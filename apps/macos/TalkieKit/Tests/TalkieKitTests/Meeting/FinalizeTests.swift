import AVFoundation
import Foundation
import Testing
@testable import TalkieKit

@Suite("Finalize")
struct FinalizeTests {
    @Test("Clock mapper fits drifted affine runs and single-observation fallback")
    func clockMapperFitsAffineRun() throws {
        let driftedRun = MeetingClockRun(
            id: 4,
            feed: .localMic,
            deviceName: "Synthetic Mic",
            deviceUID: "synthetic-mic",
            sampleRate: 48_000,
            channelCount: 1,
            firstHostSeconds: 200,
            firstSampleTime: 1_000_000,
            lastHostSeconds: 210.001,
            lastSampleTime: 1_480_000
        )
        let mapper = try ClockMapper(run: driftedRun)

        #expect(abs(mapper.hostSeconds(forSampleTime: 1_240_000) - 205.0005) < 0.000_001)
        #expect(abs(mapper.sampleTime(forHostSeconds: 205.0005) - 1_240_000) < 0.001)
        #expect(mapper.driftPartsPerMillion < -90)
        #expect(mapper.driftPartsPerMillion > -110)

        let oneObservation = MeetingClockRun(
            id: 5,
            feed: .localMic,
            deviceName: "Synthetic Mic",
            deviceUID: nil,
            sampleRate: 44_100,
            channelCount: 1,
            firstHostSeconds: 300,
            firstSampleTime: 42,
            lastHostSeconds: 300,
            lastSampleTime: 42
        )
        let fallback = try ClockMapper(run: oneObservation)
        #expect(abs(fallback.effectiveSampleRate - 44_100) < 0.000_001)
    }

    @Test("Finalizer aligns drifted device runs, inserts measured gaps, and centers playback")
    func finalizerAlignsRunsAndGaps() throws {
        let fixture = try FinalizeFixture()
        defer { fixture.remove() }

        let tracks = try MeetingFinalizer().finalize(
            manifest: fixture.manifest,
            layout: fixture.layout,
            playbackURL: fixture.playbackURL
        )

        #expect(tracks.count == 2)
        let localTrack = try #require(tracks.first { $0.feed == .localMic })
        let remoteTrack = try #require(tracks.first { $0.feed == .remoteMix })
        #expect(abs(localTrack.duration - 2.5) < 0.000_001)
        #expect(abs(remoteTrack.duration - 2.5) < 0.000_001)
        #expect(localTrack.filledGaps.count == 2)
        #expect(abs(localTrack.filledGaps[0].start - 1.000_125) < 0.000_001)
        #expect(abs((localTrack.filledGaps[0].end ?? 0) - 1.25) < 0.000_001)
        #expect(abs(localTrack.filledGaps[1].start - 2.249_75) < 0.000_001)
        #expect(abs((localTrack.filledGaps[1].end ?? 0) - 2.5) < 0.000_001)
        #expect(remoteTrack.filledGaps.isEmpty)

        let localAudio = try DecodedAudio(url: localTrack.trackURL)
        let remoteAudio = try DecodedAudio(url: remoteTrack.trackURL)
        let playbackAudio = try DecodedAudio(url: fixture.playbackURL)
        #expect(localAudio.sampleRate == 16_000)
        #expect(remoteAudio.sampleRate == 16_000)
        #expect(playbackAudio.sampleRate == 16_000)
        #expect(localAudio.channels.count == 1)
        #expect(remoteAudio.channels.count == 1)
        #expect(playbackAudio.channels.count == 2)
        #expect(localAudio.frameCount == 40_000)
        #expect(remoteAudio.frameCount == 40_000)
        #expect(playbackAudio.frameCount == 40_000)

        #expect(localAudio.rms(channel: 0, seconds: 0.50..<0.60) > 0.2)
        #expect(localAudio.rms(channel: 0, seconds: 1.10..<1.15) < 0.01)
        #expect(localAudio.rms(channel: 0, seconds: 1.50..<1.60) > 0.2)
        #expect(localAudio.rms(channel: 0, seconds: 2.35..<2.40) < 0.01)
        #expect(remoteAudio.rms(channel: 0, seconds: 1.10..<1.15) > 0.2)

        #expect(playbackAudio.maximumMagnitude < 1.01)
        #expect(playbackAudio.maximumDifferenceBetweenChannels < 0.001)
    }

    /// The free-space preflight, in bytes, for the session that exposed the
    /// need for one: 2026-09-11, 1h39m37s, mic + a Chrome system tap, which
    /// died as a CoreAudio -40 partway through the encode. No disk is filled —
    /// this is the arithmetic that must run before a single frame is written.
    @Test("Finalize disk budget charges both float32 scratch feeds plus the encodes")
    func finalizeDiskBudgetMatchesTheFullDiskSession() throws {
        let sessionSeconds = 5_977.86
        let sessionFrameCount = Int(
            (sessionSeconds * MeetingFinalizer.canonicalSampleRate).rounded())
        #expect(sessionFrameCount == 95_645_760)

        let budget = MeetingFinalizeDiskBudget(
            feedCount: 2,
            sessionFrameCount: sessionFrameCount)

        // Both feeds render to full-length Float32 CAFs that are alive at once.
        #expect(budget.scratchBytes == 765_166_080)
        // One mono AAC per feed, and a two-channel playback mix.
        #expect(budget.encodedTrackBytes == 47_822_880)
        #expect(budget.encodedPlaybackBytes == 47_822_880)
        // Scratch and the mono tracks share the `tracks/` volume.
        #expect(budget.tracksVolumeBytes == 894_287_856)
        #expect(budget.playbackVolumeBytes == 52_605_168)
        #expect(budget.requiredBytes == 946_893_024)

        // The spec's stated peak — ~870 MB of scratch for 366 MB of committed
        // input — must sit inside the reservation, with the margin above it.
        #expect(budget.scratchBytes + budget.encodedTrackBytes
            + budget.encodedPlaybackBytes == 860_811_840)
        #expect(budget.requiredBytes > budget.scratchBytes
            + budget.encodedTrackBytes + budget.encodedPlaybackBytes)
    }

    @Test("Finalize disk budget scales with feed count and holds at zero")
    func finalizeDiskBudgetScalesWithFeeds() throws {
        let frames = 16_000 * 60
        let oneFeed = MeetingFinalizeDiskBudget(feedCount: 1, sessionFrameCount: frames)
        let twoFeeds = MeetingFinalizeDiskBudget(feedCount: 2, sessionFrameCount: frames)

        #expect(twoFeeds.scratchBytes == oneFeed.scratchBytes * 2)
        #expect(twoFeeds.encodedTrackBytes == oneFeed.encodedTrackBytes * 2)
        // The playback mix is two channels whatever the feed count.
        #expect(twoFeeds.encodedPlaybackBytes == oneFeed.encodedPlaybackBytes)

        let empty = MeetingFinalizeDiskBudget(feedCount: 0, sessionFrameCount: 0)
        #expect(empty.requiredBytes == 0)
        #expect(MeetingFinalizeDiskBudget(
            feedCount: -1, sessionFrameCount: -1).requiredBytes == 0)
    }

    /// The recorder serializes finalize failures across its control socket as
    /// `String(describing:)`, so the dump has to become the same sentence the
    /// typed error produces in process.
    @Test("A disk shortfall reads the same in process and across the socket")
    func diskShortfallCopyIsReadableFromEitherPath() throws {
        let typed = MeetingFinalizer.FinalizeError.insufficientDiskSpace(
            requiredBytes: 946_893_024,
            availableBytes: 12_582_912)
        let dumped = String(describing: typed)

        let parsed = try #require(MeetingDiskSpaceShortfall.parse(dumped))
        #expect(parsed.requiredBytes == 946_893_024)
        #expect(parsed.availableBytes == 12_582_912)

        let sentence = try #require(typed.errorDescription)
        #expect(MeetingCaptureErrorCopy.userFacingMessage(from: dumped) == sentence)
        // The socket wraps the dump in the supervisor's own prose; the copy
        // layer still has to find the shortfall inside it.
        #expect(MeetingCaptureErrorCopy.userFacingMessage(
            from: "Meeting recorder refused the command: \(dumped)") == sentence)
        // A sentence, not a case name: it names both numbers and says the
        // recording is safe.
        #expect(sentence.contains("903 MB") || sentence.contains("946.9 MB"))
        #expect(sentence.localizedCaseInsensitiveContains("already"))
        #expect(!MeetingCaptureErrorCopy.looksLikeIdentifier(sentence))
    }
}

private final class FinalizeFixture {
    let temporaryDirectory: URL
    let layout: MeetingStorageLayout
    let playbackURL: URL
    var manifest: MeetingManifest

    init() throws {
        let sessionID = UUID()
        temporaryDirectory = FileManager.default.temporaryDirectory.appending(
            path: "TalkieKit-FinalizeTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        layout = MeetingStorageLayout(
            sessionID: sessionID,
            meetingRecordingsDirectory: temporaryDirectory.appending(
                path: "MeetingRecordings",
                directoryHint: .isDirectory
            )
        )
        playbackURL = temporaryDirectory.appending(path: "Audio/\(sessionID.uuidString).m4a")
        manifest = MeetingManifest(
            sessionID: sessionID,
            state: .finalizing,
            createdAt: Date(timeIntervalSince1970: 0),
            epochHostSeconds: 1_000,
            feeds: [
                MeetingFeedConfig(feed: .localMic, enabled: true),
                MeetingFeedConfig(feed: .remoteMix, enabled: true),
            ]
        )

        try FileManager.default.createDirectory(
            at: layout.segmentsDirectory(for: .localMic),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: layout.segmentsDirectory(for: .remoteMix),
            withIntermediateDirectories: true
        )

        let localRunOne = MeetingClockRun(
            id: 0,
            feed: .localMic,
            deviceName: "Synthetic Mic A",
            deviceUID: "mic-a",
            sampleRate: 8_000,
            channelCount: 1,
            firstHostSeconds: 1_000,
            firstSampleTime: 0,
            lastHostSeconds: 1_001.000_125,
            lastSampleTime: 8_000
        )
        let localRunTwo = MeetingClockRun(
            id: 1,
            feed: .localMic,
            deviceName: "Synthetic Mic B",
            deviceUID: "mic-b",
            sampleRate: 8_000,
            channelCount: 1,
            firstHostSeconds: 1_001.25,
            firstSampleTime: 500,
            lastHostSeconds: 1_002.249_75,
            lastSampleTime: 8_500
        )
        let remoteRun = MeetingClockRun(
            id: 0,
            feed: .remoteMix,
            deviceName: "Synthetic System Tap",
            deviceUID: "system",
            sampleRate: 8_000,
            channelCount: 1,
            firstHostSeconds: 1_000,
            firstSampleTime: 10_000,
            lastHostSeconds: 1_002.5,
            lastSampleTime: 30_000
        )
        manifest.clockRuns = [localRunOne, localRunTwo, remoteRun]

        let localOne = try addSegment(
            feed: .localMic,
            index: 0,
            runID: 0,
            frameCount: 16_000,
            firstHostSeconds: 1_000,
            lastHostSeconds: 1_001.000_125,
            amplitude: 0.8
        )
        let localTwo = try addSegment(
            feed: .localMic,
            index: 1,
            runID: 1,
            frameCount: 16_000,
            firstHostSeconds: 1_001.25,
            lastHostSeconds: 1_002.249_75,
            amplitude: 0.8
        )
        let remote = try addSegment(
            feed: .remoteMix,
            index: 0,
            runID: 0,
            frameCount: 40_000,
            firstHostSeconds: 1_000,
            lastHostSeconds: 1_002.5,
            amplitude: 0.8
        )
        manifest.segments = [localOne, localTwo, remote]
    }

    func remove() {
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    private func addSegment(
        feed: MeetingFeedRole,
        index: Int,
        runID: Int,
        frameCount: Int,
        firstHostSeconds: TimeInterval,
        lastHostSeconds: TimeInterval,
        amplitude: Float
    ) throws -> MeetingCommittedSegment {
        let filename = "segment-\(index).wav"
        let url = layout.segmentsDirectory(for: feed).appending(path: filename)
        try Self.writeToneWAV(
            to: url,
            // The durability writer stores canonical 16 kHz mono WAV while
            // the clock run retains the source device's nominal rate.
            sampleRate: 16_000,
            frameCount: frameCount,
            amplitude: amplitude
        )
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let byteCount = (attributes[.size] as? NSNumber)?.intValue ?? 0
        return MeetingCommittedSegment(
            feed: feed,
            index: index,
            filename: filename,
            frameCount: frameCount,
            byteCount: byteCount,
            clockRunID: runID,
            firstHostSeconds: firstHostSeconds,
            lastHostSeconds: lastHostSeconds
        )
    }

    private static func writeToneWAV(
        to url: URL,
        sampleRate: Double,
        frameCount: Int,
        amplitude: Float
    ) throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ))
        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let buffer = try #require(AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(frameCount)
        ))
        let channel = try #require(buffer.floatChannelData?[0])
        buffer.frameLength = AVAudioFrameCount(frameCount)
        for frame in 0..<frameCount {
            channel[frame] = amplitude * sin(Float(frame) * 2 * .pi * 400 / Float(sampleRate))
        }
        try file.write(from: buffer)
    }
}

private struct DecodedAudio {
    let sampleRate: Double
    let channels: [[Float]]

    init(url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        sampleRate = file.processingFormat.sampleRate
        let buffer = try #require(AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: AVAudioFrameCount(file.length)
        ))
        try file.read(into: buffer)
        let channelData = try #require(buffer.floatChannelData)
        channels = (0..<Int(file.processingFormat.channelCount)).map { channel in
            Array(UnsafeBufferPointer(
                start: channelData[channel],
                count: Int(buffer.frameLength)
            ))
        }
    }

    var frameCount: Int { channels.first?.count ?? 0 }

    var maximumMagnitude: Float {
        channels.flatMap { $0 }.reduce(0) { max($0, abs($1)) }
    }

    var maximumDifferenceBetweenChannels: Float {
        guard channels.count == 2 else { return .infinity }
        return zip(channels[0], channels[1]).reduce(0) {
            max($0, abs($1.0 - $1.1))
        }
    }

    func rms(channel: Int, seconds: Range<TimeInterval>) -> Float {
        let start = max(0, Int((seconds.lowerBound * sampleRate).rounded()))
        let end = min(frameCount, Int((seconds.upperBound * sampleRate).rounded()))
        guard end > start else { return 0 }
        let sum = channels[channel][start..<end].reduce(Float(0)) { partial, sample in
            partial + (sample * sample)
        }
        return sqrt(sum / Float(end - start))
    }
}
