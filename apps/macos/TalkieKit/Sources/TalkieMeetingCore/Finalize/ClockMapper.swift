import Foundation

/// The affine relationship between one capture clock run's device sample time
/// and the session's monotonic host clock.
///
/// A mapper is intentionally scoped to one `MeetingClockRun`. Device and format
/// changes reset device sample time and therefore require a new fit.
public struct ClockMapper: Sendable {
    public enum FitError: Error, LocalizedError, Sendable {
        case invalidClockRun(id: Int)

        public var errorDescription: String? {
            switch self {
            case .invalidClockRun(let id):
                "Clock run \(id) does not contain a valid monotonic clock fit."
            }
        }
    }

    public let runID: Int
    public let nominalSampleRate: Double
    /// Seconds on the host clock represented by one device sample.
    public let secondsPerSample: Double
    /// The `b` in `hostSeconds = (sampleTime * secondsPerSample) + b`.
    public let hostIntercept: TimeInterval

    private let referenceSampleTime: Double
    private let referenceHostSeconds: TimeInterval

    public init(run: MeetingClockRun) throws {
        let values = [
            run.sampleRate,
            run.firstHostSeconds,
            run.firstSampleTime,
            run.lastHostSeconds,
            run.lastSampleTime,
        ]
        guard values.allSatisfy(\.isFinite), run.sampleRate > 0 else {
            throw FitError.invalidClockRun(id: run.id)
        }

        let sampleDelta = run.lastSampleTime - run.firstSampleTime
        let hostDelta = run.lastHostSeconds - run.firstHostSeconds
        let fittedSecondsPerSample: Double

        if sampleDelta == 0, hostDelta == 0 {
            // A run may contain only one callback. One observation cannot
            // estimate drift, so its declared device rate is the only fit.
            fittedSecondsPerSample = 1 / run.sampleRate
        } else {
            guard sampleDelta > 0, hostDelta > 0 else {
                throw FitError.invalidClockRun(id: run.id)
            }
            fittedSecondsPerSample = hostDelta / sampleDelta
        }

        guard fittedSecondsPerSample.isFinite, fittedSecondsPerSample > 0 else {
            throw FitError.invalidClockRun(id: run.id)
        }

        runID = run.id
        nominalSampleRate = run.sampleRate
        secondsPerSample = fittedSecondsPerSample
        referenceSampleTime = run.firstSampleTime
        referenceHostSeconds = run.firstHostSeconds
        hostIntercept = run.firstHostSeconds - (run.firstSampleTime * fittedSecondsPerSample)
    }

    /// Maps a device sample time onto the monotonic host clock. The centered
    /// form avoids precision loss when device sample counters are large.
    public func hostSeconds(forSampleTime sampleTime: Double) -> TimeInterval {
        referenceHostSeconds + ((sampleTime - referenceSampleTime) * secondsPerSample)
    }

    public func sampleTime(forHostSeconds hostSeconds: TimeInterval) -> Double {
        referenceSampleTime + ((hostSeconds - referenceHostSeconds) / secondsPerSample)
    }

    /// The rate at which samples actually arrived according to the host clock.
    public var effectiveSampleRate: Double {
        1 / secondsPerSample
    }

    /// Signed device-clock drift relative to the declared sample rate.
    public var driftPartsPerMillion: Double {
        ((effectiveSampleRate / nominalSampleRate) - 1) * 1_000_000
    }
}
