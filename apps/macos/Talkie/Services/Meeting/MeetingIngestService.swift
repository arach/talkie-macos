import CryptoKit
import Foundation
import TalkieKit

private let log = Log(.audio)

/// TLK-039: turns finalized meeting captures into `.meeting` TalkieObjects and
/// runs the annotation branch. Capture and finalize happen in TalkieAgent;
/// this service runs in Talkie because the app holds provider credentials
/// (Agent-side Keychain access group is a follow-up). It is idempotent and
/// sweep-driven: manifest state on disk is the capture truth, the DB row and
/// its assets are what this service owes the library.
final class MeetingIngestService: @unchecked Sendable {

    static let shared = MeetingIngestService()

    private let repository = TalkieObjectRepository()
    private let sweepQueue = DispatchQueue(label: "to.talkie.meeting.ingest")
    private var timer: DispatchSourceTimer?
    private var sweeping = false
    private let stateLock = NSLock()
    private let annotationRetryPolicy = RetryBackoffPolicy(
        initialDelay: 30,
        maximumDelay: 60 * 60,
        jitterFraction: 0.2
    )

    private struct AnnotationWorkState: Codable {
        static let schemaVersion = 1

        var version = schemaVersion
        var fingerprint: String
        var remoteMixResult: AnnotationResult?
        var localMicResult: AnnotationResult?
        var failureCount = 0
        var nextEligibleAt: Date?
        var dormantReason: RetryBackoffPolicy.DormantReason?
        var lastHTTPStatus: Int?

        func result(for feed: MeetingFeedRole) -> AnnotationResult? {
            switch feed {
            case .remoteMix: return remoteMixResult
            case .localMic: return localMicResult
            }
        }

        mutating func setResult(_ result: AnnotationResult, for feed: MeetingFeedRole) {
            switch feed {
            case .remoteMix: remoteMixResult = result
            case .localMic: localMicResult = result
            }
        }
    }

    private enum AnnotationWorkError: Error {
        case resultPending(MeetingFeedRole)
        case noResults
    }

    static var meetingRecordingsDirectory: URL {
        TalkieEnvironment.current.appSupportDirectory
            .appendingPathComponent("MeetingRecordings", isDirectory: true)
    }

    /// Test/acceptance override: when set, the baseline row is published and
    /// the cloud annotation branch is skipped. The meeting-sim's `--offline`
    /// mode sets it with `defaults write` to prove that a meeting lands in the
    /// library with audio and duration when no provider is reachable — the
    /// baseline must never depend on the cloud.
    static let disableAnnotationDefaultsKey = "meeting.ingest.disableAnnotation"

    private var annotationDisabled: Bool {
        TalkieSharedSettings.bool(forKey: Self.disableAnnotationDefaultsKey)
            || UserDefaults.standard.bool(forKey: Self.disableAnnotationDefaultsKey)
    }

    /// Sweep on start and every 30 s. The interval is a poll fallback: a
    /// finalized meeting appears in the library within one interval.
    func start() {
        let timer = DispatchSource.makeTimerSource(queue: sweepQueue)
        timer.schedule(deadline: .now() + 5, repeating: 30)
        timer.setEventHandler { [weak self] in
            Task { await self?.sweep() }
        }
        timer.resume()
        self.timer = timer
    }

    func sweep() async {
        let canSweep = stateLock.withLock {
            guard !sweeping else { return false }
            sweeping = true
            return true
        }
        guard canSweep else { return }
        defer { stateLock.withLock { sweeping = false } }
        // MeetingRecordings is shared with the real library; adopting it
        // would pour real meetings into the sandbox database.
        #if DEBUG
        guard !SettingsManager.isSandboxMode else { return }
        #endif

        let root = Self.meetingRecordingsDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil) else { return }

        for entry in entries {
            guard let sessionID = UUID(uuidString: entry.lastPathComponent) else { continue }
            await ingest(sessionID: sessionID, root: root)
        }

        // Digest stage, sweep-level: retries digests the seam below could not
        // compute (server down at merge time), backfills meetings enriched
        // before the digest existed, and recomputes after a schema bump.
        await MeetingDigestService.shared.reconcile()
    }

    private func ingest(sessionID: UUID, root: URL) async {
        let layout = MeetingStorageLayout(sessionID: sessionID, meetingRecordingsDirectory: root)
        guard let manifest = try? MeetingManifestStore(layout: layout).load() else { return }
        var annotationState: AnnotationWorkState?

        switch manifest.state {
        case .finalized:
            break
        case .recording, .paused, .finalizing:
            // Live or crashed capture: the Agent owns recovery. Only adopt when
            // the lease is dead AND the Agent has had a chance; skip for now.
            return
        case .discarded:
            return
        }

        do {
            // 1. Baseline row: the meeting exists as soon as capture finalized.
            //    This step is deliberately cloud-free — audio, duration and
            //    capture provenance land in the library whether or not any
            //    annotation provider is reachable.
            var object: TalkieObject
            if let existing = try await repository.fetchRecording(id: sessionID) {
                object = existing
                var baselineChanged = try MeetingCapturedObject.copyUserNotes(from: manifest, to: &object)
                if try MeetingCapturedObject.copyCaptureInfo(from: manifest, to: &object) {
                    baselineChanged = true
                }
                if baselineChanged {
                    object.lastModified = Date()
                    try await repository.saveRecording(object)
                }
            } else {
                object = try MeetingCapturedObject.make(from: manifest)
                try await repository.saveRecording(object)
                log.info("Meeting ingested as baseline object",
                         detail: "\(sessionID.uuidString) outcome=\(manifest.captureOutcome?.rawValue ?? "unknown")")
            }

            // 2. Annotation branch (idempotent: skip when turns already exist).
            if object.assets?.speakerTurns?.isEmpty == false {
                Self.clearAnnotationState(for: layout)
                return
            }
            if annotationDisabled {
                Self.clearAnnotationState(for: layout)
                log.info("Meeting annotation disabled by \(Self.disableAnnotationDefaultsKey)",
                         detail: sessionID.uuidString)
                return
            }
            let providerKind = MeetingAnnotationSettings.providerKind()
            let diarizeMic = MeetingAnnotationSettings.diarizeMic()
            guard let apiKey = APIKeyStore.shared.get(providerId: providerKind.apiKeyProviderID) else {
                log.warning("Meeting annotation skipped: no \(providerKind.displayName) key", detail: sessionID.uuidString)
                return
            }
            let systemTrack = layout.trackURL(for: .remoteMix)
            let micTrack = layout.trackURL(for: .localMic)
            let provider = AnnotationProviderFactory.make(kind: providerKind, apiKey: apiKey)
            let fingerprint = Self.annotationWorkFingerprint(
                sessionID: sessionID,
                providerKind: providerKind,
                apiKey: apiKey,
                diarizeMic: diarizeMic,
                tracks: [systemTrack, micTrack]
            )
            var state = Self.loadAnnotationState(for: layout, fingerprint: fingerprint)
            annotationState = state

            if state.dormantReason != nil { return }
            if let nextEligibleAt = state.nextEligibleAt, nextEligibleAt > Date() { return }

            var wordsByFeed: [MeetingFeedRole: [MeetingAnnotatedWord]] = [:]
            for (track, feed, diarize) in [(systemTrack, MeetingFeedRole.remoteMix, true),
                                           (micTrack, MeetingFeedRole.localMic, diarizeMic)] {
                guard FileManager.default.fileExists(atPath: track.path) else { continue }
                if let cached = state.result(for: feed) {
                    wordsByFeed[feed] = cached.words
                    continue
                }

                let job = try await provider.submit(AnnotationRequest(
                    trackURL: track, feed: feed, diarize: diarize,
                    tagAudioEvents: provider.capabilities.supportsAudioEvents))
                guard let result = try await provider.result(for: job) else {
                    throw AnnotationWorkError.resultPending(feed)
                }

                wordsByFeed[feed] = result.words
                state.setResult(result, for: feed)
                state.failureCount = 0
                state.nextEligibleAt = nil
                state.dormantReason = nil
                state.lastHTTPStatus = nil
                annotationState = state
                try Self.saveAnnotationState(state, for: layout)
            }
            guard !wordsByFeed.isEmpty else {
                throw AnnotationWorkError.noResults
            }

            // 3. Merge and publish enriched.
            let warnings = manifest.events.map { "\($0.kind.rawValue): \($0.detail)" }
            let output = MeetingMerger(diarizeMic: diarizeMic).merge(MeetingMergeInput(
                sessionID: sessionID,
                duration: object.duration,
                wordsByFeed: wordsByFeed,
                pauses: manifest.pauses,
                warnings: warnings,
                status: .diarized
            ))

            var assets = object.assets ?? TalkieObjectAssets()
            assets.speakerTurns = output.turns
            assets.audioEvents = output.words.filter { $0.kind == .audioEvent }
            assets.pauses = manifest.pauses
            // The annotation state changed, so the revision moves in the same
            // save that writes it (see MeetingAudioRevision's contract). Notes
            // and workflow consumers compare against this value to decide
            // whether their output still describes this transcript.
            MeetingAudioRevision.bump(&assets)
            object.assetsJSON = assets.toJSON()
            object.text = output.transcriptText
            object.transcriptionStatus = .success
            object.transcriptionModel = providerKind.runProviderID
            object.lastModified = Date()
            try await repository.saveRecording(object)
            Self.clearAnnotationState(for: layout)
            annotationState = nil
            MeetingNotesService.onEnrichmentPublished(objectID: sessionID)
            log.info("Meeting enriched with speaker turns", detail: "\(sessionID.uuidString) turns=\(output.turns.count)")

            // 4. Digest stage: `merge` is where turns become final, so this is
            //    the seam. Pre-cooks the structure the tape draws from and the
            //    user's sibling .json; a failure here is non-fatal — the sweep
            //    reconcile retries until the server answers.
            await MeetingDigestService.shared.refreshDigest(for: object)
        } catch {
            if var annotationState {
                persistAnnotationFailure(
                    error,
                    state: &annotationState,
                    layout: layout,
                    sessionID: sessionID
                )
            }
            log.error("Meeting ingest failed", detail: "\(sessionID.uuidString): \(error)")
        }
    }

    // MARK: - Annotation work durability

    private static func annotationStateURL(for layout: MeetingStorageLayout) -> URL {
        layout.root.appending(path: "annotation-work-state.json")
    }

    private static func loadAnnotationState(
        for layout: MeetingStorageLayout,
        fingerprint: String
    ) -> AnnotationWorkState {
        let url = annotationStateURL(for: layout)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(AnnotationWorkState.self, from: data),
              decoded.version == AnnotationWorkState.schemaVersion,
              decoded.fingerprint == fingerprint else {
            return AnnotationWorkState(fingerprint: fingerprint)
        }
        return decoded
    }

    private static func saveAnnotationState(
        _ state: AnnotationWorkState,
        for layout: MeetingStorageLayout
    ) throws {
        let data = try JSONEncoder().encode(state)
        try data.write(to: annotationStateURL(for: layout), options: .atomic)
    }

    private static func clearAnnotationState(for layout: MeetingStorageLayout) {
        let url = annotationStateURL(for: layout)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            log.warning("Could not clear meeting annotation work state", detail: error.localizedDescription)
        }
    }

    private static func annotationWorkFingerprint(
        sessionID: UUID,
        providerKind: AnnotationProviderKind,
        apiKey: String,
        diarizeMic: Bool,
        tracks: [URL]
    ) -> String {
        var components = [
            "v\(AnnotationWorkState.schemaVersion)",
            sessionID.uuidString,
            providerKind.rawValue,
            diarizeMic ? "diarize-mic" : "single-mic",
            apiKey
        ]
        for track in tracks {
            let values = try? track.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            components.append(track.lastPathComponent)
            components.append("\(values?.fileSize ?? -1)")
            components.append("\(values?.contentModificationDate?.timeIntervalSince1970 ?? -1)")
        }

        let digest = SHA256.hash(data: Data(components.joined(separator: "|").utf8))
        return digest.map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0\(hex)" : hex
        }.joined()
    }

    private func persistAnnotationFailure(
        _ error: Error,
        state: inout AnnotationWorkState,
        layout: MeetingStorageLayout,
        sessionID: UUID
    ) {
        state.failureCount += 1
        state.lastHTTPStatus = nil

        if let failure = error as? HTTPResponseFailure {
            state.lastHTTPStatus = failure.statusCode
            switch annotationRetryPolicy.disposition(
                statusCode: failure.statusCode,
                responseBody: failure.responseBody,
                retryAfter: failure.retryAfter
            ) {
            case .dormant(let reason):
                state.dormantReason = reason
                state.nextEligibleAt = nil
                log.error(
                    "Meeting annotation paused until its provider configuration changes",
                    detail: "\(sessionID.uuidString) HTTP \(failure.statusCode) reason=\(reason.rawValue)"
                )
            case .retry(let minimumDelay):
                deferAnnotationRetry(
                    minimumDelay: minimumDelay,
                    state: &state,
                    sessionID: sessionID
                )
            }
        } else {
            deferAnnotationRetry(minimumDelay: nil, state: &state, sessionID: sessionID)
        }

        do {
            try Self.saveAnnotationState(state, for: layout)
        } catch {
            log.error("Could not persist meeting annotation work state", detail: error.localizedDescription)
        }
    }

    private func deferAnnotationRetry(
        minimumDelay: TimeInterval?,
        state: inout AnnotationWorkState,
        sessionID: UUID
    ) {
        let delay = annotationRetryPolicy.delay(
            failureCount: state.failureCount,
            minimumDelay: minimumDelay,
            randomUnit: Double.random(in: 0...1)
        )
        state.dormantReason = nil
        state.nextEligibleAt = Date().addingTimeInterval(delay)
        log.warning(
            "Meeting annotation deferred after a transient failure",
            detail: "\(sessionID.uuidString) attempt=\(state.failureCount) retrySeconds=\(Int(delay.rounded()))"
        )
    }

}
