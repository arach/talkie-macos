//
//  CaptureLogicTests.swift
//  TalkieKitTests
//
//  TLK-039 Lane B: the capture logic that can be exercised without audio
//  hardware — the clock-run / format-generation state machine, digital-zero
//  window detection, and bundle-ID scope matching.
//

#if os(macOS)
import CoreAudio
import Foundation
import Testing
@testable import TalkieKit

@Suite("CaptureLogic")
struct CaptureLogicTests {

    // MARK: - Helpers

    private static let sampleRate: Double = 48_000
    private static let framesPerBuffer = 512
    private static var bufferSeconds: TimeInterval { Double(framesPerBuffer) / sampleRate }

    /// Builds a contiguous stream of observations starting at run origin.
    private static func observation(index: Int,
                                    sampleRate: Double = CaptureLogicTests.sampleRate,
                                    channelCount: Int = 2,
                                    deviceName: String = "System audio (com.example.meet)",
                                    deviceUID: String? = "aggregate-1",
                                    hostOffset: TimeInterval = 0,
                                    sampleOffset: Double = 0)
    -> MeetingCaptureRunTracker.Observation {
        MeetingCaptureRunTracker.Observation(
            hostSeconds: 100 + Double(index) * bufferSeconds + hostOffset,
            sampleTime: Double(index * framesPerBuffer) + sampleOffset,
            frameCount: framesPerBuffer,
            sampleRate: sampleRate,
            channelCount: channelCount,
            deviceName: deviceName,
            deviceUID: deviceUID)
    }

    private static func process(_ objectID: AudioObjectID, _ pid: pid_t, _ bundleID: String,
                                input: Bool = false, output: Bool = true) -> AudioProcessInfo {
        AudioProcessInfo(objectID: objectID, pid: pid, bundleID: bundleID,
                         isRunningInput: input, isRunningOutput: output)
    }

    // MARK: - Clock runs

    @Test("First observation opens run 0 at format generation 0")
    func firstObservationOpensSessionStartRun() {
        var tracker = MeetingCaptureRunTracker(feed: .remoteMix)
        let boundary = tracker.observe(Self.observation(index: 0))

        #expect(boundary?.reason == .sessionStart)
        #expect(boundary?.runID == 0)
        #expect(boundary?.formatGeneration == 0)
        #expect(boundary?.gapSeconds == 0)
        #expect(tracker.runs.count == 1)
        #expect(tracker.runs[0].feed == .remoteMix)
        #expect(tracker.runs[0].sampleRate == Self.sampleRate)
    }

    @Test("Contiguous buffers extend one run and advance its range")
    func contiguousBuffersExtendTheRun() {
        var tracker = MeetingCaptureRunTracker(feed: .remoteMix)
        for index in 0..<20 {
            let boundary = tracker.observe(Self.observation(index: index))
            #expect((index == 0) == (boundary != nil))
        }

        #expect(tracker.runs.count == 1)
        #expect(tracker.formatGeneration == 0)
        let run = try! #require(tracker.currentRun)
        #expect(run.firstSampleTime == 0)
        #expect(run.lastSampleTime == Double(20 * Self.framesPerBuffer))
        #expect(run.lastHostSeconds > run.firstHostSeconds)
    }

    @Test("A format change closes the run and bumps the format generation")
    func formatChangeBumpsGeneration() {
        var tracker = MeetingCaptureRunTracker(feed: .remoteMix)
        tracker.observe(Self.observation(index: 0))
        tracker.observe(Self.observation(index: 1))

        let boundary = tracker.observe(MeetingCaptureRunTracker.Observation(
            hostSeconds: 100 + 2 * Self.bufferSeconds,
            sampleTime: 0,
            frameCount: Self.framesPerBuffer,
            sampleRate: 44_100,
            channelCount: 2,
            deviceName: "System audio (com.example.meet)",
            deviceUID: "aggregate-1"))

        #expect(boundary?.reason == .formatChanged)
        #expect(boundary?.runID == 1)
        #expect(boundary?.formatGeneration == 1)
        #expect(tracker.runs.count == 2)
        #expect(tracker.runs[1].sampleRate == 44_100)
    }

    @Test("A device change closes the run but leaves the format generation alone")
    func deviceChangeKeepsFormatGeneration() {
        var tracker = MeetingCaptureRunTracker(feed: .remoteMix)
        tracker.observe(Self.observation(index: 0))

        let boundary = tracker.observe(Self.observation(index: 1, deviceUID: "aggregate-2"))

        #expect(boundary?.reason == .deviceChanged)
        #expect(boundary?.formatGeneration == 0)
        #expect(tracker.formatGeneration == 0)
        #expect(tracker.runs.count == 2)
    }

    @Test("A marked tap rebuild wins over inference and reports the measured gap")
    func markedRebuildReportsGap() {
        var tracker = MeetingCaptureRunTracker(feed: .remoteMix)
        for index in 0..<4 { tracker.observe(Self.observation(index: index)) }
        let lastHost = try! #require(tracker.currentRun).lastHostSeconds

        tracker.markBoundary(.tapRebuilt)
        // The rebuilt aggregate has a new UID and restarts sample time at zero,
        // 250 ms later — exactly the shape of a real rebind.
        let boundary = tracker.observe(MeetingCaptureRunTracker.Observation(
            hostSeconds: lastHost + 0.25,
            sampleTime: 0,
            frameCount: Self.framesPerBuffer,
            sampleRate: Self.sampleRate,
            channelCount: 2,
            deviceName: "System audio (com.example.meet)",
            deviceUID: "aggregate-2"))

        #expect(boundary?.reason == .tapRebuilt)
        #expect(boundary?.formatGeneration == 1)
        #expect(abs((boundary?.gapSeconds ?? 0) - 0.25) < 0.001)
        #expect(tracker.runs.count == 2)
    }

    @Test("Marking twice before the next buffer still produces one run")
    func repeatedMarkingProducesOneRun() {
        var tracker = MeetingCaptureRunTracker(feed: .remoteMix)
        tracker.observe(Self.observation(index: 0))
        tracker.markBoundary(.tapRebuilt)
        tracker.markBoundary(.formatChanged)
        tracker.observe(Self.observation(index: 1, deviceUID: "aggregate-2"))

        #expect(tracker.runs.count == 2)
        #expect(tracker.formatGeneration == 1)
    }

    @Test("A sample-time jump is a discontinuity, not a format change")
    func sampleTimeJumpOpensDiscontinuityRun() {
        var tracker = MeetingCaptureRunTracker(feed: .remoteMix)
        for index in 0..<3 { tracker.observe(Self.observation(index: index)) }

        // Three buffers' worth of samples never arrived.
        let boundary = tracker.observe(Self.observation(index: 6))

        #expect(boundary?.reason == .discontinuity)
        #expect(boundary?.formatGeneration == 0)
        #expect(tracker.runs.count == 2)
    }

    @Test("Sample-time jitter inside the tolerance keeps the run open")
    func subBufferJitterDoesNotBreakTheRun() {
        var tracker = MeetingCaptureRunTracker(feed: .remoteMix)
        tracker.observe(Self.observation(index: 0))
        let tolerated = Double(Self.framesPerBuffer) * MeetingCaptureRunTracker.defaultDiscontinuityToleranceBuffers - 1

        let boundary = tracker.observe(Self.observation(index: 1, sampleOffset: tolerated))

        #expect(boundary == nil)
        #expect(tracker.runs.count == 1)
    }

    @Test("Reset clears runs and the format generation")
    func resetClearsState() {
        var tracker = MeetingCaptureRunTracker(feed: .remoteMix)
        tracker.observe(Self.observation(index: 0))
        tracker.markBoundary(.tapRebuilt)
        tracker.observe(Self.observation(index: 1, deviceUID: "aggregate-2"))
        #expect(tracker.formatGeneration == 1)

        tracker.reset()

        #expect(tracker.runs.isEmpty)
        #expect(tracker.formatGeneration == 0)
        #expect(tracker.currentRun == nil)
        #expect(tracker.observe(Self.observation(index: 0))?.reason == .sessionStart)
    }

    @Test("Every run boundary produces a manifest-shaped MeetingClockRun")
    func runsCarryManifestRanges() {
        var tracker = MeetingCaptureRunTracker(feed: .remoteMix)
        for index in 0..<5 { tracker.observe(Self.observation(index: index)) }
        tracker.markBoundary(.tapRebuilt)
        for index in 0..<5 {
            tracker.observe(Self.observation(index: index, deviceUID: "aggregate-2", hostOffset: 1))
        }

        #expect(tracker.runs.map(\.id) == [0, 1])
        for run in tracker.runs {
            #expect(run.lastHostSeconds >= run.firstHostSeconds)
            #expect(run.lastSampleTime > run.firstSampleTime)
            #expect(run.channelCount == 2)
        }
    }

    // MARK: - Zero-window health

    @Test("Digital-zero buffers accumulate zero windows and go sustained on the bound")
    func sustainedDigitalZeroIsDetected() {
        // FINDINGS 5: a denied tap delivers full-cadence zeros with no error.
        var monitor = MeetingCaptureHealthMonitor(windowDuration: 1, sustainedZeroDuration: 3)
        let silence = [Float](repeating: 0, count: Int(Self.sampleRate))

        for windowIndex in 1...5 {
            monitor.ingest(samples: silence, sampleRate: Self.sampleRate, channelCount: 1)
            let health = try! #require(monitor.health)
            #expect(health.consecutiveZeroWindows == windowIndex)
            #expect(health.totalZeroWindows == windowIndex)
            #expect(health.lastWindow.isDigitalZero)
            #expect(health.isSustainedDigitalZero == (windowIndex >= 3))
            #expect(monitor.didJustBecomeSustainedZero == (windowIndex == 3))
        }
    }

    @Test("Real signal reports RMS and never counts as a zero window")
    func realSignalIsHealthy() {
        var monitor = MeetingCaptureHealthMonitor(windowDuration: 1, sustainedZeroDuration: 3)
        let tone = [Float](repeating: 0.5, count: Int(Self.sampleRate))

        monitor.ingest(samples: tone, sampleRate: Self.sampleRate, channelCount: 1)
        let health = try! #require(monitor.health)

        #expect(abs(health.lastWindow.rms - 0.5) < 0.0001)
        #expect(health.lastWindow.peak == 0.5)
        #expect(!health.lastWindow.isDigitalZero)
        #expect(health.consecutiveZeroWindows == 0)
        #expect(!health.isSustainedDigitalZero)
    }

    @Test("A single non-zero sample breaks the zero run")
    func oneNonZeroSampleBreaksTheZeroRun() {
        var monitor = MeetingCaptureHealthMonitor(windowDuration: 1, sustainedZeroDuration: 3)
        let silence = [Float](repeating: 0, count: Int(Self.sampleRate))
        for _ in 0..<4 { monitor.ingest(samples: silence, sampleRate: Self.sampleRate, channelCount: 1) }
        #expect(try! #require(monitor.health).isSustainedDigitalZero)

        var almostSilence = silence
        almostSilence[12_345] = 1e-6
        monitor.ingest(samples: almostSilence, sampleRate: Self.sampleRate, channelCount: 1)

        let health = try! #require(monitor.health)
        #expect(health.consecutiveZeroWindows == 0)
        #expect(!health.isSustainedDigitalZero)
        #expect(health.totalZeroWindows == 4)
        #expect(health.totalWindows == 5)
    }

    @Test("A partial window does not close")
    func partialWindowDoesNotClose() {
        var monitor = MeetingCaptureHealthMonitor(windowDuration: 1, sustainedZeroDuration: 3)
        let closed = monitor.ingest(samples: [Float](repeating: 0, count: 1_000),
                                    sampleRate: Self.sampleRate, channelCount: 1)
        #expect(closed.isEmpty)
        #expect(monitor.health == nil)
    }

    @Test("Interleaved channels close the window on wall-clock duration")
    func interleavedChannelsUseWallClockWindows() {
        var monitor = MeetingCaptureHealthMonitor(windowDuration: 1, sustainedZeroDuration: 10)
        // One second of stereo audio is two seconds' worth of samples.
        let stereoSecond = [Float](repeating: 0.25, count: Int(Self.sampleRate) * 2)

        let closed = monitor.ingest(samples: stereoSecond, sampleRate: Self.sampleRate, channelCount: 2)

        #expect(closed.count == 1)
        #expect(abs(closed[0].duration - 1.0) < 0.0001)
    }

    @Test("A sample-rate change resizes the window instead of stretching it")
    func formatChangeResizesHealthWindow() {
        var monitor = MeetingCaptureHealthMonitor(windowDuration: 1, sustainedZeroDuration: 10)
        monitor.ingest(samples: [Float](repeating: 0.5, count: Int(Self.sampleRate)),
                       sampleRate: Self.sampleRate, channelCount: 1)
        #expect(monitor.health?.totalWindows == 1)

        // The tap rebuilt at 44.1 kHz; one second is now 44_100 samples.
        let closed = monitor.ingest(samples: [Float](repeating: 0.5, count: 44_100),
                                    sampleRate: 44_100, channelCount: 1)

        #expect(closed.count == 1)
        #expect(abs(closed[0].duration - 1.0) < 0.0001)
        #expect(monitor.health?.totalWindows == 2)
    }

    @Test("Reset clears health accounting")
    func healthResetClearsAccounting() {
        var monitor = MeetingCaptureHealthMonitor(windowDuration: 1, sustainedZeroDuration: 2)
        let silence = [Float](repeating: 0, count: Int(Self.sampleRate) * 3)
        monitor.ingest(samples: silence, sampleRate: Self.sampleRate, channelCount: 1)
        #expect(monitor.health != nil)

        monitor.reset()

        #expect(monitor.health == nil)
        #expect(!monitor.didJustBecomeSustainedZero)
    }

    // MARK: - Registry bundle matching

    @Test("Bundle-ID matching is case-insensitive substring matching")
    func bundleMatchingIsCaseInsensitiveSubstring() {
        let processes = [
            Self.process(10, 100, "com.google.Chrome"),
            Self.process(11, 101, "com.google.Chrome.helper"),
            Self.process(12, 102, "us.zoom.xos"),
            Self.process(13, 103, "com.apple.Music"),
        ]

        let matched = AudioProcessRegistry.filter(processes, bundleIDSubstrings: ["com.google.chrome"])

        #expect(matched.map(\.objectID) == [10, 11])
    }

    @Test("One bundle ID can resolve to several helper process objects")
    func oneBundleIDResolvesToManyHelpers() {
        // FINDINGS 13: Chrome rides audio helpers, one per renderer group.
        let processes = [
            Self.process(20, 200, "com.google.Chrome.helper"),
            Self.process(21, 201, "com.google.Chrome.helper"),
            Self.process(22, 202, "com.google.Chrome.helper.plugin"),
        ]

        let matched = AudioProcessRegistry.filter(processes, bundleIDSubstrings: ["com.google.Chrome.helper"])

        #expect(matched.count == 3)
    }

    @Test("An empty scope matches nothing rather than widening to everything")
    func emptyScopeMatchesNothing() {
        let processes = [Self.process(30, 300, "us.zoom.xos")]

        #expect(AudioProcessRegistry.filter(processes, bundleIDSubstrings: []).isEmpty)
        #expect(AudioProcessRegistry.filter(processes, bundleIDSubstrings: ["", "   "]).isEmpty)
    }

    @Test("Processes with no bundle ID never match")
    func blankBundleIDsNeverMatch() {
        let processes = [
            Self.process(40, 400, ""),
            Self.process(41, 401, "us.zoom.xos"),
        ]

        let matched = AudioProcessRegistry.filter(processes, bundleIDSubstrings: ["us.zoom"])

        #expect(matched.map(\.objectID) == [41])
    }

    @Test("Matches are deduplicated and ordered so rebind comparison is stable")
    func matchesAreDeduplicatedAndOrdered() {
        let duplicate = Self.process(50, 500, "us.zoom.xos")
        let processes = [
            Self.process(52, 520, "us.zoom.xos"),
            duplicate,
            Self.process(51, 510, "us.zoom.xos"),
            duplicate,
        ]

        let matched = AudioProcessRegistry.filter(processes, bundleIDSubstrings: ["us.zoom.xos"])

        #expect(matched.map(\.objectID) == [50, 51, 52])
        #expect(matched.map(\.pid) == [500, 510, 520])
    }

    @Test("Several scope entries union their matches")
    func severalScopeEntriesUnion() {
        let processes = [
            Self.process(60, 600, "com.google.Chrome.helper"),
            Self.process(61, 610, "us.zoom.xos"),
            Self.process(62, 620, "com.apple.Music"),
        ]

        let matched = AudioProcessRegistry.filter(
            processes, bundleIDSubstrings: ["us.zoom", "com.google.Chrome"])

        #expect(matched.map(\.objectID) == [60, 61])
    }

    // MARK: - Scope description

    @Test("Scope description names the true scope for disclosure copy")
    func scopeDescriptionIsHonest() {
        if #available(macOS 14.4, *) {
            let browser = SystemAudioTapService.describe(.processes(bundleIDs: ["com.google.Chrome"]))
            #expect(browser.contains("com.google.Chrome"))
            #expect(SystemAudioTapService.describe(.global).contains("all processes"))
            #expect(SystemAudioTapService.bundleIDs(of: .global).isEmpty)
            #expect(SystemAudioTapService.bundleIDs(of: .processes(bundleIDs: ["us.zoom.xos"])) == ["us.zoom.xos"])
        }
    }
}
#endif
