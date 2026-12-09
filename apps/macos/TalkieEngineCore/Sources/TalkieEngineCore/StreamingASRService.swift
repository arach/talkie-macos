import Foundation
import TalkieKit
import VoxCore
import VoxEngine

private let streamingLog = Log(.transcription)

/// Streaming dictation on Vox's in-process engine. The encoder runs on the ANE;
/// the app owns the microphone and feeds 16 kHz mono float32 PCM.
@MainActor
final class StreamingASRService {
    private let asr: any EmbeddedStreamingASR
    private let clientId: String
    private var session: UUID?
    private var id: String? { session?.uuidString }
    private var reducer = VoxStreamingEventReducer()
    private var activity = PCMVoiceActivityDetector()
    private let preparation: SharedSpeechPreparation
    init(asr: any EmbeddedStreamingASR = StreamingASRRouter(), clientId: String = EmbeddedVox.clientId, preparation: SharedSpeechPreparation = .shared) {
        self.asr = asr
        self.clientId = clientId
        self.preparation = preparation
    }
    var hasActiveSession: Bool { session != nil }

    func startSession(modelId: String = VoxSpeechModelPolicy.defaultModelId) async throws -> String {
        guard session == nil else { throw EngineError.operationFailed("A streaming session is already active") }
        let ticket = preparation.begin()
        defer { preparation.finish(ticket) }
        EmbeddedVox.logPlacement(try await asr.prepare(modelId: modelId), modelId: modelId)
        let sessionID = try await asr.open(clientId: clientId, modelId: modelId)
        session = sessionID
        reducer = VoxStreamingEventReducer()
        activity = PCMVoiceActivityDetector()
        return sessionID.uuidString
    }
    func feedAudio(sessionId: String, audioData: Data) async throws -> [StreamingASREvent]? {
        guard let session, id == sessionId else { throw EngineError.operationFailed("Unknown streaming session") }
        do {
            var nextActivity = activity
            let activityEvents = try nextActivity.consume(audioData)
            var updates: [StreamingASRUpdate] = []
            let samples = try EmbeddedVox.samples(from: audioData)
            // Vox bounds one append to a second of audio.
            for start in stride(from: 0, to: samples.count, by: 16_000) {
                updates += try await asr.append(sessionId: session, clientId: clientId, samples: Array(samples[start..<min(start + 16_000, samples.count)]))
            }
            guard self.session == session else { throw CancellationError() }
            activity = nextActivity
            if !activityEvents.isEmpty {
                streamingLog.debug("Streaming PCM activity", detail: "events=\(activityEvents.map(\.type).joined(separator: ",")) samples=\(samples.count)")
            }
            var events = activityEvents
            for update in updates { events += try reducer.consume(text: update.text, endOfUtterance: update.endOfUtterance) }
            return events.isEmpty ? nil : events
        } catch { await cancel(); throw error }
    }
    func stopSession(sessionId: String) async throws -> String {
        guard let session, id == sessionId else { throw EngineError.operationFailed("Unknown streaming session") }
        defer { self.session = nil }
        return InverseTextNormalizer.normalize(try await asr.finish(sessionId: session, clientId: clientId).text)
    }
    func unload() async { await cancel() }

    private func cancel() async {
        guard let session else { return }
        self.session = nil
        try? await asr.cancel(sessionId: session, clientId: clientId)
    }
}

/// The slice of `NativeStreamingASR` that dictation uses. Tests substitute a fake.
protocol EmbeddedStreamingASR: Sendable {
    /// Loads the model and returns where Core ML placed the encoder.
    func prepare(modelId: String) async throws -> CoreMLPlacement?
    func open(clientId: String, modelId: String) async throws -> UUID
    func append(sessionId: UUID, clientId: String, samples: [Float]) async throws -> [StreamingASRUpdate]
    func finish(sessionId: UUID, clientId: String) async throws -> StreamingASRUpdate
    func cancel(sessionId: UUID, clientId: String) async throws
}

extension NativeStreamingASR: EmbeddedStreamingASR {
    func prepare(modelId: String) async throws -> CoreMLPlacement? {
        try await preload(modelId: modelId) { _ in }.computePlacement
    }
    func open(clientId: String, modelId: String) async throws -> UUID {
        try await begin(clientId: clientId, modelId: modelId)
    }
    func finish(sessionId: UUID, clientId: String) async throws -> StreamingASRUpdate {
        try await finish(sessionId: sessionId, clientId: clientId, recordPerformance: true)
    }
}

/// Shared pieces of the in-process Vox engine.
enum EmbeddedVox {
    static let clientId = "talkie-agent"
    static let provider = TalkieASRProvider.shared
    static let engine = EngineManager(provider: provider)

    /// Decodes little-endian float32 PCM, rejecting partial or non-finite samples.
    static func samples(from pcm: Data) throws -> [Float] {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 4) else { throw EngineError.operationFailed("Invalid PCM packet") }
        let samples = pcm.withUnsafeBytes { raw in
            (0..<pcm.count / 4).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        guard samples.allSatisfy(\.isFinite) else { throw EngineError.operationFailed("Invalid PCM packet") }
        return samples
    }

    static func logPlacement(_ placement: CoreMLPlacement?, modelId: String) {
        guard let placement else { return }
        let share = placement.neuralEngineCostFraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "n/a"
        AppLogger.shared.info(.model, "Vox encoder placement", detail: "model=\(modelId) ane=\(placement.neuralEngineComputeOperations) cpu=\(placement.cpuComputeOperations) aneCost=\(share)")
    }
}
