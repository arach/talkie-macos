import Foundation
import Testing
@testable import TalkieKit

// TLK-039 Lane E: meeting assets schema + display-timeline assembly.

@Test("Meeting assets encode/decode losslessly")
func meetingAssetsRoundTrip() throws {
    let assets = TalkieObjectAssets(
        speakerTurns: [
            MeetingSpeakerTurn(speakerID: "local", speakerLabel: "You (mic)", start: 0, end: 12.5, text: "Kickoff."),
            MeetingSpeakerTurn(speakerID: "remote_0", speakerLabel: "Speaker 1", start: 260, end: 298, text: "Sounds good."),
        ],
        audioEvents: [
            MeetingAnnotatedWord(kind: .audioEvent, text: "laughter", start: 300, end: 302,
                                 speaker: nil, feed: .remoteMix),
        ],
        speakerCorrections: ["rename:remote_0=Alice"],
        selectedAnnotationRunID: "run-elevenlabs-01",
        pauses: [MeetingPauseRange(start: 12.5, end: 260)]
    )

    let json = try #require(assets.toJSON())
    let decoded = try #require(TalkieObjectAssets.from(json: json))

    #expect(decoded.speakerTurns == assets.speakerTurns)
    #expect(decoded.audioEvents == assets.audioEvents)
    #expect(decoded.speakerCorrections == assets.speakerCorrections)
    #expect(decoded.selectedAnnotationRunID == assets.selectedAnnotationRunID)
    #expect(decoded.pauses == assets.pauses)
    #expect(!decoded.isEmpty)
}

@Test("Pre-meeting assets JSON decodes with nil meeting fields")
func legacyAssetsDecodeWithoutMeetingFields() throws {
    // Assets JSON written before TLK-039: no meeting keys at all.
    let legacy = """
    {"segments": null, "screenshots": null}
    """
    let decoded = try #require(TalkieObjectAssets.from(json: legacy))
    #expect(decoded.speakerTurns == nil)
    #expect(decoded.audioEvents == nil)
    #expect(decoded.speakerCorrections == nil)
    #expect(decoded.selectedAnnotationRunID == nil)
    #expect(decoded.pauses == nil)
    #expect(decoded.isEmpty)
}

@Test("Legacy string speaker corrections decode into the structured model")
func legacySpeakerCorrectionDecode() throws {
    let decoded = try #require(TalkieObjectAssets.from(json: #"{"speakerCorrections":["rename:remote_0=Alice"]}"#))
    let correction = try #require(decoded.speakerCorrections?.first)

    #expect(correction.speakerID == "remote_0")
    #expect(correction.label == "Alice")
    #expect(correction.source == .manual)
}

@Test("Confirmed speaker names update every turn as one meeting revision")
func speakerRenamesUpdateTurnsAndRevision() throws {
    var assets = TalkieObjectAssets(
        speakerTurns: [
            MeetingSpeakerTurn(speakerID: "local", speakerLabel: "You (mic)", start: 0, end: 2, text: "Hello."),
            MeetingSpeakerTurn(speakerID: "remote_0", speakerLabel: "Speaker 1", start: 2, end: 5, text: "I'm Alice."),
            MeetingSpeakerTurn(speakerID: "remote_0", speakerLabel: "Speaker 1", start: 5, end: 8, text: "Next point."),
        ],
        meetingAudioRevision: 3,
        meetingDigestJSON: #"{"schema":"talkie.meeting.digest/3"}"#
    )

    let changed = MeetingSpeakerIdentity.applyRenames(
        ["remote_0": "  Alice  ", "local": "You (mic)"],
        sourcesBySpeakerID: ["remote_0": .transcript],
        to: &assets,
        at: Date(timeIntervalSince1970: 1_000)
    )

    #expect(changed)
    #expect(assets.speakerTurns?.map(\.speakerLabel) == ["You (mic)", "Alice", "Alice"])
    #expect(assets.meetingAudioRevision == 4)
    #expect(assets.meetingDigestJSON == nil)
    #expect(assets.speakerCorrections?.count == 1)
    #expect(assets.speakerCorrections?.first?.previousLabel == "Speaker 1")
    #expect(assets.speakerCorrections?.first?.source == .transcript)
}

@Test("Empty and unchanged speaker names do not create a revision")
func unchangedSpeakerRenamesAreNoOp() {
    var assets = TalkieObjectAssets(
        speakerTurns: [
            MeetingSpeakerTurn(speakerID: "remote_0", speakerLabel: "Alice", start: 0, end: 2, text: "Hello."),
        ],
        meetingAudioRevision: 4
    )

    let changed = MeetingSpeakerIdentity.applyRenames(
        ["remote_0": " Alice ", "missing": ""],
        to: &assets
    )

    #expect(!changed)
    #expect(assets.meetingAudioRevision == 4)
    #expect(assets.speakerCorrections == nil)
}

@Test("Transcript name extraction rejects conversational contractions")
func transcriptNameExtractionRejectsConversationalContractions() {
    let candidates = MeetingParticipantNameExtractor.transcriptCandidates(from: [
        MeetingSpeakerTurn(speakerID: "local", speakerLabel: "You (mic)", start: 0, end: 1, text: "I'm good."),
        MeetingSpeakerTurn(speakerID: "remote_0", speakerLabel: "Speaker 1", start: 1, end: 2, text: "I'm Alice."),
        MeetingSpeakerTurn(speakerID: "remote_1", speakerLabel: "Speaker 2", start: 2, end: 3, text: "my name is arach."),
    ])

    #expect(candidates.map(\.name) == ["Alice", "arach"])
    #expect(candidates.map(\.speakerID) == ["remote_0", "remote_1"])
}

@Test("Accessibility names require participant evidence or name-shaped text")
func accessibilityNameExtractionIsConservative() {
    #expect(MeetingParticipantNameExtractor.accessibilityName(from: "More options for Alice") == "Alice")
    #expect(MeetingParticipantNameExtractor.accessibilityName(from: "John Smith") == "John Smith")
    #expect(MeetingParticipantNameExtractor.accessibilityName(from: "Share Screen") == nil)
    #expect(MeetingParticipantNameExtractor.accessibilityName(from: "Settings") == nil)
}

@Test("Calendar names reject email addresses")
func calendarNameExtractionRejectsEmailAddresses() {
    #expect(MeetingParticipantNameExtractor.calendarName(from: "Alice") == "Alice")
    #expect(MeetingParticipantNameExtractor.calendarName(from: "alice@example.com") == nil)
}

@Test("Timeline interleaves turns and pauses by start time")
func timelineInterleavesPausesBetweenTurns() {
    let turns = [
        MeetingSpeakerTurn(speakerID: "local", speakerLabel: "You (mic)", start: 300, end: 340, text: "Later."),
        MeetingSpeakerTurn(speakerID: "local", speakerLabel: "You (mic)", start: 0, end: 60, text: "Early."),
    ]
    let pauses = [MeetingPauseRange(start: 60, end: 300)]

    let entries = MeetingTimeline.entries(turns: turns, pauses: pauses)

    #expect(entries.count == 3)
    guard case .turn(let first) = entries[0],
          case .pause(let pause) = entries[1],
          case .turn(let last) = entries[2] else {
        Issue.record("Expected turn/pause/turn order, got \(entries)")
        return
    }
    #expect(first.text == "Early.")
    #expect(pause.start == 60)
    #expect(last.text == "Later.")
}

@Test("Pause at the same instant as a turn sorts before it")
func pauseSortsBeforeTurnAtSameStart() {
    let turns = [MeetingSpeakerTurn(speakerID: "local", speakerLabel: "You (mic)", start: 100, end: 120, text: "Resumed.")]
    let pauses = [MeetingPauseRange(start: 100, end: nil)]

    let entries = MeetingTimeline.entries(turns: turns, pauses: pauses)

    #expect(entries.count == 2)
    guard case .pause = entries[0], case .turn = entries[1] else {
        Issue.record("Expected pause before turn, got \(entries)")
        return
    }
}

@Test("Timeline labels render m:ss and pause ranges")
func timelineLabels() {
    #expect(MeetingTimeline.timestampLabel(0) == "0:00")
    #expect(MeetingTimeline.timestampLabel(252) == "4:12")
    #expect(MeetingTimeline.timestampLabel(3725) == "1:02:05")
    #expect(MeetingTimeline.pauseLabel(MeetingPauseRange(start: 252, end: 290)) == "paused 4:12–4:50")
    #expect(MeetingTimeline.pauseLabel(MeetingPauseRange(start: 252)) == "paused from 4:12")
}
