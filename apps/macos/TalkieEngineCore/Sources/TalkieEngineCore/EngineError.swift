import Foundation

enum EngineError: LocalizedError {
    case modelNotLoaded
    case modelNotDownloaded(String)
    case audioConversionFailed
    case transcriptionFailed(Error)
    case operationFailed(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .modelNotLoaded:
            return "Model not loaded"
        case .modelNotDownloaded(let message):
            return message
        case .audioConversionFailed:
            return "Failed to convert audio format"
        case .transcriptionFailed(let error):
            return "Transcription failed: \(error.localizedDescription)"
        case .operationFailed(let message):
            return message
        case .emptyResponse:
            return "Engine returned an empty response"
        }
    }
}
