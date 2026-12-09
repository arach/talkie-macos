import Foundation

/// User-authored text anchored to the meeting's playback timeline.
/// `offsetSeconds` is host time minus the session epoch, including pause gaps.
/// This is distinct from the HUD's recorded-duration counter, which omits pauses.
public struct MeetingUserNote: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let text: String
    public let offsetSeconds: TimeInterval

    public init(id: UUID = UUID(), text: String, offsetSeconds: TimeInterval) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.emptyText
        }
        guard offsetSeconds.isFinite, offsetSeconds >= 0 else {
            throw ValidationError.invalidOffset
        }
        self.id = id
        self.text = text
        self.offsetSeconds = offsetSeconds
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(UUID.self, forKey: .id),
                      text: values.decode(String.self, forKey: .text),
                      offsetSeconds: values.decode(TimeInterval.self, forKey: .offsetSeconds))
    }

    public enum ValidationError: Error {
        case emptyText, invalidOffset, sessionNotRecording, conflictingID
    }
}
