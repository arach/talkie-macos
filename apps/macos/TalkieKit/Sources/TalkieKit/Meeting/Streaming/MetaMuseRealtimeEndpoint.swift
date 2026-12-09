import Foundation

/// Meta's stable, documented Muse Voice Transcribe realtime endpoint.
public enum MetaMuseRealtimeEndpoint {
    private static let endpoint = "wss://api.meta.ai/v1/asr/realtime"

    public static func url(requestedSessionID: String? = nil) throws -> URL {
        guard var components = URLComponents(string: endpoint) else {
            throw MetaMuseRealtimeError.invalidEndpoint
        }

        if let requestedSessionID, !requestedSessionID.isEmpty {
            components.queryItems = [URLQueryItem(name: "sessionId", value: requestedSessionID)]
        }

        guard let url = components.url else {
            throw MetaMuseRealtimeError.invalidEndpoint
        }
        return url
    }
}
