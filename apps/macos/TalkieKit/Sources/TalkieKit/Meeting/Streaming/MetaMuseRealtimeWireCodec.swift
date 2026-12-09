import Foundation

struct MetaMuseRealtimeWireCodec: Sendable {
    private var activeTurnIDs: [Int] = []

    mutating func handshakeMessage(
        apiKey: String,
        configuration: MetaMuseRealtimeConfiguration
    ) throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw MetaMuseRealtimeError.invalidAPIKey
        }

        let accessToken = trimmedKey.hasPrefix("Bearer ") ? trimmedKey : "Bearer \(trimmedKey)"
        let request = HandshakeRequest(
            authorization: Authorization(accessToken: accessToken),
            audioEncoding: configuration.audioEncoding,
            model: configuration.model,
            mode: configuration.mode,
            partialMode: configuration.partialMode,
            emitAudioProgress: configuration.emitAudioProgress,
            keywords: configuration.keywords,
            languageBias: configuration.languageBias,
            zdrOverride: configuration.zeroDataRetentionOverride
        )
        return try encode(request)
    }

    func endStreamMessage() throws -> String {
        try encode(EndStream(type: "endStream"))
    }

    func decodeHandshake(_ message: String) throws -> String {
        let envelope = try decode(HandshakeEnvelope.self, from: message)
        if envelope.type == "error" {
            guard let message = envelope.message, !message.isEmpty else {
                throw MetaMuseRealtimeError.invalidHandshake
            }
            throw MetaMuseRealtimeError.server(message: message, sessionID: envelope.sessionId)
        }
        guard envelope.type == nil,
              let sessionID = envelope.sessionId,
              !sessionID.isEmpty else {
            throw MetaMuseRealtimeError.invalidHandshake
        }
        return sessionID
    }

    mutating func decodeServerMessage(
        _ message: String
    ) throws -> MeetingStreamingTranscriptionEvent? {
        let envelope = try decode(ServerEnvelope.self, from: message)
        guard let type = envelope.type else {
            throw MetaMuseRealtimeError.invalidServerMessage
        }

        switch type {
        case "speechStart":
            let event = try decode(TurnBoundaryEvent.self, from: message)
            activeTurnIDs.removeAll { $0 == event.turnId }
            activeTurnIDs.append(event.turnId)
            return .speechStarted(
                turnID: event.turnId,
                audioProcessedMilliseconds: event.audioProcessedMs
            )

        case "transcript":
            let event = try decode(TranscriptEvent.self, from: message)
            return .transcript(
                turnID: activeTurnIDs.count == 1 ? activeTurnIDs[0] : nil,
                text: event.transcript,
                isFinal: event.final,
                audioProcessedMilliseconds: event.audioProcessedMs
            )

        case "speechEnd":
            let event = try decode(TurnBoundaryEvent.self, from: message)
            return .speechEnded(
                turnID: event.turnId,
                audioProcessedMilliseconds: event.audioProcessedMs
            )

        case "speaker":
            let event = try decode(SpeakerEvent.self, from: message)
            return .speaker(label: event.label, audioProcessedMilliseconds: event.audioProcessedMs)

        case "speechComplete":
            let event = try decode(SpeechCompleteEvent.self, from: message)
            activeTurnIDs.removeAll { $0 == event.turnId }
            return .turnCompleted(
                turnID: event.turnId,
                text: event.transcript,
                audioProcessedMilliseconds: event.audioProcessedMs
            )

        case "audioProgress":
            let event = try decode(AudioProgressEvent.self, from: message)
            return .audioProgress(milliseconds: event.audioProcessedMs)

        case "error":
            let event = try decode(ErrorEvent.self, from: message)
            throw MetaMuseRealtimeError.server(message: event.message, sessionID: event.sessionId)

        default:
            // Meta explicitly requires clients to ignore additive event types.
            return nil
        }
    }

    private func encode<Value: Encodable>(_ value: Value) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let message = String(data: data, encoding: .utf8) else {
            throw MetaMuseRealtimeError.invalidServerMessage
        }
        return message
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from message: String) throws -> Value {
        guard let data = message.data(using: .utf8) else {
            throw MetaMuseRealtimeError.invalidServerMessage
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch let error as MetaMuseRealtimeError {
            throw error
        } catch {
            throw MetaMuseRealtimeError.invalidServerMessage
        }
    }
}

private extension MetaMuseRealtimeWireCodec {
    struct Authorization: Encodable {
        var accessToken: String
    }

    struct HandshakeRequest: Encodable {
        var authorization: Authorization
        var audioEncoding: MetaMuseRealtimeConfiguration.AudioEncoding
        var model: String
        var mode: MetaMuseRealtimeConfiguration.Mode
        var partialMode: MetaMuseRealtimeConfiguration.PartialMode
        var emitAudioProgress: Bool
        var keywords: [String]?
        var languageBias: [String]?
        var zdrOverride: Bool?
    }

    struct EndStream: Encodable {
        var type: String
    }

    struct HandshakeEnvelope: Decodable {
        var type: String?
        var sessionId: String?
        var message: String?
    }

    struct ServerEnvelope: Decodable {
        var type: String?
    }

    struct TurnBoundaryEvent: Decodable {
        var audioProcessedMs: Int64
        var turnId: Int
    }

    struct TranscriptEvent: Decodable {
        var transcript: String
        var final: Bool
        var audioProcessedMs: Int64
    }

    struct SpeakerEvent: Decodable {
        var label: String
        var audioProcessedMs: Int64
    }

    struct SpeechCompleteEvent: Decodable {
        var transcript: String
        var audioProcessedMs: Int64
        var turnId: Int
    }

    struct AudioProgressEvent: Decodable {
        var audioProcessedMs: Int64
    }

    struct ErrorEvent: Decodable {
        var message: String
        var sessionId: String?
    }
}
