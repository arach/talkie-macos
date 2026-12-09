// TLK-039 Lane F: provider selection for meeting annotation.
//
// The ingest service should not know which vendor it is talking to. It reads
// the configured kind, resolves that kind's credential, and asks this factory
// for a `TranscriptAnnotationProvider`.

import Foundation

private let log = Log(.transcription)

/// The annotation providers Talkie can select between.
public enum AnnotationProviderKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case elevenlabs
    case deepgram

    public var id: String { rawValue }

    /// Default when the setting is missing or unrecognized.
    public static let `default`: AnnotationProviderKind = .elevenlabs

    public var displayName: String {
        switch self {
        case .elevenlabs: return "ElevenLabs Scribe v2"
        case .deepgram: return "Deepgram Nova-3"
        }
    }

    /// `APIKeyStore` provider id holding this vendor's credential.
    public var apiKeyProviderID: String {
        switch self {
        case .elevenlabs: return "elevenlabs"
        case .deepgram: return "deepgram"
        }
    }

    /// Provider id stamped onto `AnnotationRun.providerID` and
    /// `TalkieObject.transcriptionModel`.
    public var runProviderID: String {
        switch self {
        case .elevenlabs: return "elevenlabs.scribe_v2"
        case .deepgram: return "deepgram.nova_3"
        }
    }

    public var modelID: String {
        switch self {
        case .elevenlabs: return "scribe_v2"
        case .deepgram: return "nova-3"
        }
    }

    /// Canonical private Vox route. Persisted Talkie run/model IDs stay stable.
    public var voxModelID: String {
        switch self {
        case .elevenlabs: return "elevenlabs:scribe_v2"
        case .deepgram: return "deepgram:nova-3"
        }
    }

    public var voxCredentialName: String {
        switch self {
        case .elevenlabs: return "ELEVENLABS_API_KEY"
        case .deepgram: return "DEEPGRAM_API_KEY"
        }
    }

    /// USD per submitted audio hour, per track. User-facing cost surfaces must
    /// state cost per meeting-hour (both tracks), i.e. twice this.
    public var costPerAudioHourUSD: Double {
        switch self {
        case .elevenlabs: return 0.22
        case .deepgram: return 0.26
        }
    }

    /// Tolerant parse: unknown / empty / differently-cased values fall back to
    /// the default rather than failing the annotation branch.
    public static func parse(_ raw: String?) -> AnnotationProviderKind {
        guard let raw else { return .default }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: " ", with: "")
        switch normalized {
        case "elevenlabs", "eleven", "scribe", "scribev2", "elevenlabsscribev2":
            return .elevenlabs
        case "deepgram", "nova", "nova3", "deepgramnova3":
            return .deepgram
        default:
            return .default
        }
    }
}

/// Maps a provider kind + credential onto a live provider instance.
public enum AnnotationProviderFactory {

    public enum FactoryError: Error, Sendable, Equatable {
        case missingAPIKey(AnnotationProviderKind)
    }

    /// Generation/upload belongs exclusively to Vox. Tests inject a private host.
    public static func make(
        kind: AnnotationProviderKind,
        apiKey: String,
        client: VoxSpeechClient = VoxSpeechClient(clientId: "talkie-meeting-annotation")
    ) -> TranscriptAnnotationProvider {
        VoxAnnotationProvider(kind: kind, apiKey: apiKey, client: client)
    }

    /// Instantiate the configured provider, resolving its credential through
    /// `resolveKey` (the app passes `APIKeyStore.shared.get(providerId:)`).
    public static func makeConfigured(
        settings: UserDefaults = TalkieSharedSettings,
        client: VoxSpeechClient = VoxSpeechClient(clientId: "talkie-meeting-annotation"),
        resolveKey: (AnnotationProviderKind) -> String?
    ) throws -> TranscriptAnnotationProvider {
        let kind = MeetingAnnotationSettings.providerKind(settings: settings)
        guard let key = resolveKey(kind), !key.isEmpty else {
            log.warning("Meeting annotation provider has no key", detail: kind.rawValue)
            throw FactoryError.missingAPIKey(kind)
        }
        return make(kind: kind, apiKey: key, client: client)
    }
}

/// Meeting annotation settings, read from the shared (non-secret) defaults
/// suite so Talkie and TalkieAgent agree. Credentials never live here.
public enum MeetingAnnotationSettings {

    /// Default provider when `meeting.annotation.provider` is unset.
    public static let defaultProviderKind = AnnotationProviderKind.default

    /// Default for `meeting.annotation.diarizeMic`: the M3 stance is one local
    /// speaker on the mic track.
    public static let defaultDiarizeMic = false

    public static func providerKind(settings: UserDefaults = TalkieSharedSettings) -> AnnotationProviderKind {
        AnnotationProviderKind.parse(
            settings.string(forKey: AgentSettingsKey.meetingAnnotationProvider)
        )
    }

    public static func setProviderKind(
        _ kind: AnnotationProviderKind,
        settings: UserDefaults = TalkieSharedSettings
    ) {
        settings.set(kind.rawValue, forKey: AgentSettingsKey.meetingAnnotationProvider)
    }

    /// When true the mic track is submitted with diarization and the merge maps
    /// local speakers to "You (1)", "You (2)", … (conference-room laptop case).
    public static func diarizeMic(settings: UserDefaults = TalkieSharedSettings) -> Bool {
        guard settings.object(forKey: AgentSettingsKey.meetingAnnotationDiarizeMic) != nil else {
            return defaultDiarizeMic
        }
        return settings.bool(forKey: AgentSettingsKey.meetingAnnotationDiarizeMic)
    }

    public static func setDiarizeMic(_ enabled: Bool, settings: UserDefaults = TalkieSharedSettings) {
        settings.set(enabled, forKey: AgentSettingsKey.meetingAnnotationDiarizeMic)
    }
}
