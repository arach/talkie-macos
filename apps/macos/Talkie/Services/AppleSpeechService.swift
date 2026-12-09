import Foundation
import Observation
import TalkieKit

/// Compatibility entry point for old workflow/provider selections. Recognition
/// now uses Vox; Talkie no longer asks for Apple Speech permission or loads a recognizer.
@MainActor @Observable
final class AppleSpeechService {
    static let shared = AppleSpeechService()
    var isTranscribing = false
    var lastError: String?
    private init() {}
    func transcribe(audioData: Data) async throws -> String {
        guard !isTranscribing else { throw AppleSpeechError.alreadyTranscribing }
        isTranscribing = true
        lastError = nil
        defer { isTranscribing = false }
        do {
            return try await EngineClient.shared.transcribe(audioData: audioData, modelId: VoxSpeechModelPolicy.batchModelId, postProcess: .inverseTextNormalization)
        } catch { lastError = error.localizedDescription; throw error }
    }
}

enum AppleSpeechError: LocalizedError {
    case recognizerNotAvailable
    case notAuthorized
    case alreadyTranscribing
    case noResult
    case transcriptionFailed(Error)

    var errorDescription: String? {
        switch self {
        case .recognizerNotAvailable:
            return "Speech recognizer is not available"
        case .notAuthorized:
            return "Speech recognition not authorized"
        case .alreadyTranscribing:
            return "Already transcribing"
        case .noResult:
            return "No transcription result"
        case .transcriptionFailed(let error):
            return "Transcription failed: \(error.localizedDescription)"
        }
    }
}
