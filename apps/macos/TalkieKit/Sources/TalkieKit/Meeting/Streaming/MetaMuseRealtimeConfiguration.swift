import Foundation

/// Configuration fixed by Meta when the realtime handshake is accepted.
public struct MetaMuseRealtimeConfiguration: Sendable, Equatable {
    public enum AudioEncoding: String, Codable, Sendable {
        case pcm24kHz = "PCM_24KHZ"
        case pcm16kHz = "PCM_16KHZ"

        public var sampleRate: Int {
            switch self {
            case .pcm24kHz: 24_000
            case .pcm16kHz: 16_000
            }
        }

        public var bytesPerSecond: Int { sampleRate * MemoryLayout<Int16>.size }
    }

    public enum Mode: String, Codable, Sendable {
        case pushToTalk = "PUSH_TO_TALK"
        case endpointing = "ENDPOINTING"
        case diarization = "DIARIZATION"
    }

    public enum PartialMode: String, Codable, Sendable {
        case cumulative = "CUMULATIVE"
        case delta = "DELTA"
    }

    public static let defaultModel = "muse-voice-transcribe-1.0"

    public var audioEncoding: AudioEncoding
    public var model: String
    public var mode: Mode
    public var partialMode: PartialMode
    public var emitAudioProgress: Bool
    public var keywords: [String]?
    public var languageBias: [String]?
    public var zeroDataRetentionOverride: Bool?

    public init(
        audioEncoding: AudioEncoding = .pcm24kHz,
        model: String = Self.defaultModel,
        mode: Mode = .diarization,
        partialMode: PartialMode = .cumulative,
        emitAudioProgress: Bool = true,
        keywords: [String]? = nil,
        languageBias: [String]? = nil,
        zeroDataRetentionOverride: Bool? = nil
    ) {
        self.audioEncoding = audioEncoding
        self.model = model
        self.mode = mode
        self.partialMode = partialMode
        self.emitAudioProgress = emitAudioProgress
        self.keywords = keywords
        self.languageBias = languageBias
        self.zeroDataRetentionOverride = zeroDataRetentionOverride
    }
}
