import Foundation
import Testing
@testable import TalkieKit

@Suite("Meeting merge")
struct MeetingMergerTests {
    private let merger = MeetingMerger()
    private let sessionID = UUID()

    @Test("collapses take1-style alternating turns and maps speakers")
    func alternatingTurnsFromTake1Shape() {
        let input = MeetingMergeInput(
            sessionID: sessionID,
            duration: 12,
            wordsByFeed: [
                .remoteMix: Take1WordStreams.remoteClean,
                .localMic: Take1WordStreams.localClean
            ],
            pauses: [MeetingPauseRange(start: 4.4, end: 4.9)],
            warnings: [],
            status: .diarized
        )

        let output = merger.merge(input)

        #expect(output.turns.count == 4)
        #expect(output.turns[0].speakerID == "remote_0")
        #expect(output.turns[0].speakerLabel == "Speaker 1")
        #expect(output.turns[0].text == "Can you hear me okay?")
        #expect(output.turns[1].speakerID == "local")
        #expect(output.turns[1].speakerLabel == "You (mic)")
        #expect(output.turns[1].text == "Yeah I can hear you.")
        #expect(output.turns[2].speakerID == "remote_0")
        #expect(output.turns[2].text == "Great let's start with the agenda.")
        #expect(output.turns[3].speakerID == "local")
        #expect(output.turns[3].text == "Sure I have the notes open.")

        #expect(output.speakers.map(\.id) == ["remote_0", "local"])
        #expect(output.speakers.map(\.label) == ["Speaker 1", "You (mic)"])
        #expect(output.transcriptText.contains("Speaker 1: Can you hear me okay?"))
        #expect(output.transcriptText.contains("You (mic): Yeah I can hear you."))

        #expect(output.payload.status == .diarized)
        #expect(output.payload.revision == 1)
        #expect(output.payload.audio.objectId == sessionID)
        #expect(output.payload.audio.duration == 12)
        #expect(output.payload.pauses == [MeetingPauseRange(start: 4.4, end: 4.9)])
        #expect(output.payload.transcript == output.transcriptText)
        #expect(output.payload.turns == output.turns)
        #expect(output.words.contains { $0.bleed == true } == false)
    }

    @Test("marks take1 mic bleed (±0.3s duplicate) without deleting words")
    func marksMicBleedWithoutDeleting() {
        let input = MeetingMergeInput(
            sessionID: sessionID,
            duration: 12,
            wordsByFeed: [
                .remoteMix: Take1WordStreams.remoteClean,
                .localMic: Take1WordStreams.localClean + Take1WordStreams.micBleedOfRemote
            ],
            pauses: [],
            warnings: ["system feed lost 00:00-00:00"],
            status: .diarized
        )

        let output = merger.merge(input)
        let bleedWords = output.words.filter { $0.bleed == true }

        #expect(bleedWords.count == Take1WordStreams.micBleedOfRemote.count)
        #expect(bleedWords.allSatisfy { $0.feed == .localMic })
        #expect(output.words.count == Take1WordStreams.remoteClean.count
                + Take1WordStreams.localClean.count
                + Take1WordStreams.micBleedOfRemote.count)

        #expect(output.turns.count == 4)
        #expect(output.turns.map(\.speakerID) == ["remote_0", "local", "remote_0", "local"])
        #expect(output.turns.contains { $0.text == "Can you hear me okay?" && $0.speakerID == "local" } == false)
        #expect(output.payload.warnings == ["system feed lost 00:00-00:00"])
    }

    @Test("does not mark short dissimilar overlaps as bleed")
    func shortDissimilarOverlapIsNotBleed() {
        let remote = [word("right", start: 1.00, end: 1.25, feed: .remoteMix, speaker: "speaker_0")]
        let local = [word("yes", start: 1.12, end: 1.30, feed: .localMic)]
        let input = MeetingMergeInput(
            sessionID: sessionID,
            duration: 2,
            wordsByFeed: [.remoteMix: remote, .localMic: local],
            pauses: [],
            warnings: [],
            status: .diarized
        )

        let output = merger.merge(input)
        #expect(output.words.contains { $0.bleed == true } == false)
        #expect(output.turns.count == 2)
        #expect(output.turns[0].text == "right")
        #expect(output.turns[1].text == "yes")
    }

    @Test("assigns remote speakers in first-appearance order")
    func remoteSpeakerFirstAppearance() {
        let remote = [
            word("Hello", start: 0.0, end: 0.4, feed: .remoteMix, speaker: "speaker_1"),
            word("there", start: 0.4, end: 0.8, feed: .remoteMix, speaker: "speaker_1"),
            word("Hi", start: 1.0, end: 1.3, feed: .remoteMix, speaker: "speaker_0")
        ]
        let input = MeetingMergeInput(
            sessionID: sessionID,
            duration: 2,
            wordsByFeed: [.remoteMix: remote],
            pauses: [],
            warnings: [],
            status: .diarized
        )

        let output = merger.merge(input)
        #expect(output.turns[0].speakerID == "remote_0")
        #expect(output.turns[0].speakerLabel == "Speaker 1")
        #expect(output.turns[1].speakerID == "remote_1")
        #expect(output.turns[1].speakerLabel == "Speaker 2")
    }

    @Test("single-feed transcript-only degrades without bleed")
    func singleFeedTranscriptOnly() {
        let local = Take1WordStreams.localClean
        let input = MeetingMergeInput(
            sessionID: sessionID,
            duration: 10,
            wordsByFeed: [.localMic: local],
            pauses: [MeetingPauseRange(start: 4.4, end: 7.9)],
            warnings: ["remote mix never arrived"],
            status: .transcriptOnly
        )

        let output = merger.merge(input)

        #expect(output.payload.status == .transcriptOnly)
        #expect(output.speakers.count == 1)
        #expect(output.speakers.first?.id == "local")
        #expect(output.speakers.first?.label == "You (mic)")
        #expect(output.turns.allSatisfy { $0.speakerID == "local" })
        #expect(output.words.count == local.count)
        #expect(output.words.contains { $0.bleed == true } == false)
        #expect(output.transcriptText.hasPrefix("You (mic):"))
        #expect(output.payload.warnings == ["remote mix never arrived"])
        #expect(output.payload.pauses.count == 1)
        #expect(output.turns.contains { $0.text.contains("Yeah I can hear you.") })
        #expect(output.turns.contains { $0.text.contains("Sure I have the notes open.") })
    }
}

// MARK: - take1-shaped streams (FINDINGS 14)

/// Compact word streams modeled on take1: two voices, clean alternating
/// turns, mic-track remote bleed delayed ~0.18 s (inside the ±0.3 s window).
private enum Take1WordStreams {
    static let remoteClean: [MeetingAnnotatedWord] = [
        word("Can", start: 0.50, end: 0.70, feed: .remoteMix, speaker: "speaker_0"),
        word("you", start: 0.70, end: 0.85, feed: .remoteMix, speaker: "speaker_0"),
        word("hear", start: 0.85, end: 1.10, feed: .remoteMix, speaker: "speaker_0"),
        word("me", start: 1.10, end: 1.25, feed: .remoteMix, speaker: "speaker_0"),
        word("okay?", start: 1.25, end: 1.60, feed: .remoteMix, speaker: "speaker_0"),
        word("Great", start: 5.00, end: 5.25, feed: .remoteMix, speaker: "speaker_0"),
        word("let's", start: 5.25, end: 5.50, feed: .remoteMix, speaker: "speaker_0"),
        word("start", start: 5.50, end: 5.80, feed: .remoteMix, speaker: "speaker_0"),
        word("with", start: 5.80, end: 6.00, feed: .remoteMix, speaker: "speaker_0"),
        word("the", start: 6.00, end: 6.15, feed: .remoteMix, speaker: "speaker_0"),
        word("agenda.", start: 6.15, end: 6.70, feed: .remoteMix, speaker: "speaker_0")
    ]

    static let localClean: [MeetingAnnotatedWord] = [
        word("Yeah", start: 2.40, end: 2.65, feed: .localMic),
        word("I", start: 2.65, end: 2.75, feed: .localMic),
        word("can", start: 2.75, end: 2.95, feed: .localMic),
        word("hear", start: 2.95, end: 3.20, feed: .localMic),
        word("you.", start: 3.20, end: 3.50, feed: .localMic),
        word("Sure", start: 8.10, end: 8.35, feed: .localMic),
        word("I", start: 8.35, end: 8.45, feed: .localMic),
        word("have", start: 8.45, end: 8.70, feed: .localMic),
        word("the", start: 8.70, end: 8.85, feed: .localMic),
        word("notes", start: 8.85, end: 9.20, feed: .localMic),
        word("open.", start: 9.20, end: 9.55, feed: .localMic)
    ]

    /// Remote words duplicated onto the mic track, offset +0.18 s.
    static let micBleedOfRemote: [MeetingAnnotatedWord] = remoteClean.map { remote in
        word(
            remote.text,
            start: remote.start + 0.18,
            end: remote.end + 0.18,
            feed: .localMic
        )
    }
}

private func word(
    _ text: String,
    start: TimeInterval,
    end: TimeInterval,
    feed: MeetingFeedRole,
    speaker: String? = nil
) -> MeetingAnnotatedWord {
    MeetingAnnotatedWord(
        kind: .word,
        text: text,
        start: start,
        end: end,
        speaker: speaker,
        feed: feed
    )
}
