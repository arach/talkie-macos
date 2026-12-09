//
//  MeetingNotesService.swift
//  Talkie
//
//  TLK-039 M5: turns a `.meeting` row's diarized speaker turns into structured
//  notes (summary / decisions / action items / markdown) via the app's LLM
//  provider registry.
//
//  Boundaries:
//  - The payload, prompt, parse, and markdown render are pure and live in
//    TalkieKit (`MeetingAudioPayloadBuilder`, `MeetingNotesComposer`). This
//    service is the I/O half: resolve a provider, make the call, persist.
//  - Notes live in `assets.meetingNotesRuns`. `TalkieObject.text` (the
//    transcript) and `TalkieObject.notes` (the user's scratchpad) are never
//    written here — only the AI-owned `summary` / `tasks` mirror fields, so
//    the library row shows what the meeting was about.
//  - Runs are append-only. A regeneration adds a run and moves
//    `selectedNotesRunID`; it never edits an existing run.
//
//  Trigger: `MeetingNotesService.onEnrichmentPublished(objectID:)` — one call
//  from MeetingIngestService after the enriched merge is saved (that file is
//  owned by another lane; the integrator wires the call).
//

import Foundation
import TalkieKit

private let log = Log(.workflow)

@MainActor
final class MeetingNotesService {

    static let shared = MeetingNotesService()

    private let repository = TalkieObjectRepository()

    /// Rows with a generation in flight, so a sweep-driven trigger and a user
    /// tapping "Regenerate" can't bill two calls for the same meeting.
    private var inFlight: Set<UUID> = []

    private init() {}

    // MARK: - Entry points

    /// The single hook the ingest path calls after `publishEnriched` succeeds.
    /// Fire-and-forget: notes generation must never block or fail ingest.
    nonisolated static func onEnrichmentPublished(objectID: UUID) {
        Task { @MainActor in
            await MeetingNotesService.shared.generateIfNeeded(objectID: objectID)
        }
    }

    /// Re-emit rule, read side: the selected annotation revision has moved past
    /// the revision the selected notes run consumed (or that run failed).
    nonisolated func notesAreStale(_ object: TalkieObject) -> Bool {
        MeetingNotesSelection.isStale(assets: object.assets)
    }

    /// The run the detail view should render.
    nonisolated func selectedRun(_ object: TalkieObject) -> MeetingNotesRun? {
        MeetingNotesSelection.selectedRun(in: object.assets)
    }

    /// True while this row is generating, so the UI can show progress.
    func isGenerating(_ objectID: UUID) -> Bool {
        inFlight.contains(objectID)
    }

    /// Generates only when the row has something to write from — speaker turns
    /// or a baseline transcript (review S2) — and either has no usable notes or
    /// its notes are stale. Safe to call repeatedly.
    func generateIfNeeded(objectID: UUID) async {
        guard let object = await fetch(objectID) else { return }
        await generateIfNeeded(object)
    }

    func generateIfNeeded(_ object: TalkieObject) async {
        guard object.type == .meeting else { return }
        guard MeetingNotesSelection.needsGeneration(assets: object.assets,
                                                    transcriptText: object.text) else {
            log.debug("Meeting notes already current", detail: object.id.uuidString)
            return
        }
        await generate(object)
    }

    /// User-initiated "Regenerate notes". Always appends a new run, even when
    /// the current notes are fresh.
    func regenerate(objectID: UUID) async {
        guard let object = await fetch(objectID), object.type == .meeting else { return }
        await generate(object)
    }

    // MARK: - Generation

    /// The annotation state a generation was started from. Persistence
    /// compares this against the row as it is at write time: the LLM call is
    /// long enough that a run switch or a correction can land meanwhile, and
    /// notes written from the old transcript must not become the selected
    /// notes (review S1).
    private struct NotesSource: Equatable {
        var annotationRunID: String?
        var revision: Int
    }

    /// Runs one generation, then — only if the row's source moved underneath it
    /// — one fresh pass against the new source. `allowRetry` is false on that
    /// second pass, so a row whose source keeps moving can never loop.
    private func generate(_ object: TalkieObject, allowRetry: Bool = true) async {
        let sourceChanged = await performGeneration(object)
        guard sourceChanged, allowRetry else { return }
        guard let current = await fetch(object.id) else { return }
        guard MeetingNotesSelection.needsGeneration(assets: current.assets,
                                                    transcriptText: current.text) else { return }
        log.info("Meeting notes regenerating against the newer annotation source",
                 detail: current.id.uuidString)
        await generate(current, allowRetry: false)
    }

    /// Returns true when the row's annotation source changed while the LLM call
    /// was in flight, so the result was appended for audit but not selected.
    private func performGeneration(_ object: TalkieObject) async -> Bool {
        guard !inFlight.contains(object.id) else {
            log.debug("Meeting notes already generating", detail: object.id.uuidString)
            return false
        }

        guard let payload = MeetingAudioPayloadBuilder.payload(for: object) else {
            log.warning("Meeting notes skipped: no turns or transcript",
                        detail: object.id.uuidString)
            return false
        }

        inFlight.insert(object.id)
        defer { inFlight.remove(object.id) }

        let sourceRevision = payload.revision
        let sourceAnnotationRunID = object.assets?.selectedAnnotationRunID
        let source = NotesSource(annotationRunID: sourceAnnotationRunID, revision: sourceRevision)
        let (systemPrompt, userPrompt) = MeetingNotesComposer.prompt(
            payload: payload,
            title: object.title
        )

        guard let resolved = await LLMProviderRegistry.shared.resolveProviderAndModel() else {
            await persistFailure(
                objectID: object.id,
                provider: "none",
                model: nil,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                source: source,
                latencyMs: nil,
                error: "No LLM provider is configured or available."
            )
            return false
        }

        var options = GenerationOptions(
            temperature: 0.2,
            topP: 0.9,
            maxTokens: 4096,
            systemPrompt: systemPrompt
        )
        options.jsonMode = true

        let startedAt = CFAbsoluteTimeGetCurrent()
        let reply: String
        do {
            reply = try await resolved.provider.generate(
                prompt: userPrompt,
                model: resolved.modelId,
                options: options
            )
        } catch {
            let latencyMs = Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000)
            await persistFailure(
                objectID: object.id,
                provider: resolved.provider.id,
                model: resolved.modelId,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                source: source,
                latencyMs: latencyMs,
                error: "\(error)"
            )
            return false
        }
        let latencyMs = Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000)

        let draft: MeetingNotesDraft
        do {
            // Parsing is bound to the payload: its speaker labels are the only
            // owners that survive, and a transcript-only payload forces every
            // owner to nil (review S4).
            draft = try MeetingNotesComposer.parseDraft(reply, payload: payload)
        } catch {
            await persistFailure(
                objectID: object.id,
                provider: resolved.provider.id,
                model: resolved.modelId,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                response: reply,
                source: source,
                latencyMs: latencyMs,
                error: "Model reply was not usable meeting notes: \(error)"
            )
            return false
        }

        let run = MeetingNotesComposer.run(
            from: draft,
            title: object.title,
            provider: resolved.provider.id,
            model: resolved.modelId,
            sourceAnnotationRunID: sourceAnnotationRunID,
            sourceRevision: sourceRevision
        )
        let call = serviceCall(
            provider: resolved.provider.id,
            model: resolved.modelId,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            response: reply,
            latencyMs: latencyMs,
            status: "success",
            error: nil
        )

        let sourceChanged = await persist(
            run: run,
            call: call,
            objectID: object.id,
            source: source,
            mirrorDisplayFields: true
        )
        log.info("Meeting notes generated",
                 detail: "\(object.id.uuidString) rev=\(sourceRevision) provider=\(resolved.provider.id) \(latencyMs)ms")

        // The themes this run produced are what the tape groups by, and the
        // digest is where they live. Rebuild it here rather than leaving it to
        // the sweep: reconcile only recomputes when the schema, segmentation
        // or audio revision moved, and a notes run moves none of those — so a
        // digest built before the run would stay ungrouped indefinitely.
        if !sourceChanged, let fresh = await fetch(object.id) {
            await MeetingDigestService.shared.refreshDigest(for: fresh)
        }
        return sourceChanged
    }

    // MARK: - Persistence

    /// Re-reads the row before writing: the generation call is long enough that
    /// another lane (ingest, a correction) may have touched the row meanwhile.
    ///
    /// Compare-and-swap against `source` (review S1). Fetch and save are two
    /// repository calls, not one transaction, so the row's annotation state is
    /// re-read here and checked against the state the generation consumed. On a
    /// mismatch the run is appended for audit but the selection does not move to
    /// it and nothing is mirrored onto the row's display fields — those would
    /// describe a transcript the row no longer has.
    ///
    /// Returns true when the source had moved.
    @discardableResult
    private func persist(
        run: MeetingNotesRun,
        call: ServiceCallRecord,
        objectID: UUID,
        source: NotesSource,
        mirrorDisplayFields: Bool
    ) async -> Bool {
        guard var object = await fetch(objectID) else {
            log.warning("Meeting notes discarded: row disappeared", detail: objectID.uuidString)
            return false
        }

        let current = NotesSource(
            annotationRunID: object.assets?.selectedAnnotationRunID,
            revision: MeetingAudioPayloadBuilder.revision(for: object.assets)
        )
        let sourceChanged = current != source
        if sourceChanged {
            log.warning(
                "Meeting notes source changed during generation; run kept for audit but not selected",
                detail: "\(objectID.uuidString) from=\(source.annotationRunID ?? "nil")/rev\(source.revision) "
                    + "to=\(current.annotationRunID ?? "nil")/rev\(current.revision)"
            )
        }

        let assets: TalkieObjectAssets
        if sourceChanged {
            assets = MeetingNotesSelection.appendingSuperseded(run, to: object.assets)
        } else if run.status == "success" {
            assets = MeetingNotesSelection.appending(run, to: object.assets)
        } else {
            assets = MeetingNotesSelection.appendingFailure(run, to: object.assets)
        }
        // The encode is the one step that can take the row backwards. This
        // used to assign `assets.toJSON()` straight onto the column, so a nil
        // cleared every asset the row had — speaker turns, pauses, and the
        // notes runs this very call is trying to append. Bail instead: the new
        // run is lost and can be regenerated, but nothing already stored is.
        guard let assetsJSON = assets.toJSON() else {
            log.error("Meeting notes discarded: assets failed to encode",
                      detail: objectID.uuidString)
            ToastService.shared.showError("Meeting notes could not be saved — nothing was changed.")
            return sourceChanged
        }
        object.assetsJSON = assetsJSON

        var metadata = object.metadata ?? RecordingMetadata()
        metadata.serviceCalls = (metadata.serviceCalls ?? []) + [call]
        // Same rule: only overwrite when the encode produced something. A nil
        // here would drop the capture provenance the ingest sweep wrote.
        if let metadataJSON = metadata.toJSON() {
            object.metadataJSON = metadataJSON
        } else {
            log.error("Meeting notes: service-call metadata failed to encode",
                      detail: objectID.uuidString)
        }

        // Canonical-adjacent mirror only. `text` (transcript) and `notes`
        // (user scratchpad) stay untouched; these two are the AI-owned fields
        // the library and detail masthead already render.
        if mirrorDisplayFields && !sourceChanged {
            if let summary = run.summary, !summary.isEmpty {
                object.summary = summary
            }
            if let items = run.actionItems, !items.isEmpty {
                object.tasks = items.map { item in
                    if let owner = item.owner, !owner.isEmpty {
                        return "- \(item.text) (\(owner))"
                    }
                    return "- \(item.text)"
                }.joined(separator: "\n")
            }
        }

        object.lastModified = Date()

        do {
            try await repository.saveRecording(object)
        } catch {
            // Swallowing this cost a billed generation and left the user
            // looking at notes that were never written. Say it out loud.
            log.error("Meeting notes save failed", detail: "\(objectID.uuidString): \(error)")
            ToastService.shared.showError("Meeting notes could not be saved. Try Regenerate.")
        }
        return sourceChanged
    }

    private func persistFailure(
        objectID: UUID,
        provider: String,
        model: String?,
        systemPrompt: String,
        userPrompt: String,
        response: String? = nil,
        source: NotesSource,
        latencyMs: Int?,
        error: String
    ) async {
        log.error("Meeting notes generation failed", detail: "\(objectID.uuidString): \(error)")
        let run = MeetingNotesComposer.failedRun(
            provider: provider,
            model: model,
            sourceAnnotationRunID: source.annotationRunID,
            sourceRevision: source.revision,
            error: error
        )
        let call = serviceCall(
            provider: provider,
            model: model,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            response: response,
            latencyMs: latencyMs,
            status: "error",
            error: error
        )
        await persist(run: run, call: call, objectID: objectID,
                      source: source, mirrorDisplayFields: false)
    }

    /// Providers return a bare string — no usage block — so token counts are
    /// left nil rather than estimated. Latency is measured by this service.
    private func serviceCall(
        provider: String,
        model: String?,
        systemPrompt: String,
        userPrompt: String,
        response: String?,
        latencyMs: Int?,
        status: String,
        error: String?
    ) -> ServiceCallRecord {
        ServiceCallRecord(
            kind: "llm",
            provider: provider,
            model: model,
            endpoint: "chat/completions",
            messages: [
                ServiceCallMessage(role: "system", content: systemPrompt),
                ServiceCallMessage(role: "user", content: userPrompt)
            ],
            response: response,
            latencyMs: latencyMs,
            status: status,
            error: error
        )
    }

    private func fetch(_ objectID: UUID) async -> TalkieObject? {
        do {
            return try await repository.fetchRecording(id: objectID)
        } catch {
            log.error("Meeting notes fetch failed", detail: "\(objectID.uuidString): \(error)")
            return nil
        }
    }
}
