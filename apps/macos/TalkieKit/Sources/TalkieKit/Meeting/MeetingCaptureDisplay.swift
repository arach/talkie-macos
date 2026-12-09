//
//  MeetingCaptureDisplay.swift
//  TalkieKit
//
//  Display copy and channel status for a meeting's capture outcome.
//  Shared by the object header, the pending-transcript card, and the
//  library row so a lost feed is named the same way everywhere.
//

import Foundation

public enum MeetingCaptureDisplay {
    public static let placeholderTitle = "Meeting"

    public static func isPlaceholderTitle(_ title: String?) -> Bool {
        guard let title else { return true }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.caseInsensitiveCompare(placeholderTitle) == .orderedSame
    }

    /// Library / masthead fallback when the row still has the ingest default.
    public static func placeholderHeadline(duration: TimeInterval) -> String {
        "\(durationCompound(duration)) meeting"
    }

    public static func lostFeeds(in meeting: MeetingCaptureInfo) -> [MeetingFeedRole] {
        if let lost = meeting.lostFeeds?.compactMap(MeetingFeedRole.init(rawValue:)),
           !lost.isEmpty {
            return uniqued(lost)
        }
        return inferLostFeeds(fromNotes: meeting.feedNotes)
    }

    /// Names the lost feed and the surviving one. Kept identical to the
    /// sentence that shipped on the meeting masthead (TLK-039 review S3).
    public static func oneFeedLostText(_ meeting: MeetingCaptureInfo) -> String {
        let lost = lostFeeds(in: meeting)
        switch (lost.contains(.localMic), lost.contains(.remoteMix)) {
        case (true, false):
            return "Your microphone was lost — only the other side of the call was captured."
        case (false, true):
            return "The system audio was lost — only your microphone was captured."
        default:
            return "One audio feed was lost — only part of the conversation was captured."
        }
    }

    public struct Channel: Equatable, Sendable {
        public let role: MeetingFeedRole
        public let code: String
        public let lost: Bool

        public var statusLabel: String { lost ? "lost" : "captured" }
    }

    public static func channels(in meeting: MeetingCaptureInfo?) -> [Channel] {
        let lost = Set(meeting.map { lostFeeds(in: $0) } ?? [])
        return [
            Channel(role: .localMic, code: "MIC", lost: lost.contains(.localMic)),
            Channel(role: .remoteMix, code: "SYS", lost: lost.contains(.remoteMix)),
        ]
    }

    public static func durationWords(_ seconds: TimeInterval) -> String {
        if seconds < 60 {
            let n = max(Int(seconds.rounded()), 1)
            return n == 1 ? "1 second" : "\(n) seconds"
        }
        let minutes = max(Int(seconds / 60), 1)
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    public static func pendingHeadline(duration: TimeInterval) -> String {
        guard duration > 0 else { return "Audio is ready to transcribe." }
        return "\(durationWords(duration)) of audio is ready."
    }

    public static func pendingBody(lost: [MeetingFeedRole]) -> String {
        let lostMic = lost.contains(.localMic)
        let lostSys = lost.contains(.remoteMix)
        if lostSys && !lostMic {
            return "Transcribe locally to get searchable text. Only your microphone was captured, so the other side of the call will not appear."
        }
        if lostMic && !lostSys {
            return "Transcribe locally to get searchable text. Your microphone was lost, so only the other side of the call will appear."
        }
        return "Transcribe locally to get searchable text. Speaker names come later as an optional annotation."
    }

    public static func transcribingHeadline(duration: TimeInterval) -> String {
        guard duration > 0 else { return "Transcribing this meeting." }
        return "Transcribing \(durationWords(duration)) of audio."
    }

    /// What a meeting is still waiting for, for the Home readout to say in
    /// place of the shape it cannot draw yet.
    ///
    /// The beam used to hide every meeting without a current digest. A digest
    /// needs speaker turns, speaker turns need a reachable annotation
    /// provider, so one 401 could keep a finished 99-minute recording off the
    /// page entirely — the recording is the fact, the digest is a derived
    /// convenience, and a missing convenience must never hide a fact. Now the
    /// meeting is always listed and this names the gap instead.
    ///
    /// Returns nil when the digest is present and the card can draw itself.
    public static func beamPendingStage(
        hasDigest: Bool,
        transcriptionStatus: RecordingTranscriptionStatus,
        hasSpeakerTurns: Bool
    ) -> String? {
        guard !hasDigest else { return nil }
        switch transcriptionStatus {
        case .failed:
            return "Transcription failed."
        case .pending:
            return "Not transcribed yet."
        case .success:
            return hasSpeakerTurns ? "Summary pending." : "Transcript ready. Speaker names pending."
        }
    }

    // MARK: - Private

    private static func durationCompound(_ seconds: TimeInterval) -> String {
        if seconds < 60 {
            let n = max(Int(seconds.rounded()), 1)
            return n == 1 ? "1-second" : "\(n)-second"
        }
        let minutes = max(Int(seconds / 60), 1)
        return minutes == 1 ? "1-minute" : "\(minutes)-minute"
    }

    /// Reads the feed out of a `feedNotes` entry such as "feedLost (mic) ×2".
    private static func inferLostFeeds(fromNotes notes: [String]?) -> [MeetingFeedRole] {
        guard let notes else { return [] }
        var lost: [MeetingFeedRole] = []
        for note in notes where note.hasPrefix(MeetingFeedEvent.Kind.feedLost.rawValue) {
            for role in MeetingFeedRole.allCases where note.contains("(\(role.rawValue))") {
                if !lost.contains(role) { lost.append(role) }
            }
        }
        return lost
    }

    private static func uniqued(_ feeds: [MeetingFeedRole]) -> [MeetingFeedRole] {
        var seen = Set<MeetingFeedRole>()
        return feeds.filter { seen.insert($0).inserted }
    }
}
