// TLK-039 (Durability ladder, layer 3): the reconciliation matrix.
//
// The manifest, the DB row, the sidecar, and the canonical audio file cannot
// commit atomically together, so recovery enumerates the mismatch states
// explicitly and resolves each with an idempotent action keyed by the shared
// UUID. The manifest is the source of truth for capture; the DB is the source
// of truth for pipeline state.
//
// This type decides; it never executes. Actions come back typed so the caller
// (TalkieAgent's launch sweep) can apply them in one place, log them, and
// re-run the whole plan afterwards to prove it converged.

import Foundation

private let log = Log(.audio)

/// How the reconciler asks the database about a session, without depending on
/// the database. Implementations are cheap keyed lookups.
public protocol MeetingObjectProbe: Sendable {
    /// Is there a `TalkieObject` row for this session?
    func hasObjectRow(_ sessionID: UUID) -> Bool
    /// Does that row point at a canonical audio file?
    func objectHasAudioFilename(_ sessionID: UUID) -> Bool
    /// Does `Audio/<uuid>.m4a` exist on disk?
    func canonicalAudioExists(_ sessionID: UUID) -> Bool
}

/// An idempotent repair. Applying the same action twice must be a no-op.
public enum ReconciliationAction: Sendable, Equatable {
    /// Committed segment files the manifest never recorded — the crash landed
    /// between the parent-directory sync and the manifest rewrite. The proposed
    /// records carry re-derived host-time ranges (see `MeetingReconciler`).
    case adoptSegments(sessionID: UUID, segments: [MeetingCommittedSegment])
    /// `.partial` files: the writer died mid-segment. Not committed audio;
    /// retained as `.problem` per the TLK-032 rule.
    case quarantinePartials(sessionID: UUID, files: [URL])
    /// The lock file outlived its owner.
    case releaseStaleLease(sessionID: UUID, ownerPID: Int32)
    /// Manifest without row → create the row.
    case createRow(sessionID: UUID, outcome: MeetingCaptureOutcome, recoveredDuration: TimeInterval)
    /// Row without a durable manifest → nothing was ever captured.
    case markDiscardedEmpty(sessionID: UUID, reason: String)
    /// Committed segments exist but the session never finished: finalize them
    /// and stamp the capture outcome.
    case finalizeRecovered(sessionID: UUID, outcome: MeetingCaptureOutcome, recoveredDuration: TimeInterval)
    /// Per-feed tracks exist but the playback canonical was never promoted.
    case rerunPromotion(sessionID: UUID)
    /// Canonical present but `audioFilename` unset.
    case setAudioFilename(sessionID: UUID, filename: String)
    /// Node output is durable on disk but the graph never advanced.
    case recommitNode(sessionID: UUID, node: MeetingProcessingNode, state: MeetingNodeState)
}

public struct MeetingReconciliationPlan: Sendable, Equatable {
    public var sessionID: UUID
    /// True when a live lease holds the session: recovery must keep its hands off.
    public var isSessionLive: Bool
    public var actions: [ReconciliationAction]
    public var notes: [String]

    public var isClean: Bool { actions.isEmpty }
}

public struct MeetingReconciliationInput: Sendable {
    public var layout: MeetingStorageLayout
    public var manifest: MeetingManifest?
    public var lease: MeetingSessionLease?
    public var artifacts: MeetingSessionArtifacts
    public var processingRun: MeetingProcessingRun?
    /// Feeds whose annotation output is already durable in the `.tk` sidecar.
    public var sidecarAnnotationFeeds: Set<MeetingFeedRole>
    public var now: Date
    public var isProcessRunning: @Sendable (Int32) -> Bool

    public init(layout: MeetingStorageLayout,
                manifest: MeetingManifest?,
                lease: MeetingSessionLease? = nil,
                artifacts: MeetingSessionArtifacts,
                processingRun: MeetingProcessingRun? = nil,
                sidecarAnnotationFeeds: Set<MeetingFeedRole> = [],
                now: Date = Date(),
                isProcessRunning: @escaping @Sendable (Int32) -> Bool = { MeetingSessionLock.processExists($0) }) {
        self.layout = layout
        self.manifest = manifest
        self.lease = lease
        self.artifacts = artifacts
        self.processingRun = processingRun
        self.sidecarAnnotationFeeds = sidecarAnnotationFeeds
        self.now = now
        self.isProcessRunning = isProcessRunning
    }

    /// Read everything the reconciler needs off disk. Tolerant: a manifest that
    /// cannot be decoded at all is treated as absent, with the artifacts still
    /// telling us whether there is audio to save.
    public static func read(layout: MeetingStorageLayout,
                            processingRun: MeetingProcessingRun? = nil,
                            sidecarAnnotationFeeds: Set<MeetingFeedRole> = [],
                            now: Date = Date()) -> MeetingReconciliationInput {
        let store = MeetingManifestStore(layout: layout)
        var manifest: MeetingManifest?
        do {
            manifest = try store.load()
        } catch {
            log.error("Meeting manifest is unrecoverable", detail: "\(layout.sessionID): \(error)")
            manifest = nil
        }
        return MeetingReconciliationInput(
            layout: layout,
            manifest: manifest,
            lease: MeetingSessionLock.read(at: layout.lockURL),
            artifacts: MeetingSessionArtifacts.scan(layout: layout),
            processingRun: processingRun,
            sidecarAnnotationFeeds: sidecarAnnotationFeeds,
            now: now
        )
    }
}

public struct MeetingReconciler: Sendable {
    private let probe: MeetingObjectProbe

    public init(probe: MeetingObjectProbe) {
        self.probe = probe
    }

    public static func canonicalAudioFilename(for sessionID: UUID) -> String {
        "\(sessionID.uuidString).m4a"
    }

    public func plan(_ input: MeetingReconciliationInput) -> MeetingReconciliationPlan {
        let sessionID = input.layout.sessionID
        var actions: [ReconciliationAction] = []
        var notes: [String] = []

        // ── The session may still be running ─────────────────────────────────
        if let lease = input.lease,
           MeetingSessionLock.isAlive(lease, now: input.now, isProcessRunning: input.isProcessRunning) {
            return MeetingReconciliationPlan(
                sessionID: sessionID,
                isSessionLive: true,
                actions: [],
                notes: ["session held by live owner pid \(lease.ownerPID) (\(lease.ownerBundleID))"])
        }
        if let lease = input.lease {
            notes.append("lease is dead (pid \(lease.ownerPID), heartbeat \(Int(input.now.timeIntervalSince(lease.heartbeatAt)))s old)")
            actions.append(.releaseStaleLease(sessionID: sessionID, ownerPID: lease.ownerPID))
        }

        // ── Capture-side mismatches ──────────────────────────────────────────
        let adopted = adoptableSegments(manifest: input.manifest, artifacts: input.artifacts)
        if !adopted.isEmpty {
            notes.append("\(adopted.count) committed segment(s) are on disk but absent from the manifest")
            actions.append(.adoptSegments(sessionID: sessionID, segments: adopted))
        }
        if !input.artifacts.partialSegments.isEmpty {
            let files = input.artifacts.partialSegments.map(\.url)
            notes.append("\(files.count) uncommitted .partial file(s) from an interrupted segment")
            actions.append(.quarantinePartials(sessionID: sessionID, files: files))
        }

        let segments = (input.manifest?.segments ?? []) + adopted
        let recoverableFrames = segments.reduce(0) { $0 + $1.frameCount }
        let hasRecoverableAudio = recoverableFrames > 0
        let duration = recoveredDuration(of: segments)
        let hasRow = probe.hasObjectRow(sessionID)
        let state = input.manifest?.state ?? (hasRecoverableAudio ? .recording : .discarded)

        // Row without a durable manifest → nothing was ever captured.
        guard hasRecoverableAudio else {
            if hasRow {
                let reason = input.manifest == nil
                    ? "no manifest and no committed segments"
                    : "manifest holds no committed segments"
                notes.append("nothing to recover: \(reason)")
                actions.append(.markDiscardedEmpty(sessionID: sessionID, reason: reason))
            } else {
                notes.append("nothing to recover and no row to clean up")
            }
            return MeetingReconciliationPlan(sessionID: sessionID, isSessionLive: false,
                                             actions: actions, notes: notes)
        }

        if state == .discarded {
            notes.append("session was discarded by the user; \(segments.count) segment file(s) remain for retention cleanup")
            return MeetingReconciliationPlan(sessionID: sessionID, isSessionLive: false,
                                             actions: actions, notes: notes)
        }

        let outcome = captureOutcome(for: state)

        // Manifest without row → create row.
        if !hasRow {
            notes.append("manifest has \(segments.count) committed segment(s) but no TalkieObject row")
            actions.append(.createRow(sessionID: sessionID, outcome: outcome, recoveredDuration: duration))
        }

        // ── Finalize / promotion mismatches ──────────────────────────────────
        let feedsWithAudio = Set(segments.filter { $0.frameCount > 0 }.map(\.feed))
        let tracksComplete = !feedsWithAudio.isEmpty
            && feedsWithAudio.isSubset(of: input.artifacts.finalizedTracks)
        let canonicalExists = probe.canonicalAudioExists(sessionID)

        if !tracksComplete {
            actions.append(.finalizeRecovered(sessionID: sessionID, outcome: outcome,
                                              recoveredDuration: duration))
        } else if !adopted.isEmpty {
            notes.append("tracks predate the adopted segments; finalize must re-run")
            actions.append(.finalizeRecovered(sessionID: sessionID, outcome: outcome,
                                              recoveredDuration: duration))
        } else if !canonicalExists {
            // Tracks are complete; only the playback canonical is missing.
            notes.append("per-feed tracks are complete but the playback canonical was never promoted")
            actions.append(.rerunPromotion(sessionID: sessionID))
        } else if state != .finalized {
            notes.append("artifacts are complete but the manifest still reads \(state.rawValue)")
            actions.append(.finalizeRecovered(sessionID: sessionID, outcome: outcome,
                                              recoveredDuration: duration))
        }

        // Canonical present but `audioFilename` unset.
        if canonicalExists && !probe.objectHasAudioFilename(sessionID) {
            actions.append(.setAudioFilename(sessionID: sessionID,
                                             filename: Self.canonicalAudioFilename(for: sessionID)))
        }

        // ── Pipeline-graph mismatches ────────────────────────────────────────
        if let run = input.processingRun {
            if tracksComplete, shouldAdvance(run, node: .finalize) {
                notes.append("finalize output is durable but the graph never advanced")
                actions.append(.recommitNode(sessionID: sessionID, node: .finalize, state: .done))
            }
            if !input.sidecarAnnotationFeeds.isEmpty,
               feedsWithAudio.isSubset(of: input.sidecarAnnotationFeeds),
               shouldAdvance(run, node: .annotate) {
                notes.append("annotation runs are in the sidecar but the graph never advanced")
                actions.append(.recommitNode(sessionID: sessionID, node: .annotate, state: .done))
            }
            // Provider submission is honestly at-least-once: a child that was
            // submitted without a persisted request id may already have been
            // billed. Surfaced, never auto-resubmitted from here.
            for job in run.annotationJobs where job.state == .running && job.providerRequestID == nil {
                notes.append("annotation child for \(job.feed.rawValue) has no provider request id; treat as possibly-billed and re-submit at most once")
            }
        }

        return MeetingReconciliationPlan(sessionID: sessionID, isSessionLive: false,
                                         actions: actions, notes: notes)
    }

    // MARK: - Pieces

    private func captureOutcome(for state: MeetingSessionState) -> MeetingCaptureOutcome {
        switch state {
        case .recording, .paused:
            // The owner died while capture was live.
            return .interrupted
        case .finalizing, .finalized:
            // Capture had already stopped cleanly; only post-processing was lost.
            return .completed
        case .discarded:
            return .discarded
        }
    }

    /// Committed files on disk that the manifest does not list. Host times are
    /// re-derived by chaining from the previous known segment, because the range
    /// only ever existed in the writer's memory. Frame counts come from the WAV
    /// header and are exact.
    private func adoptableSegments(manifest: MeetingManifest?,
                                   artifacts: MeetingSessionArtifacts) -> [MeetingCommittedSegment] {
        var adopted: [MeetingCommittedSegment] = []
        for feed in MeetingFeedRole.allCases {
            let known = manifest?.segments(for: feed) ?? []
            let knownFilenames = Set(known.map(\.filename))
            let orphans = artifacts.committedSegments(for: feed)
                .filter { !knownFilenames.contains($0.filename) && $0.frameCount > 0 }
            guard !orphans.isEmpty else { continue }

            var chain = known
            let defaultRunID = manifest?.clockRuns.first(where: { $0.feed == feed })?.id ?? 0
            for orphan in orphans {
                let predecessor = chain.filter { $0.index < orphan.index }.max(by: { $0.index < $1.index })
                let start = predecessor?.lastHostSeconds ?? manifest?.epochHostSeconds ?? 0
                let sampleRate = orphan.sampleRate > 0 ? orphan.sampleRate : MeetingWAVFormat.canonical.sampleRate
                let segment = MeetingCommittedSegment(
                    feed: feed,
                    index: orphan.index,
                    filename: orphan.filename,
                    frameCount: orphan.frameCount,
                    byteCount: orphan.byteCount,
                    clockRunID: predecessor?.clockRunID ?? defaultRunID,
                    firstHostSeconds: start,
                    lastHostSeconds: start + TimeInterval(orphan.frameCount) / sampleRate
                )
                adopted.append(segment)
                chain.append(segment)
                chain.sort { $0.index < $1.index }
            }
        }
        return adopted
    }

    /// Longest feed, measured both by host-time span and by sample count; the
    /// larger wins so a feed with measured gaps is not under-reported.
    private func recoveredDuration(of segments: [MeetingCommittedSegment]) -> TimeInterval {
        var longest: TimeInterval = 0
        for feed in MeetingFeedRole.allCases {
            let feedSegments = segments.filter { $0.feed == feed }
            guard !feedSegments.isEmpty else { continue }
            let first = feedSegments.map(\.firstHostSeconds).min() ?? 0
            let last = feedSegments.map(\.lastHostSeconds).max() ?? 0
            let frames = feedSegments.reduce(0) { $0 + $1.frameCount }
            let sampled = TimeInterval(frames) / MeetingWAVFormat.canonical.sampleRate
            longest = max(longest, max(max(0, last - first), sampled))
        }
        return longest
    }

    private func shouldAdvance(_ run: MeetingProcessingRun, node: MeetingProcessingNode) -> Bool {
        let state = run.nodeStates[node] ?? .pending
        return state != .done && state != .skipped
    }
}
