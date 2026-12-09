import Foundation
import TalkieKit

// Compatibility for deterministic Talkie text processors; all diagnostics still
// go through TalkieLogger. Never log audio, credentials or transcript contents.

final class AppLogger {
    static let shared = AppLogger()
    private func logger(_ category: EventType) -> Log {
        switch category {
        case .audio: Log(.audio)
        case .transcription, .model, .performance: Log(.transcription)
        case .database: Log(.database)
        case .xpc: Log(.xpc)
        default: Log(.system)
        }
    }
    func info(_ category: EventType, _ message: String, detail: String? = nil) { logger(category).info(message, detail: detail) }
    func debug(_ category: EventType, _ message: String, detail: String? = nil) { logger(category).debug(message, detail: detail) }
    func warning(_ category: EventType, _ message: String, detail: String? = nil) { logger(category).warning(message, detail: detail) }
    func error(_ category: EventType, _ message: String, detail: String? = nil) { logger(category).error(message, detail: detail) }
}
