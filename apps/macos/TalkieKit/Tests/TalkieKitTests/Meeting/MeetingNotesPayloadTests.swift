import Foundation
import Testing
@testable import TalkieKit

@Suite("Meeting-audio payload builder")
struct MeetingAudioPayloadBuilderTests {

    private let objectID = UUID()

    private func turns() -> [MeetingSpeakerTurn] {
        [
            MeetingSpeakerTurn(speakerID: "remote_0", speakerLabel: "Speaker 1",
                               start: 0, end: 3, text: "Can you hear me okay?"),
            MeetingSpeakerTurn(speakerID: "local", speakerLabel: "You (mic)",
                               start: 3.2, end: 5, text: "Yeah I can hear you."),
            MeetingSpeakerTurn(speakerID: "remote_0", speakerLabel: "Speaker 1",
                               start: 5.4, end: 9, text: "Great let's start with the agenda.")
        ]
    }

    private func meetingRow(
        assets: TalkieObjectAssets?,
        text: String? = nil,
        duration: Double = 600,
        metadata: RecordingMetadata? = nil
    ) -> TalkieObject {
        var object = TalkieObject(
            id: objectID,
            type: .meeting,
            text: text,
            title: "Weekly sync",
            duration: duration,
            createdAt: Date()
        )
        object.assetsJSON = assets?.toJSON()
        object.metadataJSON = metadata?.toJSON()
        return object
    }

    @Test("builds the v1 payload from a stored row's turns")
    func buildsPayloadFromRow() throws {
        let assets = TalkieObjectAssets(
            speakerTurns: turns(),
            selectedAnnotationRunID: "run-1",
            pauses: [MeetingPauseRange(start: 4.0, end: 4.5)]
        )
        let payload = try #require(MeetingAudioPayloadBuilder.payload(for: meetingRow(assets: assets)))

        #expect(payload.schema == "talkie.vox.transform.meeting-audio.v1")
        #expect(payload.pipeline == "meeting-audio")
        #expect(payload.status == .diarized)
        #expect(payload.revision == 1)
        #expect(payload.audio.objectId == objectID)
        #expect(payload.audio.duration == 600)
        #expect(payload.turns == turns())
        #expect(payload.speakers.map(\.id) == ["remote_0", "local"])
        #expect(payload.speakers.map(\.label) == ["Speaker 1", "You (mic)"])
        #expect(payload.pauses == [MeetingPauseRange(start: 4.0, end: 4.5)])
        #expect(payload.transcript.contains("Speaker 1: Can you hear me okay?"))
        #expect(payload.transcript.contains("You (mic): Yeah I can hear you."))
    }

    @Test("payload transcript is rebuilt from turns, not from the row's text field")
    func transcriptComesFromTurns() throws {
        let assets = TalkieObjectAssets(speakerTurns: turns())
        let row = meetingRow(assets: assets, text: "a user-edited transcript")
        let payload = try #require(MeetingAudioPayloadBuilder.payload(for: row))
        #expect(payload.transcript == MeetingMerger.formatTranscript(turns()))
    }

    @Test("falls back to transcript-only when the row has text but no turns")
    func transcriptOnlyFallback() throws {
        let row = meetingRow(assets: nil, text: "we talked about the roadmap")
        let payload = try #require(MeetingAudioPayloadBuilder.payload(for: row))
        #expect(payload.status == .transcriptOnly)
        #expect(payload.turns.isEmpty)
        #expect(payload.speakers.isEmpty)
        #expect(payload.transcript == "we talked about the roadmap")
    }

    @Test("no payload when the row has neither turns nor transcript")
    func noPayloadWithoutContent() {
        #expect(MeetingAudioPayloadBuilder.payload(for: meetingRow(assets: nil)) == nil)
        #expect(MeetingAudioPayloadBuilder.payload(for: meetingRow(assets: nil, text: "   ")) == nil)
    }

    @Test("a single speaker with no annotation run reads as transcript-only")
    func singleSpeakerIsNotDiarized() throws {
        let assets = TalkieObjectAssets(speakerTurns: [turns()[1]])
        let payload = try #require(MeetingAudioPayloadBuilder.payload(for: meetingRow(assets: assets)))
        #expect(payload.status == .transcriptOnly)
    }

    @Test("legacy rows without a stored revision fall back to the derived value")
    func revisionFallsBackToDerived() {
        #expect(MeetingAudioPayloadBuilder.revision(for: nil) == MeetingMerger.initialRevision)

        let clean = TalkieObjectAssets(speakerTurns: turns())
        #expect(MeetingAudioPayloadBuilder.revision(for: clean) == 1)

        let corrected = TalkieObjectAssets(
            speakerTurns: turns(),
            speakerCorrections: ["rename remote_0 -> Alice", "merge remote_1 into remote_0"]
        )
        #expect(MeetingAudioPayloadBuilder.revision(for: corrected) == 3)
    }

    /// Review B3: the stored counter is the authority, so a change the derived
    /// arithmetic cannot see (a run switch, an edited correction) still moves it.
    @Test("a stored revision wins over the correction-count arithmetic")
    func storedRevisionWins() {
        let assets = TalkieObjectAssets(
            speakerTurns: turns(),
            speakerCorrections: ["rename remote_0 -> Alice"],
            meetingAudioRevision: 7
        )
        #expect(MeetingAudioPayloadBuilder.revision(for: assets) == 7)

        let payload = MeetingAudioPayloadBuilder.payload(for: meetingRow(assets: assets))
        #expect(payload?.revision == 7)
    }

    @Test("bumping stamps the next revision and is monotonic")
    func bumpIsMonotonic() {
        // A row with no annotation state yet starts at the merge's initial revision.
        var fresh = TalkieObjectAssets()
        MeetingAudioRevision.bump(&fresh)
        #expect(fresh.meetingAudioRevision == MeetingMerger.initialRevision)

        MeetingAudioRevision.bump(&fresh)
        #expect(fresh.meetingAudioRevision == MeetingMerger.initialRevision + 1)

        // A legacy row with turns steps past its derived value rather than
        // restarting below a revision a consumer may already have recorded.
        var legacy = TalkieObjectAssets(
            speakerTurns: turns(),
            speakerCorrections: ["rename remote_0 -> Alice"]
        )
        let derived = MeetingAudioPayloadBuilder.revision(for: legacy)
        MeetingAudioRevision.bump(&legacy)
        #expect(MeetingAudioPayloadBuilder.revision(for: legacy) > derived)
    }

    @Test("the stored revision survives an assets JSON round-trip")
    func storedRevisionRoundTrips() throws {
        let assets = TalkieObjectAssets(speakerTurns: turns(), meetingAudioRevision: 4)
        let decoded = try #require(TalkieObjectAssets.from(json: #require(assets.toJSON())))
        #expect(decoded.meetingAudioRevision == 4)
        // A row encoded before the field existed decodes with it nil.
        let legacy = try #require(TalkieObjectAssets.from(json: #"{"speakerCorrections":["a"]}"#))
        #expect(legacy.meetingAudioRevision == nil)
        #expect(MeetingAudioPayloadBuilder.revision(for: legacy) == 2)
    }

    @Test("capture warnings ride in the payload so notes can't elide a lost feed")
    func warningsTravelWithPayload() throws {
        let metadata = RecordingMetadata(meeting: MeetingCaptureInfo(
            outcome: "oneFeedLost",
            recovered: true,
            tapScope: ["us.zoom.xos"],
            feedNotes: ["system feed lost 41:02-41:19"]
        ))
        let assets = TalkieObjectAssets(speakerTurns: turns())
        let payload = try #require(
            MeetingAudioPayloadBuilder.payload(for: meetingRow(assets: assets, metadata: metadata))
        )
        #expect(payload.warnings.contains("system feed lost 41:02-41:19"))
        #expect(payload.warnings.contains("capture outcome: oneFeedLost"))
        #expect(payload.warnings.contains("capture was recovered after an interruption"))
    }

    @Test("a completed capture adds no synthetic warnings")
    func completedCaptureHasNoWarnings() throws {
        let metadata = RecordingMetadata(meeting: MeetingCaptureInfo(outcome: "completed", recovered: false))
        let assets = TalkieObjectAssets(speakerTurns: turns())
        let payload = try #require(
            MeetingAudioPayloadBuilder.payload(for: meetingRow(assets: assets, metadata: metadata))
        )
        #expect(payload.warnings.isEmpty)
    }

    @Test("payload JSON round-trips and references the object id, never a path")
    func payloadJSONRoundTrips() throws {
        let assets = TalkieObjectAssets(speakerTurns: turns(), selectedAnnotationRunID: "run-1")
        let row = meetingRow(assets: assets)
        let json = try #require(MeetingAudioPayloadBuilder.json(for: row))
        #expect(json.contains("talkie.vox.transform.meeting-audio.v1"))
        #expect(!json.contains(".m4a"))

        let decoded = try JSONDecoder().decode(
            MeetingAudioPayload.self, from: #require(json.data(using: .utf8))
        )
        #expect(decoded.audio.objectId == objectID)
        #expect(decoded.turns == turns())
        #expect(decoded.status == .diarized)
    }
}

@Suite("Meeting notes runs and the re-emit rule")
struct MeetingNotesSelectionTests {

    private func run(
        id: String,
        revision: Int,
        createdAt: Date,
        status: String = "success",
        annotationRunID: String? = "run-1"
    ) -> MeetingNotesRun {
        MeetingNotesRun(
            id: id,
            createdAt: createdAt,
            sourceAnnotationRunID: annotationRunID,
            sourceRevision: revision,
            provider: "openai",
            model: "gpt-4o-mini",
            markdown: "## Summary\n\nnotes",
            summary: "notes",
            status: status
        )
    }

    private let turns = [
        MeetingSpeakerTurn(speakerID: "remote_0", speakerLabel: "Speaker 1",
                           start: 0, end: 2, text: "hello"),
        MeetingSpeakerTurn(speakerID: "local", speakerLabel: "You (mic)",
                           start: 2, end: 4, text: "hi")
    ]

    @Test("selection pointer wins over recency")
    func selectionPointerWins() throws {
        let older = run(id: "a", revision: 1, createdAt: Date(timeIntervalSince1970: 100))
        let newer = run(id: "b", revision: 1, createdAt: Date(timeIntervalSince1970: 200))
        let assets = TalkieObjectAssets(meetingNotesRuns: [older, newer], selectedNotesRunID: "a")
        #expect(MeetingNotesSelection.selectedRun(in: assets)?.id == "a")
    }

    @Test("without a pointer the newest successful run shows")
    func newestSuccessfulRunShows() {
        let failed = run(id: "a", revision: 1, createdAt: Date(timeIntervalSince1970: 300), status: "failed")
        let succeeded = run(id: "b", revision: 1, createdAt: Date(timeIntervalSince1970: 200))
        let assets = TalkieObjectAssets(meetingNotesRuns: [failed, succeeded])
        #expect(MeetingNotesSelection.selectedRun(in: assets)?.id == "b")
    }

    @Test("notes are fresh when the payload revision and source run match the run")
    func freshNotesAreNotStale() {
        let assets = TalkieObjectAssets(
            speakerTurns: turns,
            selectedAnnotationRunID: "run-1",
            meetingNotesRuns: [run(id: "a", revision: 1, createdAt: Date())],
            selectedNotesRunID: "a"
        )
        #expect(MeetingNotesSelection.isStale(assets: assets) == false)
        #expect(MeetingNotesSelection.needsGeneration(assets: assets) == false)
    }

    @Test("a correction bumps the revision past the run and marks notes stale")
    func correctionMakesNotesStale() {
        let assets = TalkieObjectAssets(
            speakerTurns: turns,
            speakerCorrections: ["rename remote_0 -> Alice"],
            selectedAnnotationRunID: "run-1",
            meetingNotesRuns: [run(id: "a", revision: 1, createdAt: Date())],
            selectedNotesRunID: "a"
        )
        #expect(MeetingAudioPayloadBuilder.revision(for: assets) == 2)
        #expect(MeetingNotesSelection.isStale(assets: assets))
        #expect(MeetingNotesSelection.needsGeneration(assets: assets))
    }

    /// Review B3: a run switch can leave the revision looking equal — the run
    /// ID comparison is what catches notes written from the other transcript.
    @Test("a run switch marks notes stale even when the revision looks equal")
    func runSwitchMakesNotesStale() {
        let assets = TalkieObjectAssets(
            speakerTurns: turns,
            selectedAnnotationRunID: "run-2",
            meetingAudioRevision: 1,
            meetingNotesRuns: [run(id: "a", revision: 1, createdAt: Date(), annotationRunID: "run-1")],
            selectedNotesRunID: "a"
        )
        #expect(MeetingAudioPayloadBuilder.revision(for: assets) == 1)
        #expect(MeetingNotesSelection.isStale(assets: assets))
        #expect(MeetingNotesSelection.needsGeneration(assets: assets))
    }

    /// The same-count correction edit the derived revision could not see.
    @Test("a bumped revision with an unchanged correction count marks notes stale")
    func editedCorrectionMakesNotesStale() {
        let assets = TalkieObjectAssets(
            speakerTurns: turns,
            speakerCorrections: ["rename remote_0 -> Arach"],
            selectedAnnotationRunID: "run-1",
            meetingAudioRevision: 3,
            meetingNotesRuns: [run(id: "a", revision: 2, createdAt: Date())],
            selectedNotesRunID: "a"
        )
        #expect(MeetingNotesSelection.isStale(assets: assets))
    }

    @Test("a failed selected run is always stale and always regenerable")
    func failedRunIsStale() {
        let assets = TalkieObjectAssets(
            speakerTurns: turns,
            meetingNotesRuns: [run(id: "a", revision: 1, createdAt: Date(), status: "failed")],
            selectedNotesRunID: "a"
        )
        #expect(MeetingNotesSelection.isStale(assets: assets))
        #expect(MeetingNotesSelection.needsGeneration(assets: assets))
    }

    @Test("a row with no notes is ungenerated, not stale")
    func ungeneratedIsNotStale() {
        let assets = TalkieObjectAssets(speakerTurns: turns)
        #expect(MeetingNotesSelection.isStale(assets: assets) == false)
        #expect(MeetingNotesSelection.needsGeneration(assets: assets))
    }

    @Test("a row with no turns and no transcript never asks for generation")
    func noTurnsNoGeneration() {
        #expect(MeetingNotesSelection.needsGeneration(assets: nil) == false)
        #expect(MeetingNotesSelection.needsGeneration(assets: TalkieObjectAssets()) == false)
        #expect(MeetingNotesSelection.needsGeneration(assets: TalkieObjectAssets(),
                                                      transcriptText: "   \n ") == false)
    }

    /// Review S2: the gate has to match `MeetingAudioPayloadBuilder.payload`,
    /// which happily builds from a transcript when diarization produced nothing.
    @Test("a meeting with a transcript but no turns can still be written up")
    func transcriptOnlyRowIsGenerable() {
        #expect(MeetingNotesSelection.hasSource(assets: nil,
                                                transcriptText: "We agreed to ship on Friday."))
        #expect(MeetingNotesSelection.needsGeneration(assets: TalkieObjectAssets(),
                                                      transcriptText: "We agreed to ship on Friday."))
        // …and once a run exists against the same revision, it stops asking.
        let assets = TalkieObjectAssets(
            meetingNotesRuns: [run(id: "a", revision: 1, createdAt: Date(), annotationRunID: nil)],
            selectedNotesRunID: "a"
        )
        #expect(MeetingNotesSelection.needsGeneration(
            assets: assets, transcriptText: "We agreed to ship on Friday.") == false)
    }

    @Test("appending a run never mutates history and moves the selection")
    func appendingIsAppendOnly() {
        let first = run(id: "a", revision: 1, createdAt: Date(timeIntervalSince1970: 100))
        var assets = TalkieObjectAssets(
            speakerTurns: turns,
            meetingNotesRuns: [first],
            selectedNotesRunID: "a"
        )
        let second = run(id: "b", revision: 2, createdAt: Date(timeIntervalSince1970: 200))
        assets = MeetingNotesSelection.appending(second, to: assets)

        #expect(assets.meetingNotesRuns?.count == 2)
        #expect(assets.meetingNotesRuns?.first == first)
        #expect(assets.selectedNotesRunID == "b")
        #expect(MeetingNotesSelection.selectedRun(in: assets)?.id == "b")
    }

    @Test("a failed regeneration does not hide notes the user already has")
    func failureKeepsExistingSelection() {
        let good = run(id: "a", revision: 1, createdAt: Date(timeIntervalSince1970: 100))
        let failure = run(id: "b", revision: 2, createdAt: Date(timeIntervalSince1970: 200), status: "failed")
        let assets = MeetingNotesSelection.appendingFailure(
            failure,
            to: TalkieObjectAssets(speakerTurns: turns, meetingNotesRuns: [good], selectedNotesRunID: "a")
        )
        #expect(assets.meetingNotesRuns?.count == 2)
        #expect(assets.selectedNotesRunID == "a")
        #expect(MeetingNotesSelection.selectedRun(in: assets)?.id == "a")
    }

    /// Review S1: a generation whose source moved while the LLM was working is
    /// kept for audit, but it must never become the row's current notes.
    @Test("a superseded run is appended without moving the selection")
    func supersededRunIsNotSelected() {
        let good = run(id: "a", revision: 1, createdAt: Date(timeIntervalSince1970: 100))
        let superseded = run(id: "b", revision: 1, createdAt: Date(timeIntervalSince1970: 200),
                             annotationRunID: "run-1")
        let assets = MeetingNotesSelection.appendingSuperseded(
            superseded,
            to: TalkieObjectAssets(speakerTurns: turns,
                                   selectedAnnotationRunID: "run-2",
                                   meetingNotesRuns: [good],
                                   selectedNotesRunID: "a")
        )
        #expect(assets.meetingNotesRuns?.count == 2)
        #expect(assets.selectedNotesRunID == "a")
        #expect(MeetingNotesSelection.selectedRun(in: assets)?.id == "a")
    }

    @Test("a superseded run on a row with no notes still reads as stale")
    func supersededRunWithoutPriorNotesIsStale() {
        let superseded = run(id: "a", revision: 1, createdAt: Date(), annotationRunID: "run-1")
        let assets = MeetingNotesSelection.appendingSuperseded(
            superseded,
            to: TalkieObjectAssets(speakerTurns: turns, selectedAnnotationRunID: "run-2")
        )
        #expect(assets.selectedNotesRunID == nil)
        #expect(MeetingNotesSelection.isStale(assets: assets))
        #expect(MeetingNotesSelection.needsGeneration(assets: assets))
    }

    @Test("a first-ever failure is selectable so the UI can explain itself")
    func firstFailureIsSelected() {
        let failure = run(id: "a", revision: 1, createdAt: Date(), status: "failed")
        let assets = MeetingNotesSelection.appendingFailure(failure, to: TalkieObjectAssets(speakerTurns: turns))
        #expect(assets.selectedNotesRunID == "a")
        #expect(MeetingNotesSelection.selectedRun(in: assets)?.status == "failed")
    }

    @Test("appending to an empty row creates the run list")
    func appendingToEmptyAssets() {
        let assets = MeetingNotesSelection.appending(
            run(id: "a", revision: 1, createdAt: Date()), to: nil
        )
        #expect(assets.meetingNotesRuns?.count == 1)
        #expect(assets.selectedNotesRunID == "a")
    }

    @Test("notes runs survive an assets JSON round-trip")
    func runsSurviveJSONRoundTrip() throws {
        let assets = MeetingNotesSelection.appending(
            run(id: "a", revision: 2, createdAt: Date(timeIntervalSince1970: 100)),
            to: TalkieObjectAssets(speakerTurns: turns)
        )
        let json = try #require(assets.toJSON())
        let decoded = try #require(TalkieObjectAssets.from(json: json))
        #expect(decoded.selectedNotesRunID == "a")
        #expect(decoded.meetingNotesRuns?.first?.sourceRevision == 2)
        #expect(decoded.speakerTurns == turns)
    }
}
