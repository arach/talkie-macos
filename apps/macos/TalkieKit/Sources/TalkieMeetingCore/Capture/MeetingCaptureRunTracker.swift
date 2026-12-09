//
//  MeetingCaptureRunTracker.swift
//  TalkieKit
//
//  TLK-039 capture: the clock-run state machine.
//
//  Spec (Timestamps, synchronization, and drift): "A device or format change
//  closes the current clock run and starts a new one. Segment files and the
//  manifest record each run's range." Finalization fits an affine
//  sampleTime→hostTime mapping per run, so a run must never span a
//  discontinuity.
//
//  Pure value type: no Core Audio, no hardware, fully testable. Kept behind
//  `#if os(macOS)` with the rest of Capture/ — meetings are macOS-only in v1.
//

#if os(macOS)
import Foundation

/// Tracks `MeetingClockRun` boundaries and the format generation for one feed.
///
/// Two counters, deliberately distinct:
/// - `runID` advances at every boundary (format, device, rebuild, discontinuity),
///   because each of those breaks the affine sampleTime→hostTime fit.
/// - `formatGeneration` advances only when the delivered audio format identity
///   changes (a format change or a tap rebuild), because that is what forces a
///   writer to open a new file.
public struct MeetingCaptureRunTracker: Sendable {

    /// Why a run closed. `sessionStart` opens run 0 at generation 0.
    public enum BoundaryReason: String, Sendable, Equatable, CaseIterable {
        case sessionStart
        case formatChanged
        case deviceChanged
        case tapRebuilt
        case discontinuity

        /// True when the reason implies a different `AVAudioFormat` object downstream.
        public var changesFormatIdentity: Bool {
            switch self {
            case .formatChanged, .tapRebuilt: return true
            case .sessionStart, .deviceChanged, .discontinuity: return false
            }
        }
    }

    /// One callback's worth of clock information.
    public struct Observation: Sendable, Equatable {
        public var hostSeconds: TimeInterval
        public var sampleTime: Double
        public var frameCount: Int
        public var sampleRate: Double
        public var channelCount: Int
        public var deviceName: String
        public var deviceUID: String?

        public init(hostSeconds: TimeInterval, sampleTime: Double, frameCount: Int,
                    sampleRate: Double, channelCount: Int,
                    deviceName: String, deviceUID: String? = nil) {
            self.hostSeconds = hostSeconds
            self.sampleTime = sampleTime
            self.frameCount = frameCount
            self.sampleRate = sampleRate
            self.channelCount = channelCount
            self.deviceName = deviceName
            self.deviceUID = deviceUID
        }
    }

    /// Emitted when a new run opens.
    public struct Boundary: Sendable, Equatable {
        public var reason: BoundaryReason
        public var runID: Int
        public var formatGeneration: Int
        /// Host-time distance between the previous run's last buffer and this
        /// run's first. Zero at session start. This is the measured capture gap
        /// the manifest records for a rebind.
        public var gapSeconds: TimeInterval

        public init(reason: BoundaryReason, runID: Int, formatGeneration: Int, gapSeconds: TimeInterval) {
            self.reason = reason
            self.runID = runID
            self.formatGeneration = formatGeneration
            self.gapSeconds = gapSeconds
        }
    }

    /// A sample-time jump larger than this fraction of a buffer closes the run.
    ///
    /// TLK-039 acceptance requires the discontinuity at a clock-run transition
    /// to stay under one buffer duration, so anything at or beyond half a buffer
    /// is treated as a real break rather than callback jitter. Configurable so
    /// device-specific measurement can tune it without touching call sites.
    public static let defaultDiscontinuityToleranceBuffers: Double = 0.5

    public let feed: MeetingFeedRole
    public var discontinuityToleranceBuffers: Double

    public private(set) var formatGeneration: Int = 0
    public private(set) var runs: [MeetingClockRun] = []

    private var nextRunID: Int = 0
    private var lastFrameCount: Int = 0
    private var pendingReason: BoundaryReason?

    public init(feed: MeetingFeedRole,
                discontinuityToleranceBuffers: Double = MeetingCaptureRunTracker.defaultDiscontinuityToleranceBuffers) {
        self.feed = feed
        self.discontinuityToleranceBuffers = discontinuityToleranceBuffers
    }

    public var currentRun: MeetingClockRun? { runs.last }
    public var currentRunID: Int { runs.last?.id ?? 0 }

    /// Forget everything. Used between sessions.
    public mutating func reset() {
        formatGeneration = 0
        runs = []
        nextRunID = 0
        lastFrameCount = 0
        pendingReason = nil
    }

    /// Declare that the next observation opens a new run for the given reason.
    ///
    /// Called by the capture service around a tap rebuild or a reported format
    /// change, so the boundary carries the true cause instead of being inferred.
    /// A pending reason is consumed by the next observation; marking twice keeps
    /// the first reason, so a rebuild that also changes format is still one run.
    public mutating func markBoundary(_ reason: BoundaryReason) {
        guard pendingReason == nil else { return }
        pendingReason = reason
    }

    /// Feed one callback. Returns a `Boundary` when a new run opened, nil when
    /// the observation extended the current run.
    @discardableResult
    public mutating func observe(_ observation: Observation) -> Boundary? {
        let reason = pendingReason ?? detectBoundaryReason(for: observation)
        pendingReason = nil

        guard let reason else {
            extendCurrentRun(with: observation)
            return nil
        }

        let gapSeconds = runs.last.map { max(0, observation.hostSeconds - $0.lastHostSeconds) } ?? 0
        if reason.changesFormatIdentity { formatGeneration += 1 }

        let run = MeetingClockRun(
            id: nextRunID,
            feed: feed,
            deviceName: observation.deviceName,
            deviceUID: observation.deviceUID,
            sampleRate: observation.sampleRate,
            channelCount: observation.channelCount,
            firstHostSeconds: observation.hostSeconds,
            firstSampleTime: observation.sampleTime,
            lastHostSeconds: endHostSeconds(of: observation),
            lastSampleTime: observation.sampleTime + Double(observation.frameCount))
        runs.append(run)
        nextRunID += 1
        lastFrameCount = observation.frameCount

        return Boundary(reason: reason, runID: run.id,
                        formatGeneration: formatGeneration, gapSeconds: gapSeconds)
    }

    // MARK: - Internals

    private func endHostSeconds(of observation: Observation) -> TimeInterval {
        guard observation.sampleRate > 0 else { return observation.hostSeconds }
        return observation.hostSeconds + Double(observation.frameCount) / observation.sampleRate
    }

    private mutating func extendCurrentRun(with observation: Observation) {
        guard var run = runs.last else { return }
        run.lastHostSeconds = endHostSeconds(of: observation)
        run.lastSampleTime = observation.sampleTime + Double(observation.frameCount)
        runs[runs.count - 1] = run
        lastFrameCount = observation.frameCount
    }

    private func detectBoundaryReason(for observation: Observation) -> BoundaryReason? {
        guard let run = runs.last else { return .sessionStart }
        if run.sampleRate != observation.sampleRate || run.channelCount != observation.channelCount {
            return .formatChanged
        }
        if run.deviceUID != observation.deviceUID || run.deviceName != observation.deviceName {
            return .deviceChanged
        }
        guard lastFrameCount > 0 else { return nil }
        let expected = run.lastSampleTime
        let tolerance = discontinuityToleranceBuffers * Double(max(lastFrameCount, observation.frameCount))
        if abs(observation.sampleTime - expected) > tolerance { return .discontinuity }
        return nil
    }
}
#endif
