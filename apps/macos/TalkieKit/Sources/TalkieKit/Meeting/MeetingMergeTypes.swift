// TLK-039 merge contract (Lane D). Lives in TalkieKit rather than
// TalkieMeetingCore because merge inputs/outputs carry annotation and speaker
// types the detached recorder never touches.

import Foundation
import TalkieMeetingCore
// MARK: - Merge contract (Lane D)

/// Inputs to the merge: per-feed word streams (cloud annotation or local
/// transcript), pause ranges, and warnings from finalize.
public struct MeetingMergeInput: Sendable {
    public var sessionID: UUID
    public var duration: TimeInterval
    public var wordsByFeed: [MeetingFeedRole: [MeetingAnnotatedWord]]
    public var pauses: [MeetingPauseRange]
    public var warnings: [String]
    public var status: MeetingAudioPayload.Status
    /// Payload revision to emit (incremented by the caller on publishEnriched,
    /// run switch, and correction).
    public var revision: Int
    public init(sessionID: UUID, duration: TimeInterval,
                wordsByFeed: [MeetingFeedRole: [MeetingAnnotatedWord]],
                pauses: [MeetingPauseRange], warnings: [String],
                status: MeetingAudioPayload.Status, revision: Int = 1) {
        self.sessionID = sessionID
        self.duration = duration
        self.wordsByFeed = wordsByFeed
        self.pauses = pauses
        self.warnings = warnings
        self.status = status
        self.revision = revision
    }
}

/// Output of the merge. Rules (TLK-039):
/// - localMic words → speaker "local", label "You (mic)".
/// - remoteMix provider speakers → "remote_N", label "Speaker N+1".
/// - Bleed marking: a localMic word overlapping a remoteMix word within
///   ±0.3 s with high textual similarity is marked bleed, never deleted.
/// - Bleed-marked words are dropped only from display turns.
/// - The remoteMix feed is authoritative for remote speech.
public struct MeetingMergeOutput: Sendable {
    public var turns: [MeetingSpeakerTurn]
    public var words: [MeetingAnnotatedWord]
    public var speakers: [MeetingAudioPayload.Speaker]
    /// Turn-formatted readable transcript for TalkieObject.text.
    public var transcriptText: String
    public var payload: MeetingAudioPayload
    public init(turns: [MeetingSpeakerTurn], words: [MeetingAnnotatedWord],
                speakers: [MeetingAudioPayload.Speaker], transcriptText: String,
                payload: MeetingAudioPayload) {
        self.turns = turns
        self.words = words
        self.speakers = speakers
        self.transcriptText = transcriptText
        self.payload = payload
    }
}

