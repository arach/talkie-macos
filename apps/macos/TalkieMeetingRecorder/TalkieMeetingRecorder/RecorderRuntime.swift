// The recorder process's whole life: load session.json, run one
// MeetingCaptureSession, keep status.json fresh, answer the control socket,
// and EXIT the moment the session ends. Spawn-per-session is the core
// shutdown guarantee — there is no idle daemon mode to leak.
//
// Ways this process ends, all of them finalizing first when there is anything
// to finalize:
//   - `stop` / `discard` over the control socket (the supervisor's path)
//   - SIGTERM / SIGINT (activity monitor, logout, a desperate operator)
//   - the session-duration ceiling from session.json
//   - a start failure (status.json carries the error; exit non-zero)
// `kill -9` is the one un-graceful path, and the durability ladder already
// bounds it: committed segments survive, the supervisor's recovery finalizes.

import AppKit
import AVFoundation
import Foundation
import TalkieMeetingCore

private let log = Log(.audio)

final class RecorderRuntime {

    private enum StartupError: LocalizedError {
        case resumeRequiresFreshUserAction

        var errorDescription: String? {
            "This meeting session cannot resume after a power transition; start a new recording."
        }
    }

    /// How often status.json is refreshed between state changes. Readers treat
    /// a file much older than this as stale and fall back to the lease.
    static let statusInterval: TimeInterval = 2

    private let sessionRoot: URL
    private let config: MeetingRecorderSessionConfig
    private let session: MeetingCaptureSession
    private var controlServer: ControlServer?
    private var statusTimer: DispatchSourceTimer?
    private var ceilingTimer: DispatchSourceTimer?
    private var signalSources: [DispatchSourceSignal] = []
    private var powerObservers: [NSObjectProtocol] = []
    private let lifecycleGate = MeetingRecorderLifecycleGate()
    private let statusFileLock = NSLock()
    private var statusWritesEnabled = true

    init(sessionRoot: URL) throws {
        self.sessionRoot = sessionRoot
        self.config = try MeetingRecorderSessionConfig.load(sessionRoot: sessionRoot)

        let scope: SystemAudioTapService.Scope = config.scopeKind == .global
            ? .global
            : .processes(bundleIDs: config.bundleIDs)
        let micSource = EngineMicSource(preferredDeviceUID: config.micDeviceUID)
        self.session = MeetingCaptureSession(
            configuration: .init(
                sessionID: config.sessionID,
                meetingRecordingsDirectory: config.meetingRecordingsDirectory,
                audioDirectory: config.audioDirectory,
                scope: scope,
                scopedBundleIDs: config.bundleIDs,
                title: config.title,
                ownerBundleID: Bundle.main.bundleIdentifier ?? "to.talkie.recorder"
            ),
            micSource: micSource
        )
    }

    func start() throws {
        guard MeetingRecorderResumeFence.permitsAutomaticResume(
            recordedBootSessionID: config.bootSessionID,
            currentBootSessionID: MeetingBootSession.currentIdentifier,
            isPowerTransitionBlocked: MeetingRecorderResumeFence.isBlocked(sessionRoot: sessionRoot)
        ) else {
            throw StartupError.resumeRequiresFreshUserAction
        }
        installPowerObservers()
        installSignalHandlers()

        let server = ControlServer(
            socketURL: MeetingRecorderFiles.controlSocketURL(sessionID: config.sessionID),
            handler: { [weak self] request in
                self?.handle(request) ?? MeetingRecorderResponse(ok: false, error: "shutting down")
            },
            afterResponse: { [weak self] command in
                if command == .stop || command == .discard {
                    self?.exitAfterSessionEnd(owner: .controlCommand)
                }
            }
        )
        session.onLeaseLost = { [weak self] error in
            self?.exitAfterLeaseLoss(error)
        }
        try MeetingRecorderStartupTransaction.run(
            startCapture: { try self.session.start() },
            startControl: { try server.start() },
            cleanupControl: { server.shutdown() },
            rollbackCapture: { try? self.session.rollbackStartup() }
        )
        controlServer = server
        session.onCaptureFailure = { [weak self] error in
            self?.exitAfterCaptureFailure(error)
        }

        // `recording` is a readiness promise: publish it only after the control
        // socket is listening, so an immediate stop cannot miss this process.
        session.onStateChange = { [weak self] in self?.writeStatus() }
        writeStatus()
        startStatusTimer()
        startCeilingTimer()
        log.info("Recorder running", detail: config.sessionID.uuidString)
    }

    /// A start failure the spawner must see: status.json carries the message.
    static func writeFailure(sessionRoot: URL, error: Error) {
        var status = MeetingCaptureStatus(state: "failed")
        status.sessionID = try? MeetingRecorderSessionConfig.load(sessionRoot: sessionRoot).sessionID.uuidString
        MeetingRecorderStatusFile(pid: getpid(), updatedAt: Date(), status: status,
                                  lastError: "\(error)").write(sessionRoot: sessionRoot)
    }

    // MARK: - Control

    private func handle(_ request: MeetingRecorderRequest) -> MeetingRecorderResponse {
        switch request.cmd {
        case .status:
            return lifecycleGate.perform {
                MeetingRecorderResponse(ok: true, status: session.status())
            } ?? shuttingDownResponse()
        case .addUserNote:
            guard let id = request.noteID, let text = request.noteText else {
                return MeetingRecorderResponse(ok: false, error: "addUserNote requires noteID and noteText")
            }
            return lifecycleGate.perform {
                do {
                    let note = try session.addUserNote(id: id, text: text)
                    return MeetingRecorderResponse(ok: true, userNote: note)
                } catch {
                    return MeetingRecorderResponse(ok: false, error: "\(error)")
                }
            } ?? shuttingDownResponse()
        case .pause:
            return lifecycleGate.perform {
                do {
                    try session.pause()
                    return MeetingRecorderResponse(ok: true, status: session.status())
                } catch {
                    return MeetingRecorderResponse(ok: false, error: "\(error)")
                }
            } ?? shuttingDownResponse()
        case .resume:
            return lifecycleGate.perform {
                do {
                    try session.resume()
                    return MeetingRecorderResponse(ok: true, status: session.status())
                } catch {
                    return MeetingRecorderResponse(ok: false, error: "\(error)")
                }
            } ?? shuttingDownResponse()
        case .stop:
            return lifecycleGate.performTerminal(owner: .controlCommand) {
                do {
                    let result = try session.stop(reason: request.reason ?? .user)
                    persistStopResult(result)
                    return MeetingRecorderResponse(ok: true, stopResult: result)
                } catch {
                    return MeetingRecorderResponse(ok: false, error: "\(error)")
                }
            } ?? shuttingDownResponse()
        case .discard:
            return lifecycleGate.performTerminal(owner: .controlCommand) {
                do {
                    try session.discard()
                    return MeetingRecorderResponse(ok: true)
                } catch {
                    return MeetingRecorderResponse(ok: false, error: "\(error)")
                }
            } ?? shuttingDownResponse()
        }
    }

    private func shuttingDownResponse() -> MeetingRecorderResponse {
        MeetingRecorderResponse(ok: false, error: "recorder is already shutting down")
    }

    // MARK: - Shutdown paths

    /// stop/discard answered over the socket: the response is already written;
    /// tear down and exit. Also the terminal step of every other path.
    private func exitAfterSessionEnd(owner: MeetingRecorderLifecycleGate.TerminalOwner) {
        // A response for a losing control command is still delivered by the
        // socket server. It must not exit underneath the signal/ceiling path
        // that already owns finalization.
        guard lifecycleGate.isTerminalOwned(by: owner) else { return }

        statusTimer?.cancel()
        ceilingTimer?.cancel()
        controlServer?.shutdown()
        writeTerminalStatus(session.status())
        log.info("Recorder exiting", detail: config.sessionID.uuidString)
        exit(session.isRecording ? 1 : 0)
    }

    /// A replacement recorder fenced this process out of `session.lock`.
    /// Do not stop/finalize or write status: all of those files now belong to
    /// the replacement. Process exit tears down the old audio graph immediately.
    private func exitAfterLeaseLoss(_ error: Error) {
        guard lifecycleGate.performTerminal(owner: .leaseLoss, {}) != nil else { return }

        statusTimer?.cancel()
        ceilingTimer?.cancel()
        disableStatusWrites()
        log.error("Recorder exiting after lease ownership loss",
                  detail: "\(error)")
        exit(75)
    }

    /// A durable writer or manifest failure means capture can no longer honor
    /// its recording promise. Finalize whatever committed, publish one failed
    /// terminal status, and exit non-zero so supervision never presents the
    /// process as a healthy recorder.
    private func exitAfterCaptureFailure(_ error: Error) {
        let detail = error.localizedDescription
        guard lifecycleGate.performTerminal(owner: .captureFailure, { () -> Void in
            log.error("Recorder stopping after capture failure", detail: detail)
            do {
                let result = try session.stop(reason: .captureFailed)
                persistStopResult(result)
            } catch MeetingCaptureSessionError.notRecording {
                // The failure may have removed the active session while
                // unwinding. The failed status below remains authoritative.
            } catch {
                log.error("Recorder capture-failure finalize failed; manifest preserved",
                          detail: "\(error)")
            }

            var status = session.status()
            status.state = "failed"
            status.sessionID = config.sessionID.uuidString
            status.captureFailure = detail
            writeTerminalStatus(status, lastError: detail)
        }) != nil else { return }

        statusTimer?.cancel()
        ceilingTimer?.cancel()
        controlServer?.shutdown()
        exit(74)
    }

    /// SIGTERM/SIGINT and the ceiling: stop in-process, then exit.
    private func stopAndExit(reason: MeetingStopReason, trigger: String) {
        // A control stop/discard may already be finalizing on the socket
        // thread. Returning leaves that owner alive long enough to persist its
        // result and write the response; POSIX signals are installed ignored.
        guard lifecycleGate.performTerminal(owner: .runtimeTrigger, { () -> Void in
            log.warning("Recorder stopping", detail: trigger)
            do {
                let result = try session.stop(reason: reason)
                persistStopResult(result)
            } catch MeetingCaptureSessionError.notRecording {
                // Already terminal inside this process — just exit.
            } catch {
                // Finalize failed: the manifest is preserved in `finalizing`;
                // the supervisor's recovery sweep finishes the job.
                log.error("Recorder stop failed; manifest preserved", detail: "\(error)")
                var status = session.status()
                status.state = "failed"
                writeTerminalStatus(status, lastError: "\(error)")
                controlServer?.shutdown()
                exit(1)
            }
        }) != nil else { return }
        exitAfterSessionEnd(owner: .runtimeTrigger)
    }

    private func persistStopResult(_ result: MeetingCaptureStopResult) {
        guard let data = try? MeetingManifestStore.encoder.encode(result) else { return }
        try? data.write(to: MeetingRecorderFiles.stopResultURL(sessionRoot: sessionRoot),
                        options: .atomic)
    }

    private func installSignalHandlers() {
        for signalNumber in [SIGTERM, SIGINT] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [weak self] in
                self?.stopAndExit(reason: .user, trigger: "signal \(signalNumber)")
            }
            source.resume()
            signalSources.append(source)
        }
    }

    /// The recorder can outlive TalkieAgent, so it owns an independent power
    /// transition hook. Persist the no-respawn fence before checkpointing the
    /// session; wake is a defensive stop only and never a resume trigger.
    private func installPowerObservers() {
        guard powerObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter

        powerObservers.append(center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handlePowerTransition(.systemSleep, trigger: "system will sleep")
        })

        powerObservers.append(center.addObserver(
            forName: NSWorkspace.willPowerOffNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handlePowerTransition(.powerOff, trigger: "system will power off")
        })

        powerObservers.append(center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handlePowerTransition(
                .systemSleep,
                trigger: "system woke before recorder checkpointed")
        })
    }

    private func handlePowerTransition(
        _ reason: MeetingRecorderResumeFence.Reason,
        trigger: String
    ) {
        do {
            try MeetingRecorderResumeFence.block(sessionRoot: sessionRoot, reason: reason)
        } catch {
            log.error("Could not persist meeting power-transition fence",
                      detail: "\(config.sessionID.uuidString): \(error)")
        }
        stopAndExit(reason: .systemSleep, trigger: trigger)
    }

    // MARK: - Timers

    private func startStatusTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + Self.statusInterval, repeating: Self.statusInterval)
        timer.setEventHandler { [weak self] in self?.writeStatus() }
        timer.resume()
        statusTimer = timer
    }

    /// The hard ceiling. On a respawn the already-recorded time counts, so a
    /// crash-looping session cannot extend itself past the bound.
    private func startCeilingTimer() {
        let elapsed = session.status().durationSeconds ?? 0
        let remaining = max(0, config.maxSessionSeconds - elapsed)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + remaining)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.stopAndExit(reason: .autoStopped,
                             trigger: String(format: "session ceiling (%.0fs) reached", self.config.maxSessionSeconds))
        }
        timer.resume()
        ceilingTimer = timer
    }

    private func writeStatus() {
        statusFileLock.withLock {
            guard statusWritesEnabled else { return }
            MeetingRecorderStatusFile(pid: getpid(), updatedAt: Date(), status: session.status())
                .write(sessionRoot: sessionRoot)
        }
    }

    private func writeTerminalStatus(_ status: MeetingCaptureStatus,
                                     lastError: String? = nil) {
        statusFileLock.withLock {
            statusWritesEnabled = false
            MeetingRecorderStatusFile(pid: getpid(), updatedAt: Date(), status: status,
                                      lastError: lastError).write(sessionRoot: sessionRoot)
        }
    }

    private func disableStatusWrites() {
        statusFileLock.withLock {
            statusWritesEnabled = false
        }
    }
}
