// TLK-039: cloud annotation provider contract, normalized transcript types,
// and the meeting-audio workflow payload (v1). Contract file.

import Foundation

/// One word (or audio event) from a provider or the local engine, on the
/// canonical meeting timeline (seconds from session epoch).
public struct MeetingAnnotatedWord: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case word
        case audioEvent
    }
    public var kind: Kind
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval
    /// Provider-assigned speaker within the track (e.g. "speaker_0"). Nil for
    /// non-diarized tracks.
    public var speaker: String?
    public var feed: MeetingFeedRole
    public var confidence: Double?
    /// Vendor evidence stays nullable; Scribe log probability is not confidence.
    public var logProbability: Double?
    public var speakerConfidence: Double?
    public var language: String?
    /// Set by the merge when this word is probably acoustic bleed of the other feed.
    public var bleed: Bool?

    public init(kind: Kind = .word, text: String, start: TimeInterval, end: TimeInterval,
                speaker: String?, feed: MeetingFeedRole, confidence: Double? = nil, bleed: Bool? = nil,
                logProbability: Double? = nil, speakerConfidence: Double? = nil, language: String? = nil) {
        self.kind = kind
        self.text = text
        self.start = start
        self.end = end
        self.speaker = speaker
        self.feed = feed
        self.confidence = confidence
        self.bleed = bleed
        self.logProbability = logProbability
        self.speakerConfidence = speakerConfidence
        self.language = language
    }
}

/// A display turn: consecutive words by one display speaker.
public struct MeetingSpeakerTurn: Codable, Sendable, Equatable {
    /// Stable id, e.g. "local" or "remote_0".
    public var speakerID: String
    /// Display label, renameable ("You (mic)", "Speaker 1", "Alice").
    public var speakerLabel: String
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String

    public init(speakerID: String, speakerLabel: String, start: TimeInterval,
                end: TimeInterval, text: String) {
        self.speakerID = speakerID
        self.speakerLabel = speakerLabel
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Request to annotate ONE track. One request per track; the merge owns
/// cross-track assembly. (ElevenLabs multichannel cannot diarize within a
/// channel, so tracks are always submitted separately.)
public struct AnnotationRequest: Sendable {
    public var trackURL: URL
    public var feed: MeetingFeedRole
    /// Diarize this track (true for remoteMix, false for localMic in M3).
    public var diarize: Bool
    public var languageHint: String?
    public var speakerCountHint: Int?
    public var tagAudioEvents: Bool

    public init(trackURL: URL, feed: MeetingFeedRole, diarize: Bool,
                languageHint: String? = nil, speakerCountHint: Int? = nil,
                tagAudioEvents: Bool = true) {
        self.trackURL = trackURL
        self.feed = feed
        self.diarize = diarize
        self.languageHint = languageHint
        self.speakerCountHint = speakerCountHint
        self.tagAudioEvents = tagAudioEvents
    }
}

public struct AnnotationCapabilities: Sendable {
    public var supportsDiarization: Bool
    public var supportsAudioEvents: Bool
    public var maxDuration: TimeInterval
    public var maxFileBytes: Int
    /// USD per submitted audio hour (user-facing cost surfaces multiply by track count).
    public var costPerAudioHourUSD: Double
    /// True when the provider offers a real idempotency key (closes the
    /// duplicate-submission window). ElevenLabs: false.
    public var supportsIdempotencyKey: Bool

    public init(supportsDiarization: Bool, supportsAudioEvents: Bool,
                maxDuration: TimeInterval, maxFileBytes: Int,
                costPerAudioHourUSD: Double, supportsIdempotencyKey: Bool) {
        self.supportsDiarization = supportsDiarization
        self.supportsAudioEvents = supportsAudioEvents
        self.maxDuration = maxDuration
        self.maxFileBytes = maxFileBytes
        self.costPerAudioHourUSD = costPerAudioHourUSD
        self.supportsIdempotencyKey = supportsIdempotencyKey
    }
}

public struct AnnotationJob: Codable, Sendable {
    /// Provider-assigned ID when supplied; never substitute a local identifier.
    public var providerRequestID: String?
    /// Local lookup identity for synchronous adapters, not a vendor request ID.
    /// Optional for backward decoding compatibility with persisted legacy jobs.
    public var localID: String?
    public var feed: MeetingFeedRole
    public var submittedAt: Date
    public init(providerRequestID: String?, feed: MeetingFeedRole, submittedAt: Date, localID: String? = nil) {
        self.providerRequestID = providerRequestID
        self.feed = feed
        self.submittedAt = submittedAt
        self.localID = localID
    }
}

public struct AnnotationResult: Codable, Sendable {
    public var words: [MeetingAnnotatedWord]
    public var languageCode: String?
    public var billedDuration: TimeInterval?
    /// Raw vendor payload when available. Vox returns normalized evidence instead.
    public var rawProviderJSON: Data?
    /// Complete normalized Vox response, including evidence unavailable to the merge.
    public var voxEvidenceJSON: Data?
    /// Media/vendor duration is not billed duration. Never fill billedDuration from it.
    public var audioDuration: TimeInterval?
    public var durationSource: String?
    public init(words: [MeetingAnnotatedWord], languageCode: String?,
                billedDuration: TimeInterval?, rawProviderJSON: Data?,
                voxEvidenceJSON: Data? = nil, audioDuration: TimeInterval? = nil, durationSource: String? = nil) {
        self.words = words
        self.languageCode = languageCode
        self.billedDuration = billedDuration
        self.rawProviderJSON = rawProviderJSON
        self.voxEvidenceJSON = voxEvidenceJSON
        self.audioDuration = audioDuration
        self.durationSource = durationSource
    }
}

/// Cloud transcript-annotation provider. Implementations must be stateless
/// beyond configuration; retries and persistence live in the processing run.
public protocol TranscriptAnnotationProvider: Sendable {
    var id: String { get }
    var capabilities: AnnotationCapabilities { get }
    /// Submit one track. Synchronous providers may return a job whose result
    /// is immediately available via `result(for:)`.
    func submit(_ request: AnnotationRequest) async throws -> AnnotationJob
    /// Nil while still processing.
    func result(for job: AnnotationJob) async throws -> AnnotationResult?
}

/// One immutable annotation run in the .tk diarization sidecar.
/// Selection lives ONLY in assetsJSON.selectedAnnotationRunID (single authority).
public struct AnnotationRun: Codable, Sendable {
    public var runID: String
    public var providerID: String
    public var model: String
    public var feed: MeetingFeedRole
    public var providerRequestID: String
    public var sourceSHA256: String
    public var schemaVersion: Int
    public var createdAt: Date
    public var words: [MeetingAnnotatedWord]
    public var billedDuration: TimeInterval?

    public init(runID: String, providerID: String, model: String, feed: MeetingFeedRole,
                providerRequestID: String, sourceSHA256: String, schemaVersion: Int,
                createdAt: Date, words: [MeetingAnnotatedWord], billedDuration: TimeInterval?) {
        self.runID = runID
        self.providerID = providerID
        self.model = model
        self.feed = feed
        self.providerRequestID = providerRequestID
        self.sourceSHA256 = sourceSHA256
        self.schemaVersion = schemaVersion
        self.createdAt = createdAt
        self.words = words
        self.billedDuration = billedDuration
    }
}

/// The versioned workflow payload emitted by the merge
/// (`talkie.vox.transform.meeting-audio.v1`, TLK-039 + archive PR #137).
public struct MeetingAudioPayload: Codable, Sendable {
    public static let schema = "talkie.vox.transform.meeting-audio.v1"
    public enum Status: String, Codable, Sendable {
        case transcriptOnly = "transcript-only"
        case diarized
    }
    public struct AudioRef: Codable, Sendable {
        public var objectId: UUID
        public var duration: TimeInterval
        public init(objectId: UUID, duration: TimeInterval) {
            self.objectId = objectId
            self.duration = duration
        }
    }
    public struct Speaker: Codable, Sendable, Equatable {
        public var id: String
        public var label: String
        public init(id: String, label: String) {
            self.id = id
            self.label = label
        }
    }

    public var schema: String
    public var pipeline: String
    public var status: Status
    /// Incremented on publishEnriched, run switch, and correction. Consumers
    /// re-emit on revision change unless opted out (one-shot snapshot).
    public var revision: Int
    public var audio: AudioRef
    public var transcript: String
    public var speakers: [Speaker]
    public var turns: [MeetingSpeakerTurn]
    public var pauses: [MeetingPauseRange]
    public var warnings: [String]

    public init(status: Status, revision: Int, audio: AudioRef, transcript: String,
                speakers: [Speaker], turns: [MeetingSpeakerTurn],
                pauses: [MeetingPauseRange], warnings: [String]) {
        self.schema = Self.schema
        self.pipeline = "meeting-audio"
        self.status = status
        self.revision = revision
        self.audio = audio
        self.transcript = transcript
        self.speakers = speakers
        self.turns = turns
        self.pauses = pauses
        self.warnings = warnings
    }
}
