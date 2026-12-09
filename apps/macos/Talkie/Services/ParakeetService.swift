//
//  ParakeetService.swift
//  Talkie
//
//  Speech-to-text transcription service routing Parakeet models via EngineClient.
//

import Foundation
import AVFoundation
import Observation
import TalkieKit

private let logger = Log(.transcription)

// MARK: - Parakeet Model Options

enum ParakeetModel: String, CaseIterable, Codable {
    case v3 = "v3"
    case v2 = "v2"
    case tdtCtc110m = "110m"
    case tdtJa = "ja"

    var displayName: String {
        switch self {
        case .v3: return "Parakeet V3 (Multilingual)"
        case .v2: return "Parakeet V2 (English)"
        case .tdtCtc110m: return "Parakeet 110M (English)"
        case .tdtJa: return "Parakeet Japanese TDT"
        }
    }

    var description: String {
        switch self {
        case .v3: return "25 European languages. Default dictation model."
        case .v2: return "English only. Highest English recall."
        case .tdtCtc110m: return "Smaller English hybrid. Lower memory."
        case .tdtJa: return "Japanese TDT hybrid. High accuracy."
        }
    }
}

// MARK: - Parakeet Service

@Observable
@MainActor
class ParakeetService {
    static let shared = ParakeetService()

    var isTranscribing = false
    var loadedModel: ParakeetModel?
    var downloadProgress: Float = 0
    var isDownloading = false
    var lastError: String?

    /// Cached set of downloaded models - updated on download/delete
    private(set) var downloadedModels: Set<ParakeetModel> = []

    private init() {
        refreshDownloadedModels()
    }

    /// Force reset the transcription state if it gets stuck
    func resetTranscriptionState() {
        logger.warning("Force resetting Parakeet transcription state (was: \(self.isTranscribing))")
        isTranscribing = false
        lastError = nil
    }

    /// Refresh the cached downloaded models state
    func refreshDownloadedModels() {
        Task {
            await EngineClient.shared.fetchAvailableModels()
            let installed = EngineClient.shared.availableModels.contains { $0.id == VoxSpeechModelPolicy.batchModelId && $0.isDownloaded }
            downloadedModels = installed ? [.v3] : []
        }
    }

    // MARK: - Model Management

    /// Check if a model is downloaded locally (uses cached state)
    func isModelDownloaded(_ model: ParakeetModel) -> Bool {
        downloadedModels.contains(model)
    }

    /// Download a model if not already present
    func downloadModel(_ model: ParakeetModel) async throws {
        isDownloading = true
        downloadProgress = 0
        lastError = nil

        defer {
            isDownloading = false
        }

        logger.info("Downloading Parakeet model: \(model.rawValue)")
        await SystemEventManager.shared.log(.workflow, "Downloading Parakeet model", detail: model.displayName)

        do {
            try await EngineClient.shared.downloadModel("parakeet:\(model.rawValue)")

            downloadProgress = 1.0
            downloadedModels.insert(model)
            logger.info("Model \(model.rawValue) downloaded successfully")
            await SystemEventManager.shared.log(.workflow, "Parakeet model ready", detail: model.displayName)
        } catch {
            lastError = error.localizedDescription
            logger.error("Failed to download model: \(error.localizedDescription)")
            throw error
        }
    }

    // MARK: - Transcription

    /// Transcribe audio data to text
    func transcribe(audioData: Data, model: ParakeetModel = .v3) async throws -> String {
        isTranscribing = true
        lastError = nil
        defer { isTranscribing = false }

        logger.info("Starting Parakeet transcription with model: \(model.rawValue)")
        await SystemEventManager.shared.log(.transcribe, "Parakeet transcription started", detail: model.displayName)

        do {
            let transcript = try await EngineClient.shared.transcribe(
                audioData: audioData,
                modelId: "parakeet:\(model.rawValue)"
            )
            logger.info("Parakeet transcription complete: \(transcript.prefix(100))...")
            await SystemEventManager.shared.log(.transcribe, "Transcription complete", detail: "\(transcript.count) chars")
            return transcript
        } catch {
            lastError = "Transcription failed: \(error.localizedDescription)"
            logger.error("Transcription failed: \(error.localizedDescription)")
            await SystemEventManager.shared.log(.error, "Transcription failed", detail: error.localizedDescription)
            throw ParakeetError.transcriptionFailed(error)
        }
    }

    /// Unload the current model to free memory
    func unloadModel() {
        loadedModel = nil
        logger.info("Parakeet model unloaded")
    }

    /// Delete a downloaded model
    func deleteModel(_ model: ParakeetModel) throws {
        throw VoxDaemonConnection.ConnectionError.remote("Shared speech models are managed by Vox. Remove the model in Vox after all speech sessions have ended.")
    }
}

// MARK: - Errors

enum ParakeetError: LocalizedError {
    case alreadyTranscribing
    case modelNotLoaded
    case modelLoadFailed(Error)
    case transcriptionFailed(Error)
    case noAudioData
    case audioConversionFailed

    var errorDescription: String? {
        switch self {
        case .alreadyTranscribing:
            return "A transcription is already in progress"
        case .modelNotLoaded:
            return "Parakeet model is not loaded"
        case .modelLoadFailed(let error):
            return "Failed to load model: \(error.localizedDescription)"
        case .transcriptionFailed(let error):
            return "Transcription failed: \(error.localizedDescription)"
        case .noAudioData:
            return "No audio data available"
        case .audioConversionFailed:
            return "Failed to convert audio format"
        }
    }
}
