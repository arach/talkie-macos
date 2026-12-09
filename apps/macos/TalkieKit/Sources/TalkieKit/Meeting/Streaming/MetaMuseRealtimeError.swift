import Foundation

public enum MetaMuseRealtimeError: Error, LocalizedError, Sendable, Equatable {
    case invalidAPIKey
    case invalidEndpoint
    case invalidHandshake
    case invalidServerMessage
    case alreadyConnected
    case notConnected
    case inputFinished
    case invalidPCMByteCount(Int)
    case server(message: String, sessionID: String?)
    case closedBeforeEndInput
    case abnormalClosure(code: Int, reason: String?)
    case transport(String)

    public var isRetryable: Bool {
        switch self {
        case .abnormalClosure(let code, _):
            code == 1011 || code == 1013
        case .transport:
            true
        default:
            false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidAPIKey:
            "The Meta Model API key is empty."
        case .invalidEndpoint:
            "Talkie could not construct the Meta realtime transcription endpoint."
        case .invalidHandshake:
            "Meta returned an invalid realtime transcription handshake."
        case .invalidServerMessage:
            "Meta returned an invalid realtime transcription event."
        case .alreadyConnected:
            "This Meta realtime transcription session has already connected."
        case .notConnected:
            "The Meta realtime transcription session is not connected."
        case .inputFinished:
            "The Meta realtime transcription session has already ended input."
        case .invalidPCMByteCount(let count):
            "A Meta PCM frame must contain complete Int16 samples; received \(count) bytes."
        case .server(let message, let sessionID):
            if let sessionID {
                "Meta realtime transcription failed for session \(sessionID): \(message)"
            } else {
                "Meta realtime transcription failed: \(message)"
            }
        case .closedBeforeEndInput:
            "Meta closed the realtime transcription session before Talkie ended input."
        case .abnormalClosure(let code, let reason):
            if let reason, !reason.isEmpty {
                "Meta closed realtime transcription with code \(code): \(reason)"
            } else {
                "Meta closed realtime transcription with code \(code)."
            }
        case .transport(let message):
            "Meta realtime transcription transport failed: \(message)"
        }
    }
}
