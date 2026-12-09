//
//  MeetingNotesPayload.swift
//  TalkieKit
//
//  TLK-039 M5. Two pure surfaces the notes feature is built on:
//
//  1. `MeetingAudioPayloadBuilder` — a READ ADAPTER that reconstructs the
//     versioned `talkie.vox.transform.meeting-audio.v1` payload from a stored
//     `.meeting` row. The merge emits the payload once at publishEnriched;
//     everything downstream (notes generation, workflow steps) rebuilds it
//     from `assetsJSON` instead of re-running transcription or cloud work.
//  2. `MeetingNotesSelection` — the run/selection rules for
//     `assets.meetingNotesRuns` + `assets.selectedNotesRunID`, including the
//     re-emit (staleness) rule. Runs are append-only; a regeneration never
//     mutates an existing run.
//
//  Contract types live in MeetingAnnotation.swift / MeetingNotes.swift and are
//  not edited here.
//

import Foundation

// MARK: - Payload builder

/// Rebuilds the meeting-audio workflow payload from a stored `.meeting` row.
///
/// Contract rules honored (TLK-039 "Meeting-audio payload"):
/// - `audio` references the object ID, never an absolute path.
/// - `pauses` and `warnings` travel with the payload so a consumer can never
///   silently elide a pause gap or a lost-feed interval.
/// - The payload carries a `revision`; consumers re-emit when it moves.
public enum MeetingAudioPayloadBuilder {

    /// Revision of the first enriched publish. Matches `MeetingMerger.initialRevision`.
    public static let baseRevision = MeetingMerger.initialRevision

    /// Revision of a stored row's annotation state.
    ///
    /// The stored `assets.meetingAudioRevision` is authoritative: writers bump
    /// it through `MeetingAudioRevision.bump` in the same save that changes the
    /// annotation state, so a run switch or an in-place correction edit moves
    /// it even when the correction *count* does not (review B3).
    ///
    /// Rows written before the field existed have no stored value. For those
    /// the old derived arithmetic is the best available guess: revision 1 at
    /// the enriched publish, plus one per stored correction op.
    public static func revision(for assets: TalkieObjectAssets?) -> Int {
        guard let assets else { return baseRevision }
        if let stored = assets.meetingAudioRevision { return stored }
        return baseRevision + (assets.speakerCorrections?.count ?? 0)
    }

    /// `.diarized` when the row carries speaker evidence: either the merge
    /// recorded which annotation run produced the turns, or the turns contain
    /// more than one distinct speaker. Otherwise `.transcript-only`, which the
    /// notes prompt uses to suppress speaker attribution.
    public static func status(
        turns: [MeetingSpeakerTurn],
        selectedAnnotationRunID: String?
    ) -> MeetingAudioPayload.Status {
        if selectedAnnotationRunID?.isEmpty == false { return .diarized }
        let distinct = Set(turns.map(\.speakerID))
        return distinct.count > 1 ? .diarized : .transcriptOnly
    }

    /// Speakers in first-appearance order, mirroring the merge's own ordering.
    public static func speakers(from turns: [MeetingSpeakerTurn]) -> [MeetingAudioPayload.Speaker] {
        var seen: Set<String> = []
        var speakers: [MeetingAudioPayload.Speaker] = []
        for turn in turns where seen.insert(turn.speakerID).inserted {
            speakers.append(MeetingAudioPayload.Speaker(id: turn.speakerID, label: turn.speakerLabel))
        }
        return speakers
    }

    /// Builds the payload from raw row parts.
    ///
    /// Returns nil when there is nothing to describe: no turns AND no
    /// transcript text. A meeting whose annotation branch never ran has no
    /// payload rather than an empty one, so callers can't produce notes from
    /// thin air.
    public static func payload(
        objectID: UUID,
        duration: TimeInterval,
        transcriptText: String?,
        assets: TalkieObjectAssets?,
        warnings: [String] = [],
        revisionOverride: Int? = nil
    ) -> MeetingAudioPayload? {
        let turns = assets?.speakerTurns ?? []
        let fallbackTranscript = transcriptText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !turns.isEmpty || !fallbackTranscript.isEmpty else { return nil }

        let transcript = turns.isEmpty
            ? fallbackTranscript
            : MeetingMerger.formatTranscript(turns)

        return MeetingAudioPayload(
            status: status(turns: turns, selectedAnnotationRunID: assets?.selectedAnnotationRunID),
            revision: revisionOverride ?? revision(for: assets),
            audio: MeetingAudioPayload.AudioRef(objectId: objectID, duration: duration),
            transcript: transcript,
            speakers: speakers(from: turns),
            turns: turns,
            pauses: assets?.pauses ?? [],
            warnings: warnings
        )
    }

    /// Builds the payload for a stored `.meeting` row. Feed-level warnings come
    /// from the capture outcome recorded in `metadataJSON`.
    public static func payload(for object: TalkieObject) -> MeetingAudioPayload? {
        payload(
            objectID: object.id,
            duration: object.duration,
            transcriptText: object.text,
            assets: object.assets,
            warnings: warnings(for: object)
        )
    }

    /// Warnings surfaced to a payload consumer: feed notes plus a degraded
    /// capture outcome, so generated notes can say the recording was partial.
    public static func warnings(for object: TalkieObject) -> [String] {
        guard let meeting = object.metadata?.meeting else { return [] }
        var warnings = meeting.feedNotes ?? []
        if let outcome = meeting.outcome, outcome != "completed" {
            warnings.append("capture outcome: \(outcome)")
        }
        if meeting.recovered == true {
            warnings.append("capture was recovered after an interruption")
        }
        return warnings
    }

    /// Payload as compact JSON, the form a workflow step or an LLM prompt sees.
    public static func json(for object: TalkieObject) -> String? {
        guard let payload = payload(for: object) else { return nil }
        return json(payload)
    }

    public static func json(_ payload: MeetingAudioPayload) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Revision contract

/// The one place that moves `assets.meetingAudioRevision`.
///
/// **Contract (TLK-039 review B3).** `meetingAudioRevision` is a monotonic
/// counter over a meeting's annotation state — its speaker turns, the annotation
/// run that produced them, and the corrections applied on top. Every writer that
/// changes any of those MUST call `bump(&assets)` in the same save (same
/// database transaction) that writes the change. There are exactly three such
/// writers:
///
/// 1. **Enriched publish** — the merge writes new `speakerTurns`.
/// 2. **Run selection** — `selectedAnnotationRunID` moves to a different run.
/// 3. **Correction application** — a correction op is added, edited, or removed.
///
/// A count-derived revision cannot express (2) or an in-place edit in (3), which
/// is why the counter is stored rather than computed. Consumers never write it;
/// they read `MeetingAudioPayloadBuilder.revision(for:)` and compare.
public enum MeetingAudioRevision {

    /// Revision the row currently carries (stored, or derived for legacy rows).
    public static func current(for assets: TalkieObjectAssets?) -> Int {
        MeetingAudioPayloadBuilder.revision(for: assets)
    }

    /// The value the next annotation-state change should stamp.
    ///
    /// A row that has never carried annotation state starts at `baseRevision`,
    /// matching `MeetingMerger.initialRevision`. A legacy row that already has
    /// turns or corrections steps past its derived value, so a consumer that
    /// recorded the derived revision still sees the change as newer.
    public static func next(for assets: TalkieObjectAssets?) -> Int {
        if let stored = assets?.meetingAudioRevision { return stored + 1 }
        let hasLegacyState = assets?.speakerTurns?.isEmpty == false
            || assets?.speakerCorrections?.isEmpty == false
        guard hasLegacyState else { return MeetingAudioPayloadBuilder.baseRevision }
        return MeetingAudioPayloadBuilder.revision(for: assets) + 1
    }

    /// Stamps the next revision onto `assets`. Call this in the same save as the
    /// annotation-state change it describes — never on its own.
    public static func bump(_ assets: inout TalkieObjectAssets) {
        assets.meetingAudioRevision = next(for: assets)
    }

    /// Non-mutating form for call sites that build assets functionally.
    public static func bumped(_ assets: TalkieObjectAssets?) -> TalkieObjectAssets {
        var updated = assets ?? TalkieObjectAssets()
        bump(&updated)
        return updated
    }
}

// MARK: - Notes runs and selection

/// Append-only run management for `assets.meetingNotesRuns`, plus the re-emit
/// rule. No function here ever mutates an existing run.
public enum MeetingNotesSelection {

    /// The run the UI shows: `selectedNotesRunID` when it resolves, otherwise
    /// the newest successful run, otherwise the newest run of any status.
    public static func selectedRun(in assets: TalkieObjectAssets?) -> MeetingNotesRun? {
        guard let runs = assets?.meetingNotesRuns, !runs.isEmpty else { return nil }
        if let id = assets?.selectedNotesRunID, let match = runs.first(where: { $0.id == id }) {
            return match
        }
        let succeeded = runs.filter { $0.status == "success" }
        let pool = succeeded.isEmpty ? runs : succeeded
        return pool.max(by: { $0.createdAt < $1.createdAt })
    }

    /// Re-emit rule: the selected notes run no longer describes the row's
    /// current annotation state. A row with no notes at all is NOT stale — it is
    /// simply ungenerated; callers distinguish the two.
    ///
    /// Two independent tests, because either can move without the other
    /// (review B3):
    /// - the annotation revision moved past the revision the run consumed;
    /// - the row's `selectedAnnotationRunID` is no longer the run the notes were
    ///   written from. A run switch can leave the revision looking equal (a
    ///   legacy derived revision, or a bump the run also recorded), and notes
    ///   from a superseded transcript must never read as current.
    public static func isStale(assets: TalkieObjectAssets?) -> Bool {
        guard let run = selectedRun(in: assets) else { return false }
        if run.status != "success" { return true }
        if run.sourceAnnotationRunID != assets?.selectedAnnotationRunID { return true }
        return MeetingAudioPayloadBuilder.revision(for: assets) > run.sourceRevision
    }

    /// True when the row can produce notes but has no usable notes run yet.
    ///
    /// The source test matches `MeetingAudioPayloadBuilder.payload`: speaker
    /// turns OR a non-empty transcript (TLK-039 review S2). A meeting whose
    /// diarization failed but whose baseline transcript landed can still be
    /// written up — the notes prompt just gets `.transcript-only` status and
    /// suppresses speaker attribution.
    public static func hasSource(assets: TalkieObjectAssets?,
                                 transcriptText: String? = nil) -> Bool {
        if assets?.speakerTurns?.isEmpty == false { return true }
        let text = transcriptText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !text.isEmpty
    }

    public static func needsGeneration(assets: TalkieObjectAssets?,
                                       transcriptText: String? = nil) -> Bool {
        guard hasSource(assets: assets, transcriptText: transcriptText) else { return false }
        guard selectedRun(in: assets) != nil else { return true }
        return isStale(assets: assets)
    }

    /// Appends a run and points the selection at it. Existing runs are carried
    /// through untouched — history is the audit trail for a re-emit.
    public static func appending(
        _ run: MeetingNotesRun,
        to assets: TalkieObjectAssets?
    ) -> TalkieObjectAssets {
        var updated = assets ?? TalkieObjectAssets()
        var runs = updated.meetingNotesRuns ?? []
        runs.append(run)
        updated.meetingNotesRuns = runs
        updated.selectedNotesRunID = run.id
        return updated
    }

    /// Appends a run that was produced from an annotation state the row has
    /// since moved past (review S1). The run is kept for audit — it is a real
    /// LLM call the user paid for — but the selection never moves to it, so
    /// notes written from a superseded transcript can't become the row's
    /// current notes. When the row had no selection at all, the fallback in
    /// `selectedRun` may still surface it; `isStale` then reports it stale,
    /// because its source no longer matches the row.
    public static func appendingSuperseded(
        _ run: MeetingNotesRun,
        to assets: TalkieObjectAssets?
    ) -> TalkieObjectAssets {
        var updated = assets ?? TalkieObjectAssets()
        var runs = updated.meetingNotesRuns ?? []
        runs.append(run)
        updated.meetingNotesRuns = runs
        return updated
    }

    /// Records a failed generation without hiding notes the user already has:
    /// the failure is appended for the audit trail, but the selection only
    /// moves to it when there is no successful run to fall back to.
    public static func appendingFailure(
        _ run: MeetingNotesRun,
        to assets: TalkieObjectAssets?
    ) -> TalkieObjectAssets {
        var updated = assets ?? TalkieObjectAssets()
        var runs = updated.meetingNotesRuns ?? []
        let hasSuccess = runs.contains { $0.status == "success" }
        runs.append(run)
        updated.meetingNotesRuns = runs
        if !hasSuccess { updated.selectedNotesRunID = run.id }
        return updated
    }
}
