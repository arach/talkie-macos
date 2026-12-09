// TLK-039: TalkieAgent's side of the detached meeting recorder.
//
// The agent never captures meeting audio itself any more — it spawns
// TalkieMeetingRecorder.app for exactly one session, talks to it over the
// session's unix control socket, and watches its lease. The recorder is
// launched through NSWorkspace so it is launchd's child, not ours: it gets its
// own TCC identity and keeps recording when this process is rebuilt,
// relaunched, or crashes. Supervision then re-attaches on the next agent
// launch by finding the live lease.
//
// If the RECORDER dies mid-session (lease dead, manifest still `recording`),
// the watchdog respawns it over the same session root — the session resumes
// from its manifest, segment numbering intact. Respawns are bounded; past the
// bound the orphan finalizes through the ordinary recovery sweep.

import AppKit
import Darwin
import Foundation
import TalkieKit

private let log = Log(.audio)

/// Identifies the exact watchdog installation that scheduled a callback.
/// Canceling a Dispatch source does not retract handlers already submitted to
/// its target queue, so every handler must prove it still belongs to the active
/// session before reading, respawning, or clearing lifecycle state.
struct MeetingRecorderWatchdogTicket: Equatable, Sendable {
    let sessionID: UUID
    let generation: UInt64
}

/// Monotonic fencing for Dispatch watchdog callbacks. This is kept as a small
/// value type so the invalidation rule can be tested without real timers or a
/// recorder process.
struct MeetingRecorderWatchdogGeneration: Sendable {
    private(set) var value: UInt64 = 0

    mutating func install(for sessionID: UUID) -> MeetingRecorderWatchdogTicket {
        value &+= 1
        return MeetingRecorderWatchdogTicket(sessionID: sessionID, generation: value)
    }

    mutating func invalidate() {
        value &+= 1
    }

    func accepts(_ ticket: MeetingRecorderWatchdogTicket,
                 activeSessionID: UUID?) -> Bool {
        activeSessionID == ticket.sessionID && value == ticket.generation
    }
}

/// Pure launch-handshake predicate, split out so stale-file and premature-
/// socket cases can be proven deterministically without spawning an app.
struct MeetingRecorderReadiness {
    static func accepts(statusFile: MeetingRecorderStatusFile?,
                        lease: MeetingSessionLease?,
                        controlStatus: MeetingCaptureStatus?,
                        sessionID: UUID,
                        expectedPID: Int32,
                        launchedAt: Date,
                        resumeBlocked: Bool,
                        executableMatches: Bool,
                        isProcessRunning: (Int32) -> Bool) -> Bool {
        guard !resumeBlocked,
              executableMatches,
              let statusFile,
              statusFile.pid == expectedPID,
              // ISO-8601 persistence may round down to the whole second.
              statusFile.updatedAt >= launchedAt.addingTimeInterval(-1),
              statusFile.status.state == "recording",
              statusFile.status.sessionID == sessionID.uuidString,
              let lease,
              lease.ownerPID == expectedPID,
              lease.ownerToken != nil,
              isProcessRunning(lease.ownerPID),
              let controlStatus,
              controlStatus.state == "recording",
              controlStatus.sessionID == sessionID.uuidString else {
            return false
        }
        return true
    }
}

/// The watchdog's full health contract. A live PID is necessary but never
/// sufficient: PIDs are recycled, and a wedged recorder can remain alive while
/// its heartbeat, status mirror, and control socket are all dead. The lifetime
/// guard remains the mutation authority; this predicate only decides whether a
/// recorder should continue to be trusted as the current owner.
struct MeetingRecorderHealth {
    static let statusStaleAfter: TimeInterval = 10

    static func acceptsStatusMirror(
        statusFile: MeetingRecorderStatusFile?,
        lease: MeetingSessionLease?,
        sessionID: UUID,
        expectedPID: Int32,
        expectedOwnerToken: UUID,
        now: Date,
        processExists: Bool,
        executableMatches: Bool
    ) -> Bool {
        guard processExists,
              executableMatches,
              let lease,
              lease.ownerPID == expectedPID,
              lease.ownerToken == expectedOwnerToken,
              isFresh(lease.heartbeatAt, now: now, maximumAge: MeetingSessionLease.staleAfter),
              let statusFile,
              statusFile.pid == expectedPID,
              statusFile.status.state == "recording",
              statusFile.status.sessionID == sessionID.uuidString,
              isFresh(statusFile.updatedAt, now: now, maximumAge: statusStaleAfter) else {
            return false
        }
        return true
    }

    static func accepts(
        statusFile: MeetingRecorderStatusFile?,
        lease: MeetingSessionLease?,
        controlStatus: MeetingCaptureStatus?,
        sessionID: UUID,
        expectedPID: Int32,
        expectedOwnerToken: UUID,
        now: Date,
        processExists: Bool,
        executableMatches: Bool
    ) -> Bool {
        guard acceptsStatusMirror(
            statusFile: statusFile,
            lease: lease,
            sessionID: sessionID,
            expectedPID: expectedPID,
            expectedOwnerToken: expectedOwnerToken,
            now: now,
            processExists: processExists,
            executableMatches: executableMatches),
              let controlStatus,
              controlStatus.state == "recording",
              controlStatus.sessionID == sessionID.uuidString else {
            return false
        }
        return true
    }

    private static func isFresh(_ timestamp: Date,
                                now: Date,
                                maximumAge: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        // Allow a small wall-clock adjustment without accepting a timestamp
        // fabricated far into the future.
        return age >= -1 && age <= maximumAge
    }
}

/// Read-only status may include the narrow terminal transition while a stop
/// request is still waiting for its response. This is deliberately separate
/// from `MeetingRecorderHealth`: watchdog health continues to require a live
/// `recording` mirror and a responsive control socket.
struct MeetingRecorderAuthenticatedStatus {
    static func read(
        statusFile: MeetingRecorderStatusFile?,
        manifest: MeetingManifest?,
        lease: MeetingSessionLease?,
        sessionID: UUID,
        expectedPID: Int32,
        expectedOwnerToken: UUID,
        now: Date,
        processExists: Bool,
        executableMatches: Bool
    ) -> MeetingCaptureStatus? {
        guard processExists,
              executableMatches,
              let lease,
              lease.ownerPID == expectedPID,
              lease.ownerToken == expectedOwnerToken,
              isFresh(lease.heartbeatAt, now: now, maximumAge: MeetingSessionLease.staleAfter),
              let statusFile,
              statusFile.pid == expectedPID,
              isFresh(statusFile.updatedAt, now: now, maximumAge: MeetingRecorderHealth.statusStaleAfter),
              let manifest,
              manifest.sessionID == sessionID else {
            return nil
        }

        var status = statusFile.status
        switch manifest.state {
        case .recording, .paused:
            guard status.sessionID == sessionID.uuidString,
                  status.state == "recording" || status.state == "stopping" else {
                return nil
            }
        case .finalizing:
            guard status.sessionID == nil || status.sessionID == sessionID.uuidString,
                  ["idle", "recording", "stopping", "finalizing"].contains(status.state) else {
                return nil
            }
            // Older recorders detach their active session before publishing the
            // finalizing mirror. The durable manifest plus exact owner proof is
            // authoritative enough to avoid presenting that interval as idle.
            status.state = "finalizing"
            status.sessionID = sessionID.uuidString
        case .finalized, .discarded:
            return nil
        }
        return status
    }

    private static func isFresh(_ timestamp: Date,
                                now: Date,
                                maximumAge: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return age >= -1 && age <= maximumAge
    }
}

/// Strict watchdog proof for an autonomous recorder finalizer. Unlike the
/// tolerant read-only status helper above, this never coerces an idle or stale
/// mirror into finalizing: the retained app, executable argv, lease token,
/// status PID/session, and durable phase must all describe the same owner.
struct MeetingRecorderWatchdogFinalizationPolicy {
    enum GuardedAction: Equatable, Sendable {
        case leaveOwnerUntouched
        case recoverWithoutRespawn
        case clearTerminalSession
        case resumeRecording
        case failClosed
    }

    static func authenticatedPhase(
        manifest: MeetingManifest?,
        statusFile: MeetingRecorderStatusFile?,
        lease: MeetingSessionLease?,
        sessionID: UUID,
        supervisionMatches: Bool,
        retainedPID: Int32,
        retainedApplicationPID: Int32,
        retainedOwnerToken: UUID?,
        now: Date,
        processExists: Bool,
        executableMatches: Bool
    ) -> MeetingFinalizationPhase? {
        guard let manifest,
              manifest.sessionID == sessionID,
              manifest.state == .finalizing,
              let phase = manifest.finalizationPhase,
              supervisionMatches,
              retainedPID > 0,
              retainedApplicationPID == retainedPID,
              let retainedOwnerToken,
              processExists,
              executableMatches,
              let lease,
              lease.ownerPID == retainedPID,
              lease.ownerToken == retainedOwnerToken,
              isFresh(lease.heartbeatAt, now: now, maximumAge: MeetingSessionLease.staleAfter),
              let statusFile,
              statusFile.pid == retainedPID,
              isFresh(statusFile.updatedAt, now: now,
                      maximumAge: MeetingRecorderHealth.statusStaleAfter),
              statusFile.status.state == "finalizing",
              statusFile.status.sessionID == sessionID.uuidString,
              statusFile.status.finalizationPhase == phase else {
            return nil
        }
        return phase
    }

    /// Called only while the watchdog holds the session's lifetime guard.
    /// Finalizing is a one-way state: a dead owner is completed in place and a
    /// live exact process is left alone, but neither case may ever respawn.
    static func guardedAction(
        manifest: MeetingManifest?,
        exactRecorderIsLive: Bool
    ) -> GuardedAction {
        guard let manifest else { return .failClosed }
        switch manifest.state {
        case .finalizing:
            return exactRecorderIsLive ? .leaveOwnerUntouched : .recoverWithoutRespawn
        case .finalized, .discarded:
            return exactRecorderIsLive ? .leaveOwnerUntouched : .clearTerminalSession
        case .recording, .paused:
            return exactRecorderIsLive ? .failClosed : .resumeRecording
        }
    }

    private static func isFresh(_ timestamp: Date,
                                now: Date,
                                maximumAge: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return age >= -1 && age <= maximumAge
    }
}

/// Per-phase watchdog grace. Entering encoding starts a new long allowance;
/// losing exact authentication fails closed and never inherits an old timer.
struct MeetingRecorderFinalizationWatchdogTracker: Sendable {
    enum Action: Equatable, Sendable {
        case allowGrace
        case terminateExpectedRecorder
        case failClosed
    }

    private struct Observation: Equatable, Sendable {
        let pid: Int32
        let ownerToken: UUID
        let phase: MeetingFinalizationPhase
        let startedAt: Date
    }

    private var observation: Observation?

    mutating func observe(
        authenticatedPhase phase: MeetingFinalizationPhase?,
        pid: Int32,
        ownerToken: UUID?,
        now: Date,
        drainingTimeout: TimeInterval,
        encodingTimeout: TimeInterval
    ) -> Action {
        guard let phase, let ownerToken else {
            reset()
            return .failClosed
        }

        if let observation,
           observation.pid == pid,
           observation.ownerToken == ownerToken,
           observation.phase == phase {
            let elapsed = now.timeIntervalSince(observation.startedAt)
            let allowance = phase == .encoding ? encodingTimeout : drainingTimeout
            if elapsed >= 0, elapsed < allowance {
                return .allowGrace
            }
            if elapsed >= allowance {
                return .terminateExpectedRecorder
            }
        }

        observation = Observation(
            pid: pid,
            ownerToken: ownerToken,
            phase: phase,
            startedAt: now)
        return .allowGrace
    }

    mutating func reset() {
        observation = nil
    }
}

/// Orders the watchdog's graceful termination, terminal-state recheck, and
/// optional force kill. Keeping this orchestration separate makes the exact
/// post-SIGTERM reclassification boundary deterministic to test while the
/// supervisor supplies the real process and durable-state operations.
struct MeetingRecorderWatchdogTerminationFlow {
    enum Result: Equatable, Sendable {
        case terminated
        case preservedTerminalTransition
        case failed
    }

    static func run(
        requestGracefulTermination: () async -> Void,
        waitForGracefulTermination: () async -> Bool,
        mayForceTerminate: () async -> Bool,
        requestForceTermination: () async -> Void,
        waitForForceTermination: () async -> Bool
    ) async -> Result {
        await requestGracefulTermination()
        if await waitForGracefulTermination() {
            return .terminated
        }
        guard await mayForceTerminate() else {
            return .preservedTerminalTransition
        }
        await requestForceTermination()
        return await waitForForceTermination() ? .terminated : .failed
    }
}

/// Pure stop-deadline policy. A durable `.finalizing` manifest is not enough:
/// capture teardown and writer joins also use that state. The long encode
/// allowance requires the durable `.encoding` phase plus a fresh status mirror
/// authenticated to the same retained process and lease. Ambiguous identity
/// always fails closed.
struct MeetingRecorderStopProgressPolicy {
    enum Action: Equatable, Sendable {
        case allowLongFinalization
        case terminateExpectedRecorder
        case failClosed
    }

    static func action(
        manifest: MeetingManifest?,
        statusFile: MeetingRecorderStatusFile?,
        sessionID: UUID,
        supervisionMatches: Bool,
        retainedPID: Int32,
        retainedApplicationPID: Int32,
        retainedOwnerToken: UUID?,
        lease: MeetingSessionLease?,
        now: Date,
        processExists: Bool,
        executableMatches: Bool
    ) -> Action {
        guard let manifest,
              manifest.sessionID == sessionID,
              supervisionMatches,
              retainedPID > 0,
              retainedApplicationPID == retainedPID,
              let retainedOwnerToken,
              let lease,
              lease.ownerPID == retainedPID,
              lease.ownerToken == retainedOwnerToken,
              processExists,
              executableMatches else {
            return .failClosed
        }

        let authenticatedStatus = MeetingRecorderAuthenticatedStatus.read(
            statusFile: statusFile,
            manifest: manifest,
            lease: lease,
            sessionID: sessionID,
            expectedPID: retainedPID,
            expectedOwnerToken: retainedOwnerToken,
            now: now,
            processExists: processExists,
            executableMatches: executableMatches)

        switch manifest.state {
        case .finalizing:
            switch manifest.finalizationPhase {
            case .encoding:
                guard authenticatedStatus?.state == "finalizing",
                      authenticatedStatus?.sessionID == sessionID.uuidString,
                      authenticatedStatus?.finalizationPhase == .encoding else {
                    return .failClosed
                }
                return .allowLongFinalization
            case .drainingCapture, nil:
                guard let authenticatedStatus,
                      authenticatedStatus.finalizationPhase != .encoding else {
                    return .failClosed
                }
                return .terminateExpectedRecorder
            }
        case .finalized, .discarded:
            return .allowLongFinalization
        case .recording, .paused:
            guard authenticatedStatus != nil else {
                return .failClosed
            }
            return .terminateExpectedRecorder
        }
    }
}

/// Two consecutive failed probes confirm a wedged expected recorder. A dead
/// process or a recycled PID does not need a second observation because the
/// advisory guard will still arbitrate recovery, but it must never be killed.
struct MeetingRecorderHealthTracker: Sendable {
    enum Action: Equatable, Sendable {
        case healthy
        case awaitConfirmation
        case terminateExpectedRecorder
        case recoverWithoutTermination
    }

    private struct Identity: Equatable, Sendable {
        let pid: Int32
        let ownerToken: UUID?
    }

    private var lastUnhealthyIdentity: Identity?
    private var consecutiveFailures = 0

    mutating func observe(isHealthy: Bool,
                          pid: Int32,
                          ownerToken: UUID?,
                          processExists: Bool,
                          executableMatches: Bool) -> Action {
        if isHealthy {
            reset()
            return .healthy
        }
        guard processExists, executableMatches else {
            reset()
            return .recoverWithoutTermination
        }

        let identity = Identity(pid: pid, ownerToken: ownerToken)
        if lastUnhealthyIdentity == identity {
            consecutiveFailures += 1
        } else {
            lastUnhealthyIdentity = identity
            consecutiveFailures = 1
        }
        return consecutiveFailures >= 2 ? .terminateExpectedRecorder : .awaitConfirmation
    }

    mutating func reset() {
        lastUnhealthyIdentity = nil
        consecutiveFailures = 0
    }
}

/// Exact executable identity check used before adopting or terminating a live
/// PID. Path and argv lookups are injectable so PID-reuse behavior is
/// deterministic in unit tests.
struct MeetingRecorderProcessIdentity {
    static func matches(pid: Int32,
                        expectedExecutableURL: URL,
                        expectedSessionRoot: URL,
                        executablePath: (Int32) -> String? = processExecutablePath,
                        argumentsForPID: (Int32) -> [String]? = processArguments) -> Bool {
        guard pid > 0,
              let actualPath = executablePath(pid),
              let arguments = argumentsForPID(pid) else { return false }
        let actual = URL(fileURLWithPath: actualPath)
            .resolvingSymlinksInPath().standardizedFileURL
        let expected = expectedExecutableURL
            .resolvingSymlinksInPath().standardizedFileURL
        guard actual.path == expected.path,
              let flagIndex = arguments.lastIndex(of: "--session-root"),
              arguments.indices.contains(flagIndex + 1) else { return false }
        let actualRoot = URL(fileURLWithPath: arguments[flagIndex + 1])
            .resolvingSymlinksInPath().standardizedFileURL
        let expectedRoot = expectedSessionRoot
            .resolvingSymlinksInPath().standardizedFileURL
        return actualRoot.path == expectedRoot.path
    }

    private static func processExecutablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4_096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Reads argv directly from the kernel. Executable path alone cannot
    /// distinguish two TalkieMeetingRecorder processes for different sessions,
    /// and a stale lease PID can be recycled into exactly that situation.
    private static func processArguments(_ pid: Int32) -> [String]? {
        var query = [CTL_KERN, KERN_PROCARGS2, pid]
        var byteCount = 0
        guard sysctl(&query, UInt32(query.count), nil, &byteCount, nil, 0) == 0,
              byteCount >= MemoryLayout<Int32>.size else { return nil }

        var bytes = [UInt8](repeating: 0, count: byteCount)
        let readResult = bytes.withUnsafeMutableBytes { buffer in
            sysctl(&query, UInt32(query.count), buffer.baseAddress, &byteCount, nil, 0)
        }
        guard readResult == 0,
              byteCount >= MemoryLayout<Int32>.size else { return nil }
        bytes.removeSubrange(byteCount..<bytes.count)

        var argumentCount: Int32 = 0
        withUnsafeMutableBytes(of: &argumentCount) { destination in
            bytes.withUnsafeBytes { source in
                destination.copyBytes(from: source.prefix(MemoryLayout<Int32>.size))
            }
        }
        guard argumentCount > 0 else { return nil }

        var cursor = MemoryLayout<Int32>.size
        // Skip the executable path stored before argv, then its NUL padding.
        while cursor < bytes.count, bytes[cursor] != 0 { cursor += 1 }
        while cursor < bytes.count, bytes[cursor] == 0 { cursor += 1 }

        var arguments: [String] = []
        arguments.reserveCapacity(Int(argumentCount))
        for _ in 0..<argumentCount {
            guard cursor < bytes.count else { return nil }
            let start = cursor
            while cursor < bytes.count, bytes[cursor] != 0 { cursor += 1 }
            guard cursor < bytes.count,
                  let argument = String(bytes: bytes[start..<cursor], encoding: .utf8) else {
                return nil
            }
            arguments.append(argument)
            cursor += 1
        }
        return arguments
    }
}

/// LaunchServices identity retained through readiness. Keeping the concrete
/// NSRunningApplication prevents timeout cleanup from targeting a recycled PID.
private final class SpawnedMeetingRecorder: @unchecked Sendable {
    let application: NSRunningApplication
    let pid: Int32
    let launchedAt: Date
    var ownerToken: UUID?

    init(application: NSRunningApplication,
         launchedAt: Date,
         ownerToken: UUID? = nil) {
        self.application = application
        self.pid = application.processIdentifier
        self.launchedAt = launchedAt
        self.ownerToken = ownerToken
    }
}

@available(macOS 14.4, *)
nonisolated final class MeetingRecorderSupervisor: @unchecked Sendable {

    enum SupervisorError: LocalizedError {
        case recorderAppNotFound
        case recorderFailedToStart(String)
        case controlUnavailable(String)
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .recorderAppNotFound:
                return "TalkieMeetingRecorder.app not found (env TALKIE_MEETING_RECORDER_APP, Contents/Helpers, or the build directory)"
            case .recorderFailedToStart(let detail):
                return MeetingCaptureErrorCopy.userFacingMessage(from: detail)
            case .controlUnavailable(let detail):
                return "Meeting recorder is not reachable: \(detail)"
            case .commandFailed(let detail):
                return "Meeting recorder refused the command: \(detail)"
            }
        }
    }

    /// How long a spawned recorder gets to reach `recording` before the start
    /// is declared failed. Covers first-launch TCC prompt *dismissal* poorly by
    /// design — a prompt left unanswered should fail loudly, not hang a start.
    static let startTimeout: TimeInterval = 20
    /// Stop waits for finalization, which re-encodes the whole meeting; scale
    /// for hours of audio on a busy disk. This allowance begins only after the
    /// durable/authenticated phase says both capture writers have drained.
    static let stopTimeout: TimeInterval = 15 * 60
    /// Capture teardown and writer joins must complete quickly. Merely entering
    /// `.finalizing` does not extend this deadline.
    static let stopProgressTimeout: TimeInterval = 5
    static let commandTimeout: TimeInterval = 5
    static let watchdogInterval: TimeInterval = 5
    /// Respawn budget per session. Past this the recorder is clearly unable to
    /// run; the session finalizes through recovery instead of crash-looping.
    static let maxRespawns = 3

    private let meetingRecordingsDirectory: URL
    private let operations: MeetingRecorderOperationExecutor
    private let lock = NSLock()
    private var sessionID: UUID?
    private var sessionRoot: URL?
    private var watchdogGeneration = MeetingRecorderWatchdogGeneration()
    private var respawnCount = 0
    private var stopping = false
    private var respawning = false
    private var recorderProcess: SpawnedMeetingRecorder?
    private var healthTracker = MeetingRecorderHealthTracker()
    private var finalizationTracker = MeetingRecorderFinalizationWatchdogTracker()
    private var watchdog: DispatchSourceTimer?
    private let watchdogQueue = DispatchQueue(label: "to.talkie.agent.meeting.watchdog")

    init(meetingRecordingsDirectory: URL,
         operations: MeetingRecorderOperationExecutor) {
        self.meetingRecordingsDirectory = meetingRecordingsDirectory
        self.operations = operations
    }

    var activeSessionID: UUID? {
        lock.withLock { sessionID }
    }

    // MARK: - Start

    /// Publish the pending session before any filesystem or LaunchServices
    /// work. The controller performs this while holding its meeting-only power
    /// epoch gate, so willSleep cannot fall between request validation and the
    /// root becoming fenceable.
    func reserveStart(sessionID id: UUID, sessionRoot root: URL) throws {
        let priorWatchdog: DispatchSourceTimer? = try lock.withLock {
            if let active = sessionID {
                throw MeetingCaptureSessionError.alreadyRecording(active)
            }
            sessionID = id
            sessionRoot = root
            respawnCount = 0
            stopping = false
            respawning = false
            recorderProcess = nil
            healthTracker.reset()
            finalizationTracker.reset()
            watchdogGeneration.invalidate()
            let timer = watchdog
            watchdog = nil
            return timer
        }
        priorWatchdog?.cancel()
    }

    func start(config: MeetingRecorderSessionConfig) async throws {
        let root = MeetingStorageLayout(
            sessionID: config.sessionID,
            meetingRecordingsDirectory: meetingRecordingsDirectory).root
        guard lock.withLock({ sessionID == config.sessionID && sessionRoot == root }) else {
            throw SupervisorError.recorderFailedToStart(
                "session was not reserved before launch")
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try config.save(sessionRoot: root)

            removeStaleStatus(sessionRoot: root)
            let recorder = try await launchReadyRecorder(
                sessionRoot: root,
                sessionID: config.sessionID)

            let installed = lock.withLock { () -> Bool in
                guard sessionID == config.sessionID,
                      sessionRoot == root else { return false }
                recorderProcess = recorder
                healthTracker.reset()
                finalizationTracker.reset()
                return true
            }
            guard installed else {
                await terminateSpawnedRecorder(recorder)
                throw SupervisorError.recorderFailedToStart(
                    "pending session changed before recorder readiness")
            }
            startWatchdog()
        } catch {
            clearSession(expectedSessionID: config.sessionID)
            throw error
        }
    }

    /// Adopt a session whose exact recorder process is still alive after an
    /// agent relaunch. An unhealthy-but-identifiable recorder is attached for
    /// watchdog termination; treating a merely-live PID as healthy would make
    /// a wedged recorder immortal and could adopt an unrelated recycled PID.
    @discardableResult
    func adopt(sessionID id: UUID) async -> Bool {
        let layout = MeetingStorageLayout(sessionID: id, meetingRecordingsDirectory: meetingRecordingsDirectory)
        guard let lease = MeetingSessionLock.read(at: layout.lockURL),
              let ownerToken = lease.ownerToken,
              MeetingSessionLock.processExists(lease.ownerPID),
              isExpectedRecorderProcess(pid: lease.ownerPID, sessionRoot: layout.root),
              let application = await Self.runningApplication(pid: lease.ownerPID) else {
            return false
        }
        let recorder = SpawnedMeetingRecorder(
            application: application,
            launchedAt: .distantPast,
            ownerToken: ownerToken)
        let now = Date()
        let statusFile = MeetingRecorderStatusFile.read(sessionRoot: layout.root)
        let controlStatus = try? send(
            MeetingRecorderRequest(cmd: .status),
            sessionID: id,
            timeout: 1).status
        let healthy = MeetingRecorderHealth.accepts(
            statusFile: statusFile,
            lease: lease,
            controlStatus: controlStatus,
            sessionID: id,
            expectedPID: lease.ownerPID,
            expectedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true)
        lock.withLock {
            sessionID = id
            sessionRoot = layout.root
            respawnCount = 0
            stopping = false
            respawning = false
            recorderProcess = recorder
            healthTracker.reset()
            finalizationTracker.reset()
            _ = healthTracker.observe(
                isHealthy: healthy,
                pid: lease.ownerPID,
                ownerToken: ownerToken,
                processExists: true,
                executableMatches: true)
        }
        startWatchdog()
        log.info(healthy
                 ? "Re-attached to healthy meeting recorder"
                 : "Re-attached to unhealthy recorder for fenced recovery",
                 detail: "\(id.uuidString) pid \(lease.ownerPID)")
        return true
    }

    /// Respawn a recorder over a session whose owner died: session.json is
    /// already in place, the manifest carries everything committed, and the
    /// session resumes in place.
    func resume(deadSessionID id: UUID) async throws {
        let layout = MeetingStorageLayout(sessionID: id, meetingRecordingsDirectory: meetingRecordingsDirectory)
        let configURL = MeetingRecorderFiles.sessionConfigURL(sessionRoot: layout.root)
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            throw SupervisorError.recorderFailedToStart("no session.json to resume from")
        }
        removeStaleStatus(sessionRoot: layout.root)
        let recorder = try await launchReadyRecorder(
            sessionRoot: layout.root,
            sessionID: id)
        lock.withLock {
            sessionID = id
            sessionRoot = layout.root
            respawnCount = 0
            stopping = false
            respawning = false
            recorderProcess = recorder
            healthTracker.reset()
            finalizationTracker.reset()
        }
        startWatchdog()
        log.info("Resumed interrupted meeting session in place", detail: id.uuidString)
    }

    // MARK: - Commands

    func status() -> MeetingCaptureStatus? {
        let snapshot = lock.withLock { (sessionID, sessionRoot, recorderProcess) }
        guard let id = snapshot.0,
              let root = snapshot.1,
              let recorder = snapshot.2,
              let ownerToken = recorder.ownerToken else { return nil }
        // Menus and status routes are read-only surfaces. The recorder rewrites
        // this mirror every two seconds and on every state transition. Validate
        // its exact PID/session/token and freshness without risking a socket
        // wait on the AppKit main actor; the watchdog separately probes control.
        let statusFile = MeetingRecorderStatusFile.read(sessionRoot: root)
        let lease = MeetingSessionLock.read(at: MeetingStorageLayout(
            sessionID: id,
            meetingRecordingsDirectory: meetingRecordingsDirectory).lockURL)
        let processExists = MeetingSessionLock.processExists(recorder.pid)
        let executableMatches = processExists
            && isExpectedRecorderProcess(pid: recorder.pid, sessionRoot: root)
        let manifest = try? MeetingManifestStore(layout: MeetingStorageLayout(
            sessionID: id,
            meetingRecordingsDirectory: meetingRecordingsDirectory)).load()
        return MeetingRecorderAuthenticatedStatus.read(
            statusFile: statusFile,
            manifest: manifest,
            lease: lease,
            sessionID: id,
            expectedPID: recorder.pid,
            expectedOwnerToken: ownerToken,
            now: Date(),
            processExists: processExists,
            executableMatches: executableMatches)
    }

    func pause() throws {
        try sendChecked(MeetingRecorderRequest(cmd: .pause), timeout: Self.commandTimeout)
    }

    func addUserNote(id: UUID, text: String) throws -> MeetingUserNote {
        guard let sessionID = activeSessionID else {
            throw MeetingCaptureSessionError.notRecording
        }
        let response = try send(MeetingRecorderRequest(cmd: .addUserNote, noteID: id, noteText: text),
                                sessionID: sessionID, timeout: Self.commandTimeout)
        guard response.ok, let note = response.userNote else {
            throw SupervisorError.commandFailed(response.error ?? "no saved note returned")
        }
        return note
    }

    func resume() throws {
        try sendChecked(MeetingRecorderRequest(cmd: .resume), timeout: Self.commandTimeout)
    }

    func stop(reason: MeetingStopReason) async throws -> MeetingCaptureStopResult {
        let snapshot: (id: UUID, root: URL, recorder: SpawnedMeetingRecorder)? = lock.withLock {
            guard let id = sessionID,
                  let root = sessionRoot,
                  let recorder = recorderProcess else { return nil }
            stopping = true
            return (id, root, recorder)
        }
        guard let snapshot else {
            throw SupervisorError.controlUnavailable("no active session")
        }
        do {
            let response = try await sendStop(
                MeetingRecorderRequest(cmd: .stop, reason: reason),
                snapshot: snapshot)
            guard response.ok, let result = response.stopResult else {
                throw SupervisorError.commandFailed(response.error ?? "no stop result")
            }
            clearSession()
            return result
        } catch {
            // Keep supervision attached until the controller proves the
            // recorder is gone by acquiring the session's lifetime guard.
            lock.withLock { stopping = false }
            throw error
        }
    }

    func discard() throws {
        guard activeSessionID != nil else {
            throw SupervisorError.controlUnavailable("no active session")
        }
        lock.withLock { stopping = true }
        do {
            try sendChecked(MeetingRecorderRequest(cmd: .discard), timeout: Self.commandTimeout)
            clearSession()
        } catch {
            lock.withLock { stopping = false }
            throw error
        }
    }

    /// Forget the session without commanding anything (the recorder is dead
    /// and someone else is finalizing).
    func clearSession() {
        clearSession(ifCurrent: nil, expectedSessionID: nil)
    }

    private func clearSession(expectedSessionID: UUID) {
        clearSession(ifCurrent: nil, expectedSessionID: expectedSessionID)
    }

    private func clearSession(ifCurrent ticket: MeetingRecorderWatchdogTicket?,
                              expectedSessionID: UUID? = nil) {
        let timerToCancel: DispatchSourceTimer? = lock.withLock {
            if let expectedSessionID,
               sessionID != expectedSessionID {
                return nil
            }
            if let ticket,
               !watchdogGeneration.accepts(ticket, activeSessionID: sessionID) {
                return nil
            }
            sessionID = nil
            sessionRoot = nil
            stopping = false
            respawning = false
            recorderProcess = nil
            healthTracker.reset()
            finalizationTracker.reset()
            watchdogGeneration.invalidate()
            let timer = watchdog
            watchdog = nil
            return timer
        }
        guard let timerToCancel else {
            // A nil timer is also valid before watchdog installation. Distinguish
            // that from a rejected fenced callback by checking its ticket.
            if ticket == nil || lock.withLock({ sessionID == nil }) { return }
            log.debug("Ignoring stale meeting recorder watchdog clear",
                      detail: ticket?.sessionID.uuidString ?? "unknown session")
            return
        }
        timerToCancel.cancel()
    }

    private func sendChecked(_ request: MeetingRecorderRequest, timeout: TimeInterval) throws {
        guard let id = activeSessionID else {
            throw SupervisorError.controlUnavailable("no active session")
        }
        let response = try send(request, sessionID: id, timeout: timeout)
        guard response.ok else {
            throw SupervisorError.commandFailed(response.error ?? "unknown error")
        }
    }

    // MARK: - Spawn

    static func recorderAppURL() -> URL? {
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["TALKIE_MEETING_RECORDER_APP"] {
            candidates.append(URL(fileURLWithPath: override))
        }
        let bundleURL = Bundle.main.bundleURL
        candidates.append(bundleURL.appendingPathComponent("Contents/Helpers/TalkieMeetingRecorder.app"))
        // Dev layouts: flat sibling, and build/macos/<App>/<App>.app.
        let parent = bundleURL.deletingLastPathComponent()
        candidates.append(parent.appendingPathComponent("TalkieMeetingRecorder.app"))
        candidates.append(parent.deletingLastPathComponent()
            .appendingPathComponent("TalkieMeetingRecorder/TalkieMeetingRecorder.app"))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func recorderExecutableURL() -> URL? {
        guard let appURL = recorderAppURL() else { return nil }
        if let executableURL = Bundle(url: appURL)?.executableURL {
            return executableURL
        }
        // A malformed/unbuilt bundle must not make an arbitrary live PID look
        // like our recorder. The fixed target name is only a final identity
        // lookup inside the already-resolved app bundle.
        let fallback = appURL.appending(path: "Contents/MacOS/TalkieMeetingRecorder")
        return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
    }

    func isExpectedRecorderProcess(pid: Int32, sessionRoot: URL) -> Bool {
        guard let executableURL = Self.recorderExecutableURL() else { return false }
        return MeetingRecorderProcessIdentity.matches(
            pid: pid,
            expectedExecutableURL: executableURL,
            expectedSessionRoot: sessionRoot)
    }

    /// Launch through NSWorkspace so launchd, not this process, is the parent:
    /// the recorder gets its own TCC identity and survives us. AppKit owns only
    /// the asynchronous launch request; the caller resumes on its detached
    /// recorder-control task before doing any status polling.
    private func spawn(sessionRoot: URL) async throws -> SpawnedMeetingRecorder {
        guard let appURL = Self.recorderAppURL() else {
            throw SupervisorError.recorderAppNotFound
        }
        // This check belongs at the process-launch boundary, not only in the
        // watchdog decision above. A willSleep/willPowerOff notification can
        // durably fence the session while recovery is waiting for the old
        // recorder's lifetime guard to be released.
        guard !MeetingRecorderResumeFence.isBlocked(sessionRoot: sessionRoot) else {
            throw SupervisorError.recorderFailedToStart(
                "session was fenced by a power transition before launch")
        }
        do {
            let recorder = try await Self.launchRecorderApplication(
                at: appURL,
                sessionRoot: sessionRoot)
            log.info("Spawned meeting recorder", detail: "\(appURL.path) pid \(recorder.pid)")
            return recorder
        } catch {
            throw SupervisorError.recorderFailedToStart("\(error)")
        }
    }

    /// `NSWorkspace` is AppKit state and must be entered on MainActor. Its
    /// native async overlay suspends MainActor while LaunchServices responds;
    /// it does not block the UI thread like the former semaphore wait did.
    @MainActor
    private static func launchRecorderApplication(at appURL: URL,
                                                  sessionRoot: URL) async throws -> SpawnedMeetingRecorder {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["--session-root", sessionRoot.path]
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        let launchedAt = Date()
        let application = try await NSWorkspace.shared.openApplication(
            at: appURL,
            configuration: configuration)
        guard application.processIdentifier > 0 else {
            throw SupervisorError.recorderFailedToStart(
                "LaunchServices returned no process identifier")
        }
        return SpawnedMeetingRecorder(application: application, launchedAt: launchedAt)
    }

    private func removeStaleStatus(sessionRoot: URL) {
        try? FileManager.default.removeItem(
            at: MeetingRecorderFiles.statusURL(sessionRoot: sessionRoot))
    }

    private func launchReadyRecorder(sessionRoot: URL,
                                     sessionID: UUID) async throws -> SpawnedMeetingRecorder {
        let recorder = try await spawn(sessionRoot: sessionRoot)
        do {
            // The fence may have landed while LaunchServices was spawning the
            // app. Retain and terminate this exact application rather than
            // allowing an untracked recorder to continue capture.
            guard !MeetingRecorderResumeFence.isBlocked(sessionRoot: sessionRoot) else {
                throw SupervisorError.recorderFailedToStart(
                    "session was fenced by a power transition during launch")
            }
            let lease = try waitUntilRecording(
                sessionRoot: sessionRoot,
                sessionID: sessionID,
                recorder: recorder)
            recorder.ownerToken = lease.ownerToken
            return recorder
        } catch {
            await terminateSpawnedRecorder(recorder)
            throw error
        }
    }

    /// Accept readiness only from the process this launch returned, backed by
    /// that process's live token-fenced lease and a successful status exchange
    /// over the control socket. A status mirror written before `listen(2)` or
    /// left by a prior recorder can never satisfy this handshake.
    private func waitUntilRecording(sessionRoot: URL,
                                    sessionID: UUID,
                                    recorder: SpawnedMeetingRecorder) throws -> MeetingSessionLease {
        let layout = MeetingStorageLayout(
            sessionID: sessionID,
            meetingRecordingsDirectory: meetingRecordingsDirectory)
        let deadline = Date().addingTimeInterval(Self.startTimeout)
        while Date() < deadline {
            guard !MeetingRecorderResumeFence.isBlocked(sessionRoot: sessionRoot) else {
                throw SupervisorError.recorderFailedToStart(
                    "session was fenced by a power transition while becoming ready")
            }
            let statusFile = MeetingRecorderStatusFile.read(sessionRoot: sessionRoot)
            if let statusFile,
               statusFile.pid == recorder.pid,
               statusFile.updatedAt >= recorder.launchedAt.addingTimeInterval(-1) {
                if statusFile.status.state == "failed" {
                    throw SupervisorError.recorderFailedToStart(statusFile.lastError ?? "unknown failure")
                }
            }
            let lease = MeetingSessionLock.read(at: layout.lockURL)
            var controlStatus: MeetingCaptureStatus?
            if statusFile?.pid == recorder.pid,
               lease?.ownerPID == recorder.pid,
               lease?.ownerToken != nil {
                controlStatus = try? send(
                    MeetingRecorderRequest(cmd: .status),
                    sessionID: sessionID,
                    timeout: 1).status
            }
            if MeetingRecorderReadiness.accepts(
                statusFile: statusFile,
                lease: lease,
                controlStatus: controlStatus,
                sessionID: sessionID,
                expectedPID: recorder.pid,
                launchedAt: recorder.launchedAt,
                resumeBlocked: MeetingRecorderResumeFence.isBlocked(sessionRoot: sessionRoot),
                executableMatches: isExpectedRecorderProcess(
                    pid: recorder.pid,
                    sessionRoot: sessionRoot),
                isProcessRunning: MeetingSessionLock.processExists) {
                    // Close the final status/control probe window. If the
                    // fence landed after the predicate read, the caller's
                    // catch path terminates this exact spawned application.
                    guard !MeetingRecorderResumeFence.isBlocked(sessionRoot: sessionRoot) else {
                        throw SupervisorError.recorderFailedToStart(
                            "session was fenced by a power transition after readiness")
                    }
                    guard let lease else {
                        throw SupervisorError.recorderFailedToStart("lease disappeared during readiness")
                    }
                    return lease
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw SupervisorError.recorderFailedToStart("no status after \(Int(Self.startTimeout))s")
    }

    /// A failed handshake must not leave an untracked recorder. LaunchServices
    /// keeps the concrete process identity for us, avoiding a recycled-PID kill.
    @discardableResult
    private func terminateSpawnedRecorder(_ recorder: SpawnedMeetingRecorder) async -> Bool {
        log.warning("Terminating recorder that did not become ready",
                    detail: "pid \(recorder.pid)")
        _ = await Self.requestTermination(of: recorder.application, force: false)
        if await waitForTermination(of: recorder.application, attempts: 20) { return true }
        _ = await Self.requestTermination(of: recorder.application, force: true)
        return await waitForTermination(of: recorder.application, attempts: 40)
    }

    private enum StopProgressTerminationResult: Equatable {
        case terminated
        case preservedLongFinalization
        case preservedIdentityAmbiguity
        case failed
    }

    /// Watchdog termination is phase-aware. SIGTERM is itself a recorder stop
    /// request, so the process may legitimately enter draining/encoding during
    /// the grace wait. Re-authenticate that new state before force-killing it.
    private func terminateRecorderForWatchdog(
        _ recorder: SpawnedMeetingRecorder,
        sessionID: UUID,
        sessionRoot: URL,
        layout: MeetingStorageLayout,
        ticket: MeetingRecorderWatchdogTicket
    ) async -> MeetingRecorderWatchdogTerminationFlow.Result {
        await MeetingRecorderWatchdogTerminationFlow.run(
            requestGracefulTermination: {
                _ = await Self.requestTermination(of: recorder.application, force: false)
            },
            waitForGracefulTermination: {
                await self.waitForTermination(of: recorder.application, attempts: 20)
            },
            mayForceTerminate: {
                await self.watchdogMayForceTerminate(
                    recorder: recorder,
                    sessionID: sessionID,
                    sessionRoot: sessionRoot,
                    layout: layout,
                    ticket: ticket)
            },
            requestForceTermination: {
                _ = await Self.requestTermination(of: recorder.application, force: true)
            },
            waitForForceTermination: {
                await self.waitForTermination(of: recorder.application, attempts: 40)
            })
    }

    /// A short stop deadline may send SIGTERM while capture is still draining.
    /// That signal is itself a stop request, so give the recorder its graceful
    /// window and then re-authenticate the durable phase before any force kill.
    private func terminateRecorderForStopProgress(
        snapshot: (id: UUID, root: URL, recorder: SpawnedMeetingRecorder),
        layout: MeetingStorageLayout
    ) async -> StopProgressTerminationResult {
        _ = await Self.requestTermination(of: snapshot.recorder.application, force: false)
        if await waitForTermination(of: snapshot.recorder.application, attempts: 20) {
            return .terminated
        }

        let retainedApplicationPID = await MainActor.run {
            snapshot.recorder.application.processIdentifier
        }
        switch stopProgressDecision(
            snapshot: snapshot,
            layout: layout,
            retainedApplicationPID: retainedApplicationPID).action {
        case .allowLongFinalization:
            return .preservedLongFinalization
        case .failClosed:
            return .preservedIdentityAmbiguity
        case .terminateExpectedRecorder:
            _ = await Self.requestTermination(of: snapshot.recorder.application, force: true)
            return await waitForTermination(of: snapshot.recorder.application, attempts: 40)
                ? .terminated
                : .failed
        }
    }

    private func watchdogMayForceTerminate(
        recorder: SpawnedMeetingRecorder,
        sessionID: UUID,
        sessionRoot: URL,
        layout: MeetingStorageLayout,
        ticket: MeetingRecorderWatchdogTicket
    ) async -> Bool {
        guard let manifest = try? MeetingManifestStore(layout: layout).load() else {
            return false
        }
        switch manifest.state {
        case .finalizing:
            return await finalizationWatchdogAction(
                recorder: recorder,
                sessionID: sessionID,
                sessionRoot: sessionRoot,
                layout: layout,
                ticket: ticket) == .terminateExpectedRecorder
        case .finalized, .discarded:
            return false
        case .recording, .paused:
            let retainedApplicationPID = await MainActor.run {
                recorder.application.processIdentifier
            }
            let lease = MeetingSessionLock.read(at: layout.lockURL)
            return lock.withLock {
                watchdogGeneration.accepts(ticket, activeSessionID: self.sessionID)
                    && self.sessionID == sessionID
                    && self.sessionRoot == sessionRoot
                    && recorderProcess === recorder
            }
                && retainedApplicationPID == recorder.pid
                && lease?.ownerPID == recorder.pid
                && lease?.ownerToken == recorder.ownerToken
                && MeetingSessionLock.processExists(recorder.pid)
                && isExpectedRecorderProcess(pid: recorder.pid, sessionRoot: sessionRoot)
        }
    }

    private func waitForTermination(of application: NSRunningApplication,
                                    attempts: Int) async -> Bool {
        for _ in 0..<attempts {
            if await Self.isTerminated(application) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await Self.isTerminated(application)
    }

    @MainActor
    private static func requestTermination(of application: NSRunningApplication,
                                           force: Bool) -> Bool {
        guard !application.isTerminated else { return true }
        return force ? application.forceTerminate() : application.terminate()
    }

    @MainActor
    private static func isTerminated(_ application: NSRunningApplication) -> Bool {
        application.isTerminated
    }

    @MainActor
    private static func runningApplication(pid: Int32) -> NSRunningApplication? {
        guard let application = NSRunningApplication(processIdentifier: pid),
              !application.isTerminated else { return nil }
        return application
    }

    // MARK: - Watchdog

    private func startWatchdog() {
        let installation = lock.withLock { () -> (DispatchSourceTimer?, MeetingRecorderWatchdogTicket?) in
            let previous = watchdog
            watchdog = nil
            guard let sessionID else { return (previous, nil) }
            return (previous, watchdogGeneration.install(for: sessionID))
        }
        installation.0?.cancel()
        guard let ticket = installation.1 else {
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(deadline: .now() + Self.watchdogInterval, repeating: Self.watchdogInterval)
        timer.setEventHandler { [weak self, operations] in
            guard let supervisor = self else { return }
            Task.detached(priority: .utility) { [supervisor, operations] in
                do {
                    try await operations.run(named: "watchdog") {
                        await supervisor.checkRecorderAlive(ticket: ticket)
                    }
                } catch {
                    log.error("Meeting recorder watchdog operation failed",
                              detail: "\(error)")
                }
            }
        }
        lock.withLock {
            guard watchdogGeneration.accepts(ticket, activeSessionID: sessionID) else {
                timer.cancel()
                timer.resume()
                return
            }
            watchdog = timer
            timer.resume()
        }
    }

    private func finalizationWatchdogAction(
        recorder: SpawnedMeetingRecorder,
        sessionID id: UUID,
        sessionRoot root: URL,
        layout: MeetingStorageLayout,
        ticket: MeetingRecorderWatchdogTicket,
        now: Date = Date()
    ) async -> MeetingRecorderFinalizationWatchdogTracker.Action {
        let retainedApplicationPID = await MainActor.run {
            recorder.application.processIdentifier
        }
        let supervisionMatches = lock.withLock {
            watchdogGeneration.accepts(ticket, activeSessionID: sessionID)
                && sessionID == id
                && sessionRoot == root
                && recorderProcess === recorder
                && !stopping
                && !respawning
        }
        let manifest = try? MeetingManifestStore(layout: layout).load()
        let statusFile = MeetingRecorderStatusFile.read(sessionRoot: root)
        let lease = MeetingSessionLock.read(at: layout.lockURL)
        let processExists = MeetingSessionLock.processExists(recorder.pid)
        let executableMatches = processExists
            && isExpectedRecorderProcess(pid: recorder.pid, sessionRoot: root)
        let phase = MeetingRecorderWatchdogFinalizationPolicy.authenticatedPhase(
            manifest: manifest,
            statusFile: statusFile,
            lease: lease,
            sessionID: id,
            supervisionMatches: supervisionMatches,
            retainedPID: recorder.pid,
            retainedApplicationPID: retainedApplicationPID,
            retainedOwnerToken: recorder.ownerToken,
            now: now,
            processExists: processExists,
            executableMatches: executableMatches)

        return lock.withLock {
            guard watchdogGeneration.accepts(ticket, activeSessionID: sessionID),
                  sessionID == id,
                  sessionRoot == root,
                  recorderProcess === recorder,
                  !stopping,
                  !respawning else {
                finalizationTracker.reset()
                return .failClosed
            }
            // A prior failed recording probe cannot carry over and kill a
            // recorder that has legitimately moved into finalization.
            healthTracker.reset()
            return finalizationTracker.observe(
                authenticatedPhase: phase,
                pid: recorder.pid,
                ownerToken: recorder.ownerToken,
                now: now,
                drainingTimeout: Self.stopProgressTimeout,
                encodingTimeout: Self.stopTimeout)
        }
    }

    /// Resolves a manifest after the lifetime guard has been acquired. `true`
    /// means the caller must not enter the recorder-respawn path.
    func resolveGuardedWatchdogState(
        sessionID id: UUID,
        sessionRoot root: URL,
        layout: MeetingStorageLayout,
        expectedPID: Int32,
        ticket: MeetingRecorderWatchdogTicket?
    ) -> Bool {
        let manifest: MeetingManifest
        do {
            guard let loaded = try MeetingManifestStore(layout: layout).load() else {
                log.error("Meeting watchdog found no manifest under the lifetime guard",
                          detail: id.uuidString)
                return true
            }
            manifest = loaded
        } catch {
            log.error("Meeting watchdog could not load guarded manifest",
                      detail: "\(id.uuidString): \(error)")
            return true
        }

        let exactRecorderIsLive = MeetingSessionLock.processExists(expectedPID)
            && isExpectedRecorderProcess(pid: expectedPID, sessionRoot: root)
        switch MeetingRecorderWatchdogFinalizationPolicy.guardedAction(
            manifest: manifest,
            exactRecorderIsLive: exactRecorderIsLive) {
        case .leaveOwnerUntouched:
            log.warning("Meeting watchdog left live terminal recorder untouched",
                        detail: "\(id.uuidString) pid \(expectedPID)")
            return true
        case .recoverWithoutRespawn:
            do {
                let terminalState = try MeetingSessionController.finalizeOrDiscardGuardedOrphan(
                    sessionID: id,
                    layout: layout,
                    manifest: manifest)
                log.info(
                    terminalState == .finalized
                        ? "Watchdog recovered dead finalizing recorder"
                        : "Watchdog discarded empty dead finalizing recorder",
                    detail: id.uuidString)
                clearSession(ifCurrent: ticket)
            } catch {
                log.error("Watchdog guarded finalization failed; artifacts preserved",
                          detail: "\(id.uuidString): \(error)")
            }
            return true
        case .clearTerminalSession:
            log.info("Meeting recorder finished on its own", detail: id.uuidString)
            clearSession(ifCurrent: ticket)
            return true
        case .resumeRecording:
            return false
        case .failClosed:
            log.error("Meeting watchdog refused ambiguous guarded recovery",
                      detail: id.uuidString)
            return true
        }
    }

    private func handleWatchdogTerminalState(
        manifest: MeetingManifest,
        recorder: SpawnedMeetingRecorder?,
        sessionID id: UUID,
        sessionRoot root: URL,
        layout: MeetingStorageLayout,
        lease: MeetingSessionLease?,
        expectedPID: Int32,
        ticket: MeetingRecorderWatchdogTicket
    ) async {
        lock.withLock {
            healthTracker.reset()
            if manifest.state != .finalizing {
                finalizationTracker.reset()
            }
        }

        // A free guard proves the finalizer owner is gone. Resolve terminal
        // state before considering liveness timers, and never relaunch it.
        if let recoveryGuard = await acquireRecoveryGuard(
            layout: layout,
            observedLease: lease,
            waitForRelease: false) {
            _ = resolveGuardedWatchdogState(
                sessionID: id,
                sessionRoot: root,
                layout: layout,
                expectedPID: expectedPID,
                ticket: ticket)
            recoveryGuard.release()
            return
        }

        guard manifest.state == .finalizing,
              let recorder,
              recorder.pid == expectedPID else {
            // A terminal owner still holds the authoritative guard. Identity
            // ambiguity cannot authorize either a signal or a respawn.
            return
        }

        let action = await finalizationWatchdogAction(
            recorder: recorder,
            sessionID: id,
            sessionRoot: root,
            layout: layout,
            ticket: ticket)
        switch action {
        case .allowGrace:
            return
        case .failClosed:
            log.warning("Meeting finalizer ownership was not exactly authenticated",
                        detail: id.uuidString)
            return
        case .terminateExpectedRecorder:
            // Re-read immediately before the first signal. A phase or identity
            // transition starts a fresh allowance and wins this race.
            guard await finalizationWatchdogAction(
                recorder: recorder,
                sessionID: id,
                sessionRoot: root,
                layout: layout,
                ticket: ticket) == .terminateExpectedRecorder else {
                return
            }
            log.error("Meeting finalizer exceeded its authenticated phase deadline",
                      detail: "\(id.uuidString) pid \(expectedPID)")
            let result = await terminateRecorderForWatchdog(
                recorder,
                sessionID: id,
                sessionRoot: root,
                layout: layout,
                ticket: ticket)
            guard result == .terminated else {
                if case .failed = result {
                    log.error("Meeting finalizer did not terminate; guard remains authoritative",
                              detail: "\(id.uuidString) pid \(expectedPID)")
                }
                return
            }
            guard let recoveryGuard = await acquireRecoveryGuard(
                layout: layout,
                observedLease: MeetingSessionLock.read(at: layout.lockURL),
                waitForRelease: true) else {
                log.error("Terminated meeting finalizer did not release lifetime guard",
                          detail: id.uuidString)
                return
            }
            _ = resolveGuardedWatchdogState(
                sessionID: id,
                sessionRoot: root,
                layout: layout,
                expectedPID: expectedPID,
                ticket: ticket)
            recoveryGuard.release()
        }
    }

    private func checkRecorderAlive(ticket: MeetingRecorderWatchdogTicket) async {
        let snapshot: (id: UUID?, root: URL?, isStopping: Bool,
                       isRespawning: Bool, process: SpawnedMeetingRecorder?) = lock.withLock {
            guard watchdogGeneration.accepts(ticket, activeSessionID: sessionID) else {
                return (nil, nil, false, false, nil)
            }
            return (sessionID, sessionRoot, stopping, respawning, recorderProcess)
        }
        guard let id = snapshot.id, let root = snapshot.root else {
            log.debug("Ignoring stale meeting recorder watchdog callback",
                      detail: ticket.sessionID.uuidString)
            return
        }
        guard !snapshot.isStopping, !snapshot.isRespawning else { return }

        let layout = MeetingStorageLayout(sessionID: id, meetingRecordingsDirectory: meetingRecordingsDirectory)
        let lease = MeetingSessionLock.read(at: layout.lockURL)
        // The retained LaunchServices object is the process we supervise. The
        // lease may be absent/corrupt precisely when health checking matters,
        // so it cannot redirect a kill toward some other PID.
        let expectedPID = snapshot.process?.pid ?? lease?.ownerPID ?? -1
        let expectedToken = snapshot.process?.ownerToken ?? lease?.ownerToken
        let processExists = MeetingSessionLock.processExists(expectedPID)
        let executableMatches = processExists
            && isExpectedRecorderProcess(pid: expectedPID, sessionRoot: root)
        let manifest = try? MeetingManifestStore(layout: layout).load()
        if let manifest,
           manifest.state == .finalizing
            || manifest.state == .finalized
            || manifest.state == .discarded {
            await handleWatchdogTerminalState(
                manifest: manifest,
                recorder: snapshot.process,
                sessionID: id,
                sessionRoot: root,
                layout: layout,
                lease: lease,
                expectedPID: expectedPID,
                ticket: ticket)
            return
        }
        let statusFile = MeetingRecorderStatusFile.read(sessionRoot: root)
        var controlStatus: MeetingCaptureStatus?
        if executableMatches,
           expectedToken != nil {
            controlStatus = try? send(
                MeetingRecorderRequest(cmd: .status),
                sessionID: id,
                timeout: 1).status
        }
        let isHealthy: Bool
        if let expectedToken {
            isHealthy = MeetingRecorderHealth.accepts(
                statusFile: statusFile,
                lease: lease,
                controlStatus: controlStatus,
                sessionID: id,
                expectedPID: expectedPID,
                expectedOwnerToken: expectedToken,
                now: Date(),
                processExists: processExists,
                executableMatches: executableMatches)
        } else {
            // Tokenless legacy leases can be decoded for recovery, but cannot
            // authenticate a recorder for ongoing supervision.
            isHealthy = false
        }
        let healthAction = lock.withLock { () -> MeetingRecorderHealthTracker.Action in
            guard watchdogGeneration.accepts(ticket, activeSessionID: sessionID),
                  !stopping,
                  !respawning else { return .healthy }
            finalizationTracker.reset()
            return healthTracker.observe(
                isHealthy: isHealthy,
                pid: expectedPID,
                ownerToken: expectedToken,
                processExists: processExists,
                executableMatches: executableMatches)
        }
        switch healthAction {
        case .healthy:
            return
        case .awaitConfirmation:
            log.warning("Meeting recorder health probe failed; awaiting confirmation",
                        detail: "\(id.uuidString) pid \(expectedPID)")
            return
        case .terminateExpectedRecorder:
            // The recorder may have autonomously crossed the one-way terminal
            // boundary after the failed health probe. Terminal state is never
            // a recording-respawn state and gets its own phase allowance.
            if let currentManifest = try? MeetingManifestStore(layout: layout).load(),
               currentManifest.state == .finalizing
                || currentManifest.state == .finalized
                || currentManifest.state == .discarded {
                await handleWatchdogTerminalState(
                    manifest: currentManifest,
                    recorder: snapshot.process,
                    sessionID: id,
                    sessionRoot: root,
                    layout: layout,
                    lease: MeetingSessionLock.read(at: layout.lockURL),
                    expectedPID: expectedPID,
                    ticket: ticket)
                return
            }
            guard let recorder = snapshot.process,
                  recorder.pid == expectedPID,
                  recorder.ownerToken == expectedToken,
                  isExpectedRecorderProcess(pid: expectedPID, sessionRoot: root) else {
                // Identity changed between observation and action. Never kill
                // by PID alone; the next guard probe will arbitrate safely.
                return
            }
            if let currentLease = MeetingSessionLock.read(at: layout.lockURL),
               (currentLease.ownerPID != expectedPID
                || currentLease.ownerToken != expectedToken) {
                // A different owner published between probes. The guard will
                // keep its files safe; this watchdog no longer owns a target.
                return
            }
            log.error("Meeting recorder is live but unresponsive; terminating exact process",
                      detail: "\(id.uuidString) pid \(expectedPID)")
            let terminationResult = await terminateRecorderForWatchdog(
                recorder,
                sessionID: id,
                sessionRoot: root,
                layout: layout,
                ticket: ticket)
            guard terminationResult == .terminated else {
                if terminationResult == .failed {
                    log.error("Meeting recorder did not terminate; guard remains authoritative",
                              detail: "\(id.uuidString) pid \(expectedPID)")
                }
                // SIGTERM may have started a legitimate finalizer. The next
                // tick observes its phase with a fresh grace interval.
                return
            }
        case .recoverWithoutTermination:
            if processExists {
                log.warning("Meeting recorder lease PID was reused; refusing to terminate it",
                            detail: "\(id.uuidString) pid \(expectedPID)")
            }
        }

        // Only the lifetime guard grants permission to inspect terminal state
        // and respawn. A wedged recorder must release it through process death;
        // a recycled PID is ignored only after this guard is acquired.
        guard let recoveryGuard = await acquireRecoveryGuard(
            layout: layout,
            observedLease: lease,
            waitForRelease: healthAction == .terminateExpectedRecorder) else {
            log.warning("Meeting recorder recovery deferred; lifetime guard is still held",
                        detail: id.uuidString)
            return
        }

        // Re-read only after gaining mutation authority. A recorder can move
        // from recording into finalizing between the failed health probe and
        // process exit; that state is recovered in place and never respawned.
        if resolveGuardedWatchdogState(
            sessionID: id,
            sessionRoot: root,
            layout: layout,
            expectedPID: expectedPID,
            ticket: ticket) {
            recoveryGuard.release()
            return
        }

        // Sleep/power-off fencing is a durable user-consent boundary. Recovery
        // owns finalization of a fenced session; the watchdog must never turn a
        // power transition into a fresh background capture on wake.
        if MeetingRecorderResumeFence.isBlocked(sessionRoot: root) {
            recoveryGuard.release()
            log.warning("Meeting recorder respawn blocked by power-transition fence",
                        detail: id.uuidString)
            clearSession(ifCurrent: ticket)
            return
        }

        let decision: (attempt: Int?, exhausted: Bool) = lock.withLock {
            guard sessionID == id,
                  watchdogGeneration.accepts(ticket, activeSessionID: sessionID),
                  !stopping,
                  !respawning else {
                return (nil, false)
            }
            guard respawnCount < Self.maxRespawns else {
                return (nil, true)
            }
            respawnCount += 1
            respawning = true
            healthTracker.reset()
            finalizationTracker.reset()
            return (respawnCount, false)
        }
        // The recorder can acquire only after our recovery proof releases the
        // same lifetime guard. No file mutation happens between these steps.
        recoveryGuard.release()

        if decision.exhausted {
            log.error("Meeting recorder exceeded respawn budget; leaving session for recovery",
                      detail: id.uuidString)
            clearSession(ifCurrent: ticket)
            return
        }
        guard let attempt = decision.attempt else { return }
        defer {
            lock.withLock {
                guard sessionID == ticket.sessionID,
                      watchdogGeneration.accepts(ticket, activeSessionID: sessionID) else { return }
                respawning = false
            }
        }
        log.warning("Meeting recorder unhealthy; respawning to resume",
                    detail: "\(id.uuidString) attempt \(attempt)/\(Self.maxRespawns)")
        do {
            removeStaleStatus(sessionRoot: root)
            let recorder = try await launchReadyRecorder(
                sessionRoot: root,
                sessionID: id)
            lock.withLock {
                guard sessionID == id,
                      watchdogGeneration.accepts(ticket, activeSessionID: sessionID) else { return }
                recorderProcess = recorder
            }
            log.info("Meeting recorder resumed after respawn", detail: id.uuidString)
        } catch {
            log.error("Meeting recorder respawn failed", detail: "\(error)")
        }
    }

    /// Attempts to become the sole mutation authority. For a terminated exact
    /// recorder we briefly wait for kernel process teardown to release flock;
    /// dead/PID-reuse cases get a single nonblocking proof.
    private func acquireRecoveryGuard(
        layout: MeetingStorageLayout,
        observedLease: MeetingSessionLease?,
        waitForRelease: Bool
    ) async -> MeetingSessionLock? {
        let deadline = Date().addingTimeInterval(waitForRelease ? 5 : 0)
        repeat {
            let observedOwnerIsExpected = observedLease.map {
                MeetingSessionLock.processExists($0.ownerPID)
                    && isExpectedRecorderProcess(
                        pid: $0.ownerPID,
                        sessionRoot: layout.root)
            } ?? false
            let candidate = MeetingSessionLock(layout: layout)
            do {
                _ = try candidate.acquire(isProcessRunning: { pid in
                    if pid == observedLease?.ownerPID {
                        return observedOwnerIsExpected
                    }
                    return MeetingSessionLock.processExists(pid)
                })
                return candidate
            } catch {
                if !waitForRelease || Date() >= deadline { return nil }
                try? await Task.sleep(for: .milliseconds(100))
            }
        } while Date() < deadline
        return nil
    }

    // MARK: - Stop progress

    /// The stop request has been accepted but has not answered. Only a durable
    /// post-drain phase with a matching authenticated status mirror gets the
    /// long encode allowance. Everything earlier remains on the short deadline
    /// and is actionable only after a fresh, exact identity proof.
    private func resolveStopProgressDeadline(
        snapshot: (id: UUID, root: URL, recorder: SpawnedMeetingRecorder)
    ) async throws -> Bool {
        let layout = MeetingStorageLayout(
            sessionID: snapshot.id,
            meetingRecordingsDirectory: meetingRecordingsDirectory)
        let retainedApplicationPID = await MainActor.run {
            snapshot.recorder.application.processIdentifier
        }
        let decision = stopProgressDecision(
            snapshot: snapshot,
            layout: layout,
            retainedApplicationPID: retainedApplicationPID)

        switch decision.action {
        case .allowLongFinalization:
            log.info("Meeting stop made durable progress; retaining long response allowance",
                     detail: snapshot.id.uuidString)
            return true
        case .failClosed:
            throw SupervisorError.controlUnavailable(
                "stop made no durable progress, but exact recorder identity could not be proven")
        case .terminateExpectedRecorder:
            // Capture may finish draining while the first proof is assembled.
            // Re-read the durable phase, status mirror, lease, and executable
            // immediately before termination; an encoding transition wins.
            let finalDecision = stopProgressDecision(
                snapshot: snapshot,
                layout: layout,
                retainedApplicationPID: retainedApplicationPID)
            switch finalDecision.action {
            case .allowLongFinalization:
                log.info("Meeting stop crossed into authenticated encoding before termination",
                         detail: snapshot.id.uuidString)
                return true
            case .failClosed:
                throw SupervisorError.controlUnavailable(
                    "stop identity changed before exact recorder termination")
            case .terminateExpectedRecorder:
                break
            }
            log.error("Meeting stop made no durable progress; terminating exact recorder",
                      detail: "\(snapshot.id.uuidString) pid \(snapshot.recorder.pid)")
            let terminationResult = await terminateRecorderForStopProgress(
                snapshot: snapshot,
                layout: layout)
            switch terminationResult {
            case .preservedLongFinalization:
                log.info("Meeting stop crossed into authenticated encoding after graceful termination",
                         detail: snapshot.id.uuidString)
                return true
            case .preservedIdentityAmbiguity:
                throw SupervisorError.controlUnavailable(
                    "stop identity changed after graceful termination; refusing to force-kill")
            case .failed:
                throw SupervisorError.controlUnavailable(
                    "stop made no durable progress and the exact recorder did not terminate")
            case .terminated:
                break
            }
            guard let recoveryGuard = await acquireRecoveryGuard(
                layout: layout,
                observedLease: finalDecision.lease,
                waitForRelease: true) else {
                throw SupervisorError.controlUnavailable(
                    "exact recorder terminated but its lifetime guard did not release")
            }
            recoveryGuard.release()
            throw SupervisorError.controlUnavailable(
                "stop made no durable progress; exact recorder terminated for guarded recovery")
        }
    }

    private func stopProgressDecision(
        snapshot: (id: UUID, root: URL, recorder: SpawnedMeetingRecorder),
        layout: MeetingStorageLayout,
        retainedApplicationPID: Int32
    ) -> (action: MeetingRecorderStopProgressPolicy.Action, lease: MeetingSessionLease?) {
        let supervisionMatches = lock.withLock {
            sessionID == snapshot.id
                && sessionRoot == snapshot.root
                && recorderProcess === snapshot.recorder
                && stopping
        }
        let manifest = try? MeetingManifestStore(layout: layout).load()
        let statusFile = MeetingRecorderStatusFile.read(sessionRoot: snapshot.root)
        let lease = MeetingSessionLock.read(at: layout.lockURL)
        let processExists = MeetingSessionLock.processExists(snapshot.recorder.pid)
        let executableMatches = processExists
            && isExpectedRecorderProcess(pid: snapshot.recorder.pid, sessionRoot: snapshot.root)
        let action = MeetingRecorderStopProgressPolicy.action(
            manifest: manifest,
            statusFile: statusFile,
            sessionID: snapshot.id,
            supervisionMatches: supervisionMatches,
            retainedPID: snapshot.recorder.pid,
            retainedApplicationPID: retainedApplicationPID,
            retainedOwnerToken: snapshot.recorder.ownerToken,
            lease: lease,
            now: Date(),
            processExists: processExists,
            executableMatches: executableMatches)
        return (action, lease)
    }

    // MARK: - Socket client

    private func sendStop(
        _ request: MeetingRecorderRequest,
        snapshot: (id: UUID, root: URL, recorder: SpawnedMeetingRecorder)
    ) async throws -> MeetingRecorderResponse {
        let path = MeetingRecorderFiles.controlSocketURL(sessionID: snapshot.id).path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SupervisorError.controlUnavailable("socket(): errno \(errno)") }
        defer { close(fd) }

        var tv = timeval(tv_sec: Int(Self.stopTimeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw SupervisorError.controlUnavailable("socket path too long")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: Array(path.utf8))
        }
        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            throw SupervisorError.controlUnavailable("connect(): errno \(errno)")
        }

        var payload = try MeetingRecorderWire.encoder.encode(request)
        payload.append(0x0A)
        let written = payload.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        guard written else { throw SupervisorError.controlUnavailable("write(): errno \(errno)") }

        let startedAt = Date()
        let progressDeadline = startedAt.addingTimeInterval(Self.stopProgressTimeout)
        let responseDeadline = startedAt.addingTimeInterval(Self.stopTimeout)
        var progressObserved = false
        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)

        while response.count < 1_048_576, !response.contains(0x0A) {
            let deadline = progressObserved ? responseDeadline : min(progressDeadline, responseDeadline)
            if try !waitForSocketReadable(fd, until: deadline) {
                if progressObserved {
                    throw SupervisorError.controlUnavailable("no response")
                }
                // Close the timeout/data-arrival race before inspecting or
                // terminating anything.
                if try waitForSocketReadable(fd, until: Date()) {
                    continue
                }
                progressObserved = try await resolveStopProgressDeadline(snapshot: snapshot)
                continue
            }
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else {
                throw SupervisorError.controlUnavailable("no response")
            }
            response.append(contentsOf: chunk[0..<n])
        }
        guard let newline = response.firstIndex(of: 0x0A) else {
            throw SupervisorError.controlUnavailable("no response")
        }
        return try MeetingRecorderWire.decoder.decode(
            MeetingRecorderResponse.self,
            from: response[..<newline])
    }

    private func waitForSocketReadable(_ fd: Int32, until deadline: Date) throws -> Bool {
        while true {
            let remainingMilliseconds = max(
                0,
                Int(ceil(deadline.timeIntervalSinceNow * 1_000)))
            var descriptor = pollfd(
                fd: fd,
                events: Int16(POLLIN | POLLHUP | POLLERR),
                revents: 0)
            let result = Darwin.poll(
                &descriptor,
                1,
                Int32(min(remainingMilliseconds, Int(Int32.max))))
            if result > 0 { return true }
            if result == 0 { return false }
            if errno == EINTR { continue }
            throw SupervisorError.controlUnavailable("poll(): errno \(errno)")
        }
    }

    private func send(_ request: MeetingRecorderRequest,
                      sessionID: UUID,
                      timeout: TimeInterval) throws -> MeetingRecorderResponse {
        let path = MeetingRecorderFiles.controlSocketURL(sessionID: sessionID).path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SupervisorError.controlUnavailable("socket(): errno \(errno)") }
        defer { close(fd) }

        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw SupervisorError.controlUnavailable("socket path too long")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: Array(path.utf8))
        }
        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            throw SupervisorError.controlUnavailable("connect(): errno \(errno)")
        }

        var payload = try MeetingRecorderWire.encoder.encode(request)
        payload.append(0x0A)
        let written = payload.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        guard written else { throw SupervisorError.controlUnavailable("write(): errno \(errno)") }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while response.count < 1_048_576, !response.contains(0x0A) {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            response.append(contentsOf: chunk[0..<n])
        }
        guard let newline = response.firstIndex(of: 0x0A) else {
            throw SupervisorError.controlUnavailable("no response")
        }
        return try MeetingRecorderWire.decoder.decode(MeetingRecorderResponse.self,
                                                      from: response[..<newline])
    }
}
