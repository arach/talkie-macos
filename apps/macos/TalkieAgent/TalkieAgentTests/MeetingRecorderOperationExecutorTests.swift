import Foundation
import Testing
import TalkieKit
@testable import TalkieAgent

struct MeetingRecorderOperationExecutorTests {
    @Test("Power transition cannot slip between start validation and pending publication")
    func powerGateSerializesPendingPublication() throws {
        let gate = MeetingRecorderPowerGate()
        let preSleepTicket = gate.makeTicket()
        let publishEntered = DispatchSemaphore(value: 0)
        let allowPublish = DispatchSemaphore(value: 0)
        let reserveFinished = DispatchSemaphore(value: 0)
        let transitionStarted = DispatchSemaphore(value: 0)
        let transitionFinished = DispatchSemaphore(value: 0)
        let probe = RecorderPowerGateProbe()

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try gate.reserve(preSleepTicket) {
                    probe.markPublished()
                    publishEntered.signal()
                    allowPublish.wait()
                }
            } catch {
                probe.record(error)
            }
            reserveFinished.signal()
        }
        #expect(publishEntered.wait(timeout: .now() + 1) == .success)

        DispatchQueue.global(qos: .userInitiated).async {
            transitionStarted.signal()
            _ = gate.beginTransition { UUID() }
            transitionFinished.signal()
        }
        #expect(transitionStarted.wait(timeout: .now() + 1) == .success)
        #expect(transitionFinished.wait(timeout: .now() + 0.05) == .timedOut)

        allowPublish.signal()
        #expect(reserveFinished.wait(timeout: .now() + 1) == .success)
        #expect(transitionFinished.wait(timeout: .now() + 1) == .success)
        #expect(probe.wasPublished)
        #expect(probe.error == nil)

        let duringTransitionTicket = gate.makeTicket()
        _ = gate.finishWake()
        assertPowerTicketRejected(preSleepTicket, by: gate)
        assertPowerTicketRejected(duringTransitionTicket, by: gate)

        let afterWakeTicket = gate.makeTicket()
        try gate.reserve(afterWakeTicket) {}
    }

    @Test("Delayed sleep and wake work cannot target a fresh post-wake session")
    func powerTransitionWorkKeepsCapturedSessionTarget() throws {
        let gate = MeetingRecorderPowerGate()
        let oldSessionID = UUID()
        let freshSessionID = UUID()

        let sleepStopTarget = gate.beginTransition { oldSessionID }
        let wakeRecoveryTarget = gate.finishWake()
        let postWakeTicket = gate.makeTicket()
        try gate.reserve(postWakeTicket) {}

        #expect(sleepStopTarget == oldSessionID)
        #expect(wakeRecoveryTarget == oldSessionID)
        #expect(!MeetingRecorderTransitionTarget.matches(
            expectedSessionID: sleepStopTarget,
            activeSessionID: freshSessionID))
        #expect(!MeetingRecorderTransitionTarget.matches(
            expectedSessionID: wakeRecoveryTarget,
            activeSessionID: freshSessionID))
        #expect(MeetingRecorderTransitionTarget.matches(
            expectedSessionID: wakeRecoveryTarget,
            activeSessionID: oldSessionID))
    }

    @Test("Meeting recorder pins only an explicitly fixed microphone")
    func meetingRecorderMicSelectionFollowsSystemDefault() {
        let systemDefault = MicDeviceSelection(
            deviceID: 10,
            uid: "current-default",
            name: "Current Default",
            isFixedDevice: false)
        let fixed = MicDeviceSelection(
            deviceID: 11,
            uid: "fixed-device",
            name: "Fixed Device",
            isFixedDevice: true)

        #expect(MeetingRecorderMicSelection.pinnedDeviceUID(from: systemDefault) == nil)
        #expect(MeetingRecorderMicSelection.pinnedDeviceUID(from: fixed) == "fixed-device")
        #expect(MeetingRecorderMicSelection.pinnedDeviceUID(from: nil) == nil)
    }

    @Test("Guard contention retries lease publication and ignores stale or wrong-session leases")
    func guardedLeasePublicationIsRetried() async {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let staleExpected = MeetingSessionLease(
            ownerPID: 222,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: UUID(),
            heartbeatAt: now.addingTimeInterval(-MeetingSessionLease.staleAfter - 1))
        let wrongSession = MeetingSessionLease(
            ownerPID: 111,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: UUID(),
            heartbeatAt: now)
        let expected = MeetingSessionLease(
            ownerPID: 222,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: UUID(),
            heartbeatAt: now)
        let probe = RecorderLeasePublicationProbe(
            observations: [staleExpected, nil, wrongSession, expected])

        let lease = await MeetingRecorderGuardedLeaseWaiter.wait(
            attempts: 4,
            readLease: { probe.next() },
            belongsToSession: { $0.ownerPID == expected.ownerPID },
            now: { now },
            waitBetweenAttempts: { probe.markWait() })

        #expect(lease?.ownerToken == expected.ownerToken)
        #expect(probe.readCount == 4)
        #expect(probe.waitCount == 3)
    }

    @Test("Pending session is visible before recorder launch work")
    func supervisorPublishesPendingStart() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "meeting-pending-\(UUID().uuidString)", directoryHint: .isDirectory)
        let supervisor = MeetingRecorderSupervisor(
            meetingRecordingsDirectory: root,
            operations: MeetingRecorderOperationExecutor())
        let sessionID = UUID()
        let sessionRoot = root.appending(path: sessionID.uuidString, directoryHint: .isDirectory)

        try supervisor.reserveStart(sessionID: sessionID, sessionRoot: sessionRoot)

        #expect(supervisor.activeSessionID == sessionID)
        supervisor.clearSession()
        #expect(supervisor.activeSessionID == nil)
    }

    @Test("Recorder controls leave MainActor and return there with their result")
    @MainActor
    func leavesMainActor() async throws {
        let executor = MeetingRecorderOperationExecutor()

        let ranOnMainThread = try await executor.run(named: "thread-probe") {
            currentThreadIsMain()
        }

        #expect(!ranOnMainThread)
        #expect(currentThreadIsMain())
    }

    @Test("Recorder controls isolate an AppKit hop from blocking work")
    @MainActor
    func isolatesMainActorHop() async throws {
        let executor = MeetingRecorderOperationExecutor()

        let threadCheckpoints = try await executor.run(named: "actor-hop-probe") {
            let beforeMainActorHop = currentThreadIsMain()
            let onMainActor = await MainActor.run { currentThreadIsMain() }
            let afterMainActorHop = currentThreadIsMain()
            return [beforeMainActorHop, onMainActor, afterMainActorHop]
        }

        #expect(threadCheckpoints == [false, true, false])
        #expect(currentThreadIsMain())
    }

    @Test("Recorder controls are serialized")
    func serializesOperations() async throws {
        let executor = MeetingRecorderOperationExecutor()
        let probe = RecorderControlConcurrencyProbe()

        async let first: Int = executor.run(named: "first") {
            probe.measure(1)
        }
        async let second: Int = executor.run(named: "second") {
            probe.measure(2)
        }

        let values = try await [first, second]
        #expect(Set(values) == [1, 2])
        #expect(probe.maximumConcurrentOperations == 1)
    }

    @Test("Watchdog respawn and stop use the same serialized lifecycle gate")
    func serializesWatchdogAndStop() async throws {
        let executor = MeetingRecorderOperationExecutor()
        let probe = RecorderControlConcurrencyProbe()

        async let watchdog: Int = executor.run(named: "watchdog") {
            probe.measure(1)
        }
        async let stop: Int = executor.run(named: "stop") {
            probe.measure(2)
        }

        let values = try await [watchdog, stop]
        #expect(Set(values) == [1, 2])
        #expect(probe.maximumConcurrentOperations == 1)
    }

    @Test("A queued watchdog ticket cannot act on a replacement session")
    func rejectsStaleWatchdogForReplacementSession() {
        let oldSessionID = UUID()
        let newSessionID = UUID()
        var generation = MeetingRecorderWatchdogGeneration()

        let oldTicket = generation.install(for: oldSessionID)
        generation.invalidate()
        let newTicket = generation.install(for: newSessionID)

        #expect(!generation.accepts(oldTicket, activeSessionID: newSessionID))
        #expect(generation.accepts(newTicket, activeSessionID: newSessionID))
    }

    @Test("Reinstalling a watchdog fences callbacks for the same session ID")
    func rejectsStaleWatchdogForReinstalledSession() {
        let sessionID = UUID()
        var generation = MeetingRecorderWatchdogGeneration()

        let oldTicket = generation.install(for: sessionID)
        let replacementTicket = generation.install(for: sessionID)

        #expect(!generation.accepts(oldTicket, activeSessionID: sessionID))
        #expect(generation.accepts(replacementTicket, activeSessionID: sessionID))
    }

    @Test("Recorder readiness requires fresh exact-PID lease, status, and control socket")
    func launchReadinessRequiresWholeHandshake() {
        let sessionID = UUID()
        let launchedAt = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        var status = MeetingCaptureStatus(state: "recording")
        status.sessionID = sessionID.uuidString
        let statusFile = MeetingRecorderStatusFile(
            pid: pid,
            updatedAt: launchedAt,
            status: status)
        let lease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: UUID(),
            heartbeatAt: launchedAt)

        #expect(MeetingRecorderReadiness.accepts(
            statusFile: statusFile,
            lease: lease,
            controlStatus: status,
            sessionID: sessionID,
            expectedPID: pid,
            launchedAt: launchedAt,
            resumeBlocked: false,
            executableMatches: true,
            isProcessRunning: { _ in true }))
        #expect(!MeetingRecorderReadiness.accepts(
            statusFile: statusFile,
            lease: lease,
            controlStatus: nil,
            sessionID: sessionID,
            expectedPID: pid,
            launchedAt: launchedAt,
            resumeBlocked: false,
            executableMatches: true,
            isProcessRunning: { _ in true }))
        #expect(!MeetingRecorderReadiness.accepts(
            statusFile: statusFile,
            lease: lease,
            controlStatus: status,
            sessionID: sessionID,
            expectedPID: pid,
            launchedAt: launchedAt,
            resumeBlocked: false,
            executableMatches: false,
            isProcessRunning: { _ in true }))

        #expect(!MeetingRecorderReadiness.accepts(
            statusFile: statusFile,
            lease: lease,
            controlStatus: status,
            sessionID: sessionID,
            expectedPID: pid,
            launchedAt: launchedAt,
            resumeBlocked: true,
            executableMatches: true,
            isProcessRunning: { _ in true }))
    }

    @Test("A prior status mirror cannot satisfy a new recorder launch")
    func launchReadinessRejectsStaleStatus() {
        let sessionID = UUID()
        let launchedAt = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        var status = MeetingCaptureStatus(state: "recording")
        status.sessionID = sessionID.uuidString
        let staleStatus = MeetingRecorderStatusFile(
            pid: pid,
            updatedAt: launchedAt.addingTimeInterval(-2),
            status: status)
        let lease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: UUID(),
            heartbeatAt: launchedAt)

        #expect(!MeetingRecorderReadiness.accepts(
            statusFile: staleStatus,
            lease: lease,
            controlStatus: status,
            sessionID: sessionID,
            expectedPID: pid,
            launchedAt: launchedAt,
            resumeBlocked: false,
            executableMatches: true,
            isProcessRunning: { _ in true }))
    }

    @Test("A live but stale and unresponsive recorder is terminated only after confirmation")
    func watchdogConfirmsWedgedRecorder() {
        let sessionID = UUID()
        let ownerToken = UUID()
        let now = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        var status = MeetingCaptureStatus(state: "recording")
        status.sessionID = sessionID.uuidString
        let staleStatus = MeetingRecorderStatusFile(
            pid: pid,
            updatedAt: now.addingTimeInterval(-MeetingRecorderHealth.statusStaleAfter - 1),
            status: status)
        let staleLease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: ownerToken,
            heartbeatAt: now.addingTimeInterval(-MeetingSessionLease.staleAfter - 1))

        let healthy = MeetingRecorderHealth.accepts(
            statusFile: staleStatus,
            lease: staleLease,
            controlStatus: nil,
            sessionID: sessionID,
            expectedPID: pid,
            expectedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true)
        #expect(!healthy)

        var tracker = MeetingRecorderHealthTracker()
        #expect(tracker.observe(
            isHealthy: healthy,
            pid: pid,
            ownerToken: ownerToken,
            processExists: true,
            executableMatches: true) == .awaitConfirmation)
        #expect(tracker.observe(
            isHealthy: healthy,
            pid: pid,
            ownerToken: ownerToken,
            processExists: true,
            executableMatches: true) == .terminateExpectedRecorder)
    }

    @Test("A recycled live PID is recovered under the guard and never terminated")
    func watchdogRejectsPIDReuse() {
        let sessionID = UUID()
        let ownerToken = UUID()
        let now = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        var status = MeetingCaptureStatus(state: "recording")
        status.sessionID = sessionID.uuidString
        let statusFile = MeetingRecorderStatusFile(pid: pid, updatedAt: now, status: status)
        let lease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: ownerToken,
            heartbeatAt: now)

        #expect(!MeetingRecorderHealth.accepts(
            statusFile: statusFile,
            lease: lease,
            controlStatus: status,
            sessionID: sessionID,
            expectedPID: pid,
            expectedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: false))
        var tracker = MeetingRecorderHealthTracker()
        #expect(tracker.observe(
            isHealthy: false,
            pid: pid,
            ownerToken: ownerToken,
            processExists: true,
            executableMatches: false) == .recoverWithoutTermination)

        let expected = URL(fileURLWithPath: "/Applications/TalkieMeetingRecorder.app/Contents/MacOS/TalkieMeetingRecorder")
        let expectedRoot = URL(fileURLWithPath: "/meetings/session-a")
        #expect(!MeetingRecorderProcessIdentity.matches(
            pid: pid,
            expectedExecutableURL: expected,
            expectedSessionRoot: expectedRoot,
            executablePath: { _ in "/usr/bin/unrelated-process" },
            argumentsForPID: { _ in [expected.path, "--session-root", expectedRoot.path] }))
        #expect(!MeetingRecorderProcessIdentity.matches(
            pid: pid,
            expectedExecutableURL: expected,
            expectedSessionRoot: expectedRoot,
            executablePath: { _ in expected.path },
            argumentsForPID: { _ in [
                expected.path,
                "--session-root",
                "/meetings/different-session",
            ] }))
        #expect(MeetingRecorderProcessIdentity.matches(
            pid: pid,
            expectedExecutableURL: expected,
            expectedSessionRoot: expectedRoot,
            executablePath: { _ in expected.path },
            argumentsForPID: { _ in [expected.path, "--session-root", expectedRoot.path] }))
    }

    @Test("Read status rejects stale and token-mismatched mirrors")
    func readStatusRequiresFreshOwnedMirror() {
        let sessionID = UUID()
        let ownerToken = UUID()
        let now = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        var status = MeetingCaptureStatus(state: "recording")
        status.sessionID = sessionID.uuidString
        let lease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: ownerToken,
            heartbeatAt: now)
        let freshStatus = MeetingRecorderStatusFile(pid: pid, updatedAt: now, status: status)

        #expect(MeetingRecorderHealth.acceptsStatusMirror(
            statusFile: freshStatus,
            lease: lease,
            sessionID: sessionID,
            expectedPID: pid,
            expectedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true))
        #expect(!MeetingRecorderHealth.acceptsStatusMirror(
            statusFile: freshStatus,
            lease: lease,
            sessionID: sessionID,
            expectedPID: pid,
            expectedOwnerToken: UUID(),
            now: now,
            processExists: true,
            executableMatches: true))
        let staleStatus = MeetingRecorderStatusFile(
            pid: pid,
            updatedAt: now.addingTimeInterval(-MeetingRecorderHealth.statusStaleAfter - 1),
            status: status)
        #expect(!MeetingRecorderHealth.acceptsStatusMirror(
            statusFile: staleStatus,
            lease: lease,
            sessionID: sessionID,
            expectedPID: pid,
            expectedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true))
    }

    @Test("Authenticated status exposes finalizing without weakening watchdog health")
    func authenticatedStatusExposesFinalizing() throws {
        let sessionID = UUID()
        let ownerToken = UUID()
        let now = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        var idleStatus = MeetingCaptureStatus(state: "idle")
        let statusFile = MeetingRecorderStatusFile(
            pid: pid,
            updatedAt: now,
            status: idleStatus)
        let lease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: ownerToken,
            heartbeatAt: now)
        var manifest = makeStopProgressManifest(sessionID: sessionID, state: .finalizing)

        let visible = MeetingRecorderAuthenticatedStatus.read(
            statusFile: statusFile,
            manifest: manifest,
            lease: lease,
            sessionID: sessionID,
            expectedPID: pid,
            expectedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true)

        #expect(visible?.state == "finalizing")
        #expect(visible?.sessionID == sessionID.uuidString)
        #expect(!MeetingRecorderHealth.acceptsStatusMirror(
            statusFile: statusFile,
            lease: lease,
            sessionID: sessionID,
            expectedPID: pid,
            expectedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true))

        #expect(MeetingRecorderAuthenticatedStatus.read(
            statusFile: statusFile,
            manifest: manifest,
            lease: lease,
            sessionID: sessionID,
            expectedPID: pid,
            expectedOwnerToken: UUID(),
            now: now,
            processExists: true,
            executableMatches: true) == nil)

        idleStatus.sessionID = sessionID.uuidString
        manifest.state = .recording
        let recordingFile = MeetingRecorderStatusFile(
            pid: pid,
            updatedAt: now,
            status: idleStatus)
        #expect(MeetingRecorderAuthenticatedStatus.read(
            statusFile: recordingFile,
            manifest: manifest,
            lease: lease,
            sessionID: sessionID,
            expectedPID: pid,
            expectedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true) == nil)
    }

    @Test("Only authenticated post-drain encoding gets the long stop allowance")
    func stopProgressDistinguishesDrainFromEncoding() {
        let sessionID = UUID()
        let ownerToken = UUID()
        let now = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        let lease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: ownerToken,
            heartbeatAt: now)
        var drainingManifest = makeStopProgressManifest(
            sessionID: sessionID,
            state: .finalizing)
        drainingManifest.finalizationPhase = .drainingCapture
        let drainingStatus = makeStopProgressStatusFile(
            sessionID: sessionID,
            pid: pid,
            phase: .drainingCapture,
            now: now)
        var encodingManifest = drainingManifest
        encodingManifest.finalizationPhase = .encoding
        let encodingStatus = makeStopProgressStatusFile(
            sessionID: sessionID,
            pid: pid,
            phase: .encoding,
            now: now)

        #expect(MeetingRecorderSupervisor.stopProgressTimeout
            < MeetingRecorderSupervisor.stopTimeout)
        #expect(MeetingRecorderStopProgressPolicy.action(
            manifest: drainingManifest,
            statusFile: drainingStatus,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            lease: lease,
            now: now,
            processExists: true,
            executableMatches: true) == .terminateExpectedRecorder)
        #expect(MeetingRecorderStopProgressPolicy.action(
            manifest: encodingManifest,
            statusFile: encodingStatus,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            lease: lease,
            now: now,
            processExists: true,
            executableMatches: true) == .allowLongFinalization)

        var legacyManifest = drainingManifest
        legacyManifest.finalizationPhase = nil
        let legacyStatus = makeStopProgressStatusFile(
            sessionID: sessionID,
            pid: pid,
            phase: nil,
            now: now)
        #expect(MeetingRecorderStopProgressPolicy.action(
            manifest: legacyManifest,
            statusFile: legacyStatus,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            lease: lease,
            now: now,
            processExists: true,
            executableMatches: true) == .terminateExpectedRecorder)
    }

    @Test("Encoding allowance identity mismatch always fails closed")
    func stopProgressRejectsEveryIdentityMismatch() {
        let sessionID = UUID()
        let ownerToken = UUID()
        let now = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        var manifest = makeStopProgressManifest(sessionID: sessionID, state: .finalizing)
        manifest.finalizationPhase = .encoding
        let statusFile = makeStopProgressStatusFile(
            sessionID: sessionID,
            pid: pid,
            phase: .encoding,
            now: now)
        let lease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: ownerToken,
            heartbeatAt: now)

        #expect(MeetingRecorderStopProgressPolicy.action(
            manifest: manifest,
            statusFile: statusFile,
            sessionID: sessionID,
            supervisionMatches: false,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            lease: lease,
            now: now,
            processExists: true,
            executableMatches: true) == .failClosed)
        #expect(MeetingRecorderStopProgressPolicy.action(
            manifest: manifest,
            statusFile: statusFile,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid + 1,
            retainedOwnerToken: ownerToken,
            lease: lease,
            now: now,
            processExists: true,
            executableMatches: true) == .failClosed)
        #expect(MeetingRecorderStopProgressPolicy.action(
            manifest: manifest,
            statusFile: statusFile,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: UUID(),
            lease: lease,
            now: now,
            processExists: true,
            executableMatches: true) == .failClosed)
        #expect(MeetingRecorderStopProgressPolicy.action(
            manifest: manifest,
            statusFile: statusFile,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            lease: lease,
            now: now,
            processExists: true,
            executableMatches: false) == .failClosed)

        let replacedLease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: UUID(),
            heartbeatAt: lease.heartbeatAt)
        #expect(MeetingRecorderStopProgressPolicy.action(
            manifest: manifest,
            statusFile: statusFile,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            lease: replacedLease,
            now: now,
            processExists: true,
            executableMatches: true) == .failClosed)

        let mismatchedStatus = makeStopProgressStatusFile(
            sessionID: sessionID,
            pid: pid + 1,
            phase: .encoding,
            now: now)
        #expect(MeetingRecorderStopProgressPolicy.action(
            manifest: manifest,
            statusFile: mismatchedStatus,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            lease: lease,
            now: now,
            processExists: true,
            executableMatches: true) == .failClosed)
    }

    @Test("Watchdog trusts only an exact fresh finalizing phase")
    func watchdogFinalizingAuthenticationIsStrict() {
        let sessionID = UUID()
        let ownerToken = UUID()
        let now = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        var manifest = makeStopProgressManifest(sessionID: sessionID, state: .finalizing)
        manifest.finalizationPhase = .encoding
        let lease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: ownerToken,
            heartbeatAt: now)
        let statusFile = makeStopProgressStatusFile(
            sessionID: sessionID,
            pid: pid,
            phase: .encoding,
            now: now)

        #expect(MeetingRecorderWatchdogFinalizationPolicy.authenticatedPhase(
            manifest: manifest,
            statusFile: statusFile,
            lease: lease,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true) == .encoding)

        var wrongStateStatus = statusFile.status
        wrongStateStatus.state = "idle"
        let wrongStateFile = MeetingRecorderStatusFile(
            pid: pid,
            updatedAt: now,
            status: wrongStateStatus)
        #expect(MeetingRecorderWatchdogFinalizationPolicy.authenticatedPhase(
            manifest: manifest,
            statusFile: wrongStateFile,
            lease: lease,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true) == nil)

        let wrongTokenLease = MeetingSessionLease(
            ownerPID: pid,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: UUID(),
            heartbeatAt: now)
        #expect(MeetingRecorderWatchdogFinalizationPolicy.authenticatedPhase(
            manifest: manifest,
            statusFile: statusFile,
            lease: wrongTokenLease,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true) == nil)

        var phaseMismatchStatus = statusFile.status
        phaseMismatchStatus.finalizationPhase = .drainingCapture
        let phaseMismatchFile = MeetingRecorderStatusFile(
            pid: pid,
            updatedAt: now,
            status: phaseMismatchStatus)
        #expect(MeetingRecorderWatchdogFinalizationPolicy.authenticatedPhase(
            manifest: manifest,
            statusFile: phaseMismatchFile,
            lease: lease,
            sessionID: sessionID,
            supervisionMatches: true,
            retainedPID: pid,
            retainedApplicationPID: pid,
            retainedOwnerToken: ownerToken,
            now: now,
            processExists: true,
            executableMatches: true) == nil)
    }

    @Test("Watchdog gives draining a short grace and encoding a fresh long grace")
    func watchdogFinalizingPhaseDeadlines() {
        let ownerToken = UUID()
        let now = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        var tracker = MeetingRecorderFinalizationWatchdogTracker()

        #expect(tracker.observe(
            authenticatedPhase: .drainingCapture,
            pid: pid,
            ownerToken: ownerToken,
            now: now,
            drainingTimeout: 5,
            encodingTimeout: 900) == .allowGrace)
        #expect(tracker.observe(
            authenticatedPhase: .drainingCapture,
            pid: pid,
            ownerToken: ownerToken,
            now: now.addingTimeInterval(5),
            drainingTimeout: 5,
            encodingTimeout: 900) == .terminateExpectedRecorder)

        #expect(tracker.observe(
            authenticatedPhase: .encoding,
            pid: pid,
            ownerToken: ownerToken,
            now: now.addingTimeInterval(5),
            drainingTimeout: 5,
            encodingTimeout: 900) == .allowGrace)
        #expect(tracker.observe(
            authenticatedPhase: .encoding,
            pid: pid,
            ownerToken: ownerToken,
            now: now.addingTimeInterval(904),
            drainingTimeout: 5,
            encodingTimeout: 900) == .allowGrace)
        #expect(tracker.observe(
            authenticatedPhase: .encoding,
            pid: pid,
            ownerToken: ownerToken,
            now: now.addingTimeInterval(905),
            drainingTimeout: 5,
            encodingTimeout: 900) == .terminateExpectedRecorder)

        #expect(tracker.observe(
            authenticatedPhase: nil,
            pid: pid,
            ownerToken: ownerToken,
            now: now.addingTimeInterval(906),
            drainingTimeout: 5,
            encodingTimeout: 900) == .failClosed)
        #expect(tracker.observe(
            authenticatedPhase: .encoding,
            pid: pid,
            ownerToken: ownerToken,
            now: now.addingTimeInterval(907),
            drainingTimeout: 5,
            encodingTimeout: 900) == .allowGrace)
    }

    @Test("SIGTERM phase transition is reclassified before watchdog force kill")
    func watchdogGracefulTerminationRechecksEncodingPhase() async {
        let ownerToken = UUID()
        let now = Date(timeIntervalSince1970: 2_000_000)
        let pid: Int32 = 4_242
        var tracker = MeetingRecorderFinalizationWatchdogTracker()
        #expect(tracker.observe(
            authenticatedPhase: .drainingCapture,
            pid: pid,
            ownerToken: ownerToken,
            now: now,
            drainingTimeout: 5,
            encodingTimeout: 900) == .allowGrace)
        #expect(tracker.observe(
            authenticatedPhase: .drainingCapture,
            pid: pid,
            ownerToken: ownerToken,
            now: now.addingTimeInterval(5),
            drainingTimeout: 5,
            encodingTimeout: 900) == .terminateExpectedRecorder)
        let trace = RecorderWatchdogTerminationTrace()

        let result = await MeetingRecorderWatchdogTerminationFlow.run(
            requestGracefulTermination: {
                trace.append(.gracefulRequest)
            },
            waitForGracefulTermination: {
                trace.append(.gracefulWait)
                return false
            },
            mayForceTerminate: {
                trace.append(.terminalRecheck)
                return tracker.observe(
                    authenticatedPhase: .encoding,
                    pid: pid,
                    ownerToken: ownerToken,
                    now: now.addingTimeInterval(5),
                    drainingTimeout: 5,
                    encodingTimeout: 900) == .terminateExpectedRecorder
            },
            requestForceTermination: {
                trace.append(.forceRequest)
            },
            waitForForceTermination: {
                trace.append(.forceWait)
                return true
            })

        #expect(result == .preservedTerminalTransition)
        #expect(trace.steps == [.gracefulRequest, .gracefulWait, .terminalRecheck])
    }

    @Test("Guarded finalizing state recovers dead owners and never respawns")
    func watchdogGuardedFinalizingNeverRespawns() {
        for phase in [MeetingFinalizationPhase.drainingCapture, .encoding] {
            var manifest = makeStopProgressManifest(sessionID: UUID(), state: .finalizing)
            manifest.finalizationPhase = phase
            #expect(MeetingRecorderWatchdogFinalizationPolicy.guardedAction(
                manifest: manifest,
                exactRecorderIsLive: true) == .leaveOwnerUntouched)
            #expect(MeetingRecorderWatchdogFinalizationPolicy.guardedAction(
                manifest: manifest,
                exactRecorderIsLive: false) == .recoverWithoutRespawn)
        }

        let recording = makeStopProgressManifest(sessionID: UUID(), state: .recording)
        #expect(MeetingRecorderWatchdogFinalizationPolicy.guardedAction(
            manifest: recording,
            exactRecorderIsLive: false) == .resumeRecording)
        let finalized = makeStopProgressManifest(sessionID: UUID(), state: .finalized)
        #expect(MeetingRecorderWatchdogFinalizationPolicy.guardedAction(
            manifest: finalized,
            exactRecorderIsLive: false) == .clearTerminalSession)
        #expect(MeetingRecorderWatchdogFinalizationPolicy.guardedAction(
            manifest: nil,
            exactRecorderIsLive: false) == .failClosed)
    }

    @Test("Dead draining and encoding manifests finalize in place under the guard")
    func watchdogGuardedRecoveryPreservesCommittedManifest() throws {
        let scratchRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkie-watchdog-finalization-\(UUID().uuidString)",
                                    isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratchRoot) }

        for phase in [MeetingFinalizationPhase.drainingCapture, .encoding] {
            let sessionID = UUID()
            let layout = MeetingStorageLayout(
                sessionID: sessionID,
                meetingRecordingsDirectory: scratchRoot)
            try FileManager.default.createDirectory(
                at: layout.root,
                withIntermediateDirectories: true)
            var manifest = makeStopProgressManifest(sessionID: sessionID, state: .finalizing)
            manifest.finalizationPhase = phase
            manifest.segments = [MeetingCommittedSegment(
                feed: .localMic,
                index: 7,
                filename: "segment-0007.wav",
                frameCount: 8_000,
                byteCount: 16_044,
                clockRunID: 3,
                firstHostSeconds: 100,
                lastHostSeconds: 100.5)]
            let expectedPhase = phase
            let expectedSegments = manifest.segments
            let store = MeetingManifestStore(layout: layout)
            try store.save(manifest)
            let lifetimeGuard = MeetingSessionLock(layout: layout)
            _ = try lifetimeGuard.acquire()
            defer { lifetimeGuard.release() }

            let terminalState = try MeetingSessionController.finalizeOrDiscardGuardedOrphan(
                sessionID: sessionID,
                layout: layout,
                manifest: manifest,
                audioDirectory: scratchRoot,
                finalizer: { finalizingManifest, _, _ in
                    #expect(finalizingManifest.state == .finalizing)
                    #expect(finalizingManifest.finalizationPhase == expectedPhase)
                    #expect(finalizingManifest.segments == expectedSegments)
                    return []
                })

            #expect(terminalState == .finalized)
            let recovered = try #require(try store.load())
            #expect(recovered.state == .finalized)
            #expect(recovered.finalizationPhase == expectedPhase)
            #expect(recovered.segments == expectedSegments)
            #expect(recovered.captureOutcome == .interrupted)
            #expect(recovered.recovered == true)
        }
    }

    @Test("Supervisor clears dead finalizing sessions and blocks its respawn branch")
    func watchdogGuardedResolutionClearsWithoutRespawn() throws {
        let scratchRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkie-watchdog-resolution-\(UUID().uuidString)",
                                    isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratchRoot) }

        for phase in [MeetingFinalizationPhase.drainingCapture, .encoding] {
            let sessionID = UUID()
            let layout = MeetingStorageLayout(
                sessionID: sessionID,
                meetingRecordingsDirectory: scratchRoot)
            try FileManager.default.createDirectory(
                at: layout.root,
                withIntermediateDirectories: true)
            var manifest = makeStopProgressManifest(sessionID: sessionID, state: .finalizing)
            manifest.finalizationPhase = phase
            try MeetingManifestStore(layout: layout).save(manifest)
            let lifetimeGuard = MeetingSessionLock(layout: layout)
            _ = try lifetimeGuard.acquire()

            let supervisor = MeetingRecorderSupervisor(
                meetingRecordingsDirectory: scratchRoot,
                operations: MeetingRecorderOperationExecutor())
            try supervisor.reserveStart(sessionID: sessionID, sessionRoot: layout.root)
            let blocksRespawn = supervisor.resolveGuardedWatchdogState(
                sessionID: sessionID,
                sessionRoot: layout.root,
                layout: layout,
                expectedPID: Int32.max,
                ticket: nil)

            #expect(blocksRespawn)
            #expect(supervisor.activeSessionID == nil)
            let recovered = try #require(try MeetingManifestStore(layout: layout).load())
            #expect(recovered.state == .discarded)
            #expect(recovered.recovered == true)
            lifetimeGuard.release()
        }
    }

    @Test("Recorder control errors cross the worker boundary unchanged")
    func preservesErrors() async {
        let executor = MeetingRecorderOperationExecutor()

        do {
            let _: Bool = try await executor.run(named: "error-probe") {
                throw RecorderControlProbeError.expected
            }
            Issue.record("Expected the worker operation to throw")
        } catch let error as RecorderControlProbeError {
            #expect(error == .expected)
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }
}

private func makeStopProgressManifest(
    sessionID: UUID,
    state: MeetingSessionState
) -> MeetingManifest {
    MeetingManifest(
        sessionID: sessionID,
        state: state,
        createdAt: Date(timeIntervalSince1970: 2_000_000),
        epochHostSeconds: 1_000,
        feeds: [])
}

private func makeStopProgressStatusFile(
    sessionID: UUID,
    pid: Int32,
    phase: MeetingFinalizationPhase?,
    now: Date
) -> MeetingRecorderStatusFile {
    var status = MeetingCaptureStatus(state: "finalizing")
    status.sessionID = sessionID.uuidString
    status.finalizationPhase = phase
    return MeetingRecorderStatusFile(pid: pid, updatedAt: now, status: status)
}

private func assertPowerTicketRejected(
    _ ticket: MeetingRecorderPowerGate.Ticket,
    by gate: MeetingRecorderPowerGate
) {
    do {
        try gate.reserve(ticket) {}
        Issue.record("Expected power-transition ticket to be rejected")
    } catch MeetingRecorderPowerGateError.transitionInvalidatedStart {
        // Expected.
    } catch {
        Issue.record("Unexpected ticket rejection: \(error)")
    }
}

/// `Thread.isMainThread` is intentionally exposed through a synchronous
/// helper because Foundation marks direct access from an async context as
/// unavailable in Swift 6.
private nonisolated func currentThreadIsMain() -> Bool {
    Thread.isMainThread
}

private enum RecorderControlProbeError: Error, Equatable {
    case expected
}

private final class RecorderControlConcurrencyProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var concurrentOperations = 0
    private var storedMaximum = 0

    var maximumConcurrentOperations: Int {
        lock.withLock { storedMaximum }
    }

    func measure(_ value: Int) -> Int {
        lock.withLock {
            concurrentOperations += 1
            storedMaximum = max(storedMaximum, concurrentOperations)
        }
        Thread.sleep(forTimeInterval: 0.05)
        lock.withLock { concurrentOperations -= 1 }
        return value
    }
}

private final class RecorderPowerGateProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var storedPublished = false
    private var storedError: Error?

    var wasPublished: Bool { lock.withLock { storedPublished } }
    var error: Error? { lock.withLock { storedError } }

    func markPublished() {
        lock.withLock { storedPublished = true }
    }

    func record(_ error: Error) {
        lock.withLock { storedError = error }
    }
}

private final class RecorderLeasePublicationProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var observations: [MeetingSessionLease?]
    private var storedReadCount = 0
    private var storedWaitCount = 0

    init(observations: [MeetingSessionLease?]) {
        self.observations = observations
    }

    var readCount: Int { lock.withLock { storedReadCount } }
    var waitCount: Int { lock.withLock { storedWaitCount } }

    func next() -> MeetingSessionLease? {
        lock.withLock {
            storedReadCount += 1
            return observations.isEmpty ? nil : observations.removeFirst()
        }
    }

    func markWait() {
        lock.withLock { storedWaitCount += 1 }
    }
}

private final class RecorderWatchdogTerminationTrace: @unchecked Sendable {
    enum Step: Equatable {
        case gracefulRequest
        case gracefulWait
        case terminalRecheck
        case forceRequest
        case forceWait
    }

    private let lock = NSLock()
    private var storedSteps: [Step] = []

    var steps: [Step] { lock.withLock { storedSteps } }

    func append(_ step: Step) {
        lock.withLock { storedSteps.append(step) }
    }
}
