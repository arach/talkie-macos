import Foundation
import Testing
@testable import TalkieKit

/// TLK-039 `meeting.annotation.diarizeMic`: the conference-room-laptop case
/// where several people share one microphone.
@Suite("Meeting merge — diarized mic")
struct MeetingMergerDiarizedMicTests {

    private let sessionID = UUID()

    private func micWord(
        _ text: String,
        _ start: TimeInterval,
        _ end: TimeInterval,
        speaker: String?
    ) -> MeetingAnnotatedWord {
        MeetingAnnotatedWord(
            text: text, start: start, end: end, speaker: speaker, feed: .localMic
        )
    }

    private func remoteWord(
        _ text: String,
        _ start: TimeInterval,
        _ end: TimeInterval,
        speaker: String = "speaker_0"
    ) -> MeetingAnnotatedWord {
        MeetingAnnotatedWord(
            text: text, start: start, end: end, speaker: speaker, feed: .remoteMix
        )
    }

    /// Two people around one laptop mic, plus one remote speaker.
    private var twoLocalSpeakers: [MeetingAnnotatedWord] {
        [
            micWord("Yeah", 1.0, 1.3, speaker: "speaker_0"),
            micWord("we", 1.3, 1.5, speaker: "speaker_0"),
            micWord("shipped", 1.5, 1.9, speaker: "speaker_0"),
            micWord("it.", 1.9, 2.2, speaker: "speaker_0"),
            micWord("Actually", 3.0, 3.5, speaker: "speaker_1"),
            micWord("staging", 3.5, 4.0, speaker: "speaker_1"),
            micWord("only.", 4.0, 4.4, speaker: "speaker_1"),
            micWord("Right,", 6.0, 6.4, speaker: "speaker_0"),
            micWord("staging.", 6.4, 7.0, speaker: "speaker_0")
        ]
    }

    private func input(
        mic: [MeetingAnnotatedWord],
        remote: [MeetingAnnotatedWord] = []
    ) -> MeetingMergeInput {
        MeetingMergeInput(
            sessionID: sessionID,
            duration: 10,
            wordsByFeed: [.localMic: mic, .remoteMix: remote],
            pauses: [],
            warnings: [],
            status: .diarized
        )
    }

    @Test("flag off keeps the single You (mic) speaker even on a diarized mic track")
    func flagOffCollapsesToSingleLocalSpeaker() {
        let output = MeetingMerger().merge(input(mic: twoLocalSpeakers))

        #expect(output.turns.count == 1)
        #expect(output.turns[0].speakerID == "local")
        #expect(output.turns[0].speakerLabel == "You (mic)")
        #expect(output.speakers.map(\.id) == ["local"])
    }

    @Test("flag on splits mic speakers into You (1) / You (2)")
    func flagOnSplitsLocalSpeakers() throws {
        let output = MeetingMerger(diarizeMic: true).merge(input(mic: twoLocalSpeakers))

        #expect(output.turns.count == 3)
        #expect(output.turns[0].speakerID == "local_0")
        #expect(output.turns[0].speakerLabel == "You (1)")
        #expect(output.turns[0].text == "Yeah we shipped it.")
        #expect(output.turns[1].speakerID == "local_1")
        #expect(output.turns[1].speakerLabel == "You (2)")
        #expect(output.turns[1].text == "Actually staging only.")
        // Returning to the first local speaker reuses their id and label.
        #expect(output.turns[2].speakerID == "local_0")
        #expect(output.turns[2].speakerLabel == "You (1)")

        #expect(output.speakers.map(\.id) == ["local_0", "local_1"])
        #expect(output.speakers.map(\.label) == ["You (1)", "You (2)"])
        #expect(output.transcriptText.contains("You (1): Yeah we shipped it."))
        #expect(output.transcriptText.contains("You (2): Actually staging only."))
        #expect(output.payload.speakers == output.speakers)
    }

    @Test("flag on with one mic speaker stays You (mic)")
    func flagOnSingleSpeakerStaysCollapsed() {
        let mic = [
            micWord("Just", 1.0, 1.3, speaker: "speaker_0"),
            micWord("me", 1.3, 1.6, speaker: "speaker_0"),
            micWord("here.", 1.6, 2.0, speaker: "speaker_0")
        ]
        let output = MeetingMerger(diarizeMic: true).merge(input(mic: mic))

        #expect(output.turns.count == 1)
        #expect(output.turns[0].speakerID == "local")
        #expect(output.turns[0].speakerLabel == "You (mic)")
    }

    @Test("flag on with an undiarized mic track stays You (mic)")
    func flagOnUndiarizedTrackStaysCollapsed() {
        let mic = [
            micWord("No", 1.0, 1.3, speaker: nil),
            micWord("speakers", 1.3, 1.8, speaker: nil),
            micWord("here.", 1.8, 2.2, speaker: nil)
        ]
        let output = MeetingMerger(diarizeMic: true).merge(input(mic: mic))

        #expect(output.turns.count == 1)
        #expect(output.turns[0].speakerID == "local")
        #expect(output.turns[0].speakerLabel == "You (mic)")
    }

    @Test("bleed marking still works when mic speakers are split")
    func bleedStillMarkedWhenSplit() throws {
        let remote = [
            remoteWord("Quarterly", 5.0, 5.6),
            remoteWord("numbers", 5.6, 6.1),
            remoteWord("next.", 6.1, 6.6)
        ]
        // The laptop mic picks up the speaker output as well as the two people.
        let bleed = [
            micWord("Quarterly", 5.05, 5.65, speaker: "speaker_0"),
            micWord("numbers", 5.62, 6.12, speaker: "speaker_0")
        ]
        let mic = [
            micWord("Yeah", 1.0, 1.3, speaker: "speaker_0"),
            micWord("agreed.", 1.3, 1.9, speaker: "speaker_0"),
            micWord("Sounds", 2.5, 2.9, speaker: "speaker_1"),
            micWord("good.", 2.9, 3.3, speaker: "speaker_1")
        ] + bleed

        let output = MeetingMerger(diarizeMic: true).merge(input(mic: mic, remote: remote))

        // Bleed is marked, never deleted.
        let bleedWords = output.words.filter { $0.bleed == true }
        #expect(bleedWords.count == 2)
        #expect(Set(bleedWords.map(\.text)) == ["Quarterly", "numbers"])
        #expect(bleedWords.allSatisfy { $0.feed == .localMic })
        #expect(output.words.count == mic.count + remote.count)

        // …and dropped from the display turns, so no local speaker echoes the
        // remote line.
        #expect(output.turns.contains { $0.speakerID.hasPrefix("local") && $0.text.contains("Quarterly") } == false)
        #expect(output.turns.map(\.speakerLabel) == ["You (1)", "You (2)", "Speaker 1"])
        #expect(output.turns[2].text == "Quarterly numbers next.")
    }

    @Test("local speaker numbering is stable when a bleed word comes first")
    func numberingIgnoresBleedFiltering() {
        // speaker_1's only non-bleed words come later, but the map is built from
        // the full mic stream, so the numbering follows the raw track order.
        let remote = [remoteWord("Hello", 0.5, 1.0)]
        let mic = [
            micWord("Hello", 0.52, 1.02, speaker: "speaker_0"),  // bleed
            micWord("Hi", 2.0, 2.3, speaker: "speaker_1"),
            micWord("there.", 2.3, 2.8, speaker: "speaker_1"),
            micWord("Morning.", 4.0, 4.6, speaker: "speaker_0")
        ]

        let output = MeetingMerger(diarizeMic: true).merge(input(mic: mic, remote: remote))

        #expect(output.words.filter { $0.bleed == true }.count == 1)
        let local = output.turns.filter { $0.speakerID.hasPrefix("local") }
        #expect(local.map(\.speakerID) == ["local_1", "local_0"])
        #expect(local.map(\.speakerLabel) == ["You (2)", "You (1)"])
    }
}
