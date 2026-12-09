import Foundation

/// Provider-neutral input contract for a meeting received from outside Talkie.
///
/// A converter owns vendor-specific parsing. Talkie receives this normalized
/// package, validates it, and can later adapt it into persistence and processing
/// plans without teaching the meeting core about individual providers.
public struct MeetingImportPackage: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public struct Source: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            case file
            case provider
        }

        public var kind: Kind
        /// Stable identifier for the converter that produced this package.
        public var adapterID: String
        /// Provider name when the original meeting came from a named service.
        public var provider: String?
        /// Provider-owned identifier used for exact duplicate detection.
        public var externalID: String?
        /// Original filename when the package was derived from a local export.
        public var originalFilename: String?
        public var importedAt: Date

        public init(
            kind: Kind,
            adapterID: String,
            provider: String? = nil,
            externalID: String? = nil,
            originalFilename: String? = nil,
            importedAt: Date = Date()
        ) {
            self.kind = kind
            self.adapterID = adapterID
            self.provider = provider
            self.externalID = externalID
            self.originalFilename = originalFilename
            self.importedAt = importedAt
        }
    }

    public struct Meeting: Codable, Sendable, Equatable {
        public var title: String?
        public var startedAt: Date?
        public var endedAt: Date?
        public var durationSeconds: TimeInterval?
        public var participants: [Participant]

        public init(
            title: String? = nil,
            startedAt: Date? = nil,
            endedAt: Date? = nil,
            durationSeconds: TimeInterval? = nil,
            participants: [Participant] = []
        ) {
            self.title = title
            self.startedAt = startedAt
            self.endedAt = endedAt
            self.durationSeconds = durationSeconds
            self.participants = participants
        }
    }

    public struct Participant: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var displayName: String
        public var email: String?

        public init(id: String, displayName: String, email: String? = nil) {
            self.id = id
            self.displayName = displayName
            self.email = email
        }
    }

    public struct Media: Codable, Sendable, Equatable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            case audio
            case video
        }

        public enum Role: String, Codable, Sendable {
            case mixed
            case localMic = "local-mic"
            case remoteMix = "remote-mix"
            case camera
            case screen
            case other
        }

        public var id: String
        public var kind: Kind
        public var role: Role
        /// POSIX path relative to the normalized package root.
        public var path: String
        public var mimeType: String?
        public var durationSeconds: TimeInterval?
        /// Lowercase hexadecimal SHA-256 when the converter computed one.
        public var sha256: String?

        public init(
            id: String,
            kind: Kind,
            role: Role = .mixed,
            path: String,
            mimeType: String? = nil,
            durationSeconds: TimeInterval? = nil,
            sha256: String? = nil
        ) {
            self.id = id
            self.kind = kind
            self.role = role
            self.path = path
            self.mimeType = mimeType
            self.durationSeconds = durationSeconds
            self.sha256 = sha256
        }
    }

    public struct Transcript: Codable, Sendable, Equatable {
        public struct Speaker: Codable, Sendable, Equatable, Identifiable {
            public var id: String
            public var displayName: String

            public init(id: String, displayName: String) {
                self.id = id
                self.displayName = displayName
            }
        }

        public struct Segment: Codable, Sendable, Equatable {
            public var speakerID: String?
            /// Nil for transcripts without usable timing information.
            public var startSeconds: TimeInterval?
            /// Nil for transcripts without usable timing information.
            public var endSeconds: TimeInterval?
            public var text: String

            public init(
                speakerID: String? = nil,
                startSeconds: TimeInterval? = nil,
                endSeconds: TimeInterval? = nil,
                text: String
            ) {
                self.speakerID = speakerID
                self.startSeconds = startSeconds
                self.endSeconds = endSeconds
                self.text = text
            }
        }

        public var languageCode: String?
        /// Canonical readable transcript when the converter can provide one.
        public var text: String?
        public var speakers: [Speaker]
        /// Source-order segments. Timing is optional, but start/end must appear together.
        public var segments: [Segment]

        public init(
            languageCode: String? = nil,
            text: String? = nil,
            speakers: [Speaker] = [],
            segments: [Segment] = []
        ) {
            self.languageCode = languageCode
            self.text = text
            self.speakers = speakers
            self.segments = segments
        }

        public var canonicalText: String? {
            if let text = text?.trimmedForMeetingImport, !text.isEmpty {
                return text
            }
            let joined = segments
                .map(\.text)
                .map(\.trimmedForMeetingImport)
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            return joined.isEmpty ? nil : joined
        }
    }

    public struct Note: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            case raw
            case enhanced
            case summary
            case other
        }

        public var kind: Kind
        public var title: String?
        public var markdown: String

        public init(kind: Kind, title: String? = nil, markdown: String) {
            self.kind = kind
            self.title = title
            self.markdown = markdown
        }
    }

    public enum ValidationError: Error, CustomStringConvertible, Equatable {
        case unsupportedSchema(Int)
        case missingSourceAdapter
        case emptyMeeting
        case invalidMeetingDuration
        case invalidMeetingRange
        case duplicateParticipantID(String)
        case invalidParticipant(Int)
        case duplicateMediaID(String)
        case invalidMedia(Int)
        case invalidMediaPath(String)
        case invalidMediaDuration(String)
        case invalidMediaChecksum(String)
        case emptyTranscript
        case duplicateSpeakerID(String)
        case invalidSpeaker(Int)
        case unknownSpeakerID(String)
        case emptyTranscriptSegment(Int)
        case incompleteSegmentTiming(Int)
        case invalidSegmentTiming(Int)
        case emptyNote(Int)

        public var description: String {
            switch self {
            case .unsupportedSchema(let version):
                "Unsupported meeting import schema version \(version)."
            case .missingSourceAdapter:
                "The meeting import source must name the adapter that produced it without outer whitespace."
            case .emptyMeeting:
                "A meeting import must contain media or a transcript."
            case .invalidMeetingDuration:
                "Meeting duration must be greater than zero."
            case .invalidMeetingRange:
                "Meeting end time must not precede its start time."
            case .duplicateParticipantID(let id):
                "Participant ID is duplicated: \(id)."
            case .invalidParticipant(let index):
                "Participant \(index) must have a normalized non-empty ID and display name."
            case .duplicateMediaID(let id):
                "Media ID is duplicated: \(id)."
            case .invalidMedia(let index):
                "Media item \(index) must have a normalized non-empty ID."
            case .invalidMediaPath(let path):
                "Media path must be a safe package-relative POSIX path: \(path)."
            case .invalidMediaDuration(let id):
                "Media duration must be greater than zero: \(id)."
            case .invalidMediaChecksum(let id):
                "Media SHA-256 must be 64 lowercase hexadecimal characters: \(id)."
            case .emptyTranscript:
                "A transcript must contain readable text or at least one segment."
            case .duplicateSpeakerID(let id):
                "Transcript speaker ID is duplicated: \(id)."
            case .invalidSpeaker(let index):
                "Transcript speaker \(index) must have a normalized non-empty ID and display name."
            case .unknownSpeakerID(let id):
                "Transcript segment references an unknown speaker: \(id)."
            case .emptyTranscriptSegment(let index):
                "Transcript segment \(index) has no text."
            case .incompleteSegmentTiming(let index):
                "Transcript segment \(index) must provide both start and end times or neither."
            case .invalidSegmentTiming(let index):
                "Transcript segment \(index) has an invalid time range."
            case .emptyNote(let index):
                "Meeting note \(index) has no Markdown content."
            }
        }
    }

    public var schemaVersion: Int
    public var source: Source
    public var meeting: Meeting
    public var media: [Media]
    public var transcript: Transcript?
    public var notes: [Note]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        source: Source,
        meeting: Meeting = Meeting(),
        media: [Media] = [],
        transcript: Transcript? = nil,
        notes: [Note] = []
    ) {
        self.schemaVersion = schemaVersion
        self.source = source
        self.meeting = meeting
        self.media = media
        self.transcript = transcript
        self.notes = notes
    }

    public var canonicalTranscriptText: String? {
        transcript?.canonicalText
    }

    /// Best known duration without inspecting media bytes.
    public var inferredDurationSeconds: TimeInterval? {
        let candidates = [meeting.durationSeconds]
            + media.map(\.durationSeconds)
            + (transcript?.segments.map(\.endSeconds) ?? [])
        return candidates.compactMap { $0 }.max()
    }

    /// Validates only the normalized contract. File existence, byte counts,
    /// hashes, and persistence belong to the future ingestion layer.
    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ValidationError.unsupportedSchema(schemaVersion)
        }
        let adapterID = source.adapterID.trimmedForMeetingImport
        guard !adapterID.isEmpty, adapterID == source.adapterID else {
            throw ValidationError.missingSourceAdapter
        }
        guard !media.isEmpty || canonicalTranscriptText != nil else {
            throw ValidationError.emptyMeeting
        }
        if let duration = meeting.durationSeconds, !duration.isFinite || duration <= 0 {
            throw ValidationError.invalidMeetingDuration
        }
        if let startedAt = meeting.startedAt,
           let endedAt = meeting.endedAt,
           endedAt < startedAt {
            throw ValidationError.invalidMeetingRange
        }

        var participantIDs: Set<String> = []
        for (index, participant) in meeting.participants.enumerated() {
            let id = participant.id.trimmedForMeetingImport
            let displayName = participant.displayName.trimmedForMeetingImport
            guard !id.isEmpty,
                  id == participant.id,
                  !displayName.isEmpty,
                  displayName == participant.displayName else {
                throw ValidationError.invalidParticipant(index)
            }
            guard participantIDs.insert(id).inserted else {
                throw ValidationError.duplicateParticipantID(id)
            }
        }

        var mediaIDs: Set<String> = []
        for (index, item) in media.enumerated() {
            let id = item.id.trimmedForMeetingImport
            guard !id.isEmpty, id == item.id else {
                throw ValidationError.invalidMedia(index)
            }
            guard mediaIDs.insert(id).inserted else {
                throw ValidationError.duplicateMediaID(id)
            }
            guard Self.isSafeRelativePath(item.path) else {
                throw ValidationError.invalidMediaPath(item.path)
            }
            if let duration = item.durationSeconds, !duration.isFinite || duration <= 0 {
                throw ValidationError.invalidMediaDuration(id)
            }
            if let sha256 = item.sha256, !Self.isLowercaseSHA256(sha256) {
                throw ValidationError.invalidMediaChecksum(id)
            }
        }

        if let transcript {
            guard transcript.canonicalText != nil else {
                throw ValidationError.emptyTranscript
            }

            var speakerIDs: Set<String> = []
            for (index, speaker) in transcript.speakers.enumerated() {
                let id = speaker.id.trimmedForMeetingImport
                let displayName = speaker.displayName.trimmedForMeetingImport
                guard !id.isEmpty,
                      id == speaker.id,
                      !displayName.isEmpty,
                      displayName == speaker.displayName else {
                    throw ValidationError.invalidSpeaker(index)
                }
                guard speakerIDs.insert(id).inserted else {
                    throw ValidationError.duplicateSpeakerID(id)
                }
            }

            for (index, segment) in transcript.segments.enumerated() {
                guard !segment.text.trimmedForMeetingImport.isEmpty else {
                    throw ValidationError.emptyTranscriptSegment(index)
                }
                if let rawSpeakerID = segment.speakerID {
                    let speakerID = rawSpeakerID.trimmedForMeetingImport
                    guard speakerID == rawSpeakerID,
                          !speakerID.isEmpty,
                          speakerIDs.contains(speakerID) else {
                        throw ValidationError.unknownSpeakerID(speakerID)
                    }
                }
                switch (segment.startSeconds, segment.endSeconds) {
                case (nil, nil):
                    break
                case (.some, nil), (nil, .some):
                    throw ValidationError.incompleteSegmentTiming(index)
                case let (.some(start), .some(end))
                    where !start.isFinite || !end.isFinite || start < 0 || end < start:
                    throw ValidationError.invalidSegmentTiming(index)
                case (.some, .some):
                    break
                }
            }
        }

        for (index, note) in notes.enumerated()
            where note.markdown.trimmedForMeetingImport.isEmpty {
            throw ValidationError.emptyNote(index)
        }
    }

    public func validated() throws -> Self {
        try validate()
        return self
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        let trimmed = path.trimmedForMeetingImport
        guard trimmed == path,
              !path.isEmpty,
              !path.hasPrefix("/"),
              !path.hasPrefix("~"),
              !path.contains("\\") else {
            return false
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func isLowercaseSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { character in
            character.isASCII && (character.isNumber || ("a"..."f").contains(character))
        }
    }
}

private extension String {
    var trimmedForMeetingImport: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
