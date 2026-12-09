import Foundation
import Testing
@testable import TalkieAgent

struct TalkieEditorSupervisorTests {
    @Test("Endpoint manifest preserves the loopback discovery contract")
    func endpointManifestRoundTrip() throws {
        let expected = TalkieEditorSupervisor.EndpointManifest(
            schemaVersion: 1,
            baseURL: "http://127.0.0.1:43128",
            healthPath: "/api/health",
            tokenPath: "/Library/Application Support/Talkie.dev/Editor/token",
            port: 43_128,
            pid: 42,
            environment: "dev",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(expected)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(TalkieEditorSupervisor.EndpointManifest.self, from: data) == expected)
        #expect(TalkieEditorSupervisor.defaultPort == 43_128)
        #expect(TalkieEditorSupervisor.endpointFilename == "endpoint.json")
        #expect(TalkieEditorSupervisor.tokenFilename == "token")
    }
}
