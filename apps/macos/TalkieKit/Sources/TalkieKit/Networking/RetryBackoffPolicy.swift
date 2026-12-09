import Foundation

/// Classifies HTTP failures and computes bounded exponential retry delays.
///
/// Callers persist the resulting eligibility date. `randomUnit` is injected so
/// policy tests can use a virtual, deterministic source of jitter.
public struct RetryBackoffPolicy: Sendable, Equatable {
    public enum DormantReason: String, Codable, Sendable, Equatable {
        case authentication
        case authorization
        case quota
        case requestRejected
    }

    public enum Disposition: Sendable, Equatable {
        case retry(minimumDelay: TimeInterval?)
        case dormant(DormantReason)
    }

    public var initialDelay: TimeInterval
    public var maximumDelay: TimeInterval
    public var jitterFraction: Double

    public init(
        initialDelay: TimeInterval,
        maximumDelay: TimeInterval,
        jitterFraction: Double = 0.2
    ) {
        precondition(initialDelay >= 0)
        precondition(maximumDelay >= initialDelay)
        precondition((0...1).contains(jitterFraction))
        self.initialDelay = initialDelay
        self.maximumDelay = maximumDelay
        self.jitterFraction = jitterFraction
    }

    public func disposition(
        statusCode: Int,
        responseBody: String?,
        retryAfter: TimeInterval? = nil
    ) -> Disposition {
        switch statusCode {
        case 401:
            return .dormant(.authentication)
        case 403:
            return .dormant(.authorization)
        default:
            break
        }

        if Self.indicatesQuotaExhaustion(responseBody) || statusCode == 402 {
            return .dormant(.quota)
        }

        switch statusCode {
        case 408, 425, 429, 500...599:
            return .retry(minimumDelay: retryAfter)
        case 400...499:
            return .dormant(.requestRejected)
        default:
            return .retry(minimumDelay: retryAfter)
        }
    }

    /// Delay for the Nth consecutive failure. A server Retry-After value is
    /// honored up to `maximumDelay`; callers choose that bound per workload.
    public func delay(
        failureCount: Int,
        minimumDelay: TimeInterval? = nil,
        randomUnit: Double
    ) -> TimeInterval {
        let exponent = min(max(0, failureCount - 1), 30)
        let exponential = min(maximumDelay, initialDelay * pow(2, Double(exponent)))
        let unit = min(1, max(0, randomUnit))
        let jitterMultiplier = (1 - jitterFraction) + (2 * jitterFraction * unit)
        let jittered = min(maximumDelay, exponential * jitterMultiplier)
        let serverMinimum = min(maximumDelay, max(0, minimumDelay ?? 0))
        return max(jittered, serverMinimum)
    }

    /// Parses both delta-seconds and RFC 7231 HTTP-date Retry-After values.
    public static func retryAfterDelay(
        headerValue: String?,
        now: Date = Date()
    ) -> TimeInterval? {
        guard let raw = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }

        if let seconds = TimeInterval(raw), seconds >= 0 {
            return seconds
        }

        for format in [
            "EEE',' dd MMM yyyy HH':'mm':'ss zzz",
            "EEEE',' dd-MMM-yy HH':'mm':'ss zzz",
            "EEE MMM d HH':'mm':'ss yyyy"
        ] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                return max(0, date.timeIntervalSince(now))
            }
        }

        return nil
    }

    private static func indicatesQuotaExhaustion(_ responseBody: String?) -> Bool {
        guard let body = responseBody?.lowercased() else { return false }
        return [
            "quota",
            "billing",
            "payment required",
            "insufficient_credit",
            "insufficient credit",
            "credits exhausted",
            "credit balance"
        ].contains { body.contains($0) }
    }
}
