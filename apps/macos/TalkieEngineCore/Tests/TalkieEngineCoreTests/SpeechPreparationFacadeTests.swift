import Foundation
import Testing
import TalkieKit
import VoxCore
import VoxEngine
@testable import TalkieEngineCore

@MainActor
struct SpeechPreparationFacadeTests {
    @Test func streamingPreparationIsVisibleAndCancellationClearsIt() async throws {
        let preparation = SharedSpeechPreparation()
        let service = StreamingASRService(asr: SlowPreparationASR(), preparation: preparation)
        let task = Task { try await service.startSession(modelId: "synthetic-hold-preload") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !preparation.isPreparing && ContinuousClock.now < deadline { await Task.yield() }
        #expect(preparation.isPreparing)
        try await Task.sleep(for: .milliseconds(40))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!preparation.isPreparing && !service.hasActiveSession)
        #expect(preparation.totalPreparationSeconds > 0)
    }

    @Test func batchPreloadErrorClearsPreparationWithoutClaimingReady() async throws {
        let preparation = SharedSpeechPreparation()
        let engine = EngineService(engine: EngineManager(provider: FailingPreloadProvider()), preparation: preparation)
        await #expect(throws: (any Error).self) { try await engine.preloadModel("synthetic-fail-preload") }
        #expect(!preparation.isPreparing)
        #expect(preparation.totalPreparationSeconds > 0)
    }

    @Test func finalModelSelectionReachesTheEmbeddedProvider() async throws {
        let provider = RecordingPreloadProvider()
        let service = EngineService(engine: EngineManager(provider: provider), preparation: SharedSpeechPreparation())
        try await service.preloadModel(VoxSpeechModelPolicy.defaultModelId)
        try await service.preloadModel(VoxSpeechModelPolicy.graniteModelId)
        try await service.preloadModel(VoxSpeechModelPolicy.batchModelId)
        #expect(await provider.requestedModels == [VoxSpeechModelPolicy.batchModelId, VoxSpeechModelPolicy.graniteModelId, VoxSpeechModelPolicy.batchModelId])
        let catalog = await service.availableModelsSnapshot()
        #expect(catalog.map(\.id) == [VoxSpeechModelPolicy.batchModelId, VoxSpeechModelPolicy.graniteModelId])
        #expect(catalog.last?.isDownloaded == true)
    }
}

private actor RecordingPreloadProvider: ASRProvider {
    private(set) var requestedModels: [String] = []
    func models() -> [ASRModelInfo] {
        [VoxSpeechModelPolicy.batchModelId, VoxSpeechModelPolicy.graniteModelId].map {
            ASRModelInfo(id: $0, name: $0, backend: $0 == VoxSpeechModelPolicy.graniteModelId ? "granite-metal" : "coreml", installed: true, preloaded: requestedModels.last == $0, available: true)
        }
    }
    func install(modelId: String, progress: @escaping @Sendable (ModelProgress) -> Void) throws -> ASRModelInfo {
        guard let model = models().first(where: { $0.id == modelId }) else { throw FailingPreloadProvider.Failure() }
        return model
    }
    func preload(modelId: String, progress: @escaping @Sendable (ModelProgress) -> Void) throws -> ASRModelInfo {
        requestedModels.append(modelId)
        return try install(modelId: modelId, progress: progress)
    }
    func transcribe(url: URL, modelId: String) throws -> TranscriptionOutput { throw FailingPreloadProvider.Failure() }
}

/// Holds preparation for two seconds, honouring cancellation.
private struct SlowPreparationASR: EmbeddedStreamingASR {
    func prepare(modelId: String) async throws -> CoreMLPlacement? {
        try await Task.sleep(for: .seconds(2))
        return nil
    }
    func open(clientId: String, modelId: String) async throws -> UUID { UUID() }
    func append(sessionId: UUID, clientId: String, samples: [Float]) async throws -> [StreamingASRUpdate] { [] }
    func finish(sessionId: UUID, clientId: String) async throws -> StreamingASRUpdate {
        StreamingASRUpdate(text: "", words: [], endOfUtterance: true, endpointSource: nil, processedAudioMs: 0, chunkLatencyMs: 0)
    }
    func cancel(sessionId: UUID, clientId: String) async throws {}
}

private struct FailingPreloadProvider: ASRProvider {
    struct Failure: Error {}
    func models() async -> [ASRModelInfo] { [] }
    func install(modelId: String, progress: @escaping @Sendable (ModelProgress) -> Void) async throws -> ASRModelInfo { throw Failure() }
    func preload(modelId: String, progress: @escaping @Sendable (ModelProgress) -> Void) async throws -> ASRModelInfo {
        try await Task.sleep(for: .milliseconds(10))
        throw Failure()
    }
    func transcribe(url: URL, modelId: String) async throws -> TranscriptionOutput { throw Failure() }
}
