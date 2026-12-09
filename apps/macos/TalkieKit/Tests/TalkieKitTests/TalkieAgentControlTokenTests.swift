#if os(macOS)
import Foundation
import Testing
@testable import TalkieKit

struct TalkieAgentControlTokenTests {
    @Test("Control tokens are stable, owner-only, and environment-isolated")
    func tokenLifecycle() throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "talkie-agent-control-token-tests-\(UUID().uuidString)",
                       directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }

        let first = try TalkieAgentControlToken.loadOrCreate(
            environment: .dev,
            applicationSupportDirectory: base)
        let second = try TalkieAgentControlToken.loadOrCreate(
            environment: .dev,
            applicationSupportDirectory: base)

        #expect(first == second)
        #expect(TalkieAgentControlToken.isValid(first))
        #expect(try TalkieAgentControlToken.read(
            environment: .dev,
            applicationSupportDirectory: base) == first)

        let devURL = TalkieAgentControlToken.tokenURL(
            environment: .dev,
            applicationSupportDirectory: base)
        let productionURL = TalkieAgentControlToken.tokenURL(
            environment: .production,
            applicationSupportDirectory: base)
        #expect(devURL != productionURL)

        let attributes = try FileManager.default.attributesOfItem(atPath: devURL.path)
        let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
        #expect(permissions.intValue & 0o777 == 0o600)

        let directoryAttributes = try FileManager.default.attributesOfItem(
            atPath: devURL.deletingLastPathComponent().path)
        let directoryPermissions = try #require(
            directoryAttributes[.posixPermissions] as? NSNumber)
        #expect(directoryPermissions.intValue & 0o777 == 0o700)
    }

    @Test("Malformed credentials are rejected and repaired only by the Agent owner")
    func malformedTokenHandling() throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "talkie-agent-control-token-repair-\(UUID().uuidString)",
                       directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }

        let url = TalkieAgentControlToken.tokenURL(
            environment: .dev,
            applicationSupportDirectory: base)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data("not-a-token".utf8).write(to: url)

        #expect(throws: TalkieAgentControlToken.TokenError.self) {
            try TalkieAgentControlToken.read(
                environment: .dev,
                applicationSupportDirectory: base)
        }

        let repaired = try TalkieAgentControlToken.loadOrCreate(
            environment: .dev,
            applicationSupportDirectory: base)
        #expect(TalkieAgentControlToken.isValid(repaired))
    }
}
#endif
