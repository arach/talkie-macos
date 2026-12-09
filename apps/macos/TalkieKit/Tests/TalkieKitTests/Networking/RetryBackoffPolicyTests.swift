import Foundation
import Testing
@testable import TalkieKit

@Suite("Retry backoff policy")
struct RetryBackoffPolicyTests {
    private let policy = RetryBackoffPolicy(
        initialDelay: 5,
        maximumDelay: 300,
        jitterFraction: 0.2
    )

    @Test("authentication, authorization, quota, and terminal requests go dormant")
    func terminalHTTPFailuresGoDormant() {
        #expect(policy.disposition(statusCode: 401, responseBody: nil) == .dormant(.authentication))
        #expect(policy.disposition(statusCode: 403, responseBody: nil) == .dormant(.authorization))
        #expect(policy.disposition(statusCode: 429, responseBody: "quota_exceeded") == .dormant(.quota))
        #expect(policy.disposition(statusCode: 422, responseBody: "bad input") == .dormant(.requestRejected))
    }

    @Test("transport-class HTTP failures remain retryable")
    func transientHTTPFailuresRetry() {
        #expect(policy.disposition(statusCode: 429, responseBody: "slow down", retryAfter: 17)
            == .retry(minimumDelay: 17))
        #expect(policy.disposition(statusCode: 503, responseBody: nil) == .retry(minimumDelay: nil))
    }

    @Test("exponential delay is deterministic under injected jitter and bounded")
    func delayIsExponentialAndBounded() {
        #expect(policy.delay(failureCount: 1, randomUnit: 0.5) == 5)
        #expect(policy.delay(failureCount: 2, randomUnit: 0.5) == 10)
        #expect(policy.delay(failureCount: 20, randomUnit: 0.5) == 300)
        #expect(policy.delay(failureCount: 1, minimumDelay: 45, randomUnit: 0) == 45)
        #expect(policy.delay(failureCount: 1, minimumDelay: 900, randomUnit: 1) == 300)
    }

    @Test("Retry-After parses seconds and an HTTP date against a virtual clock")
    func parsesRetryAfter() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-08-30T12:00:00Z"))
        #expect(RetryBackoffPolicy.retryAfterDelay(headerValue: "90", now: now) == 90)
        #expect(RetryBackoffPolicy.retryAfterDelay(
            headerValue: "Sun, 30 Aug 2026 12:02:00 GMT",
            now: now
        ) == 120)
        #expect(RetryBackoffPolicy.retryAfterDelay(headerValue: "not-a-delay", now: now) == nil)
    }
}
