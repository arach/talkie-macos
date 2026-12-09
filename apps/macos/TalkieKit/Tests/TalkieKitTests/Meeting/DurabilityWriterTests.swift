import Foundation
import AVFoundation
import XCTest
@testable import TalkieKit

/// TLK-039 Lane A: the committed-segment writer's two-phase commit, backpressure
/// bound, and crash windows. No audio hardware, no network.
final class MeetingDurabilityWriterTests: XCTestCase {

    private let packetFrames: AVAudioFrameCount = 1_600   // 0.1 s at 16 kHz
    private let packetDuration: TimeInterval = 0.1

    private func makeWriter(_ scratch: MeetingScratch,
                            feed: MeetingFeedRole = .localMic,
                            configure: (inout CommittedSegmentWriterConfiguration) -> Void = { _ in },
                            callbacks: CommittedSegmentWriterCallbacks = .init(),
                            sink: MeetingSegmentSink? = nil) throws -> CommittedSegmentWriter {
        var configuration = CommittedSegmentWriterConfiguration()
        configuration.drainMode = .manual
        configuration.segmentInterval = 0.5
        configure(&configuration)
        let writer = CommittedSegmentWriter(feed: feed, layout: scratch.layout,
                                            configuration: configuration,
                                            callbacks: callbacks, sink: sink)
        try writer.start()
        return writer
    }

    private func feed(_ writer: CommittedSegmentWriter, packets: Int, startingAt start: TimeInterval = 0,
                      source: MeetingCaptureSource = meetingTestSource) {
        for index in 0..<packets {
            let hostSeconds = start + Double(index) * packetDuration
            writer.enqueue(buffer: makeMeetingCanonicalRateBuffer(frameCount: packetFrames),
                           hostSeconds: hostSeconds,
                           sampleTime: hostSeconds * 16_000,
                           source: source)
        }
    }

    // MARK: - Happy path

    func testRotatesAtThirtySecondEquivalentAndCommitsEverySegment() throws {
        let scratch = MeetingScratch()
        let sink = MeetingRecordingSink()
        let writer = try makeWriter(scratch, sink: sink)

        feed(writer, packets: 12)          // 1.2 s → 0.5 + 0.5 + 0.2
        writer.drainPending()
        let summary = writer.finish()

        XCTAssertEqual(summary.segments.count, 3)
        XCTAssertEqual(summary.segments.map(\.index), [0, 1, 2])
        XCTAssertEqual(summary.segments.map(\.frameCount), [8_000, 8_000, 3_200])
        // Only committed segments reach the sink, and every one of them exists.
        XCTAssertEqual(sink.segments.map(\.filename), summary.segments.map(\.filename))
        for segment in summary.segments {
            let url = scratch.layout.segmentsDirectory(for: .localMic)
                .appendingPathComponent(segment.filename)
            assertMeetingCanonicalWAV(url, expectedFrames: segment.frameCount)
            XCTAssertEqual(segment.byteCount, DurableFile.fileSize(of: url))
        }
        // Nothing uncommitted is left behind.
        XCTAssertFalse(scratch.segmentFilenames(feed: .localMic).contains { $0.hasSuffix(".partial") })
        XCTAssertEqual(summary.telemetry.droppedPackets, 0)
        XCTAssertGreaterThan(summary.telemetry.peakAmplitude, 0,
                             "a non-silent input must not commit as digital zeros (FINDINGS 5/16)")
    }

    func testDownmixesAndResamplesRealTapFormatToCanonical() throws {
        let scratch = MeetingScratch()
        let writer = try makeWriter(scratch, feed: .remoteMix) { $0.segmentInterval = 30 }
        let tapSource = MeetingCaptureSource(deviceName: "Tap", deviceUID: "tap",
                                             sampleRate: 48_000, channelCount: 2)

        for index in 0..<10 {
            let hostSeconds = Double(index) * 0.1
            writer.enqueue(buffer: makeMeetingTapBuffer(frameCount: 4_800),
                           hostSeconds: hostSeconds,
                           sampleTime: hostSeconds * 48_000,
                           source: tapSource)
        }
        writer.drainPending()
        let summary = writer.finish()

        XCTAssertEqual(summary.segments.count, 1)
        let segment = try XCTUnwrap(summary.segments.first)
        // 1.0 s of 48 kHz stereo → ~16 000 frames of 16 kHz mono.
        XCTAssertEqual(Double(segment.frameCount), 16_000, accuracy: 200)
        assertMeetingCanonicalWAV(scratch.layout.segmentURL(feed: .remoteMix, index: 0))
    }

    func testDedicatedWriterThreadCommitsTheSameSegments() throws {
        let scratch = MeetingScratch()
        let sink = MeetingRecordingSink()
        let writer = try makeWriter(scratch, configure: { $0.drainMode = .dedicatedThread }, sink: sink)

        feed(writer, packets: 12)
        writer.flush()
        let summary = writer.finish()

        XCTAssertEqual(summary.segments.count, 3)
        XCTAssertEqual(summary.segments.map(\.frameCount), [8_000, 8_000, 3_200])
        XCTAssertEqual(sink.segments.count, 3)
    }

    // MARK: - Validation gate

    func testValidationFailureNeverLeavesARenamedSegment() throws {
        let scratch = MeetingScratch()
        let sink = MeetingRecordingSink()
        let failures = MeetingLockedValue<[Int]>([])
        let terminalFailureCount = MeetingLockedValue(0)
        var callbacks = CommittedSegmentWriterCallbacks()
        callbacks.onValidationFailure = { index, _ in failures.mutate { $0.append(index) } }
        callbacks.onTerminalFailure = { _ in terminalFailureCount.mutate { $0 += 1 } }

        struct Rejected: Error {}
        let writer = try makeWriter(scratch, configure: { configuration in
            configuration.validate = { _, _ in throw Rejected() }
        }, callbacks: callbacks, sink: sink)

        feed(writer, packets: 12)
        writer.drainPending()
        let summary = writer.finish()

        XCTAssertTrue(summary.segments.isEmpty, "a segment that failed validation must not be committed")
        XCTAssertTrue(sink.segments.isEmpty, "only committed segments may appear in the manifest")
        let filenames = scratch.segmentFilenames(feed: .localMic)
        XCTAssertFalse(filenames.contains { $0.hasSuffix(".wav") },
                       "no segment-NNNN.wav may exist for a file that failed validation")
        XCTAssertFalse(filenames.contains { $0.hasSuffix(".partial") })
        XCTAssertTrue(filenames.allSatisfy { $0.hasSuffix(".problem") })
        XCTAssertEqual(failures.value, [0], "validation loss is terminal; later packets are not recorded")
        XCTAssertEqual(terminalFailureCount.value, 1)
        XCTAssertEqual(summary.telemetry.validationFailures, 1)
        XCTAssertEqual(writer.currentState, .failed)
    }

    func testDefaultValidatorRejectsAFrameCountMismatch() throws {
        let scratch = MeetingScratch()
        try FileManager.default.createDirectory(at: scratch.layout.segmentsDirectory(for: .localMic),
                                                withIntermediateDirectories: true)
        let url = try writeMeetingCommittedSegmentFile(layout: scratch.layout, feed: .localMic,
                                                index: 0, frameCount: 4_000)
        let validator = MeetingSegmentValidator()
        XCTAssertNoThrow(try validator.validate(url, expectedFrameCount: 4_000))
        XCTAssertThrowsError(try validator.validate(url, expectedFrameCount: 5_000))
    }

    // MARK: - Backpressure

    func testBacklogOverflowDropsPacketsRecordsAGapAndNeverBlocks() throws {
        let scratch = MeetingScratch()
        let sink = MeetingRecordingSink()
        let gaps = MeetingLockedValue<[MeetingWriterGap]>([])
        var callbacks = CommittedSegmentWriterCallbacks()
        callbacks.onGap = { gap in gaps.mutate { $0.append(gap) } }

        // 0.25 s of backlog: two 0.1 s packets fit, the third does not.
        let writer = try makeWriter(scratch, configure: { $0.backlogSeconds = 0.25 },
                                    callbacks: callbacks, sink: sink)

        XCTAssertTrue(writer.enqueue(buffer: makeMeetingCanonicalRateBuffer(frameCount: packetFrames),
                                     hostSeconds: 0.0, sampleTime: 0, source: meetingTestSource))
        XCTAssertTrue(writer.enqueue(buffer: makeMeetingCanonicalRateBuffer(frameCount: packetFrames),
                                     hostSeconds: 0.1, sampleTime: 1_600, source: meetingTestSource))
        XCTAssertFalse(writer.enqueue(buffer: makeMeetingCanonicalRateBuffer(frameCount: packetFrames),
                                      hostSeconds: 0.2, sampleTime: 3_200, source: meetingTestSource),
                       "the callback must be told the packet was dropped, never blocked")
        XCTAssertFalse(writer.enqueue(buffer: makeMeetingCanonicalRateBuffer(frameCount: packetFrames),
                                      hostSeconds: 0.3, sampleTime: 4_800, source: meetingTestSource))

        writer.drainPending()
        // Capture resumes after the writer caught up.
        writer.enqueue(buffer: makeMeetingCanonicalRateBuffer(frameCount: packetFrames),
                       hostSeconds: 0.4, sampleTime: 6_400, source: meetingTestSource)
        writer.drainPending()
        let summary = writer.finish()

        XCTAssertEqual(summary.telemetry.droppedPackets, 2)
        XCTAssertEqual(summary.telemetry.droppedSeconds, 0.2, accuracy: 0.001)
        XCTAssertEqual(summary.telemetry.highWaterPackets, 2)
        XCTAssertEqual(summary.telemetry.highWaterSeconds, 0.2, accuracy: 0.001)

        XCTAssertEqual(gaps.value.count, 1)
        let gap = try XCTUnwrap(gaps.value.first)
        XCTAssertEqual(gap.droppedPackets, 2)
        XCTAssertEqual(gap.startHostSeconds, 0.2, accuracy: 0.001)
        XCTAssertEqual(gap.endHostSeconds, 0.4, accuracy: 0.001)

        // The hole lands *between* two segments, which is what makes it
        // measurable at finalize time.
        XCTAssertEqual(summary.segments.count, 2)
        XCTAssertEqual(summary.segments[0].lastHostSeconds, 0.2, accuracy: 0.001)
        XCTAssertEqual(summary.segments[1].firstHostSeconds, 0.4, accuracy: 0.001)
        XCTAssertTrue(sink.events.contains { $0.kind == .writerStalled })
    }

    func testMeasuredCaptureGapClosesTheSegment() throws {
        let scratch = MeetingScratch()
        let writer = try makeWriter(scratch) { $0.segmentInterval = 30 }

        feed(writer, packets: 3, startingAt: 0)          // covers 0.0 → 0.3
        writer.drainPending()
        feed(writer, packets: 3, startingAt: 5.0)        // feed came back 4.7 s later
        writer.drainPending()
        let summary = writer.finish()

        XCTAssertEqual(summary.segments.count, 2)
        XCTAssertEqual(summary.gaps.count, 1)
        XCTAssertEqual(summary.gaps[0].startHostSeconds, 0.3, accuracy: 0.001)
        XCTAssertEqual(summary.gaps[0].endHostSeconds, 5.0, accuracy: 0.001)
        XCTAssertEqual(summary.gaps[0].droppedPackets, 0)
    }

    func testDeviceSwitchClosesTheClockRunAndTheSegment() throws {
        let scratch = MeetingScratch()
        let sink = MeetingRecordingSink()
        let writer = try makeWriter(scratch, configure: { $0.segmentInterval = 30 }, sink: sink)

        feed(writer, packets: 3, startingAt: 0)
        writer.drainPending()
        let airpods = MeetingCaptureSource(deviceName: "AirPods", deviceUID: "airpods",
                                           sampleRate: 16_000, channelCount: 1)
        feed(writer, packets: 3, startingAt: 0.3, source: airpods)
        writer.drainPending()
        let summary = writer.finish()

        XCTAssertEqual(summary.segments.count, 2)
        XCTAssertEqual(summary.clockRuns.count, 2)
        XCTAssertNotEqual(summary.segments[0].clockRunID, summary.segments[1].clockRunID)
        XCTAssertTrue(sink.events.contains { $0.kind == .deviceSwitched })
    }

    // MARK: - Storage exhaustion

    func testStorageExhaustionStopsCleanlyAtTheLastCommittedSegment() throws {
        let scratch = MeetingScratch()
        let sink = MeetingRecordingSink()
        let exhaustion = MeetingLockedValue<DurableFileError?>(nil)
        let terminalFailureCount = MeetingLockedValue(0)
        var callbacks = CommittedSegmentWriterCallbacks()
        callbacks.onStorageExhausted = { error in exhaustion.mutate { $0 = error } }
        callbacks.onTerminalFailure = { _ in terminalFailureCount.mutate { $0 += 1 } }

        let writer = try makeWriter(scratch, configure: { configuration in
            configuration.makeSegmentFile = { url in
                let index = MeetingSessionArtifacts.segmentIndex(from: url.lastPathComponent) ?? 0
                if index >= 1 {
                    throw DurableFileError.storageExhausted(path: url.path, code: ENOSPC)
                }
                return try MeetingWAVWriter(url: url, format: .canonical)
            }
        }, callbacks: callbacks, sink: sink)

        feed(writer, packets: 12)
        writer.drainPending()
        let summary = writer.finish()

        XCTAssertTrue(summary.stoppedByStorageExhaustion)
        XCTAssertEqual(summary.segments.count, 1, "committed segments stay recoverable")
        assertMeetingCanonicalWAV(scratch.layout.segmentURL(feed: .localMic, index: 0), expectedFrames: 8_000)
        XCTAssertEqual(exhaustion.value?.isStorageExhausted, true)
        XCTAssertEqual(terminalFailureCount.value, 1)
        XCTAssertTrue(sink.events.contains { $0.kind == .storageExhausted })
        XCTAssertFalse(writer.enqueue(buffer: makeMeetingCanonicalRateBuffer(frameCount: packetFrames),
                                      hostSeconds: 9, sampleTime: 0, source: meetingTestSource),
                       "a stopped writer must refuse further packets")
    }

    // MARK: - Crash windows

    func testCrashMidSegmentLeavesAPartialAndNoManifestEntry() throws {
        let scratch = MeetingScratch()
        let store = MeetingManifestStore(layout: scratch.layout)
        let journal = MeetingSegmentJournal(store: store, manifest: makeMeetingTestManifest(sessionID: scratch.sessionID))
        let writer = try makeWriter(scratch, configure: { $0.segmentInterval = 30 }, sink: journal)

        feed(writer, packets: 4)
        writer.drainPending()
        // No finish(): this is `kill -9` during a segment.

        let filenames = scratch.segmentFilenames(feed: .localMic)
        XCTAssertEqual(filenames, ["segment-0000.partial"])
        let manifest = try XCTUnwrap(try store.load())
        XCTAssertTrue(manifest.segments.isEmpty,
                      "an uncommitted segment must never appear in the manifest")

        let artifacts = MeetingSessionArtifacts.scan(layout: scratch.layout)
        XCTAssertEqual(artifacts.partialSegments.count, 1)
        XCTAssertTrue(artifacts.committedSegments.isEmpty)
    }

    func testJournalManifestHoldsOnlyCommittedSegments() throws {
        let scratch = MeetingScratch()
        let store = MeetingManifestStore(layout: scratch.layout)
        let journal = MeetingSegmentJournal(store: store, manifest: makeMeetingTestManifest(sessionID: scratch.sessionID))
        let writer = try makeWriter(scratch, sink: journal)

        feed(writer, packets: 12)
        writer.drainPending()
        let summary = writer.finish()

        let manifest = try XCTUnwrap(try store.load())
        XCTAssertEqual(manifest.segments.count, summary.segments.count)
        XCTAssertEqual(manifest.segments.map(\.filename), summary.segments.map(\.filename))
        XCTAssertEqual(manifest.clockRuns.count, 1)
        for segment in manifest.segments {
            XCTAssertTrue(scratch.exists(scratch.layout.segmentsDirectory(for: .localMic)
                .appendingPathComponent(segment.filename)))
            XCTAssertTrue(manifest.clockRuns.contains { $0.id == segment.clockRunID },
                          "the manifest must never reference a clock run it does not contain")
        }
        XCTAssertEqual(manifest.committedDuration(for: .localMic), 1.2, accuracy: 0.001)
    }

    func testAbandonKeepsCommittedSegmentsAndDropsTheOpenOne() throws {
        let scratch = MeetingScratch()
        let writer = try makeWriter(scratch)

        feed(writer, packets: 7)   // one full segment + 0.2 s open
        writer.drainPending()
        writer.abandon()

        XCTAssertEqual(scratch.segmentFilenames(feed: .localMic), ["segment-0000.wav"])
    }
}
