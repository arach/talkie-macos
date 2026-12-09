import Foundation
import Testing
@testable import TalkieKit

@Suite("Connection stability policy")
struct ConnectionStabilityPolicyTests {
    @Test("backoff resets only after the full healthy interval")
    func requiresStableInterval() {
        let policy = ConnectionStabilityPolicy(minimumHealthyDuration: 10)
        let establishedAt = Date(timeIntervalSince1970: 1_000)

        #expect(!policy.isStable(establishedAt: nil, now: establishedAt.addingTimeInterval(100)))
        #expect(!policy.isStable(establishedAt: establishedAt, now: establishedAt.addingTimeInterval(9.999)))
        #expect(policy.isStable(establishedAt: establishedAt, now: establishedAt.addingTimeInterval(10)))
    }
}
