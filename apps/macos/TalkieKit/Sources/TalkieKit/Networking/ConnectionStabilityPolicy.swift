import Foundation

/// Pure stable-connection gate for reconnect backoff resets.
public struct ConnectionStabilityPolicy: Sendable, Equatable {
    public var minimumHealthyDuration: TimeInterval

    public init(minimumHealthyDuration: TimeInterval) {
        precondition(minimumHealthyDuration >= 0)
        self.minimumHealthyDuration = minimumHealthyDuration
    }

    public func isStable(establishedAt: Date?, now: Date) -> Bool {
        guard let establishedAt else { return false }
        return now.timeIntervalSince(establishedAt) >= minimumHealthyDuration
    }
}
