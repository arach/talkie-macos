import Foundation
import TalkieGraniteC
import TalkieKit
import VoxCore
import VoxEngine

/// Granite is an optional file-transcription provider. All other model IDs retain
/// the pinned Vox provider. Instances share one residency coordinator.
public struct TalkieASRProvider: ASRProvider {
    public static let graniteModelId = "granite:speech-5.0-470m-q8"
    public static let shared = TalkieASRProvider()
    private static let defaultCoordinator = GraniteProviderCoordinator()
    private let coordinator: GraniteProviderCoordinator

    public init() { coordinator = Self.defaultCoordinator }
    init(coordinator: GraniteProviderCoordinator) { self.coordinator = coordinator }

    public func models() async -> [ASRModelInfo] { await coordinator.models() }
    public func install(modelId: String, progress: @escaping @Sendable (ModelProgress) -> Void) async throws -> ASRModelInfo {
        try await coordinator.install(modelId: modelId, progress: progress)
    }
    public func preload(modelId: String, progress: @escaping @Sendable (ModelProgress) -> Void) async throws -> ASRModelInfo {
        try await coordinator.preload(modelId: modelId, progress: progress)
    }
    public func transcribe(url: URL, modelId: String) async throws -> TranscriptionOutput {
        let cancellation = GraniteCancellation()
        return try await withTaskCancellationHandler {
            try await coordinator.transcribe(url: url, modelId: modelId, cancellation: cancellation)
        } onCancel: {
            cancellation.cancel()
        }
    }
    public func importGraniteModel(from url: URL) async throws -> ASRModelInfo {
        try await coordinator.importModel(from: url)
    }
    public func unloadGranite() async { await coordinator.unloadGranite() }
    public func unloadAll() async throws { try await coordinator.unloadAll() }
}

/// Actors can reenter while awaiting Vox. This FIFO gate spans the entire
/// operation, including awaited native preload/unload, so two heavy models
/// cannot be loaded by overlapping requests through this provider.
actor GraniteProviderCoordinator {
    private let native: any ASRProvider
    private var cohere: CohereProvider?
    private let granite: GraniteSession
    private let evictNative: @Sendable () async throws -> Void
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(native: any ASRProvider = NativeASRProvider(), granite: GraniteSession = GraniteSession(),
         evictNative: @escaping @Sendable () async throws -> Void = {
             // Reject an active native streaming lease before touching Parakeet.
             try await NativeStreamingASR.shared.unload()
             let parakeet = ParakeetProvider()
             for model in await parakeet.models() where model.preloaded {
                 _ = try await parakeet.unload(modelId: model.id)
             }
         }) {
        self.native = native
        self.granite = granite
        self.evictNative = evictNative
    }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    func models() async -> [ASRModelInfo] {
        let models = await native.models()
        let graniteInfo = await granite.info()
        let cohereModels = await (cohere ?? CohereProvider()).models()
        return models + cohereModels + [graniteInfo]
    }

    /// Called while holding the operation gate. Vox owns the Cohere session for
    /// the lifetime of its provider, so dropping it releases its Core ML models.
    private func provider(for modelId: String) async throws -> any ASRProvider {
        if modelId == VoxSpeechModelPolicy.cohereNanoModelId {
            if let cohere { return cohere }
            try await evictNative()
            await granite.unload()
            let provider = CohereProvider()
            cohere = provider
            return provider
        }
        cohere = nil
        return native
    }

    func install(modelId: String, progress: @escaping @Sendable (ModelProgress) -> Void) async throws -> ASRModelInfo {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        if modelId == TalkieASRProvider.graniteModelId {
            let info = await granite.info()
            guard info.installed else { throw GraniteError.modelNotImported }
            progress(ModelProgress(modelId: modelId, progress: 1, status: "installed"))
            return info
        }
        return try await provider(for: modelId).install(modelId: modelId, progress: progress)
    }

    func preload(modelId: String, progress: @escaping @Sendable (ModelProgress) -> Void) async throws -> ASRModelInfo {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        if modelId == TalkieASRProvider.graniteModelId {
            try await evictNative()
            cohere = nil
            let info = try await granite.preload()
            progress(ModelProgress(modelId: modelId, progress: 1, status: "ready"))
            return info
        }
        await granite.unload()
        return try await provider(for: modelId).preload(modelId: modelId, progress: progress)
    }

    func transcribe(url: URL, modelId: String, cancellation: GraniteCancellation) async throws -> TranscriptionOutput {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        if modelId == TalkieASRProvider.graniteModelId {
            try await evictNative()
            cohere = nil
            return try await granite.transcribe(url: url, cancellation: cancellation)
        }
        await granite.unload()
        return try await provider(for: modelId).transcribe(url: url, modelId: modelId)
    }

    func importModel(from url: URL) async throws -> ASRModelInfo {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        return try await granite.importModel(from: url)
    }

    func unloadGranite() async {
        await acquire()
        defer { release() }
        await granite.unload()
    }

    func unloadAll() async throws {
        await acquire()
        defer { release() }
        cohere = nil
        await granite.unload()
        try await evictNative()
    }
}

/// The lock protects only a request's binding. Cancellation is the sole native
/// operation allowed concurrently; clear() completes before context reuse/free.
final class GraniteCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var cancelNative: (@Sendable () -> Void)?
    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        cancelNative?()
    }
    func bind(_ action: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        cancelNative = action
        if cancelled { action() }
    }
    func clear() {
        lock.lock()
        defer { lock.unlock() }
        cancelNative = nil
    }
    func check() throws {
        lock.lock()
        let value = cancelled
        lock.unlock()
        if value { throw CancellationError() }
        try Task.checkCancellation()
    }
}

protocol GraniteContext: AnyObject, Sendable {
    func resetCancellation()
    func cancel()
    func transcribe(_ samples: [Float]) throws -> String
    func close()
}

/// The GraniteSession actor exclusively owns load/run/free. Only cancel() is
/// called outside that actor, and the C bridge implements it with an atomic flag.
final class GraniteNativeContext: GraniteContext, @unchecked Sendable {
    private var pointer: OpaquePointer?
    init(library: URL, model: URL) throws {
        var error = [CChar](repeating: 0, count: 1024)
        pointer = tg_create(library.path, model.path, &error, error.count)
        guard pointer != nil else { throw GraniteError.native(String(cString: error)) }
    }
    func resetCancellation() { tg_reset_cancel(pointer) }
    func cancel() { tg_cancel(pointer) }
    func transcribe(_ samples: [Float]) throws -> String {
        var error = [CChar](repeating: 0, count: 1024)
        let text = samples.withUnsafeBufferPointer { buffer in
            tg_transcribe(pointer, buffer.baseAddress, buffer.count, &error, error.count)
        }
        guard let text else { throw GraniteError.native(String(cString: error)) }
        defer { tg_free_text(text) }
        return String(cString: text)
    }
    func close() {
        if let pointer { tg_destroy(pointer); self.pointer = nil }
    }
    deinit { close() }
}

actor GraniteSession {
    private let store: GraniteModelStore
    private let runtimeURL: @Sendable () -> URL?
    private let createContext: @Sendable (URL, URL) throws -> any GraniteContext
    private let loadAudio: (@Sendable (URL) throws -> GraniteAudio)?
    private var context: (any GraniteContext)?

    init(store: GraniteModelStore = GraniteModelStore(),
         runtimeURL: @escaping @Sendable () -> URL? = { GraniteRuntimeLocation.libraryURL() },
         createContext: @escaping @Sendable (URL, URL) throws -> any GraniteContext = { try GraniteNativeContext(library: $0, model: $1) },
         loadAudio: (@Sendable (URL) throws -> GraniteAudio)? = nil) {
        self.store = store
        self.runtimeURL = runtimeURL
        self.createContext = createContext
        self.loadAudio = loadAudio
    }

    func info() -> ASRModelInfo {
        ASRModelInfo(id: TalkieASRProvider.graniteModelId, name: "Granite Speech 470M Q8", backend: "granite-metal",
                     installed: store.isInstalled, preloaded: context != nil, available: runtimeURL() != nil,
                     idleUnloadSeconds: 0)
    }

    func preload() throws -> ASRModelInfo {
        _ = try loadContext()
        return info()
    }

    private func loadContext() throws -> any GraniteContext {
        try Task.checkCancellation()
        if let context { return context }
        guard let library = runtimeURL() else { throw GraniteError.runtimeMissing }
        let model = try store.verifiedModelURL()
        let loaded = try createContext(library, model)
        do { try Task.checkCancellation() } catch { loaded.close(); throw error }
        context = loaded
        return loaded
    }

    func importModel(from url: URL) throws -> ASRModelInfo {
        unload()
        try store.importModel(from: url)
        return info()
    }

    func unload() {
        context?.close()
        context = nil
    }

    func transcribe(url: URL, cancellation: GraniteCancellation) throws -> TranscriptionOutput {
        let started = ContinuousClock.now
        try cancellation.check()
        let wasPreloaded = context != nil
        let loadStarted = ContinuousClock.now
        let native = try loadContext()
        let loadMs = Self.milliseconds(since: loadStarted)
        native.resetCancellation()
        cancellation.bind { native.cancel() }
        defer { cancellation.clear() }
        try cancellation.check()
        let inferenceStarted = ContinuousClock.now
        var pieces: [String] = []
        var inferenceMs = 0
        func transcribeChunk(_ samples: [Float]) throws {
            try cancellation.check()
            let chunkStarted = ContinuousClock.now
            defer { inferenceMs += Self.milliseconds(since: chunkStarted) }
            do { pieces.append(try native.transcribe(samples)) }
            catch { try cancellation.check(); throw error }
            try cancellation.check()
        }
        let audio: GraniteAudio
        if let loadAudio {
            audio = try loadAudio(url)
            var chunker = GraniteAudioChunker()
            try chunker.append(audio.samples, consume: transcribeChunk)
            try chunker.finish(consume: transcribeChunk)
        } else {
            audio = try GraniteAudioLoader.stream(url, consume: transcribeChunk)
        }
        try cancellation.check()
        // Keep the native short-output contract; trim only at multi-window joins.
        let text = pieces.count == 1 ? pieces[0] : pieces.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }.joined(separator: " ")
        let audioMs = max(0, Self.milliseconds(since: inferenceStarted) - inferenceMs)
        let total = Self.milliseconds(since: started)
        return TranscriptionOutput(modelId: TalkieASRProvider.graniteModelId, text: text, elapsedMs: total,
            metrics: TranscriptionMetrics(traceId: UUID().uuidString, audioDurationMs: audio.durationMs,
                inputBytes: audio.inputBytes, wasPreloaded: wasPreloaded, fileCheckMs: 0, modelCheckMs: 0,
                modelLoadMs: loadMs, audioLoadMs: audioMs, audioPrepareMs: 0, inferenceMs: inferenceMs, totalMs: total),
            words: [])
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let components = (ContinuousClock.now - start).components
        return Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000)
    }
}
