import Foundation
import Testing
@testable import TalkieKit

@Suite("Meeting notes composer")
struct MeetingNotesComposerTests {

    @Test("drafts written before themes decode and new themes survive a round trip")
    func draftThemesRemainBackwardCompatible() throws {
        let legacy = Data(#"{"summary":"Weekly sync","decisions":[],"actionItems":[],"openQuestions":[],"followUps":[]}"#.utf8)
        var draft = try JSONDecoder().decode(MeetingNotesDraft.self, from: legacy)
        #expect(draft.summary == "Weekly sync")
        #expect(draft.themes.isEmpty)
        draft.themes = [MeetingNotesTheme(title: "Roadmap", startSeconds: 0, endSeconds: 120)]
        let encoded = try JSONEncoder().encode(draft)
        #expect(try JSONDecoder().decode(MeetingNotesDraft.self, from: encoded) == draft)
    }

    private func payload(status: MeetingAudioPayload.Status, warnings: [String] = []) -> MeetingAudioPayload {
        MeetingAudioPayload(
            status: status,
            revision: 1,
            audio: MeetingAudioPayload.AudioRef(objectId: UUID(), duration: 900),
            transcript: "Speaker 1: hello\nYou (mic): hi",
            speakers: [
                MeetingAudioPayload.Speaker(id: "remote_0", label: "Speaker 1"),
                MeetingAudioPayload.Speaker(id: "local", label: "You (mic)")
            ],
            turns: [],
            pauses: [],
            warnings: warnings
        )
    }

    // MARK: - Prompt

    @Test("diarized prompt names the payload's speaker labels as the only allowed names")
    func diarizedPromptCarriesSpeakers() {
        let (system, user) = MeetingNotesComposer.prompt(payload: payload(status: .diarized), title: "Weekly sync")
        #expect(system.contains("never invent participants"))
        #expect(user.contains("Weekly sync"))
        #expect(user.contains("Speaker 1, You (mic)"))
        #expect(user.contains("ONLY names you may use"))
        #expect(user.contains("talkie.vox.transform.meeting-audio.v1"))
        #expect(user.contains("\"actionItems\""))
    }

    @Test("transcript-only prompt forbids speaker attribution")
    func transcriptOnlyPromptForbidsAttribution() {
        let (_, user) = MeetingNotesComposer.prompt(payload: payload(status: .transcriptOnly), title: nil)
        #expect(user.contains("no speaker separation"))
        #expect(user.contains("leave every action item owner null"))
        #expect(!user.contains("ONLY names you may use"))
    }

    @Test("capture warnings reach the prompt so the summary can admit gaps")
    func warningsReachPrompt() {
        let (_, user) = MeetingNotesComposer.prompt(
            payload: payload(status: .diarized, warnings: ["system feed lost 41:02-41:19"]),
            title: nil
        )
        #expect(user.contains("system feed lost 41:02-41:19"))
        #expect(user.contains("Capture warnings"))
    }

    // MARK: - Parse

    @Test("parses a clean JSON reply")
    func parsesCleanJSON() throws {
        let reply = """
        {
          "summary": "The team reviewed the roadmap.",
          "decisions": ["Ship M5 on Friday"],
          "actionItems": [{"text": "Draft the release note", "owner": "Speaker 1"}],
          "openQuestions": ["Who owns the migration?"],
          "followUps": ["Send the deck"]
        }
        """
        let draft = try MeetingNotesComposer.parseDraft(reply)
        #expect(draft.summary == "The team reviewed the roadmap.")
        #expect(draft.decisions == ["Ship M5 on Friday"])
        #expect(draft.actionItems == [MeetingActionItem(text: "Draft the release note", owner: "Speaker 1")])
        #expect(draft.openQuestions == ["Who owns the migration?"])
        #expect(draft.followUps == ["Send the deck"])
    }

    @Test("parses JSON wrapped in code fences and prose")
    func parsesFencedJSON() throws {
        let reply = """
        Sure! Here are the notes:

        ```json
        {"summary": "Short sync.", "decisions": [], "actionItems": [], "openQuestions": [], "followUps": []}
        ```

        Let me know if you want more detail.
        """
        let draft = try MeetingNotesComposer.parseDraft(reply)
        #expect(draft.summary == "Short sync.")
        #expect(draft.decisions.isEmpty)
    }

    @Test("braces inside strings do not truncate the object")
    func bracesInStringsAreSafe() throws {
        let reply = #"{"summary": "We discussed the {placeholder} syntax.", "decisions": ["use {{TRANSCRIPT}}"]}"#
        let draft = try MeetingNotesComposer.parseDraft(reply)
        #expect(draft.summary == "We discussed the {placeholder} syntax.")
        #expect(draft.decisions == ["use {{TRANSCRIPT}}"])
    }

    @Test("accepts the archive's task/owner action-item shape and bare strings")
    func acceptsAlternateActionItemShapes() throws {
        let reply = """
        {"summary": "s",
         "actionItems": [
           {"task": "File the bug", "owner": "You (mic)"},
           "Book the room",
           {"text": "Follow up", "assignee": "Speaker 2"}
         ]}
        """
        let draft = try MeetingNotesComposer.parseDraft(reply)
        #expect(draft.actionItems == [
            MeetingActionItem(text: "File the bug", owner: "You (mic)"),
            MeetingActionItem(text: "Book the room", owner: nil),
            MeetingActionItem(text: "Follow up", owner: "Speaker 2")
        ])
    }

    @Test("placeholder owners are dropped rather than invented")
    func placeholderOwnersDropped() throws {
        let reply = """
        {"summary": "s", "actionItems": [
          {"text": "a", "owner": "unassigned"},
          {"text": "b", "owner": "TBD"},
          {"text": "c", "owner": null},
          {"text": "d", "owner": "Speaker 1"}
        ]}
        """
        let draft = try MeetingNotesComposer.parseDraft(reply)
        #expect(draft.actionItems.map(\.owner) == [nil, nil, nil, "Speaker 1"])
    }

    // MARK: - Owner allowlist (review S4)

    @Test("an owner the payload never contained is dropped")
    func hallucinatedOwnerDropped() throws {
        let reply = """
        {"summary": "s", "actionItems": [
          {"text": "a", "owner": "Alice"},
          {"text": "b", "owner": "speaker 1"},
          {"text": "c", "owner": "Speaker 1 (host)"}
        ]}
        """
        let draft = try MeetingNotesComposer.parseDraft(reply, payload: payload(status: .diarized))
        #expect(draft.actionItems.map(\.owner) == [nil, nil, nil])
        #expect(draft.actionItems.map(\.text) == ["a", "b", "c"])
    }

    @Test("an owner that is exactly a payload speaker label is kept")
    func exactLabelOwnerKept() throws {
        let reply = """
        {"summary": "s", "actionItems": [
          {"text": "a", "owner": "Speaker 1"},
          {"text": "b", "owner": "You (mic)"}
        ]}
        """
        let draft = try MeetingNotesComposer.parseDraft(reply, payload: payload(status: .diarized))
        #expect(draft.actionItems == [
            MeetingActionItem(text: "a", owner: "Speaker 1"),
            MeetingActionItem(text: "b", owner: "You (mic)")
        ])
    }

    @Test("a transcript-only payload forces every owner to nil")
    func transcriptOnlyForcesNilOwners() throws {
        let reply = """
        {"summary": "s", "actionItems": [
          {"text": "a", "owner": "Speaker 1"},
          {"text": "b", "owner": "You (mic)"}
        ]}
        """
        let draft = try MeetingNotesComposer.parseDraft(
            reply, payload: payload(status: .transcriptOnly)
        )
        #expect(draft.actionItems.map(\.owner) == [nil, nil])
        #expect(draft.actionItems.map(\.text) == ["a", "b"])
    }

    @Test("a reply with no JSON object throws")
    func noJSONThrows() {
        #expect(throws: MeetingNotesComposerError.noJSONObject) {
            try MeetingNotesComposer.parseDraft("I could not find any meeting content.")
        }
    }

    @Test("an all-empty JSON object throws rather than producing blank notes")
    func emptyDraftThrows() {
        #expect(throws: MeetingNotesComposerError.emptyDraft) {
            try MeetingNotesComposer.parseDraft(
                #"{"summary": "", "decisions": [], "actionItems": [], "openQuestions": [], "followUps": []}"#
            )
        }
    }

    // MARK: - Render

    @Test("markdown renders every populated section in order")
    func markdownRendersSections() {
        let draft = MeetingNotesDraft(
            summary: "We reviewed the roadmap.",
            decisions: ["Ship M5 on Friday"],
            actionItems: [
                MeetingActionItem(text: "Draft the release note", owner: "Speaker 1"),
                MeetingActionItem(text: "Book the room", owner: nil)
            ],
            openQuestions: ["Who owns the migration?"],
            followUps: ["Send the deck"]
        )
        let markdown = MeetingNotesComposer.markdown(for: draft, title: "Weekly sync")

        #expect(markdown.hasPrefix("# Weekly sync"))
        #expect(markdown.contains("## Summary"))
        #expect(markdown.contains("## Decisions\n\n- Ship M5 on Friday"))
        #expect(markdown.contains("- [ ] Draft the release note — **Speaker 1**"))
        #expect(markdown.contains("- [ ] Book the room\n"))
        #expect(markdown.contains("## Open Questions"))
        #expect(markdown.contains("## Follow-ups"))
        #expect(!markdown.hasSuffix("\n"))

        let summaryRange = markdown.range(of: "## Summary")
        let decisionsRange = markdown.range(of: "## Decisions")
        #expect(summaryRange != nil && decisionsRange != nil)
        if let summaryRange, let decisionsRange {
            #expect(summaryRange.lowerBound < decisionsRange.lowerBound)
        }
    }

    @Test("empty sections are omitted")
    func emptySectionsOmitted() {
        let draft = MeetingNotesDraft(summary: "Just a short sync.")
        let markdown = MeetingNotesComposer.markdown(for: draft, title: nil)
        #expect(markdown == "## Summary\n\nJust a short sync.")
    }

    // MARK: - Run assembly

    @Test("a success run mirrors the draft and remembers the revision it consumed")
    func successRunMirrorsDraft() {
        let draft = MeetingNotesDraft(
            summary: "s",
            decisions: ["d"],
            actionItems: [MeetingActionItem(text: "a", owner: "You (mic)")]
        )
        let run = MeetingNotesComposer.run(
            from: draft,
            title: "Weekly sync",
            provider: "openai",
            model: "gpt-4o-mini",
            sourceAnnotationRunID: "run-1",
            sourceRevision: 3
        )
        #expect(run.status == "success")
        #expect(run.summary == "s")
        #expect(run.decisions == ["d"])
        #expect(run.actionItems == [MeetingActionItem(text: "a", owner: "You (mic)")])
        #expect(run.sourceRevision == 3)
        #expect(run.sourceAnnotationRunID == "run-1")
        #expect(run.provider == "openai")
        #expect(run.markdown.contains("# Weekly sync"))
        #expect(run.error == nil)
    }

    @Test("a failed run records the attempt against the same revision")
    func failedRunRecordsAttempt() {
        let run = MeetingNotesComposer.failedRun(
            provider: "anthropic",
            model: nil,
            sourceAnnotationRunID: "run-1",
            sourceRevision: 2,
            error: "no provider available"
        )
        #expect(run.status == "failed")
        #expect(run.error == "no provider available")
        #expect(run.sourceRevision == 2)
        #expect(run.markdown.isEmpty)
    }

    @Test("a failed run leaves the row regenerable")
    func failedRunStaysRegenerable() {
        let failed = MeetingNotesComposer.failedRun(
            provider: "openai", model: nil, sourceAnnotationRunID: nil,
            sourceRevision: 1, error: "timeout"
        )
        let assets = MeetingNotesSelection.appending(failed, to: TalkieObjectAssets(
            speakerTurns: [
                MeetingSpeakerTurn(speakerID: "local", speakerLabel: "You (mic)",
                                   start: 0, end: 1, text: "hi"),
                MeetingSpeakerTurn(speakerID: "remote_0", speakerLabel: "Speaker 1",
                                   start: 1, end: 2, text: "hello")
            ]
        ))
        #expect(MeetingNotesSelection.needsGeneration(assets: assets))
    }
}
