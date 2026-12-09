//
//  MeetingCaptureHealthMonitor.swift
//  TalkieKit
//
//  TLK-039 capture: per-window level accounting and digital-zero detection.
//
//  FINDINGS 5: an ungranted system-audio tap delivers buffers at full cadence
//  containing digital zeros (rms = 0). Nothing in the API surface reports the
//  denial. FINDINGS 16: mic TCC denial is silent zeros too. FINDINGS 8: the tap
//  is pre-volume and pre-mute, so a muted Mac still produces real signal —
//  exact zeros therefore mean denial or a dead source, never "turned down".
//
//  So the only way a feed can report "I am not actually recording anything" is
//  this monitor. Pure value type: no hardware, fully testable.
//

#if os(macOS)
import Foundation

/// Windowed RMS/peak accounting for one capture feed, with sustained
/// digital-zero detection.
public struct MeetingCaptureHealthMonitor: Sendable {

    /// Accounting window. Short enough that the HUD meter stays live, long
    /// enough that one starved callback does not read as a dead feed.
    public static let defaultWindowDuration: TimeInterval = 1.0

    /// How long an unbroken run of digital-zero windows must last before the
    /// feed is reported unhealthy.
    ///
    /// TLK-039 does not fix this number: it is a meter-calibration value (spec
    /// "Capture → System audio feed", M1 gate). It is deliberately far below
    /// the spec's 10-minute unattended auto-stop bound, which is a separate
    /// detection-lane concern.
    public static let defaultSustainedZeroDuration: TimeInterval = 10.0

    /// One completed window of samples.
    public struct WindowSummary: Sendable, Equatable {
        public var rms: Double
        public var peak: Float
        public var sampleCount: Int
        public var duration: TimeInterval

        public init(rms: Double, peak: Float, sampleCount: Int, duration: TimeInterval) {
            self.rms = rms
            self.peak = peak
            self.sampleCount = sampleCount
            self.duration = duration
        }

        /// Exact digital silence. Not a threshold: a real source, however quiet,
        /// dithers off zero (FINDINGS 5/8).
        public var isDigitalZero: Bool { peak == 0 }
    }

    /// Rolling health for the feed, handed to the HUD and the manifest.
    public struct Health: Sendable, Equatable {
        public var lastWindow: WindowSummary
        public var consecutiveZeroWindows: Int
        public var zeroWindowSeconds: TimeInterval
        public var totalWindows: Int
        public var totalZeroWindows: Int
        /// True once the zero run reaches `sustainedZeroDuration`.
        public var isSustainedDigitalZero: Bool

        public init(lastWindow: WindowSummary, consecutiveZeroWindows: Int,
                    zeroWindowSeconds: TimeInterval, totalWindows: Int,
                    totalZeroWindows: Int, isSustainedDigitalZero: Bool) {
            self.lastWindow = lastWindow
            self.consecutiveZeroWindows = consecutiveZeroWindows
            self.zeroWindowSeconds = zeroWindowSeconds
            self.totalWindows = totalWindows
            self.totalZeroWindows = totalZeroWindows
            self.isSustainedDigitalZero = isSustainedDigitalZero
        }
    }

    public var windowDuration: TimeInterval
    public var sustainedZeroDuration: TimeInterval

    public private(set) var health: Health?
    /// True on the window where the zero run first crosses the bound, so the
    /// caller can raise one health event per episode instead of one per window.
    public private(set) var didJustBecomeSustainedZero: Bool = false

    private var sumOfSquares: Double = 0
    private var peak: Float = 0
    private var sampleCount: Int = 0
    private var windowSampleTarget: Int = 0
    private var windowSampleRate: Double = 0
    private var windowChannelCount: Int = 0
    private var consecutiveZeroWindows: Int = 0
    private var totalWindows: Int = 0
    private var totalZeroWindows: Int = 0
    private var wasSustainedZero: Bool = false

    public init(windowDuration: TimeInterval = MeetingCaptureHealthMonitor.defaultWindowDuration,
                sustainedZeroDuration: TimeInterval = MeetingCaptureHealthMonitor.defaultSustainedZeroDuration) {
        self.windowDuration = windowDuration
        self.sustainedZeroDuration = sustainedZeroDuration
    }

    public mutating func reset() {
        health = nil
        didJustBecomeSustainedZero = false
        sumOfSquares = 0
        peak = 0
        sampleCount = 0
        windowSampleTarget = 0
        windowSampleRate = 0
        windowChannelCount = 0
        consecutiveZeroWindows = 0
        totalWindows = 0
        totalZeroWindows = 0
        wasSustainedZero = false
    }

    /// Accumulate float samples from a callback. `channelCount` counts every
    /// interleaved channel, so the window closes on wall-clock duration
    /// regardless of channel layout. Returns the windows that closed.
    @discardableResult
    public mutating func ingest(_ samples: UnsafeBufferPointer<Float>,
                                sampleRate: Double,
                                channelCount: Int) -> [WindowSummary] {
        guard sampleRate > 0, channelCount > 0, !samples.isEmpty else { return [] }
        // Recompute on a format change so the window stays one wall-clock second.
        if windowSampleRate != sampleRate || windowChannelCount != channelCount {
            windowSampleRate = sampleRate
            windowChannelCount = channelCount
            windowSampleTarget = max(1, Int((windowDuration * sampleRate).rounded()) * channelCount)
            sumOfSquares = 0
            peak = 0
            sampleCount = 0
        }

        var closed: [WindowSummary] = []
        didJustBecomeSustainedZero = false

        for sample in samples {
            let magnitude = abs(sample)
            if magnitude > peak { peak = magnitude }
            sumOfSquares += Double(sample) * Double(sample)
            sampleCount += 1
            if sampleCount >= windowSampleTarget {
                closed.append(closeWindow(sampleRate: sampleRate, channelCount: channelCount))
            }
        }
        return closed
    }

    /// Array overload, for tests and non-pointer callers.
    @discardableResult
    public mutating func ingest(samples: [Float], sampleRate: Double, channelCount: Int = 1) -> [WindowSummary] {
        samples.withUnsafeBufferPointer { ingest($0, sampleRate: sampleRate, channelCount: channelCount) }
    }

    private mutating func closeWindow(sampleRate: Double, channelCount: Int) -> WindowSummary {
        let count = sampleCount
        let duration = Double(count) / (sampleRate * Double(channelCount))
        let summary = WindowSummary(
            rms: count > 0 ? (sumOfSquares / Double(count)).squareRoot() : 0,
            peak: peak,
            sampleCount: count,
            duration: duration)

        sumOfSquares = 0
        peak = 0
        sampleCount = 0

        totalWindows += 1
        if summary.isDigitalZero {
            consecutiveZeroWindows += 1
            totalZeroWindows += 1
        } else {
            consecutiveZeroWindows = 0
            wasSustainedZero = false
        }

        let zeroSeconds = Double(consecutiveZeroWindows) * duration
        let sustained = consecutiveZeroWindows > 0 && zeroSeconds >= sustainedZeroDuration
        if sustained && !wasSustainedZero { didJustBecomeSustainedZero = true }
        wasSustainedZero = sustained

        health = Health(lastWindow: summary,
                        consecutiveZeroWindows: consecutiveZeroWindows,
                        zeroWindowSeconds: zeroSeconds,
                        totalWindows: totalWindows,
                        totalZeroWindows: totalZeroWindows,
                        isSustainedDigitalZero: sustained)
        return summary
    }
}
#endif
