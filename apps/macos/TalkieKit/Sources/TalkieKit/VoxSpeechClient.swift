import Darwin
import Foundation
import VoxClient

/// The only speech backend used by Talkie's macOS processes. This client owns
/// no model and never starts a second daemon or falls back to embedded inference.
public struct VoxSpeechClient: Sendable {
    public struct Model: Decodable, Sendable {
        public let id: String
        public let name: String
        public let backend: String
        public let installed: Bool
        public let preloaded: Bool
        public let available: Bool
    }
    public struct Result: Decodable, Sendable {
        public let text: String
        public let words: [WordSegment]?
        public let modelId: String?
        public let elapsedMs: Int?
        public let metrics: Metrics?
    }
    public struct Metrics: Decodable, Sendable {
        public let audioDurationMs: Double?
        public let modelLoadMs: Double?
        public let inferenceMs: Double?
        public let totalMs: Double?
    }
    public struct Update: Decodable, Sendable {
        public let text: String
        public let words: [WordSegment]
        public let endOfUtterance: Bool
        public let endpointSource: String?
        public let processedAudioMs: Int
        public let chunkLatencyMs: Double
    }
    public struct StreamStart: Decodable, Sendable {
        public let sessionId: String
        public let sampleRate: Int
        public let channels: Int
        public let encoding: String
        public let maxPacketSamples: Int
        public let nextSequence: Int
    }
    public struct StreamReply: Decodable, Sendable {
        public let sessionId: String
        public let nextSequence: Int
        public let updates: [Update]
    }

    public let clientId: String
    private let endpoint: VoxDaemonConnection.Endpoint?
    public init(clientId: String, endpoint: VoxDaemonConnection.Endpoint? = nil) {
        self.clientId = clientId
        self.endpoint = endpoint
    }

    /// A persistent connection is required because voxd binds PCM sessions to it.
    public func connect() throws -> VoxDaemonConnection {
        try VoxDaemonConnection(endpoint: endpoint ?? Self.discoverEndpoint(), clientId: clientId)
    }

    public func request(_ method: String, parameters: [String: String] = [:]) async throws -> Data {
        let connection = try connect()
        do {
            let data = try await request(method, object: parameters, on: connection)
            await connection.close()
            return data
        } catch { await connection.close(); throw error }
    }

    public func models() async throws -> [Model] {
        struct Response: Decodable { let models: [Model] }
        return try JSONDecoder().decode(Response.self, from: await request("models.list")).models
    }

    public func transcribe(path: String, modelId: String?) async throws -> Result {
        var params = ["path": path]
        if let modelId { params["modelId"] = modelId }
        return try JSONDecoder().decode(Result.self, from: await request("transcribe.file", parameters: params))
    }

    public func request(_ method: String, object: [String: String], on connection: VoxDaemonConnection) async throws -> Data {
        var object = object
        object["clientId"] = clientId
        let timeout: Duration = ["models.install", "models.preload"].contains(method) ? .seconds(SpeechProcessingBudget.preparationSeconds) : .seconds(SpeechProcessingBudget.transcriptionSeconds)
        return try await connection.call(method: method, parameters: JSONEncoder().encode(object), timeout: timeout)
    }

    public func append(sessionId: String, sequence: Int, pcm: Data, on connection: VoxDaemonConnection) async throws -> StreamReply {
        struct Parameters: Encodable {
            let clientId: String
            let sessionId: String
            let sequence: Int
            let audioBase64: String
        }
        let params = Parameters(clientId: clientId, sessionId: sessionId, sequence: sequence, audioBase64: pcm.base64EncodedString())
        return try JSONDecoder().decode(StreamReply.self, from: await connection.call(method: "transcribe.stream.append", parameters: JSONEncoder().encode(params), timeout: .seconds(30)))
    }

    /// Capability discovery is fail-closed: owner-only regular file, no symlink,
    /// private Unix socket, no arbitrary hostname or fallback TCP listener.
    public static func discoverEndpoint(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> VoxDaemonConnection.Endpoint {
        let environment = VoxOperatorTestProfile.speechEnvironment(environment, enabled: VoxOperatorTestProfile.isEnabled)
        // Explicit host-provisioned capability, matching standalone voxd's
        // VOX_SOCKET_PATH + VOX_AUTH_TOKEN contract. Both are required; no TCP.
        if environment["VOX_SOCKET_PATH"] != nil || environment["VOX_AUTH_TOKEN"] != nil {
            guard let path = environment["VOX_SOCKET_PATH"], path.hasPrefix("/"),
                  let token = environment["VOX_AUTH_TOKEN"], token.utf8.count >= 32,
                  token.utf8.count <= 256, !token.contains("\r"), !token.contains("\n") else {
                throw VoxDaemonConnection.ConnectionError.unavailable("incomplete private daemon capability")
            }
            return VoxDaemonConnection.Endpoint(socketPath: path, token: token)
        }
        let fm = FileManager.default
        let home = environment["VOX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? fm.homeDirectoryForCurrentUser.appending(path: ".vox", directoryHint: .isDirectory)
        let url = environment["VOX_RUNTIME_PATH"].map { URL(fileURLWithPath: $0) }
            ?? home.appending(path: "runtime.json")
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw VoxDaemonConnection.ConnectionError.unavailable("private runtime capability not found") }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              info.st_nlink == 1, info.st_size > 0, info.st_size <= 16384 else {
            throw VoxDaemonConnection.ConnectionError.unavailable("unsafe runtime capability")
        }
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
        guard Darwin.read(fd, &bytes, bytes.count) == bytes.count,
              let value = try JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
              let path = value["socketPath"] as? String, path.hasPrefix("/"),
              let token = (value["authToken"] as? String) ?? environment["VOX_AUTH_TOKEN"], !token.isEmpty else {
            throw VoxDaemonConnection.ConnectionError.unavailable("voxd must expose an authenticated private socket")
        }
        return VoxDaemonConnection.Endpoint(socketPath: path, token: token)
    }
}

extension VoxSpeechClient {
    public struct Voice: Decodable, Sendable, Equatable {
        public let id: String
        public let name: String
        public let language: String?
        public let available: Bool?
        public let isDefault: Bool?
        /// Additive evidence from Vox; absent/unknown values are not standard.
        public let quality: String?
    }

    public func voices(modelId: String, credentials: [String: String] = [:]) async throws -> [Voice] {
        struct Parameters: Encodable {
            let clientId: String
            let modelId: String
            let credentials: [String: String]
        }
        struct Response: Decodable { let voices: [Voice] }
        let connection = try connect()
        do {
            let params = Parameters(clientId: clientId, modelId: modelId, credentials: credentials)
            let data = try await connection.call(method: "synthesize.voices", parameters: JSONEncoder().encode(params))
            let voices = try JSONDecoder().decode(Response.self, from: data).voices
            await connection.close()
            return voices
        } catch {
            await connection.close()
            throw Self.safeProviderFailure(error, credentials: credentials, text: nil)
        }
    }

    /// Provider credentials are scoped to this private request and never logged
    /// or written into a Talkie configuration file.
    public func synthesize(text: String, modelId: String, voiceId: String? = nil, speed: Double? = nil, credentials: [String: String] = [:]) async throws -> Data {
        struct Parameters: Encodable {
            let clientId: String
            let text: String
            let modelId: String
            let voiceId: String?
            let speed: Double?
            let credentials: [String: String]
            let format = "wav"
        }
        struct Response: Decodable { let audioBase64: String; let format: String }
        let connection = try connect()
        do {
            // "system" is Talkie's existing default-selection sentinel, not a
            // native voice identifier. Let Vox resolve it, never guess an ID.
            let selectedVoice = modelId == "avspeech:system" && voiceId == "system" ? nil : voiceId
            let params = Parameters(clientId: clientId, text: text, modelId: modelId, voiceId: selectedVoice, speed: speed, credentials: credentials)
            let data = try await connection.call(method: "synthesize.generate", parameters: JSONEncoder().encode(params))
            let response = try JSONDecoder().decode(Response.self, from: data)
            guard response.format == "wav", let audio = Data(base64Encoded: response.audioBase64),
                  audio.count >= 44, audio.prefix(4) == Data("RIFF".utf8),
                  audio.subdata(in: 8..<12) == Data("WAVE".utf8) else { throw VoxDaemonConnection.ConnectionError.protocolViolation }
            await connection.close()
            return audio
        } catch {
            await connection.close()
            throw Self.safeProviderFailure(error, credentials: credentials, text: text)
        }
    }

    /// Explicit, consented cloud annotation through the shared host. No ambient
    /// vendor credentials, model fallback or client-side upload/retry.
    public func annotate(path: String, modelId: String, credentials: [String: String],
                         diarize: Bool, tagAudioEvents: Bool, languageCode: String?, numSpeakers: Int?) async throws -> Data {
        struct Parameters: Encodable {
            let clientId: String
            let path: String
            let modelId: String
            let credentials: [String: String]
            let diarize: Bool
            let tagAudioEvents: Bool
            let languageCode: String?
            let numSpeakers: Int?
        }
        let connection = try connect()
        do {
            let params = Parameters(clientId: clientId, path: path, modelId: modelId, credentials: credentials,
                                    diarize: diarize, tagAudioEvents: tagAudioEvents, languageCode: languageCode, numSpeakers: numSpeakers)
            let data = try await connection.call(method: "annotate.file", parameters: JSONEncoder().encode(params), timeout: .seconds(3600))
            await connection.close()
            return data
        } catch {
            await connection.close()
            let safe = Self.safeProviderFailure(error, credentials: credentials, text: nil)
            // Preserve status-based dormant/retry behavior without reflecting a
            // vendor body. Vox's current status-only annotation error contract.
            if let remote = safe as? VoxClientError, case .server(let message) = remote,
               message.hasPrefix("annotation_http_error: HTTP "),
               let status = Int(message.dropFirst("annotation_http_error: HTTP ".count)), (400...599).contains(status) {
                throw HTTPResponseFailure(statusCode: status, responseBody: nil, retryAfter: nil)
            }
            throw safe
        }
    }

    /// Defense at the app boundary. Providers must also redact before logging;
    /// this guard does not claim to sanitize a daemon's own files or diagnostics.
    private static func safeProviderFailure(_ error: any Error, credentials: [String: String], text: String?) -> any Error {
        guard let remote = error as? VoxClientError, case .server(let message) = remote else { return error }
        var privateValues = credentials.values.flatMap { [$0, $0.trimmingCharacters(in: .whitespacesAndNewlines)] }.filter { !$0.isEmpty }
        if let text, !text.isEmpty { privateValues.append(text) }
        if privateValues.contains(where: { message.contains($0) }) {
            return VoxDaemonConnection.ConnectionError.remote("Vox returned an unsafe speech-provider error. Check the provider configuration.")
        }
        return error
    }
}
