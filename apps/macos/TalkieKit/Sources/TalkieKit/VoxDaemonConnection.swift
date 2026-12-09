import Foundation
import VoxClient

/// Model-free RPC transport to the user-owned Vox daemon. One acknowledged
/// request per connection; use a separate connection for inventory/status.
/// Streaming sessions keep this connection for their whole lifetime.
public actor VoxDaemonConnection {
    public enum ConnectionError: Error, LocalizedError, Sendable {
        case unavailable(String)
        case busy
        case protocolViolation
        case remote(String)
        public var errorDescription: String? {
            switch self {
            case .unavailable(let reason): "Vox is unavailable: \(reason). Start voxd and try again."
            case .busy: "A Vox request is already in progress on this connection."
            case .protocolViolation: "Vox returned an invalid protocol response."
            case .remote(let message): message
            }
        }
    }

    public struct Endpoint: Sendable {
        public let socketPath: String
        public let token: String
        public init(socketPath: String, token: String) {
            self.socketPath = socketPath
            self.token = token
        }
    }

    private let endpoint: Endpoint
    private let client: VoxDaemonClient
    private var connected = false
    private var busy = false
    private var shouldClose = false

    public init(endpoint: Endpoint, clientId: String = "talkie") {
        self.endpoint = endpoint
        self.client = VoxDaemonClient(clientId: clientId)
    }

    public func close() async {
        shouldClose = true
        connected = false
        await client.disconnect()
    }

    public func call(
        method: String,
        parameters: Data,
        timeout: Duration = .seconds(120),
        onProgress: @escaping @Sendable (String, Data) -> Void = { _, _ in }
    ) async throws -> Data {
        guard !busy else { throw ConnectionError.busy }
        guard !shouldClose else { throw ConnectionError.unavailable("connection closed") }
        busy = true
        defer { busy = false }
        do {
            if !connected {
                try await client.connect(.unix(socketPath: endpoint.socketPath, authToken: endpoint.token))
                guard !shouldClose else { throw ConnectionError.unavailable("connection closed") }
                connected = true
            }
            let params = try JSONDecoder().decode([String: VoxClient.JSONValue].self, from: parameters)
            let result = try await client.call(method, params: params, timeout: timeout) { progress in
                if let data = try? JSONEncoder().encode(progress.data) { onProgress(progress.event, data) }
            }
            return try JSONEncoder().encode(result)
        } catch {
            // VoxClient owns authenticated framing and teardown. Never reconnect
            // and replay an uncertain inference/PCM operation.
            shouldClose = true
            connected = false
            await client.disconnect()
            throw error
        }
    }
}
