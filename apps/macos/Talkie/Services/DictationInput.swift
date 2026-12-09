//
//  DictationInput.swift
//  Talkie
//
//  Short dictation input for command and text-entry surfaces.
//  Captures audio → transcribes via TalkieEngine → returns text or a caller-owned audio file.
//
//  Instrumented with os_signpost for Instruments profiling
//

import AVFoundation
import AppKit
import os.signpost
import Observation
import TalkieKit
import CoreAudio
import AudioToolbox

private let logger = Log(.audio)

// MARK: - Performance Instrumentation

/// Signpost log for dictation input transcription performance profiling in Instruments
private let dictationInputPerformanceLog = OSLog(subsystem: "to.talkie.app.performance", category: "DictationInput")

/// Signposter for dictation input transcription intervals
private let dictationInputSignposter = OSSignposter(subsystem: "to.talkie.app.performance", category: "DictationInput")

/// Shared owner for short dictation and command input.
/// Captures audio, transcribes via TalkieEngine, and keeps persistence decisions with callers.
public enum DictationInputPurpose: String {
    case unspecified
    case composeDictation
    case composeCommand
    case draftsDictation
    case draftsCommand
    case interstitialDictation
    case interstitialCommand
    case terminalDictation
    case skillsChatDictation
    case workflowChatDictation
    case captureMarkupDictation
    case markdownEditorDictation

    var displayName: String {
        switch self {
        case .unspecified:
            return "Another voice action"
        case .composeDictation:
            return "Compose dictation"
        case .composeCommand:
            return "Compose command"
        case .draftsDictation:
            return "Drafts dictation"
        case .draftsCommand:
            return "Drafts command"
        case .interstitialDictation:
            return "Interstitial dictation"
        case .interstitialCommand:
            return "Interstitial command"
        case .terminalDictation:
            return "Terminal dictation"
        case .workflowChatDictation:
            return "Workflow chat dictation"
        case .skillsChatDictation:
            return "Skills chat dictation"
        case .captureMarkupDictation:
            return "Capture markup dictation"
        case .markdownEditorDictation:
            return "Markdown editor dictation"
        }
    }
}

@MainActor
@Observable
public final class DictationInput {
    public static let shared = DictationInput()

    // MARK: - Published State

    public private(set) var isRecording: Bool = false
    public private(set) var isPreparing: Bool = false
    public private(set) var isTranscribing: Bool = false
    public private(set) var audioLevel: Float = 0
    public private(set) var error: String?
    public private(set) var activePurpose: DictationInputPurpose?

    private let recoveryStore = DictationRecoveryStore(directory:
        TalkieEnvironment.current.componentAppSupportDirectory(named: "Talkie")
            .appending(path: "ComposeRecovery", directoryHint: .isDirectory))
    private var recoveryFallback: (record: DictationRecovery, audioURL: URL)?
    public var recoveryAudioURL: URL { recoveryFallback?.audioURL ?? recoveryStore.audioURL }
    public var pendingRecovery: DictationRecovery? { recoveryFallback?.record ?? recoveryStore.load() }
    public var recoveryNotice: String {
        recoveryFallback == nil
            ? "Unresolved dictation retained until you retry, keep the provisional Apple preview, or discard."
            : "Final transcription failed. Provisional Apple preview and audio retained for this session; recovery storage failed."
    }

    public func discardRecovery() {
        if let recoveryFallback { try? FileManager.default.removeItem(at: recoveryFallback.audioURL) }
        recoveryFallback = nil
        recoveryStore.discard()
    }

    public func retryRecovery() async throws -> (text: String, audioURL: URL) {
        guard !isRecording, !isPreparing, !isTranscribing, pendingRecovery != nil else {
            throw DictationInputError.notRecording
        }
        isTranscribing = true
        defer { isTranscribing = false }
        let audioURL = recoveryAudioURL
        let text = try await EngineClient.shared.transcribe(audioPath: audioURL.path,
            modelId: AgentSettings.shared.selectedModelId, priority: .high,
            postProcess: .inverseTextNormalization)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw DictationInputError.transcriptionFailed("Final transcription returned no text; the provisional preview is retained.")
        }
        // Persistence copies from this checkpoint and consumes it only after
        // the library audio and database commit both succeed.
        return (text, audioURL)
    }

    // MARK: - Private State

    private var capture: MicrophoneFileCapture?
    private var meterTask: Task<Void, Never>?
    private var previewsCapture = false
    private var tempFileURL: URL?
    private var captureToken: UUID?

    // MARK: - Instrumentation State

    /// Signpost state for the overall capture → transcribe flow
    private var captureSignpostState: OSSignpostIntervalState?
    private var captureSignpostID: OSSignpostID?

    /// Timing for performance monitoring
    private var captureStartTime: CFAbsoluteTime = 0
    private var recordingDuration: TimeInterval = 0

    private init() {}

    // MARK: - Public API

    /// Start capturing audio from the microphone
    public func startCapture(purpose: DictationInputPurpose = .unspecified, livePreview: Bool = false) async throws {
        if let busyDescription = activeCaptureDescription { throw DictationInputError.captureBusy(busyDescription) }
        error = nil
        isPreparing = true
        activePurpose = purpose
        let token = UUID()
        captureToken = token
        captureSignpostID = dictationInputSignposter.makeSignpostID()
        captureSignpostState = dictationInputSignposter.beginInterval("DictationInputCapture", id: captureSignpostID!)
        captureStartTime = CFAbsoluteTimeGetCurrent()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dictation_input_\(UUID()).m4a")
        tempFileURL = url
        do {
            AudioDeviceManager.shared.ensureInitialized()
            AudioDeviceManager.shared.refreshDevices()
            guard let device = AudioDeviceManager.shared.resolveSelectedDevice()?.device else {
                throw DictationInputError.captureStartFailed("No microphone is available")
            }
            let sink = livePreview ? try LiveTranscriptMonitor.shared.start() : nil
            previewsCapture = livePreview
            let uid = device.uid
            let recording = try await Task.detached(priority: .userInitiated) {
                try MicrophoneFileCapture(url: url, deviceUID: uid, preview: sink)
            }.value
            guard captureToken == token else { recording.stop(); throw CancellationError() }
            capture = recording
            guard await Task.detached(priority: .userInitiated, operation: { recording.record() }).value else {
                throw DictationInputError.captureStartFailed("The microphone could not start")
            }
            // A started session is not proof that it is delivering samples.
            for _ in 0..<40 {
                guard captureToken == token else { recording.stop(); throw CancellationError() }
                if recording.snapshot.frames > 0 { break }
                if let failure = recording.snapshot.failure { throw DictationInputError.captureStartFailed(failure) }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard captureToken == token else { recording.stop(); throw CancellationError() }
            guard recording.snapshot.frames > 0 else {
                throw DictationInputError.captureStartFailed("The microphone delivered no audio. Check the input in Audio Settings.")
            }
            isPreparing = false
            isRecording = true
            logger.info("Dictation input capture started", detail: "purpose=\(purpose.rawValue) device=\(device.name) preview=\(livePreview)")
            meterTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, self.captureToken == token else { return }
                    let snapshot = recording.snapshot
                    self.audioLevel = min(1, pow(10, snapshot.power / 20) * 8)
                    self.error = snapshot.silentDuration >= 3
                        ? "No audio detected. Check your microphone and mute setting."
                        : snapshot.failure
                    try? await Task.sleep(for: .milliseconds(66))
                }
            }
        } catch {
            // A cancelled startup must not clean up a later capture.
            if captureToken == token {
                cancel()
                self.error = error.localizedDescription
            }
            throw error
        }
    }

    /// Stop capturing and transcribe the audio
    /// Returns the transcribed text
    public func stopAndTranscribe() async throws -> String {
        guard isRecording else {
            if let activeCaptureDescription {
                throw DictationInputError.captureBusy(activeCaptureDescription)
            }
            throw DictationInputError.notRecording
        }

        // Calculate recording duration
        recordingDuration = CFAbsoluteTimeGetCurrent() - captureStartTime

        // Emit event for recording stop
        os_signpost(.event, log: dictationInputPerformanceLog, name: "DictationInput",
                    "recording_stop")

        // Stop capture
        capture?.stop()
        capture = nil
        meterTask?.cancel()
        meterTask = nil
        captureToken = nil
        isRecording = false
        isTranscribing = true
        audioLevel = 0

        defer {
            isTranscribing = false
            cleanup()
            activePurpose = nil
        }

        // The file is closed before preview draining and the final batch pass.
        if previewsCapture {
            previewsCapture = false
            await LiveTranscriptMonitor.shared.stop()
        }

        guard let fileURL = tempFileURL else {
            endCaptureSignpost(success: false, error: "no_audio_file")
            throw DictationInputError.noAudioFile
        }

        // Validate file
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? Int,
              size > 1000 else {
            cleanup()
            endCaptureSignpost(success: false, error: "audio_too_small")
            throw DictationInputError.audioFileTooSmall
        }

        logger.info("Captured audio: \(size) bytes")

        // Begin transcription phase signpost
        let transcribeSignpostID = dictationInputSignposter.makeSignpostID()
        let transcribeState = dictationInputSignposter.beginInterval("DictationInputTranscribe", id: transcribeSignpostID)
        let transcribeStart = CFAbsoluteTimeGetCurrent()

        // Transcribe

        do {
            // Use EngineClient to transcribe (it handles connection internally)
            let transcript = try await EngineClient.shared.transcribe(
                audioPath: fileURL.path,
                modelId: AgentSettings.shared.selectedModelId,
                priority: .high,          // Real-time voice instructions - highest priority
                postProcess: .inverseTextNormalization
            )

            // End transcription signpost
            let transcribeDuration = CFAbsoluteTimeGetCurrent() - transcribeStart
            dictationInputSignposter.endInterval("DictationInputTranscribe", transcribeState,
                                            "words=\(transcript.split(separator: " ").count) duration=\(String(format: "%.0f", transcribeDuration * 1000))ms")

            // End overall capture signpost
            endCaptureSignpost(success: true, wordCount: transcript.split(separator: " ").count)

            // Report to performance monitor
            await MainActor.run {
                PerformanceMonitor.shared.addOperation(
                    category: .inference,
                    name: "Dictation Input Transcription",
                    duration: transcribeDuration
                )
            }

            logger.info("Dictation transcribed", detail: "characters=\(transcript.count) model=\(AgentSettings.shared.selectedModelId)")
            return transcript
        } catch {
            // End signposts with error
            dictationInputSignposter.endInterval("DictationInputTranscribe", transcribeState, "error")
            endCaptureSignpost(success: false, error: error.localizedDescription)

            logger.error("Transcription failed: \(error.localizedDescription)")
            throw DictationInputError.transcriptionFailed(error.localizedDescription)
        }
    }

    /// End the overall capture signpost with result
    private func endCaptureSignpost(success: Bool, wordCount: Int = 0, error: String? = nil) {
        guard let state = captureSignpostState else { return }

        let totalDuration = CFAbsoluteTimeGetCurrent() - captureStartTime
        let recDuration = self.recordingDuration
        if success {
            dictationInputSignposter.endInterval("DictationInputCapture", state,
                                            "success recording=\(String(format: "%.1f", recDuration))s total=\(String(format: "%.0f", totalDuration * 1000))ms words=\(wordCount)")
        } else {
            dictationInputSignposter.endInterval("DictationInputCapture", state,
                                            "failed: \(error ?? "unknown")")
        }
        captureSignpostState = nil
        captureSignpostID = nil
    }

    /// Stop capturing and transcribe, returning both text and audio URL for persistent storage.
    /// Unlike stopAndTranscribe(), this does NOT delete the temp audio file — the caller owns cleanup.
    public func stopAndTranscribePersistent(recoveryPreview: (() -> String)? = nil) async throws -> (text: String, audioURL: URL) {
        guard isRecording else {
            if let activeCaptureDescription {
                throw DictationInputError.captureBusy(activeCaptureDescription)
            }
            throw DictationInputError.notRecording
        }

        // Calculate recording duration
        recordingDuration = CFAbsoluteTimeGetCurrent() - captureStartTime

        // Emit event for recording stop
        os_signpost(.event, log: dictationInputPerformanceLog, name: "DictationInput",
                    "recording_stop_persistent")

        // Stop capture
        capture?.stop()
        capture = nil
        meterTask?.cancel()
        meterTask = nil
        captureToken = nil
        isRecording = false
        isTranscribing = true
        audioLevel = 0

        defer {
            isTranscribing = false
            // Deliberately NOT calling cleanup() — caller will handle the temp file
            tempFileURL = nil
            activePurpose = nil
        }

        // The file is closed before preview draining and the final batch pass.
        if previewsCapture {
            previewsCapture = false
            await LiveTranscriptMonitor.shared.stop()
        }

        guard let fileURL = tempFileURL else {
            endCaptureSignpost(success: false, error: "no_audio_file")
            throw DictationInputError.noAudioFile
        }

        // Checkpoint the closed audio and drained preview before final decoding.
        // Keep the durable copy until library persistence succeeds as well.
        if let recoveryPreview {
            do {
                _ = try recoveryStore.save(audio: fileURL, preview: recoveryPreview(), duration: recordingDuration)
            } catch {
                recoveryFallback = (DictationRecovery(preview: recoveryPreview(), duration: recordingDuration), fileURL)
                endCaptureSignpost(success: false, error: "recovery_checkpoint_failed")
                throw DictationInputError.transcriptionFailed("Could not checkpoint this recording; original audio and preview retained for this session. " + error.localizedDescription)
            }
        }

        // Validate file
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? Int,
              size > 1000 else {
            cleanup()
            endCaptureSignpost(success: false, error: "audio_too_small")
            throw DictationInputError.audioFileTooSmall
        }

        logger.info("Captured audio (persistent): \(size) bytes")

        // Begin transcription phase signpost
        let transcribeSignpostID = dictationInputSignposter.makeSignpostID()
        let transcribeState = dictationInputSignposter.beginInterval("DictationInputTranscribe", id: transcribeSignpostID)
        let transcribeStart = CFAbsoluteTimeGetCurrent()

        // Transcribe (no cleanup — caller owns the file)

        do {
            let transcript = try await EngineClient.shared.transcribe(
                audioPath: fileURL.path,
                modelId: AgentSettings.shared.selectedModelId,
                priority: .high,
                postProcess: .inverseTextNormalization
            )

            if recoveryPreview != nil,
               transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw DictationInputError.transcriptionFailed("Final transcription returned no text.")
            }

            let transcribeDuration = CFAbsoluteTimeGetCurrent() - transcribeStart
            dictationInputSignposter.endInterval("DictationInputTranscribe", transcribeState,
                                            "words=\(transcript.split(separator: " ").count) duration=\(String(format: "%.0f", transcribeDuration * 1000))ms")
            endCaptureSignpost(success: true, wordCount: transcript.split(separator: " ").count)

            await MainActor.run {
                PerformanceMonitor.shared.addOperation(
                    category: .inference,
                    name: "Dictation Input Transcription (Persistent)",
                    duration: transcribeDuration
                )
            }

            logger.info("Transcribed (persistent)", detail: "characters=\(transcript.count) model=\(AgentSettings.shared.selectedModelId)")
            if recoveryPreview != nil {
                try? FileManager.default.removeItem(at: fileURL)
                return (text: transcript, audioURL: recoveryStore.audioURL)
            }
            return (text: transcript, audioURL: fileURL)
        } catch {
            dictationInputSignposter.endInterval("DictationInputTranscribe", transcribeState, "error")
            endCaptureSignpost(success: false, error: error.localizedDescription)
            // Compose already has a durable checkpoint; non-Compose callers
            // retain their existing temporary-file cleanup behavior.
            try? FileManager.default.removeItem(at: fileURL)
            logger.error("Transcription failed (persistent): \(error.localizedDescription)")
            throw DictationInputError.transcriptionFailed(error.localizedDescription)
        }
    }

    /// Cancel any ongoing capture without transcribing
    public func cancel() {
        guard isPreparing || isRecording else { return }
        captureToken = nil
        capture?.stop()
        capture = nil
        meterTask?.cancel()
        meterTask = nil
        if previewsCapture { LiveTranscriptMonitor.shared.cancel(); previewsCapture = false }
        isPreparing = false
        isRecording = false
        audioLevel = 0
        endCaptureSignpost(success: false, error: "cancelled")
        cleanup()
        activePurpose = nil
        logger.info("Capture cancelled")
    }

    private func cleanup() {
        if let url = tempFileURL {
            try? FileManager.default.removeItem(at: url)
            logger.debug("Cleaned up temp file")
        }
        tempFileURL = nil
    }

    private var activeCaptureDescription: String? {
        guard isPreparing || isRecording || isTranscribing else { return nil }

        let purposeDescription = activePurpose?.displayName ?? "Another voice action"
        if isPreparing {
            return "\(purposeDescription) is still starting"
        }
        if isRecording {
            return "\(purposeDescription) is already recording"
        }
        if isTranscribing {
            return "\(purposeDescription) is still transcribing"
        }
        return "\(purposeDescription) is still active"
    }

    #if DEBUG
    /// Local hardware probe. Prints sample metadata only and removes its audio.
    static func runCaptureProbe(args: [String]) async -> Int32 {
        do {
            if let fixture = args.first(where: { $0.hasPrefix("fixture=") }) {
                let path = String(fixture.dropFirst("fixture=".count))
                // Exercise cancel-before-ready, restart, resampling, preview drain,
                // and the selected final model with a synthetic file, never the library.
                _ = try LiveTranscriptMonitor.shared.start()
                try await Task.sleep(for: .milliseconds(100))
                LiveTranscriptMonitor.shared.cancel()
                let sink = try LiveTranscriptMonitor.shared.start()
                let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048) else { throw CocoaError(.fileReadCorruptFile) }
                var updates = 0
                var previous = ""
                while file.framePosition < file.length {
                    try file.read(into: buffer)
                    sink(buffer)
                    try await Task.sleep(for: .seconds(Double(buffer.frameLength) / file.processingFormat.sampleRate))
                    let text = LiveTranscriptMonitor.shared.transcript
                    if text != previous { updates += 1; previous = text }
                }
                await LiveTranscriptMonitor.shared.stop()
                let preview = LiveTranscriptMonitor.shared.transcript
                let previewError = LiveTranscriptMonitor.shared.lastError
                let final = try await EngineClient.shared.transcribe(audioPath: path, modelId: AgentSettings.shared.selectedModelId, priority: .high, postProcess: .inverseTextNormalization)
                let report: [String: Any] = ["previewUpdates": updates, "previewCharacters": preview.count,
                    "previewTail": preview.localizedCaseInsensitiveContains("watermelon"),
                    "previewError": previewError ?? "none", "finalCharacters": final.count,
                    "finalTail": final.localizedCaseInsensitiveContains("watermelon"), "model": AgentSettings.shared.selectedModelId]
                FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]))
                return previewError == nil && preview.localizedCaseInsensitiveContains("watermelon") && final.localizedCaseInsensitiveContains("watermelon") ? 0 : 1
            }
            try await shared.startCapture(purpose: .draftsDictation, livePreview: args.contains("preview"))
            var observations: [[String: Any]] = []
            for second in 1...10 {
                try await Task.sleep(for: .seconds(1))
                guard let value = shared.capture?.snapshot else { throw CancellationError() }
                observations.append(["second": second, "frames": value.frames, "duration": value.duration,
                                     "power": value.power, "receiving": value.receiving, "failure": value.failure ?? "none", "appMuted": AVAudioApplication.shared.isInputMuted])
            }
            shared.cancel()
            await StreamingPreviewFeed.waitForCleanup()
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: observations, options: [.sortedKeys, .prettyPrinted]))
            return 0
        } catch {
            shared.cancel()
            LiveTranscriptMonitor.shared.cancel()
            await StreamingPreviewFeed.waitForCleanup()
            logger.error("Capture pipeline probe failed", detail: error.localizedDescription)
            return 1
        }
    }
    #endif
}

// MARK: - Markdown editor adapter

/// Bridges the Talkie Markdown editor (in TalkieKit) to the app's real
/// dictation engine. TalkieKit declares the `MarkdownStudioDictating` seam;
/// `DictationInput` lives in the app target, so this thin adapter is what
/// actually captures + transcribes voice for the editor's Dictate actions.
@MainActor
final class StudioDictationProvider: MarkdownStudioDictating {
    var audioLevel: Float { DictationInput.shared.audioLevel }

    func start() async throws {
        try await DictationInput.shared.startCapture(purpose: .markdownEditorDictation)
    }

    func stop() async throws -> (text: String, audioURL: URL) {
        try await DictationInput.shared.stopAndTranscribePersistent()
    }

    func cancel() {
        DictationInput.shared.cancel()
    }
}

// MARK: - Errors

public enum DictationInputError: LocalizedError {
    case captureStartFailed(String)
    case captureBusy(String)
    case notRecording
    case noAudioFile
    case audioFileTooSmall
    case transcriptionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .captureStartFailed(let reason):
            return "Failed to start capture: \(reason)"
        case .captureBusy(let reason):
            return "\(reason). Finish it before starting another voice action."
        case .notRecording:
            return "Not currently recording"
        case .noAudioFile:
            return "No audio file created"
        case .audioFileTooSmall:
            return "Recording too short"
        case .transcriptionFailed(let reason):
            return "Transcription failed: \(reason)"
        }
    }
}
