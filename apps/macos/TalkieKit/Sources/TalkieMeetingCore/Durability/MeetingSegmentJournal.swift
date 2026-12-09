// TLK-039: the bridge between the per-feed writers and the one shared manifest.
//
// Both feeds commit into the same `manifest.json`, so segment records, clock
// runs, and health events funnel through a single journal that serializes the
// updates and rewrites the manifest atomically after each commit. This is the
// "the manifest is then rewritten through the same synced temp-file-and-rename
// protocol" half of the durability ladder's first layer.

import Foundation

private let log = Log(.audio)

public final class MeetingSegmentJournal: MeetingSegmentSink, @unchecked Sendable {
    public typealias SaveManifest = @Sendable (MeetingManifest) throws -> Void

    private let saveManifest: SaveManifest
    private let lock = NSLock()
    private var current: MeetingManifest
    private var lastPersistError: Error?
    private var persistFailureHandler: (@Sendable (Error) -> Void)?

    /// Called when the manifest could not be rewritten. Storage exhaustion here
    /// is the same class of failure as a failed segment write: the session must
    /// stop cleanly, not silently keep recording into an unrecorded future.
    public var onPersistFailure: (@Sendable (Error) -> Void)? {
        get { lock.withLock { persistFailureHandler } }
        set { lock.withLock { persistFailureHandler = newValue } }
    }

    public init(store: MeetingManifestStore, manifest: MeetingManifest) {
        self.saveManifest = { try store.save($0) }
        self.current = manifest
    }

    /// Injectable persistence boundary for deterministic durability tests. The
    /// journal still owns serialization; the closure only performs one save.
    public init(manifest: MeetingManifest, saveManifest: @escaping SaveManifest) {
        self.saveManifest = saveManifest
        self.current = manifest
    }

    public convenience init(layout: MeetingStorageLayout, manifest: MeetingManifest) {
        self.init(store: MeetingManifestStore(layout: layout), manifest: manifest)
    }

    public var manifest: MeetingManifest {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// Mutate and persist in one step.
    public func update(_ body: (inout MeetingManifest) -> Void) throws {
        lock.lock()
        body(&current)
        do {
            try persistCurrentLocked()
            lock.unlock()
        } catch {
            lastPersistError = error
            let handler = persistFailureHandler
            lock.unlock()
            reportPersistFailure(error, handler: handler)
            throw error
        }
    }

    /// Persist the current manifest without changing it.
    public func save() throws {
        lock.lock()
        do {
            try persistCurrentLocked()
            lock.unlock()
        } catch {
            lastPersistError = error
            let handler = persistFailureHandler
            lock.unlock()
            reportPersistFailure(error, handler: handler)
            throw error
        }
    }

    /// Recorder-owned mutation seam; never rewrite the manifest from the UI.
    /// A successful return means the note reached durable storage. Reusing an
    /// ID with the same text makes a command retry safe, retaining its first time.
    /// Paused sessions reject additions: their audio clock has no new content.
    @discardableResult
    public func addUserNote(id: UUID = UUID(), text: String,
                            atHostSeconds: TimeInterval) throws -> MeetingUserNote {
        lock.lock()
        defer { lock.unlock() }
        if let existing = current.userNotes?.first(where: { $0.id == id }) {
            guard existing.text == text else { throw MeetingUserNote.ValidationError.conflictingID }
            return existing
        }
        guard current.state == .recording else {
            throw MeetingUserNote.ValidationError.sessionNotRecording
        }
        let note = try MeetingUserNote(id: id, text: text,
                                       offsetSeconds: atHostSeconds - current.epochHostSeconds)
        var candidate = current
        candidate.userNotes = (candidate.userNotes ?? []) + [note]
        try saveManifest(candidate)
        current = candidate
        return note
    }

    // MARK: - MeetingSegmentSink

    public func reserveClockRun(feed: MeetingFeedRole,
                                source: MeetingCaptureSource,
                                firstHostSeconds: TimeInterval,
                                firstSampleTime: Double) -> MeetingClockRun {
        lock.lock()
        let id = (current.clockRuns.map(\.id).max() ?? 0) + 1
        let run = MeetingClockRun(
            id: id,
            feed: feed,
            deviceName: source.deviceName,
            deviceUID: source.deviceUID,
            sampleRate: source.sampleRate,
            channelCount: source.channelCount,
            firstHostSeconds: firstHostSeconds,
            firstSampleTime: firstSampleTime,
            lastHostSeconds: firstHostSeconds,
            lastSampleTime: firstSampleTime
        )
        current.clockRuns.append(run)
        let failure = persistCurrentLockedCapturingFailure()
        let handler = persistFailureHandler
        lock.unlock()
        if let failure { reportPersistFailure(failure, handler: handler) }
        return run
    }

    public func upsertClockRun(_ run: MeetingClockRun) {
        lock.lock()
        if let index = current.clockRuns.firstIndex(where: { $0.id == run.id }) {
            current.clockRuns[index] = run
        } else {
            current.clockRuns.append(run)
        }
        let failure = persistCurrentLockedCapturingFailure()
        let handler = persistFailureHandler
        lock.unlock()
        // Persisted immediately so the run's final host/sample range survives a
        // crash even when it closes without another segment behind it.
        if let failure { reportPersistFailure(failure, handler: handler) }
    }

    public func commitSegment(_ segment: MeetingCommittedSegment) {
        lock.lock()
        if let index = current.segments.firstIndex(where: { $0.feed == segment.feed && $0.index == segment.index }) {
            current.segments[index] = segment
        } else {
            current.segments.append(segment)
        }
        let failure = persistCurrentLockedCapturingFailure()
        let handler = persistFailureHandler
        lock.unlock()
        if let failure { reportPersistFailure(failure, handler: handler) }
    }

    public func recordEvent(_ event: MeetingFeedEvent) {
        lock.lock()
        current.events.append(event)
        let failure = persistCurrentLockedCapturingFailure()
        let handler = persistFailureHandler
        lock.unlock()
        if let failure { reportPersistFailure(failure, handler: handler) }
    }

    // MARK: - Persistence

    /// Caller holds `lock`. Keeping the durable write inside the same critical
    /// section as mutation prevents an older snapshot from landing after a
    /// newer one when the two feed writers commit concurrently.
    private func persistCurrentLocked() throws {
        try saveManifest(current)
        lastPersistError = nil
    }

    private func persistCurrentLockedCapturingFailure() -> Error? {
        do {
            try persistCurrentLocked()
            return nil
        } catch {
            lastPersistError = error
            return error
        }
    }

    private func reportPersistFailure(_ error: Error,
                                      handler: (@Sendable (Error) -> Void)?) {
        log.error("Failed to rewrite meeting manifest", detail: "\(error)")
        handler?(error)
    }
}
