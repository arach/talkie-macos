import Foundation
import TalkieKit

private let log = Log(.audio)

/// Serial worker for recorder process and socket operations.
///
/// The supervisor deliberately uses synchronous filesystem and Unix-socket
/// primitives because it owns a small request/response protocol. Each operation
/// runs in a detached task, while this actor chains those tasks to keep commands
/// ordered. The blocking work therefore occupies neither this actor's executor
/// nor the AppKit main actor.
actor MeetingRecorderOperationExecutor {
    private var tail: Task<Void, Never>?

    func run<T: Sendable>(
        named name: String,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let previous = tail
        let task = Task.detached(priority: .userInitiated) {
            await previous?.value
            let startedAt = CFAbsoluteTimeGetCurrent()
            log.debug("Meeting recorder control operation started",
                      detail: name)
            do {
                let value = try await operation()
                let elapsed = Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1_000)
                log.debug("Meeting recorder control operation finished",
                          detail: "\(name) \(elapsed)ms")
                return value
            } catch {
                let elapsed = Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1_000)
                log.warning("Meeting recorder control operation failed",
                            detail: "\(name) \(elapsed)ms: \(error)")
                throw error
            }
        }
        tail = Task.detached(priority: .userInitiated) {
            _ = try? await task.value
        }
        return try await task.value
    }
}

enum MeetingRecorderPowerGateError: LocalizedError {
    case transitionInvalidatedStart

    var errorDescription: String? {
        "Meeting recording did not start because the Mac is sleeping or the request predates wake."
    }
}

/// Meeting-only power epoch. Reserving the pending supervisor session happens
/// while this lock is held, so willSleep either invalidates an older request or
/// observes a session root it can durably fence; there is no gap between those
/// two outcomes.
final class MeetingRecorderPowerGate: @unchecked Sendable {
    struct Ticket: Equatable, Sendable {
        fileprivate let generation: UInt64
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var transitionInProgress = false
    private var transitionSessionID: UUID?

    func makeTicket() -> Ticket {
        lock.withLock { Ticket(generation: generation) }
    }

    func reserve(_ ticket: Ticket, publishPending: () throws -> Void) throws {
        try lock.withLock {
            guard !transitionInProgress,
                  ticket.generation == generation else {
                throw MeetingRecorderPowerGateError.transitionInvalidatedStart
            }
            try publishPending()
        }
    }

    func beginTransition(captureActiveSession: () -> UUID?) -> UUID? {
        lock.withLock {
            generation &+= 1
            transitionInProgress = true
            if transitionSessionID == nil {
                transitionSessionID = captureActiveSession()
            }
            return transitionSessionID
        }
    }

    func finishWake() -> UUID? {
        lock.withLock {
            let interruptedSessionID = transitionSessionID
            transitionSessionID = nil
            // Also invalidate requests received while the transition flag was
            // set. Only a call initiated after didWake gets this generation.
            generation &+= 1
            transitionInProgress = false
            return interruptedSessionID
        }
    }
}

struct MeetingRecorderTransitionTarget {
    static func matches(expectedSessionID: UUID?, activeSessionID: UUID?) -> Bool {
        guard let expectedSessionID else { return false }
        return activeSessionID == expectedSessionID
    }
}

/// A system-default selection is deliberately not pinned into the detached
/// recorder config. Leaving the UID nil lets route-change recovery resolve the
/// then-current default input (for example, when switching to AirPods).
struct MeetingRecorderMicSelection {
    static func pinnedDeviceUID(from selection: MicDeviceSelection?) -> String? {
        guard let selection, selection.isFixedDevice else { return nil }
        return selection.uid
    }
}

/// Bounded publication wait after kernel guard contention. A recorder writes
/// its tokened JSON lease immediately after acquiring flock, but recovery can
/// observe the narrow interval between those operations. Retry that interval;
/// never infer ownership from an absent or wrong-session lease.
struct MeetingRecorderGuardedLeaseWaiter {
    static func wait(
        attempts: Int = 20,
        readLease: () -> MeetingSessionLease?,
        belongsToSession: (MeetingSessionLease) -> Bool,
        now: () -> Date = Date.init,
        waitBetweenAttempts: () async -> Void = {
            try? await Task.sleep(for: .milliseconds(100))
        }
    ) async -> MeetingSessionLease? {
        guard attempts > 0 else { return nil }
        for attempt in 0..<attempts {
            if let lease = readLease() {
                let heartbeatAge = now().timeIntervalSince(lease.heartbeatAt)
                if lease.ownerToken != nil,
                   heartbeatAge >= -1,
                   heartbeatAge <= MeetingSessionLease.staleAfter,
                   belongsToSession(lease) {
                    return lease
                }
            }
            if attempt + 1 < attempts {
                await waitBetweenAttempts()
            }
        }
        return nil
    }
}

/// TLK-039: the agent's meeting-session facade.
///
/// Capture itself runs in the detached TalkieMeetingRecorder process (see
/// `MeetingCaptureSession` in TalkieMeetingCore and `MeetingRecorderSupervisor`
/// here), so a rebuild, relaunch, or crash of this agent no longer interrupts
/// a recording. This controller keeps the API the routes, menu, and signal
/// monitor already speak, and owns the policy the recorder must not:
/// which apps count as meeting-capable, when to auto-resume, and how dead
/// sessions get finalized.
@available(macOS 14.4, *)
nonisolated final class MeetingSessionController: @unchecked Sendable {

    static let shared = MeetingSessionController()

    typealias Status = MeetingCaptureStatus
    typealias StopResult = MeetingCaptureStopResult
    typealias MeetingSessionError = MeetingCaptureSessionError

    /// Meeting-capable apps for the process-scoped tap (TLK-039 detection
    /// table). Browsers are included; scope honesty is handled in UX copy.
    static let meetingBundleIDs = [
        "us.zoom.xos", "com.microsoft.teams", "Cisco-Systems.Spark",
        "com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox",
        "company.thebrowser.Browser", "com.apple.FaceTime", "com.tinyspeck.slackmacgap",
    ]

    static var meetingRecordingsDirectory: URL {
        TalkieEnvironment.current.appSupportDirectory
            .appendingPathComponent("MeetingRecordings", isDirectory: true)
    }

    private let operations: MeetingRecorderOperationExecutor
    private let supervisor: MeetingRecorderSupervisor
    private let powerGate = MeetingRecorderPowerGate()

    /// Guards the disk-space retry schedule. A shortfall is transient, so the
    /// sweep must not spend its single attempt on it — see `scheduleDiskSpaceRetry`.
    private let diskRetryLock = NSLock()
    private var diskRetryScheduled = false
    private var diskRetryAttempt = 0

    private init() {
        let operations = MeetingRecorderOperationExecutor()
        self.operations = operations
        self.supervisor = MeetingRecorderSupervisor(
            meetingRecordingsDirectory: Self.meetingRecordingsDirectory,
            operations: operations)
    }

    // MARK: - Start

    /// - Parameter scopeOverride: test/detection hook. `nil` uses the default
    ///   meeting-app process scope; `.global` taps everything; explicit bundle
    ///   IDs scope to those (the meeting-sim harness taps its own player).
    /// - Parameter title: manifest title; the launch-recovery resume path marks
    ///   its sessions so the library shows which rows are continuation halves.
    @discardableResult
    func start(scopeOverride: SystemAudioTapService.Scope? = nil,
               title: String = "Meeting") async throws -> UUID {
        // Capture before queueing behind another recorder operation. A request
        // already pending when willSleep arrives must not become fresh merely
        // because its serialized body runs after didWake.
        let powerTicket = powerGate.makeTicket()
        return try await operations.run(named: "start") { [self] in
            try await startNow(
                scopeOverride: scopeOverride,
                title: title,
                powerTicket: powerTicket)
        }
    }

    private func startNow(scopeOverride: SystemAudioTapService.Scope?,
                          title: String,
                          powerTicket: MeetingRecorderPowerGate.Ticket) async throws -> UUID {
        if let active = supervisor.activeSessionID {
            throw MeetingSessionError.alreadyRecording(active)
        }

        let scopedBundleIDs: [String]
        if case .processes(let bundleIDs) = scopeOverride {
            scopedBundleIDs = bundleIDs
        } else {
            scopedBundleIDs = Self.meetingBundleIDs
        }
        let scopeKind: MeetingTapScopeKind = scopeOverride == .global ? .global : .processes

        let micSelection = try? MicDeviceResolver().resolveSelection()
        let config = MeetingRecorderSessionConfig(
            sessionID: UUID(),
            meetingRecordingsDirectory: Self.meetingRecordingsDirectory,
            audioDirectory: AudioStorage.audioDirectory,
            scopeKind: scopeKind,
            bundleIDs: scopedBundleIDs,
            title: title,
            micDeviceUID: MeetingRecorderMicSelection.pinnedDeviceUID(from: micSelection)
        )
        let layout = MeetingStorageLayout(
            sessionID: config.sessionID,
            meetingRecordingsDirectory: Self.meetingRecordingsDirectory)
        try powerGate.reserve(powerTicket) {
            try supervisor.reserveStart(sessionID: config.sessionID, sessionRoot: layout.root)
        }
        try await supervisor.start(config: config)
        log.info("Meeting session started (detached recorder)", detail: config.sessionID.uuidString)
        return config.sessionID
    }

    // MARK: - Pause / resume

    /// Small native seam for a future capture surface. Keep the ID when retrying.
    @discardableResult
    func addUserNote(id: UUID = UUID(), text: String) throws -> MeetingUserNote {
        try supervisor.addUserNote(id: id, text: text)
    }

    func pause() async throws {
        try await operations.run(named: "pause") { [self] in
            guard supervisor.activeSessionID != nil else { throw MeetingSessionError.notRecording }
            try supervisor.pause()
        }
    }

    func resume() async throws {
        try await operations.run(named: "resume") { [self] in
            guard supervisor.activeSessionID != nil else { throw MeetingSessionError.notRecording }
            try supervisor.resume()
        }
    }

    // MARK: - Stop / discard

    func stop(reason: MeetingStopReason = .user) async throws -> StopResult {
        try await operations.run(named: "stop") { [self] in
            try await stopNow(reason: reason)
        }
    }

    private func stopNow(reason: MeetingStopReason) async throws -> StopResult {
        guard let sessionID = supervisor.activeSessionID else {
            throw MeetingSessionError.notRecording
        }
        do {
            return try await supervisor.stop(reason: reason)
        } catch let error as MeetingRecorderSupervisor.SupervisorError {
            // The recorder is unreachable — it died with the session open.
            // "Very good at shutting down" means stop still works: finalize
            // what its manifest committed and answer from that.
            log.warning("Recorder unreachable on stop; finalizing from manifest",
                        detail: "\(sessionID.uuidString): \(error)")
            await recoverOrphanSessions(resumeInterrupted: false)
            if let result = Self.stopResult(fromFinalized: sessionID) {
                return result
            }
            // The recorder may have died *because* the volume filled. Its
            // manifest is still finalizing and every segment is durable, so
            // this is a wait, not a loss.
            if MeetingDiskSpaceShortfall.parse(String(describing: error)) != nil
                || MeetingDiskSpaceShortfall.parse(error.localizedDescription) != nil {
                scheduleDiskSpaceRetry(sessionID: sessionID)
            }
            throw error
        }
    }

    func discard() async throws {
        try await operations.run(named: "discard") { [self] in
            try discardNow()
        }
    }

    private func discardNow() throws {
        guard let sessionID = supervisor.activeSessionID else {
            throw MeetingSessionError.notRecording
        }
        do {
            try supervisor.discard()
        } catch let error as MeetingRecorderSupervisor.SupervisorError {
            log.warning("Recorder unreachable on discard; discarding from manifest",
                        detail: "\(sessionID.uuidString): \(error)")
            let layout = MeetingStorageLayout(sessionID: sessionID,
                                              meetingRecordingsDirectory: Self.meetingRecordingsDirectory)
            let sessionLock = MeetingSessionLock(layout: layout)
            do {
                _ = try sessionLock.acquire()
            } catch let lockError {
                // A socket failure is not ownership proof. Leave a recorder
                // that still owns the lifetime guard completely untouched.
                log.warning("Discard fallback left guarded recorder untouched",
                            detail: "\(sessionID.uuidString): \(lockError)")
                throw error
            }
            defer { sessionLock.release() }
            supervisor.clearSession()
            let store = MeetingManifestStore(layout: layout)
            if var manifest = try? store.load() {
                manifest.state = .discarded
                manifest.captureOutcome = .discarded
                try? store.save(manifest)
            }
            try? FileManager.default.removeItem(at: layout.root)
        }
        log.info("Meeting session discarded", detail: sessionID.uuidString)
    }

    // MARK: - System power transitions

    /// Synchronously establishes the consent fence before macOS can suspend
    /// this process, then asks the detached recorder to checkpoint and stop.
    /// Other recording modes own separate capture objects and are untouched.
    func prepareForPowerTransition(_ reason: MeetingRecorderResumeFence.Reason) {
        let transitionSessionID = powerGate.beginTransition {
            supervisor.activeSessionID
        }
        guard let transitionSessionID else { return }
        _ = fenceSession(transitionSessionID, for: reason)
        Task.detached(priority: .userInitiated) { [self] in
            do {
                try await operations.run(named: "power-stop") { [self] in
                    guard MeetingRecorderTransitionTarget.matches(
                        expectedSessionID: transitionSessionID,
                        activeSessionID: supervisor.activeSessionID) else { return }
                    _ = try await stopNow(reason: .systemSleep)
                }
            } catch MeetingCaptureSessionError.notRecording {
                // A simultaneous user stop already established the same
                // terminal state.
            } catch {
                log.error("Could not stop meeting for power transition",
                          detail: "\(reason.rawValue): \(error)")
            }
        }
    }

    /// Wake is never a capture-resume trigger. Fence any recorder that
    /// survived long enough to still be supervised, stop it, then recover
    /// remaining committed artifacts without the launch auto-resume policy.
    func recoverAfterSystemWake(expectedSessionID: UUID?) async {
        if let expectedSessionID {
            _ = fenceSession(expectedSessionID, for: .systemSleep)
        }
        do {
            try await operations.run(named: "wake-recovery") { [self] in
                if MeetingRecorderTransitionTarget.matches(
                    expectedSessionID: expectedSessionID,
                    activeSessionID: supervisor.activeSessionID) {
                    do {
                        _ = try await stopNow(reason: .systemSleep)
                    } catch MeetingCaptureSessionError.notRecording {
                        // Already terminal.
                    } catch {
                        log.error("Could not stop meeting after wake", detail: "\(error)")
                    }
                }
                await recoverOrphanSessions(resumeInterrupted: false)
            }
        } catch {
            log.error("Meeting wake recovery operation failed", detail: "\(error)")
        }
    }

    /// Called synchronously from didWake before wake recovery is queued. This
    /// is the epoch boundary that makes only later user actions startable.
    func systemDidWake() -> UUID? {
        powerGate.finishWake()
    }

    @discardableResult
    private func fenceSession(
        _ sessionID: UUID,
        for reason: MeetingRecorderResumeFence.Reason
    ) -> Bool {
        let layout = MeetingStorageLayout(
            sessionID: sessionID,
            meetingRecordingsDirectory: Self.meetingRecordingsDirectory)
        do {
            try MeetingRecorderResumeFence.block(sessionRoot: layout.root, reason: reason)
            log.info("Meeting automatic resume blocked for power transition",
                     detail: "\(sessionID.uuidString): \(reason.rawValue)")
        } catch {
            // Stopping is still worth attempting, but the durable marker
            // failure is explicit because recovery must otherwise fail closed
            // through the boot-session check.
            log.error("Could not persist meeting power-transition fence",
                      detail: "\(sessionID.uuidString): \(error)")
        }
        return true
    }

    // MARK: - Status

    func status() -> Status {
        supervisor.status() ?? Status(state: "idle")
    }

    // MARK: - Launch recovery

    /// How recently a dead session's lease must have beaten for the sweep to
    /// restart capture. Resume is additionally restricted to the boot that
    /// created the host-time epoch and forbidden after a power transition.
    static let autoResumeWindow: TimeInterval = 10 * 60

    /// First wait after a finalize that ran out of room, doubling per attempt.
    static let diskRetryBaseDelay: TimeInterval = 30
    /// Ceiling for that backoff. Retries never stop on their own: a shortfall
    /// clears the moment the user frees space, and the retry is a directory
    /// scan plus a byte comparison that fails in microseconds while it has not.
    static let diskRetryMaxDelay: TimeInterval = 10 * 60

    /// Re-runs the sweep after a disk shortfall instead of burning recovery's
    /// only attempt against a volume that is still full. Exactly one retry is
    /// outstanding at a time; a sweep that gets past the shortfall clears the
    /// schedule through `noteDiskSpaceRecovered`.
    private func scheduleDiskSpaceRetry(sessionID: UUID) {
        let delay: TimeInterval = diskRetryLock.withLock {
            guard !diskRetryScheduled else { return -1 }
            diskRetryScheduled = true
            let attempt = diskRetryAttempt
            diskRetryAttempt += 1
            let scaled = Self.diskRetryBaseDelay * pow(2, Double(attempt))
            return min(scaled, Self.diskRetryMaxDelay)
        }
        guard delay >= 0 else { return }

        log.warning("Meeting finalize is waiting on disk space; retry scheduled",
                    detail: "\(sessionID.uuidString): retrying in \(Int(delay))s")
        Task.detached(priority: .utility) { [self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            diskRetryLock.withLock { diskRetryScheduled = false }
            // A finalize retry, never a capture restart: the launch auto-resume
            // policy belongs to launch, not to a volume that freed up an hour
            // into an unrelated session.
            do {
                try await operations.run(named: "disk-retry") { [self] in
                    await recoverOrphanSessions(resumeInterrupted: false)
                }
            } catch {
                log.error("Meeting disk-space retry failed", detail: "\(error)")
            }
        }
    }

    /// Called when a sweep finishes without a shortfall, so the next one starts
    /// from the base delay rather than an hour-old ceiling. A retry already
    /// asleep is left to fire into a sweep that finds nothing to do — this runs
    /// *inside* that very sweep, so it cannot wait on its own task.
    private func noteDiskSpaceRecovered() {
        diskRetryLock.withLock {
            // A sleeping retry still owns the scheduled slot until it wakes.
            diskRetryAttempt = 0
        }
    }

    func recoverOrphanSessions() async {
        do {
            try await operations.run(named: "recover") { [self] in
                await recoverOrphanSessions(resumeInterrupted: true)
            }
        } catch {
            // The recovery body handles every expected per-session failure.
            // Keep this guard for future throwing work added to the executor.
            log.error("Meeting recovery operation failed", detail: "\(error)")
        }
    }

    /// Finishes one orphan while its caller holds `session.lock`. Both launch
    /// recovery and the watchdog use this transaction so a dead recorder in a
    /// durable finalizing phase is completed in place, never relaunched over
    /// its manifest.
    @discardableResult
    static func finalizeOrDiscardGuardedOrphan(
        sessionID: UUID,
        layout: MeetingStorageLayout,
        manifest initialManifest: MeetingManifest,
        audioDirectory: URL = AudioStorage.audioDirectory,
        finalizer: @escaping MeetingCaptureSession.Finalizer = { manifest, layout, playbackURL in
            try MeetingFinalizer().finalize(
                manifest: manifest,
                layout: layout,
                playbackURL: playbackURL)
        }
    ) throws -> MeetingSessionState {
        var manifest = initialManifest
        let store = MeetingManifestStore(layout: layout)

        // Killed mid-pause: close the open range at the last committed audio
        // so finalization sees a bounded hole, not one that runs forever.
        if manifest.state == .paused {
            let lastAudio = manifest.segments.map(\.lastHostSeconds).max()
                ?? manifest.epochHostSeconds
            MeetingCaptureSession.closeOpenPause(
                in: &manifest,
                at: lastAudio - manifest.epochHostSeconds)
        }

        guard manifest.segments.contains(where: { $0.frameCount > 0 }) else {
            manifest.state = .discarded
            manifest.captureOutcome = .discarded
            manifest.recovered = true
            try store.save(manifest)
            return .discarded
        }

        // Recovery is a session interruption, not evidence that a feed lost audio.
        manifest.state = .finalizing
        manifest.captureOutcome = .interrupted
        manifest.recovered = true
        try store.save(manifest)

        let playbackURL = audioDirectory
            .appendingPathComponent("\(sessionID.uuidString).m4a")
        _ = try finalizer(manifest, layout, playbackURL)
        manifest.state = .finalized
        try store.save(manifest)
        return .finalized
    }

    /// The launch sweep, in order:
    /// 1. A live lease is a recorder that outlived its old supervisor —
    ///    RE-ATTACH, never touch its files.
    /// 2. A dead lease over a `recording` manifest with a recent heartbeat may
    ///    RESUME IN PLACE only when session.json proves the same boot and no
    ///    sleep/power fence exists. Every other interruption is finalized.
    /// 3. Everything else non-terminal is finalized from committed segments.
    ///    A session killed while paused is finalized but never resumed — the
    ///    user asked for silence.
    private func recoverOrphanSessions(resumeInterrupted: Bool) async {
        let root = Self.meetingRecordingsDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil) else { return }

        struct Interrupted {
            var heartbeatAt: Date
            var sessionID: UUID
        }
        var interrupted: [Interrupted] = []
        var sawDiskShortfall = false
        let currentBootSessionID = MeetingBootSession.currentIdentifier

        for entry in entries {
            guard let sessionID = UUID(uuidString: entry.lastPathComponent) else { continue }
            let layout = MeetingStorageLayout(sessionID: sessionID, meetingRecordingsDirectory: root)
            let sessionLock = MeetingSessionLock(layout: layout)
            let observedLease = sessionLock.readLease()
            let observedOwnerPID = observedLease?.ownerPID
            let observedOwnerIsExpectedRecorder = observedOwnerPID.map {
                supervisor.isExpectedRecorderProcess(pid: $0, sessionRoot: layout.root)
            } ?? false

            do {
                // The lifetime guard is the authority for every recovery
                // mutation. This also closes the startup window where a new
                // recorder owns the guard but has not published its lease yet.
                _ = try sessionLock.acquire(isProcessRunning: { pid in
                    if pid == observedOwnerPID {
                        return observedOwnerIsExpectedRecorder
                    }
                    return MeetingSessionLock.processExists(pid)
                })
            } catch {
                // Only kernel advisory-lock contention proves that another
                // current-protocol owner may be attached. A tokenless legacy
                // lease rejected after we acquired the guard is deliberately
                // left fail-closed and must never be adopted by PID alone.
                let activeGuardWasContended: Bool
                if case MeetingSessionLockError.heldByActiveOwner = error {
                    activeGuardWasContended = true
                } else {
                    activeGuardWasContended = false
                }
                if activeGuardWasContended,
                   supervisor.activeSessionID == nil {
                    let guardedLease = await MeetingRecorderGuardedLeaseWaiter.wait(
                        readLease: { sessionLock.readLease() },
                        belongsToSession: { lease in
                            MeetingSessionLock.processExists(lease.ownerPID)
                                && supervisor.isExpectedRecorderProcess(
                                    pid: lease.ownerPID,
                                    sessionRoot: layout.root)
                        })
                    if guardedLease != nil {
                        _ = await supervisor.adopt(sessionID: sessionID)
                    }
                }
                log.debug("Recovery left guarded meeting session untouched",
                          detail: "\(sessionID.uuidString): \(error)")
                continue
            }
            defer { sessionLock.release() }

            // If this was the supervisor's session, acquiring the guard proves
            // its recorder no longer owns it. Only now is clearing safe.
            if supervisor.activeSessionID == sessionID {
                supervisor.clearSession()
            }

            let store = MeetingManifestStore(layout: layout)
            guard var manifest = try? store.load() else { continue }
            guard manifest.state == .recording || manifest.state == .paused
                || manifest.state == .finalizing else { continue }

            if resumeInterrupted,
               manifest.state == .recording,
               let heartbeatAt = observedLease?.heartbeatAt,
               Date().timeIntervalSince(heartbeatAt) <= Self.autoResumeWindow {
                let config = try? MeetingRecorderSessionConfig.load(sessionRoot: layout.root)
                let powerBlocked = MeetingRecorderResumeFence.isBlocked(sessionRoot: layout.root)
                if MeetingRecorderResumeFence.permitsAutomaticResume(
                    recordedBootSessionID: config?.bootSessionID,
                    currentBootSessionID: currentBootSessionID,
                    isPowerTransitionBlocked: powerBlocked) {
                    interrupted.append(Interrupted(
                        heartbeatAt: heartbeatAt,
                        sessionID: sessionID))
                    // An in-place resume continues this very session, so it
                    // must not be finalized here.
                    continue
                }
                log.info("Meeting interruption requires fresh user action",
                         detail: "\(sessionID.uuidString): boot/fence denied automatic resume")
            }

            log.warning("Recovering orphan meeting session", detail: sessionID.uuidString)
            do {
                let terminalState = try Self.finalizeOrDiscardGuardedOrphan(
                    sessionID: sessionID,
                    layout: layout,
                    manifest: manifest)
                log.info(
                    terminalState == .finalized
                        ? "Orphan meeting recovered"
                        : "Empty orphan meeting discarded",
                    detail: sessionID.uuidString)
            } catch MeetingFinalizer.FinalizeError.insufficientDiskSpace(
                let requiredBytes, let availableBytes) {
                // The manifest is still `finalizing` and every committed
                // segment is untouched. This is the one recovery failure that
                // clears by itself, so it gets a retry instead of the sweep's
                // single attempt.
                log.warning("Orphan meeting recovery is waiting on disk space",
                            detail: "\(sessionID.uuidString): needs \(requiredBytes) bytes, "
                                + "\(availableBytes) available")
                sawDiskShortfall = true
                scheduleDiskSpaceRetry(sessionID: sessionID)
            } catch {
                log.error("Orphan meeting recovery failed; artifacts preserved",
                          detail: "\(sessionID.uuidString): \(error)")
            }
        }

        if !sawDiskShortfall {
            noteDiskSpaceRecovered()
        }

        guard supervisor.activeSessionID == nil,
              let newest = interrupted.max(by: { $0.heartbeatAt < $1.heartbeatAt }) else { return }
        do {
            try await supervisor.resume(deadSessionID: newest.sessionID)
        } catch {
            log.error("Could not resume interrupted meeting capture", detail: "\(error)")
        }
    }

    /// A StopResult reconstructed from a finalized manifest, for the stop path
    /// where the recorder died and recovery finalized on its behalf.
    private static func stopResult(fromFinalized sessionID: UUID) -> StopResult? {
        let layout = MeetingStorageLayout(sessionID: sessionID,
                                          meetingRecordingsDirectory: meetingRecordingsDirectory)
        guard let manifest = try? MeetingManifestStore(layout: layout).load(),
              manifest.state == .finalized else { return nil }

        var duration: TimeInterval = 0
        for feed in MeetingFeedRole.allCases {
            let frames = manifest.segments(for: feed).reduce(0) { $0 + $1.frameCount }
            duration = max(duration, TimeInterval(frames) / MeetingWAVFormat.canonical.sampleRate)
        }
        let trackFilenames = (try? FileManager.default.contentsOfDirectory(
            atPath: layout.tracksDirectory.path)) ?? []

        return StopResult(
            sessionID: sessionID.uuidString,
            durationSeconds: duration,
            micSegments: manifest.segments(for: .localMic).count,
            systemSegments: manifest.segments(for: .remoteMix).count,
            playbackFilename: "\(sessionID.uuidString).m4a",
            trackFilenames: trackFilenames.sorted(),
            outcome: (manifest.captureOutcome ?? .interrupted).rawValue,
            lostFeeds: MeetingCaptureSession.lostFeeds(in: manifest).map(\.rawValue)
        )
    }
}
