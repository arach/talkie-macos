import Foundation
import TalkieKit

/// Authorization policy for meeting mutations on the Agent's HTTP bridge.
/// Read-only status and detection routes stay available to local diagnostics;
/// starting, stopping, pausing, or deleting a recording requires the bearer
/// token established by the Agent that owns the loopback listener.
enum MeetingControlAuthorization {
    enum Rejection: Equatable {
        case browserOrigin
        case invalidHost
        case invalidBearer
    }

    private static let mutationPaths: Set<String> = [
        "/agent/meeting/start",
        "/agent/meeting/stop",
        "/agent/meeting/discard",
        "/agent/meeting/keep",
        "/agent/meeting/pause",
        "/agent/meeting/resume",
    ]

    static func requiresAuthorization(method: String, path: String) -> Bool {
        method.caseInsensitiveCompare("POST") == .orderedSame
            && mutationPaths.contains(path)
    }

    static func rejection(
        for headers: [String: String],
        expectedToken: String,
        port: UInt16 = UInt16(TalkieNetworkPorts.agentHTTP)
    ) -> Rejection? {
        // A browser page has no legitimate reason to mutate local capture.
        // Reject it even if a token were accidentally reflected into script.
        if headers["origin"] != nil || headers["sec-fetch-site"] != nil {
            return .browserOrigin
        }

        let allowedHosts: Set<String> = [
            "127.0.0.1",
            "127.0.0.1:\(port)",
            "localhost",
            "localhost:\(port)",
        ]
        guard let host = headers["host"]?.lowercased(), allowedHosts.contains(host) else {
            return .invalidHost
        }

        guard let authorization = headers["authorization"] else {
            return .invalidBearer
        }
        let parts = authorization.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 2,
              String(parts[0]).caseInsensitiveCompare("Bearer") == .orderedSame,
              constantTimeEqual(String(parts[1]), expectedToken) else {
            return .invalidBearer
        }
        return nil
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }

        var difference: UInt8 = 0
        for index in left.indices {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }
}
