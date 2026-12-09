import Foundation
import AVFoundation
import XCTest
@testable import TalkieKit

final class MeetingLockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Value

    init(_ value: Value) {
        storedValue = value
    }

    func mutate(_ mutation: (inout Value) -> Void) {
        lock.withLock {
            mutation(&storedValue)
        }
    }

    var value: Value {
        lock.withLock { storedValue }
    }
}

/// Scratch session directory that cleans itself up.
final class MeetingScratch {
    let root: URL
    let sessionID: UUID
    let layout: MeetingStorageLayout

    init(sessionID: UUID = UUID()) {
        self.sessionID = sessionID
        self.root = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkie-meeting-durability-\(UUID().uuidString)", isDirectory: true)
        self.layout = MeetingStorageLayout(sessionID: sessionID, meetingRecordingsDirectory: root)
        try? FileManager.default.createDirectory(at: layout.root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func contents(of directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    func segmentFilenames(feed: MeetingFeedRole) -> [String] {
        contents(of: layout.segmentsDirectory(for: feed))
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
}

// MARK: - Buffers

/// 16 kHz mono float32: the converter runs format-only (no resampler latency),
/// so frame counts are exact and rotation is deterministic.
func makeMeetingCanonicalRateBuffer(frameCount: AVAudioFrameCount, amplitude: Float = 0.25) -> AVAudioPCMBuffer {
    makeMeetingTestBuffer(frameCount: frameCount, sampleRate: 16_000, channels: 1, amplitude: amplitude)
}

/// 48 kHz stereo float32: what a real tap delivers (FINDINGS 2).
func makeMeetingTapBuffer(frameCount: AVAudioFrameCount, amplitude: Float = 0.25) -> AVAudioPCMBuffer {
    makeMeetingTestBuffer(frameCount: frameCount, sampleRate: 48_000, channels: 2, amplitude: amplitude)
}

func makeMeetingTestBuffer(frameCount: AVAudioFrameCount, sampleRate: Double,
                channels: AVAudioChannelCount, amplitude: Float) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
    buffer.frameLength = frameCount
    let data = buffer.floatChannelData!
    for channel in 0..<Int(channels) {
        for frame in 0..<Int(frameCount) {
            data[channel][frame] = amplitude * sinf(2 * .pi * 440 * Float(frame) / Float(sampleRate))
        }
    }
    return buffer
}

let meetingTestSource = MeetingCaptureSource(deviceName: "Test Device", deviceUID: "test-uid",
                                      sampleRate: 16_000, channelCount: 1)

// MARK: - Sinks

final class MeetingRecordingSink: MeetingSegmentSink {
    private let lock = NSLock()
    private(set) var segments: [MeetingCommittedSegment] = []
    private(set) var clockRuns: [MeetingClockRun] = []
    private(set) var events: [MeetingFeedEvent] = []
    private var runCounter = 0

    func reserveClockRun(feed: MeetingFeedRole,
                         source: MeetingCaptureSource,
                         firstHostSeconds: TimeInterval,
                         firstSampleTime: Double) -> MeetingClockRun {
        lock.withLock {
            runCounter += 1
            let run = MeetingClockRun(
                id: runCounter,
                feed: feed,
                deviceName: source.deviceName,
                deviceUID: source.deviceUID,
                sampleRate: source.sampleRate,
                channelCount: source.channelCount,
                firstHostSeconds: firstHostSeconds,
                firstSampleTime: firstSampleTime,
                lastHostSeconds: firstHostSeconds,
                lastSampleTime: firstSampleTime
            )
            clockRuns.append(run)
            return run
        }
    }

    func upsertClockRun(_ run: MeetingClockRun) {
        if let index = clockRuns.firstIndex(where: { $0.id == run.id }) {
            clockRuns[index] = run
        } else {
            clockRuns.append(run)
        }
    }

    func commitSegment(_ segment: MeetingCommittedSegment) { segments.append(segment) }
    func recordEvent(_ event: MeetingFeedEvent) { events.append(event) }
}

// MARK: - Fixtures on disk

@discardableResult
func writeMeetingCommittedSegmentFile(layout: MeetingStorageLayout, feed: MeetingFeedRole,
                               index: Int, frameCount: Int) throws -> URL {
    let directory = layout.segmentsDirectory(for: feed)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = layout.segmentURL(feed: feed, index: index)
    let writer = try MeetingWAVWriter(url: url)
    try writer.append([Int16](repeating: 1_000, count: frameCount))
    try writer.finishWriting()
    try writer.sync()
    writer.close()
    return url
}

/// A `.partial` left by a writer that died mid-segment: samples on disk, header
/// still declaring zero frames.
@discardableResult
func writeMeetingPartialSegmentFile(layout: MeetingStorageLayout, feed: MeetingFeedRole,
                             index: Int, frameCount: Int) throws -> URL {
    let directory = layout.segmentsDirectory(for: feed)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = layout.partialSegmentURL(feed: feed, index: index)
    let writer = try MeetingWAVWriter(url: url)
    try writer.append([Int16](repeating: 1_000, count: frameCount))
    writer.close()
    return url
}

@discardableResult
func writeMeetingFinalizedTrack(layout: MeetingStorageLayout, feed: MeetingFeedRole) throws -> URL {
    try FileManager.default.createDirectory(at: layout.tracksDirectory, withIntermediateDirectories: true)
    let url = layout.trackURL(for: feed)
    try Data([0, 1, 2, 3]).write(to: url)
    return url
}

func makeMeetingTestManifest(sessionID: UUID, state: MeetingSessionState = .recording,
                  feeds: [MeetingFeedRole] = [.localMic, .remoteMix]) -> MeetingManifest {
    MeetingManifest(
        sessionID: sessionID,
        state: state,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        epochHostSeconds: 100,
        feeds: feeds.map { MeetingFeedConfig(feed: $0, enabled: true) }
    )
}

// MARK: - Probe

struct StubMeetingObjectProbe: MeetingObjectProbe {
    var rows: Set<UUID> = []
    var withAudioFilename: Set<UUID> = []
    var canonicals: Set<UUID> = []

    func hasObjectRow(_ sessionID: UUID) -> Bool { rows.contains(sessionID) }
    func objectHasAudioFilename(_ sessionID: UUID) -> Bool { withAudioFilename.contains(sessionID) }
    func canonicalAudioExists(_ sessionID: UUID) -> Bool { canonicals.contains(sessionID) }
}

// MARK: - Assertions

extension XCTestCase {
    func assertMeetingCanonicalWAV(_ url: URL, expectedFrames: Int? = nil,
                            file: StaticString = #filePath, line: UInt = #line) {
        do {
            let info = try MeetingWAVInspector.inspect(url)
            XCTAssertEqual(info.format, MeetingWAVFormat.canonical,
                           "\(url.lastPathComponent) is not canonical 16 kHz mono 16-bit",
                           file: file, line: line)
            XCTAssertGreaterThan(info.frameCount, 0, file: file, line: line)
            if let expectedFrames {
                XCTAssertEqual(info.frameCount, expectedFrames, file: file, line: line)
            }
            let decoded = try MeetingWAVInspector.decodedFrameCount(url)
            XCTAssertEqual(decoded.frames, info.frameCount,
                           "system decoder disagrees with the header", file: file, line: line)
        } catch {
            XCTFail("\(url.lastPathComponent) failed inspection: \(error)", file: file, line: line)
        }
    }
}
