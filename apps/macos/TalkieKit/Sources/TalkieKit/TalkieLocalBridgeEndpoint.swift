import Foundation

/// Administrative requests must follow the service manifest beside their auth token.
/// A different interface on the same port may belong to another Talkie environment.
public struct TalkieLocalBridgeEndpoint: Equatable, Sendable {
    /// URL-host form, including brackets for IPv6.
    public let host: String
    public let port: Int

    public init?(manifestData: Data) {
        struct Manifest: Decodable {
            let service: String
            let bindAddress: String
            let port: Int
        }
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData),
              manifest.service == "talkie-bridge",
              (1...65535).contains(manifest.port) else { return nil }

        let address = manifest.bindAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty,
              !address.contains(where: { $0.isWhitespace || "/?#@".contains($0) }) else { return nil }
        switch address {
        case "0.0.0.0": host = "127.0.0.1"
        case "::": host = "[::1]"
        default: host = address.contains(":") && !address.hasPrefix("[") ? "[\(address)]" : address
        }
        port = manifest.port
    }

    public static func read(appSupportDirectory: URL) -> Self? {
        let url = appSupportDirectory.appending(path: "Bridge/.config/bridge-service.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return Self(manifestData: data)
    }
}
