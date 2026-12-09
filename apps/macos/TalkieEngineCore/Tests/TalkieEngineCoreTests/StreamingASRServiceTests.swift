import Foundation
import Testing
import TalkieKit
import VoxCore
@testable import TalkieEngineCore

@MainActor
struct StreamingASRServiceTests {
    @Test func activityIsIndependentOfDelayedTextAndDecoderEndpoint() async throws {
        let service = StreamingASRService(asr: DelayedDecoderASR())
        do {
            let id = try await service.startSession(modelId: "synthetic-activity")
            // No text from packets 1/2. Onset must still follow PCM energy.
            #expect(try await service.feedAudio(sessionId: id, audioData: pcm(value: 0, count: 1600)) == nil)
            let onset = try await service.feedAudio(sessionId: id, audioData: pcm(value: 0.02, count: 160))
            #expect(onset?.map(\.type) == ["speechStart"])
            // Decoder EOU arrives at packet 3, after only 80 ms quiet input.
            // It confirms text, but must not masquerade as acoustic silence.
            let decoded = try await service.feedAudio(sessionId: id, audioData: pcm(value: 0, count: 1280))
            #expect(decoded?.map(\.type) == ["transcript"])
            #expect(decoded?.first?.isFinal == true)
            let silence = try await service.feedAudio(sessionId: id, audioData: pcm(value: 0, count: 11_520))
            #expect(silence?.map(\.type) == ["speechEnd"])
            #expect(silence?.first?.silenceDuration == 0.8)
            let resumed = try await service.feedAudio(sessionId: id, audioData: pcm(value: 0.02, count: 160))
            #expect(resumed?.map(\.type) == ["speechStart"])
            let final = try await service.stopSession(sessionId: id)
            #expect(final == "delayed decoder final tail")
            #expect(!service.hasActiveSession)
            let next = try await service.startSession(modelId: "synthetic-activity")
            #expect(try await service.feedAudio(sessionId: next, audioData: pcm(value: 0, count: 16_000)) == nil)
            await service.unload()
            #expect(!service.hasActiveSession)
        } catch { await service.unload(); throw error }
    }

    private func pcm(value: Float, count: Int) -> Data {
        var data = Data(capacity: count * 4)
        for _ in 0..<count {
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }
}

/// Emits no text for packets 1 and 2, then a decoder endpoint on packet 3,
/// after only 80 ms of quiet input.
actor DelayedDecoderASR: EmbeddedStreamingASR {
    private var packets = 0
    func prepare(modelId: String) async throws -> CoreMLPlacement? { nil }
    func open(clientId: String, modelId: String) async throws -> UUID { packets = 0; return UUID() }
    func append(sessionId: UUID, clientId: String, samples: [Float]) async throws -> [StreamingASRUpdate] {
        packets += 1
        return packets == 3 ? [update("delayed decoder")] : []
    }
    func finish(sessionId: UUID, clientId: String) async throws -> StreamingASRUpdate { update("delayed decoder final tail") }
    func cancel(sessionId: UUID, clientId: String) async throws {}
    private func update(_ text: String) -> StreamingASRUpdate {
        StreamingASRUpdate(text: text, words: [], endOfUtterance: true, endpointSource: "model", processedAudioMs: packets * 560, chunkLatencyMs: 1)
    }
}
