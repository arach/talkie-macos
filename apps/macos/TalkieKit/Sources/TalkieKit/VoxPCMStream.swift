import Foundation

/// Bounded, ordered external-audio session. The daemon owns the encoder and
/// decoder; the app owns the microphone. Never replays an ambiguous PCM packet.
public actor VoxPCMStream {
    private let client: VoxSpeechClient
    private var connection: VoxDaemonConnection?
    private var id: String?
    private var sequence = 0
    private var busy = false
    private var generation: UInt64 = 0

    public init(client: VoxSpeechClient) { self.client = client }

    public func start(modelId: String = VoxSpeechModelPolicy.defaultModelId) async throws -> String {
        guard !busy, id == nil else { throw VoxDaemonConnection.ConnectionError.busy }
        busy = true
        defer { busy = false }
        let token = generation
        let connection = try client.connect()
        self.connection = connection
        do {
            _ = try await client.request("models.preload", object: ["modelId": modelId], on: connection)
            let data = try await client.request("transcribe.stream.start", object: ["modelId": modelId], on: connection)
            let start = try JSONDecoder().decode(VoxSpeechClient.StreamStart.self, from: data)
            guard start.sampleRate == 16000, start.channels == 1, start.encoding == "float32le",
                  start.maxPacketSamples == 16000, start.nextSequence == 0 else { throw VoxDaemonConnection.ConnectionError.protocolViolation }
            try Task.checkCancellation()
            guard generation == token else { throw CancellationError() }
            self.connection = connection
            id = start.sessionId
            sequence = 0
            return start.sessionId
        } catch { self.connection = nil; await connection.close(); throw error }
    }

    public func append(_ pcm: Data) async throws -> [VoxSpeechClient.Update] {
        guard !busy else { throw VoxDaemonConnection.ConnectionError.busy }
        guard let id, let connection else { throw VoxDaemonConnection.ConnectionError.unavailable("stream has ended") }
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 4), pcm.count <= 256_000 else { throw VoxDaemonConnection.ConnectionError.protocolViolation }
        for offset in stride(from: 0, to: pcm.count, by: 4) {
            let bits = pcm.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            guard Float(bitPattern: UInt32(littleEndian: bits)).isFinite else { throw VoxDaemonConnection.ConnectionError.protocolViolation }
        }
        busy = true
        defer { busy = false }
        do {
            var updates: [VoxSpeechClient.Update] = []
            for offset in stride(from: 0, to: pcm.count, by: 64_000) {
                let packet = pcm.subdata(in: offset..<min(offset + 64_000, pcm.count))
                let reply = try await client.append(sessionId: id, sequence: sequence, pcm: packet, on: connection)
                guard self.id == id else { throw CancellationError() }
                guard reply.sessionId == id, reply.nextSequence == sequence + 1 else { throw VoxDaemonConnection.ConnectionError.protocolViolation }
                sequence = reply.nextSequence
                updates += reply.updates
            }
            return updates
        } catch { self.connection = nil; self.id = nil; await connection.close(); throw error }
    }

    public func finish() async throws -> VoxSpeechClient.Update {
        guard !busy else { throw VoxDaemonConnection.ConnectionError.busy }
        guard let id, let connection else { throw VoxDaemonConnection.ConnectionError.unavailable("stream has ended") }
        busy = true
        defer { busy = false }
        do {
            struct Final: Decodable { let sessionId: String; let result: VoxSpeechClient.Update }
            let data = try await client.request("transcribe.stream.finish", object: ["sessionId": id], on: connection)
            let reply = try JSONDecoder().decode(Final.self, from: data)
            guard self.id == id else { throw CancellationError() }
            guard reply.sessionId == id else { throw VoxDaemonConnection.ConnectionError.protocolViolation }
            self.connection = nil
            self.id = nil
            await connection.close()
            return reply.result
        } catch { self.connection = nil; self.id = nil; await connection.close(); throw error }
    }

    public func cancel() async {
        generation &+= 1
        guard let connection else { return }
        self.connection = nil
        let oldID = id
        id = nil
        if !busy, let oldID { _ = try? await client.request("transcribe.stream.cancel", object: ["sessionId": oldID], on: connection) }
        await connection.close()
    }
}
