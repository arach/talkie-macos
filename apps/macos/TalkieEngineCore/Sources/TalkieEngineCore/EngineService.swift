import Cocoa
import Foundation
import TalkieKit
import VoxCore
import VoxEngine

/// Speech engine hosted by TalkieAgent. Final transcription runs in-process,
/// using the selected local model; live previews have a separate route.
@MainActor
final class EngineService: NSObject, TalkieEngineProtocol, EmbeddedEngineRuntime {
    private let engine: EngineManager
    private let managesEmbeddedResidency: Bool
    private let stream: StreamingASRService
    private let startedAt = Date()
    private var activeTranscriptions = 0
    private var isTranscribing: Bool { activeTranscriptions > 0 }
    private let preparation: SharedSpeechPreparation
    private var isWarmingUp: Bool { preparation.isPreparing }
    private var isShuttingDown = false
    private var totalTranscriptions = 0
    private var models: [ASRModelInfo] = []
    private var downloadTask: Task<Void, Error>?
    private var progress: DownloadProgress?
    /// Vox shares Parakeet engines across provider instances.
    private let parakeet = ParakeetProvider()
    private var residentModelId: String?
    private var evictedModelId: String?
    private var pressureSource: DispatchSourceMemoryPressure?

    init(engine: EngineManager? = nil, preparation: SharedSpeechPreparation = .shared) {
        self.engine = engine ?? EmbeddedVox.engine
        self.managesEmbeddedResidency = engine == nil
        self.preparation = preparation
        self.stream = StreamingASRService(preparation: preparation)
        super.init()
    }

    func ping() async -> Bool { !isShuttingDown }

    func statusSnapshot() async -> EngineStatus {
        models = await engine.models()
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        return EngineStatus(
            pid: ProcessInfo.processInfo.processIdentifier,
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
            startedAt: startedAt, bundleId: Bundle.main.bundleIdentifier ?? "talkie-agent",
            isDebugBuild: debug, loadedModelId: models.first(where: \.preloaded)?.id,
            isTranscribing: isTranscribing, isWarmingUp: isWarmingUp,
            downloadedModels: models.filter(\.installed).map(\.id),
            totalTranscriptions: totalTranscriptions, memoryUsageMB: physicalFootprintMB()
        )
    }

    func transcribe(audioPath: String, modelId: String, externalRefId: String?, priority: TranscriptionPriority, postProcess: PostProcessOption) async throws -> String {
        try await transcribeWithTimings(audioPath: audioPath, modelId: modelId, externalRefId: externalRefId, priority: priority, postProcess: postProcess).text
    }

    func transcribeWithTimings(audioPath: String, modelId: String, externalRefId: String?, priority: TranscriptionPriority, postProcess: PostProcessOption) async throws -> (text: String, timedTranscription: TimedTranscription?) {
        guard !isShuttingDown else { throw EngineError.operationFailed("Speech engine is shutting down") }
        let trace = TranscriptionTrace()
        trace.externalRefId = externalRefId
        activeTranscriptions += 1
        EngineStatusManager.shared.isTranscribing = true
        defer { activeTranscriptions -= 1; EngineStatusManager.shared.isTranscribing = isTranscribing }
        let resolvedModelId = VoxSpeechModelPolicy.resolveBatch(modelId)
        trace.begin("vox_preload")
        try await prepareModel(resolvedModelId)
        trace.end()
        trace.begin("vox_inference")
        let raw = try await engine.transcribe(url: URL(fileURLWithPath: audioPath), modelId: resolvedModelId)
        trace.end()
        let finalTranscript: String
            switch postProcess {
            case .none:
                // Raw transcription - no processing
                trace.begin("postprocess")
                trace.end("none (raw)")
                finalTranscript = raw.text

            case .inverseTextNormalization:
                trace.begin("postprocess")
                let normalized = InverseTextNormalizer.normalize(raw.text)
                if normalized != raw.text {
                    AppLogger.shared.info(.transcription, "Inverse text normalization applied")
                    EngineStatusManager.shared.log(.debug, "ITN", "spoken-form → written-form")
                }
                finalTranscript = normalized
                trace.end(normalized != raw.text ? "itn" : "itn (no changes)")

            case .dictionary:
                // Apply dictionary replacements, then number/punctuation normalization
                trace.begin("postprocess")
                let processed = TextPostProcessor.shared.process(raw.text)
                var text = processed.processed
                if processed.hasChanges {
                    AppLogger.shared.info(.transcription, "Dictionary applied", detail: processed.replacementSummary)
                    EngineStatusManager.shared.log(.debug, "Dictionary", processed.replacementSummary)
                }

                // Run number + punctuation normalization on natural text
                let normalized = InverseTextNormalizer.normalize(text)
                if normalized != text {
                    let changes = text == processed.processed ? "numbers/punctuation" : "dictionary + numbers/punctuation"
                    AppLogger.shared.info(.transcription, "Text normalized", detail: changes)
                    text = normalized
                }
                finalTranscript = text
                trace.end(text != raw.text ? "dictionary+normalize" : "dictionary (no changes)")

            case .intentRecognition:
                // Recognize voice navigation intent and return JSON-encoded IntentResult
                trace.begin("postprocess")
                let intentResult = await VoiceIntentRecognizer.shared.recognize(raw.text)
                if let jsonData = try? JSONEncoder().encode(intentResult),
                   let jsonString = String(data: jsonData, encoding: .utf8) {
                    finalTranscript = jsonString
                    AppLogger.shared.info(.transcription, "Intent recognized",
                                         detail: "\(intentResult.intent.rawValue) (\((intentResult.confidence * 100).formatted(.number.precision(.fractionLength(0))))%)")
                    EngineStatusManager.shared.log(.debug, "Intent", "\(intentResult.intent.rawValue) @ \((intentResult.confidence * 100).formatted(.number.precision(.fractionLength(0))))%")
                } else {
                    // Fallback to raw transcript if encoding fails
                    finalTranscript = raw.text
                    AppLogger.shared.warning(.transcription, "Intent encoding failed, returning raw transcript")
                }
                trace.end("intent: \(intentResult.intent.rawValue)")

            case .proceduralProcessor:
                // Deterministic protocol dictation → syntax (e.g. "git space push space dash u" → "git push -u")
                trace.begin("postprocess")
                let processed = ProceduralProcessor.shared.process(raw.text)
                finalTranscript = processed
                let charCount = processed.count
                AppLogger.shared.info(.transcription, "Procedural processor applied",
                                     detail: "chars=\(processed.count)")
                EngineStatusManager.shared.log(.debug, "Procedural", "\(charCount) chars output")
                trace.end("procedural (\(charCount) chars)")

            @unknown default:
                // Future PostProcessOption values — fall back to dictionary processing
                trace.begin("postprocess")
                let fallbackResult = TextPostProcessor.shared.process(raw.text)
                finalTranscript = fallbackResult.processed
                AppLogger.shared.warning(.transcription, "Unknown postProcess option, falling back to dictionary")
                trace.end("fallback dictionary")
            }


        totalTranscriptions += 1
        EngineStatusManager.shared.totalTranscriptions = totalTranscriptions
        EngineStatusManager.shared.recordMetric(elapsed: trace.elapsedSeconds, audioDuration: Double(raw.metrics.audioDurationMs) / 1000, wordCount: finalTranscript.split(separator: " ").count, trace: trace, modelId: resolvedModelId, audioFilename: URL(fileURLWithPath: audioPath).lastPathComponent, audioSamples: nil)
        let words = raw.words.map { WordSegment(word: $0.word, start: $0.start, end: $0.end, confidence: $0.confidence) }
        let timed = words.isEmpty ? nil : TimedTranscription(text: finalTranscript, words: words)
        return (finalTranscript, timed)
    }

    private func doTranscribeShared(audioPath: String, modelId: String, externalRefId: String?, postProcess: PostProcessOption, reply: @escaping (String?, TimedTranscription?, String?) -> Void) async {
        do {
            let result = try await transcribeWithTimings(audioPath: audioPath, modelId: modelId, externalRefId: externalRefId, priority: .userInitiated, postProcess: postProcess)
            reply(result.text, result.timedTranscription, nil)
        } catch { reply(nil, nil, error.localizedDescription) }
    }

    func preloadModel(_ modelId: String) async throws {
        guard !isShuttingDown else { throw EngineError.operationFailed("Speech engine is shutting down") }
        guard !stream.hasActiveSession, !isTranscribing else {
            throw EngineError.operationFailed("Finish the current recording or transcription before changing models.")
        }
        try await prepareModel(VoxSpeechModelPolicy.selectionModelId(modelId))
        models = await engine.models()
        let cleanup = LegacySpeechModelCleanup.removeObsoleteMarkers(talkieSupportDirectory: TalkieEnvironment.current.appSupportDirectory, voxIsReady: true, recordingIsActive: stream.hasActiveSession || isTranscribing)
        if !cleanup.removed.isEmpty { AppLogger.shared.info(.model, "Removed obsolete Talkie speech installation markers", detail: "count=\(cleanup.removed.count)") }
    }
    private func prepareModel(_ modelId: String) async throws {
        let ticket = preparation.begin()
        defer { preparation.finish(ticket) }
        let info = try await engine.preload(modelId: modelId) { _ in }
        EmbeddedVox.logPlacement(info.computePlacement, modelId: modelId)
        if managesEmbeddedResidency, VoxSpeechModelPolicy.isFinalTranscriptModel(modelId) {
            await keepResident(modelId)
        }
    }
    /// Keep the selected final model warm. The provider releases the previous
    /// model when switching, and pressure/shutdown explicitly release this one.
    private func keepResident(_ modelId: String) async {
        residentModelId = modelId
        evictedModelId = nil
        if modelId == VoxSpeechModelPolicy.batchModelId {
            do {
                try await parakeet.setIdleUnload(modelId: modelId, seconds: 0)
            } catch {
                AppLogger.shared.warning(.model, "Could not disable idle unload", detail: error.localizedDescription)
            }
        }
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let event = self.pressureSource?.data else { return }
                Task { await self.handleMemoryPressure(event) }
            }
        }
        source.resume()
        pressureSource = source
    }
    private func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) async {
        if event.contains(.critical) {
            guard let modelId = residentModelId, evictedModelId == nil, !isTranscribing, !isWarmingUp else { return }
            do { try await EmbeddedVox.provider.unloadAll() }
            catch {
                AppLogger.shared.warning(.model, "Could not release speech model", detail: error.localizedDescription)
                return
            }
            evictedModelId = modelId
            AppLogger.shared.info(.model, "Unloaded dictation model under critical memory pressure", detail: "model=\(modelId)")
        } else if event.contains(.normal), let modelId = evictedModelId {
            evictedModelId = nil
            AppLogger.shared.info(.model, "Memory pressure cleared; reloading dictation model", detail: "model=\(modelId)")
            try? await preloadModel(modelId)
        }
    }
    private func doPreloadModel(_ modelId: String, reply: @escaping (String?) -> Void) async {
        do { try await preloadModel(modelId); reply(nil) } catch { reply(error.localizedDescription) }
    }
    func unloadModel() async {
        await stream.unload()
        if managesEmbeddedResidency {
            do { try await EmbeddedVox.provider.unloadAll() }
            catch { AppLogger.shared.warning(.model, "Could not release speech model", detail: error.localizedDescription) }
        }
        residentModelId = nil
        evictedModelId = nil
    }

    func downloadModel(_ modelId: String) async throws {
        guard downloadTask == nil else { throw EngineError.operationFailed("A Vox model download is already running") }
        let id = VoxSpeechModelPolicy.selectionModelId(modelId)
        progress = DownloadProgress(modelId: modelId, progress: 0, downloadedBytes: 0, totalBytes: nil, isDownloading: true)
        let engine = self.engine
        let task = Task { [weak self] in
            _ = try await engine.install(modelId: id) { update in
                Task { @MainActor [weak self] in
                    guard self?.progress?.modelId == modelId else { return }
                    self?.progress = DownloadProgress(modelId: modelId, progress: update.progress, downloadedBytes: 0, totalBytes: nil, isDownloading: true)
                }
            }
        }
        downloadTask = task
        defer { downloadTask = nil; progress = nil }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        models = await engine.models()
    }
    private func doDownloadModel(_ modelId: String, reply: @escaping (String?) -> Void) async {
        do { try await downloadModel(modelId); reply(nil) } catch { reply(error.localizedDescription) }
    }
    func downloadProgressSnapshot() async -> DownloadProgress? { progress }
    func cancelDownload() async { downloadTask?.cancel() }

    func availableModelsSnapshot() async -> [ModelInfo] {
        models = await engine.models()
        return models.filter { $0.available && VoxSpeechModelPolicy.isSelectable(modelId: $0.id, backend: $0.backend) }.map { model in
            let parsed = ModelInfo.parseModelId(model.id)
            return ModelInfo(id: model.id, family: parsed.family, modelId: parsed.modelId, displayName: model.name, sizeDescription: model.id == VoxSpeechModelPolicy.graniteModelId ? "506 MB" : "Vox store", description: model.backend, isDownloaded: model.installed, isLoaded: model.preloaded)
        }
    }
    func updateDictionary(_ entries: [DictionaryEntry]) async throws { TextPostProcessor.shared.updateDictionary(entries) }
    func setDictionaryEnabled(_ enabled: Bool) async { TextPostProcessor.shared.setEnabled(enabled) }
    func setSymbolicMappingEnabled(_ enabled: Bool) async { TextPostProcessor.shared.isSymbolicMappingEnabled = enabled }
    func setFillerRemovalEnabled(_ enabled: Bool) async { TextPostProcessor.shared.setFillerRemovalEnabled(enabled) }
    func reloadSymbolicMapping() async throws { SymbolicMapper.shared.reloadFromFile() }
    func startStreamingASR() async throws -> String {
        guard !isShuttingDown else { throw EngineError.operationFailed("Speech engine is shutting down") }
        let selected = TalkieSharedSettings.string(forKey: AgentSettingsKey.selectedModelId) ?? TalkieDefaults.dictationModelId
        return try await stream.startSession(modelId: VoxSpeechModelPolicy.resolveStreaming(selected))
    }
    func feedStreamingASR(sessionId: String, audio: Data) async throws -> [StreamingASREvent]? {
        try await stream.feedAudio(sessionId: sessionId, audioData: audio)
    }
    func stopStreamingASR(sessionId: String) async throws -> String { try await stream.stopSession(sessionId: sessionId) }

    nonisolated func requestShutdown(waitForCompletion: Bool, reply: @escaping (Bool) -> Void) {
        Task { @MainActor in
            self.isShuttingDown = true
            if waitForCompletion {
                let deadline = ContinuousClock.now.advanced(by: .seconds(120))
                while self.isTranscribing, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
            }
            await self.unloadModel()
            reply(true)
            // This is an Agent-hosted facade, not a separate engine process.
            // Never terminate TalkieAgent here.
        }
    }

    private func physicalFootprintMB() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1024 / 1024) : nil
    }
    private func doTranscribeWithTimings(
        audioPath: String,
        modelId: String,
        externalRefId: String?,
        postProcess: PostProcessOption,
        reply: @escaping (String?, Data?, String?) -> Void
    ) async {
        // Reuse the shared transcription pipeline, pass timing data in reply
        await doTranscribeShared(
            audioPath: audioPath,
            modelId: modelId,
            externalRefId: externalRefId,
            postProcess: postProcess
        ) { transcript, timedTranscription, error in
            reply(transcript, timedTranscription?.toData(), error)
        }
    }

    private func doTranscribe(
        audioPath: String,
        modelId: String,
        externalRefId: String?,
        postProcess: PostProcessOption,
        reply: @escaping (String?, String?) -> Void
    ) async {
        // Delegate to shared pipeline, discard timing data
        await doTranscribeShared(
            audioPath: audioPath,
            modelId: modelId,
            externalRefId: externalRefId,
            postProcess: postProcess
        ) { transcript, _, error in
            reply(transcript, error)
        }
    }

    nonisolated func transcribe(
        audioPath: String,
        modelId: String,
        externalRefId: String?,
        priority: TranscriptionPriority,
        postProcess: PostProcessOption,
        reply: @escaping (String?, String?) -> Void
    ) {
        Task(priority: priority.taskPriority) { @MainActor in
            do {
                let transcript = try await self.transcribe(
                    audioPath: audioPath,
                    modelId: modelId,
                    externalRefId: externalRefId,
                    priority: priority,
                    postProcess: postProcess
                )
                reply(transcript, nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    /// Transcribe with word-level timestamps
    nonisolated func transcribeWithTimings(
        audioPath: String,
        modelId: String,
        externalRefId: String?,
        priority: TranscriptionPriority,
        postProcess: PostProcessOption,
        reply: @escaping (String?, Data?, String?) -> Void
    ) {
        Task(priority: priority.taskPriority) { @MainActor in
            do {
                let result = try await self.transcribeWithTimings(
                    audioPath: audioPath,
                    modelId: modelId,
                    externalRefId: externalRefId,
                    priority: priority,
                    postProcess: postProcess
                )
                reply(result.text, result.timedTranscription?.toData(), nil)
            } catch {
                reply(nil, nil, error.localizedDescription)
            }
        }
    }


    nonisolated func unloadModel(reply: @escaping () -> Void) {
        Task { @MainActor in
            await self.unloadModel()
            reply()
        }
    }

    nonisolated func getStatus(reply: @escaping (Data?) -> Void) {
        Task { @MainActor in
            reply(try? JSONEncoder().encode(await self.statusSnapshot()))
        }
    }


    nonisolated func ping(reply: @escaping (Bool) -> Void) {
        Task { @MainActor in
            reply(await self.ping())
        }
    }


    nonisolated func getDownloadProgress(reply: @escaping (Data?) -> Void) {
        Task { @MainActor in
            guard let progress = await self.downloadProgressSnapshot() else {
                reply(nil)
                return
            }

            reply(try? JSONEncoder().encode(progress))
        }
    }

    nonisolated func cancelDownload(reply: @escaping () -> Void) {
        Task { @MainActor in
            await self.cancelDownload()
            reply()
        }
    }

    // MARK: - Dictionary Management

    nonisolated func updateDictionary(entriesJSON: Data, reply: @escaping (String?) -> Void) {
        Task { @MainActor in
            do {
                let entries = try JSONDecoder().decode([DictionaryEntry].self, from: entriesJSON)
                try await self.updateDictionary(entries)
                reply(nil)
            } catch {
                AppLogger.shared.error(.system, "Failed to decode dictionary", detail: error.localizedDescription)
                EngineStatusManager.shared.log(.error, "Dictionary", "Failed to decode: \(error.localizedDescription)")
                reply(error.localizedDescription)
            }
        }
    }

    nonisolated func setDictionaryEnabled(_ enabled: Bool, reply: @escaping () -> Void) {
        Task { @MainActor in
            await self.setDictionaryEnabled(enabled)
            reply()
        }
    }

    nonisolated func setSymbolicMappingEnabled(_ enabled: Bool, reply: @escaping () -> Void) {
        Task { @MainActor in
            await self.setSymbolicMappingEnabled(enabled)
            reply()
        }
    }

    nonisolated func setFillerRemovalEnabled(_ enabled: Bool, reply: @escaping () -> Void) {
        Task { @MainActor in
            await self.setFillerRemovalEnabled(enabled)
            reply()
        }
    }

    nonisolated func reloadSymbolicMapping(reply: @escaping (String?) -> Void) {
        Task { @MainActor in
            do {
                try await self.reloadSymbolicMapping()
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    nonisolated func getAvailableModels(reply: @escaping (Data?) -> Void) {
        AppLogger.shared.info(.transcription, "[XPC] getAvailableModels called")
        Task { @MainActor in
            do {
                let data = try JSONEncoder().encode(await self.availableModelsSnapshot())
                AppLogger.shared.info(.transcription, "[Models] Encoded \(data.count) bytes of model data")
                reply(data)
            } catch {
                AppLogger.shared.error(.transcription, "[Models] Failed to encode models: \(error.localizedDescription)")
                reply(nil)
            }
        }
    }


    nonisolated func startStreamingASR(_ reply: @escaping (String?, String?) -> Void) {
        AppLogger.shared.info(.system, "[XPC] startStreamingASR called")
        Task { @MainActor in
            do {
                let sessionId = try await self.startStreamingASR()
                reply(sessionId, nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }


    nonisolated func feedStreamingASR(sessionId: String, audio: Data, _ reply: @escaping (Data?, String?) -> Void) {
        Task { @MainActor in
            do {
                let events = try await self.feedStreamingASR(sessionId: sessionId, audio: audio)
                let data = try events.map { try JSONEncoder().encode($0) }
                reply(data, nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }


    nonisolated func stopStreamingASR(sessionId: String, _ reply: @escaping (String?, String?) -> Void) {
        AppLogger.shared.info(.system, "[XPC] stopStreamingASR called", detail: sessionId.prefix(8).description)
        Task { @MainActor in
            do {
                let transcript = try await self.stopStreamingASR(sessionId: sessionId)
                reply(transcript, nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }


    nonisolated func preloadModel(_ modelId: String, reply: @escaping (String?) -> Void) {
        Task { @MainActor in
            do {
                try await self.preloadModel(modelId)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }


    nonisolated func downloadModel(_ modelId: String, reply: @escaping (String?) -> Void) {
        Task { @MainActor in
            do {
                try await self.downloadModel(modelId)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }


}
