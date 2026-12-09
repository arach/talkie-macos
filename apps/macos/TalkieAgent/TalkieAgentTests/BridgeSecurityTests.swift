import Foundation
import Testing
@testable import TalkieAgent

struct BridgeServerConfigurationTests {
    @Test("Agent HTTP bridge is restricted to IPv4 loopback")
    func bridgeHostIsLoopback() {
        #expect(BridgeServerConfiguration.bindHost == "127.0.0.1")
    }
}

struct MeetingControlAuthorizationTests {
    private let token = String(repeating: "a", count: 64)

    @Test("Only meeting mutation routes require bridge authorization")
    func sensitiveRouteClassification() {
        let mutationPaths = [
            "/agent/meeting/start",
            "/agent/meeting/stop",
            "/agent/meeting/discard",
            "/agent/meeting/keep",
            "/agent/meeting/pause",
            "/agent/meeting/resume",
        ]

        for path in mutationPaths {
            #expect(MeetingControlAuthorization.requiresAuthorization(method: "POST", path: path))
            #expect(MeetingControlAuthorization.requiresAuthorization(method: "post", path: path))
            #expect(!MeetingControlAuthorization.requiresAuthorization(method: "GET", path: path))
        }
        #expect(!MeetingControlAuthorization.requiresAuthorization(
            method: "GET",
            path: "/agent/meeting/status"
        ))
        #expect(!MeetingControlAuthorization.requiresAuthorization(
            method: "GET",
            path: "/agent/meeting/signals"
        ))
        #expect(!MeetingControlAuthorization.requiresAuthorization(method: "GET", path: "/health"))
        #expect(!MeetingControlAuthorization.requiresAuthorization(method: "POST", path: "/agent/dictation/start"))
    }

    @Test("A valid bearer credential from a loopback host is accepted")
    func validCredentialIsAccepted() {
        #expect(MeetingControlAuthorization.rejection(
            for: [
                "host": "127.0.0.1:19827",
                "authorization": "Bearer \(token)",
            ],
            expectedToken: token
        ) == nil)
        #expect(MeetingControlAuthorization.rejection(
            for: [
                "host": "LOCALHOST:19827",
                "authorization": "bearer \(token)",
            ],
            expectedToken: token
        ) == nil)
    }

    @Test("Missing, malformed, and incorrect credentials are rejected")
    func invalidCredentialsAreRejected() {
        #expect(MeetingControlAuthorization.rejection(
            for: ["host": "127.0.0.1:19827"],
            expectedToken: token
        ) == .invalidBearer)
        #expect(MeetingControlAuthorization.rejection(
            for: [
                "host": "127.0.0.1:19827",
                "authorization": token,
            ],
            expectedToken: token
        ) == .invalidBearer)
        #expect(MeetingControlAuthorization.rejection(
            for: [
                "host": "127.0.0.1:19827",
                "authorization": "Bearer \(String(repeating: "b", count: 64))",
            ],
            expectedToken: token
        ) == .invalidBearer)
    }

    @Test("Browser-originated requests are rejected even with the token")
    func browserRequestsAreRejected() {
        let authorizedHeaders = [
            "host": "127.0.0.1:19827",
            "authorization": "Bearer \(token)",
        ]

        #expect(MeetingControlAuthorization.rejection(
            for: authorizedHeaders.merging(["origin": "https://example.com"]) { current, _ in current },
            expectedToken: token
        ) == .browserOrigin)
        #expect(MeetingControlAuthorization.rejection(
            for: authorizedHeaders.merging(["sec-fetch-site": "cross-site"]) { current, _ in current },
            expectedToken: token
        ) == .browserOrigin)
    }

    @Test("DNS-rebinding and non-loopback Host headers are rejected")
    func invalidHostsAreRejected() {
        for host in ["example.com:19827", "192.168.1.10:19827", "127.0.0.1:8080"] {
            #expect(MeetingControlAuthorization.rejection(
                for: [
                    "host": host,
                    "authorization": "Bearer \(token)",
                ],
                expectedToken: token
            ) == .invalidHost)
        }
    }
}

struct MeetingStartRequestParserTests {
    @Test("Empty JSON object keeps the intentional default meeting-app scope")
    func emptyObjectUsesDefaultScope() throws {
        let selection = try MeetingStartRequestParser.parse(Data("{}".utf8))

        #expect(selection == .defaultMeetingApps)
    }

    @Test("Explicit global scope is accepted")
    func globalScopeIsAccepted() throws {
        let selection = try MeetingStartRequestParser.parse(Data(#"{"scope":"global"}"#.utf8))

        #expect(selection == .global)
    }

    @Test("Explicit non-empty process scope is accepted")
    func processScopeIsAccepted() throws {
        let selection = try MeetingStartRequestParser.parse(
            Data(#"{"scope":"processes","bundleIDs":["us.zoom.xos"]}"#.utf8)
        )

        #expect(selection == .processes(bundleIDs: ["us.zoom.xos"]))
    }

    @Test(
        "Invalid meeting start requests are rejected",
        arguments: [
            InvalidMeetingStartRequest(
                name: "missing body",
                body: nil,
                expectedError: .missingBody
            ),
            InvalidMeetingStartRequest(
                name: "malformed JSON",
                body: Data("{".utf8),
                expectedError: .malformedJSON
            ),
            InvalidMeetingStartRequest(
                name: "non-object JSON",
                body: Data("[]".utf8),
                expectedError: .malformedJSON
            ),
            InvalidMeetingStartRequest(
                name: "unknown field",
                body: Data(#"{"unexpected":true}"#.utf8),
                expectedError: .unknownFields(["unexpected"])
            ),
            InvalidMeetingStartRequest(
                name: "missing scope in a non-empty object",
                body: Data(#"{"bundleIDs":["us.zoom.xos"]}"#.utf8),
                expectedError: .missingScope
            ),
            InvalidMeetingStartRequest(
                name: "unknown scope",
                body: Data(#"{"scope":"everything"}"#.utf8),
                expectedError: .unsupportedScope
            ),
            InvalidMeetingStartRequest(
                name: "missing process bundle IDs",
                body: Data(#"{"scope":"processes"}"#.utf8),
                expectedError: .missingProcessBundleIDs
            ),
            InvalidMeetingStartRequest(
                name: "empty process bundle IDs",
                body: Data(#"{"scope":"processes","bundleIDs":[]}"#.utf8),
                expectedError: .missingProcessBundleIDs
            ),
            InvalidMeetingStartRequest(
                name: "blank process bundle ID",
                body: Data(#"{"scope":"processes","bundleIDs":[" "]}"#.utf8),
                expectedError: .invalidProcessBundleID
            ),
            InvalidMeetingStartRequest(
                name: "bundle IDs supplied for global scope",
                body: Data(#"{"scope":"global","bundleIDs":["us.zoom.xos"]}"#.utf8),
                expectedError: .unexpectedBundleIDs
            ),
        ]
    )
    func invalidRequestIsRejected(request: InvalidMeetingStartRequest) {
        do {
            _ = try MeetingStartRequestParser.parse(request.body)
            Issue.record("Expected \(request.name) to be rejected")
        } catch let error as MeetingStartRequestParser.ValidationError {
            #expect(error == request.expectedError)
        } catch {
            Issue.record("Unexpected error for \(request.name): \(error)")
        }
    }
}

struct InvalidMeetingStartRequest: CustomTestStringConvertible, Sendable {
    let name: String
    let body: Data?
    let expectedError: MeetingStartRequestParser.ValidationError

    var testDescription: String { name }
}
