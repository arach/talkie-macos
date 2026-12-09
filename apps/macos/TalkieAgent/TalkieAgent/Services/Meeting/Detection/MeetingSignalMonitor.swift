//
//  MeetingSignalMonitor.swift
//  TalkieAgent
//
//  TLK-039 M4 detection. Runs in TalkieAgent because that is where the audio
//  process table and the meeting session already live.
//
//  What it does: watches the default input device for "someone is using the
//  mic", reads the audio process table to find out *who*, classifies that
//  against `MeetingAppCatalog`, and debounces the result through
//  `MeetingSignalStateMachine`.
//
//  What it does NOT do: start a recording. Ever. It publishes candidates on
//  `GET /meeting/signals`; Talkie prompts; the user decides. The one thing it
//  does on its own is *stop* a recording it can attribute to an ended meeting,
//  and only after the full auto-stop bound has elapsed.
//
//  No TCC grant is needed for any of the reads here (FINDINGS 1).
//

import AppKit
import CoreAudio
import Foundation
import TalkieKit

@available(macOS 14.4, *)
final class MeetingSignalMonitor: @unchecked Sendable {

    static let shared = MeetingSignalMonitor()

    private static let log = Log(.audio)

    /// Sampling cadence. The device and process-list listeners fire an extra
    /// evaluation on every transition, so worst-case prompt latency is
    /// `startDebounce + pollInterval` — inside the 10 s acceptance bound with
    /// room to spare, without hammering the process table.
    private static let pollInterval: TimeInterval = 2

    /// How many transitions to retain for pollers that missed a tick.
    private static let recentEventLimit = 20

    // MARK: - State

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "to.talkie.agent.meeting.signals")

    private var machine = MeetingSignalStateMachine()
    private var timer: DispatchSourceTimer?
    private var processListToken: AudioProcessRegistry.ObservationToken?
    private var deviceRunningListener: AudioListenerToken?
    private var defaultDeviceListener: AudioListenerToken?
    private var isRunning = false
    /// Bumped by every `start` and every `stop`. The queued install reads the
    /// generation it was scheduled under and does nothing if it no longer
    /// matches — see `start()` for why (review S8).
    private var generation: UInt64 = 0
    private var recentEvents: [MeetingSignalEventRecord] = []
    private var autoStopState = MeetingAutoStopState(
        armed: false, boundSeconds: MeetingAutoStopEvaluator.defaultBoundSeconds)

    /// Tap scope of the session the Agent is currently recording, recorded by
    /// `AgentRoutes` at start. Auto-stop needs to know *which app* the running
    /// session belongs to, and the controller's status only carries a
    /// human-readable scope description. Empty (or nil) disables auto-stop,
    /// which is the correct behaviour for a global tap and for a session the
    /// Agent adopted after a relaunch and cannot attribute.
    private var sessionScopeBundleIDs: [String]?

    /// The end signal the user answered "Keep recording" to, as
    /// `MeetingAutoStopEvaluator.endKey(for:)`. See that file for the snooze
    /// semantic: it holds until a NEW end cycle mints a different key, or until
    /// a session starts or ends.
    private var snoozedEndKey: String?

    private var settings: MeetingDetectionSettings { MeetingDetectionSettings() }

    private init() {}

    // MARK: - Lifecycle

    /// TLK-039 review S8: the install is asynchronous, so it can land after a
    /// `stop` that has already cleared the handles — leaving a live timer and
    /// live CoreAudio listeners attached to a monitor that reports itself
    /// stopped, with nothing left holding a reference that could cancel them.
    ///
    /// The fix is a generation token, captured here and re-checked inside the
    /// queued work and again as each resource is stored. `stop` bumps the
    /// generation, so a stale install refuses to store anything and tears down
    /// what it built. A generation is cheaper than serializing all lifecycle
    /// mutation onto `queue`, which would make `stop()` either asynchronous or
    /// blocking — and `stop()` is called from shutdown paths that can afford
    /// neither.
    func start() {
        let generation: UInt64? = lock.withLock {
            guard !isRunning else { return nil }
            isRunning = true
            self.generation &+= 1
            return self.generation
        }
        guard let generation else { return }

        queue.async { [weak self] in
            guard let self, self.isCurrent(generation) else { return }
            self.installListeners(generation: generation)
            self.scheduleTimer(generation: generation)
            self.evaluate()
        }
        Self.log.info("Meeting signal monitor started",
                      detail: "poll \(Self.pollInterval)s, prompt-only")
    }

    func stop() {
        lock.withLock {
            guard isRunning else { return }
            isRunning = false
            // Bumped before the handles are cleared, so an install already in
            // flight cannot re-populate them behind this call.
            generation &+= 1
            timer?.cancel()
            timer = nil
            processListToken?.cancel()
            processListToken = nil
            deviceRunningListener?.cancel()
            deviceRunningListener = nil
            defaultDeviceListener?.cancel()
            defaultDeviceListener = nil
            machine.reset()
        }
        Self.log.info("Meeting signal monitor stopped")
    }

    /// Whether the lifecycle this work was scheduled under is still the current
    /// one.
    private func isCurrent(_ generation: UInt64) -> Bool {
        lock.withLock { isRunning && self.generation == generation }
    }

    private func scheduleTimer(generation: UInt64) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.pollInterval, repeating: Self.pollInterval)
        timer.setEventHandler { [weak self] in self?.evaluate() }
        timer.resume()
        let stored = lock.withLock { () -> Bool in
            guard isRunning, self.generation == generation else { return false }
            self.timer = timer
            return true
        }
        // A stop landed between building the timer and storing it. Nothing else
        // holds this source, so cancelling here is the only chance to.
        if !stored { timer.cancel() }
    }

    private func installListeners(generation: UInt64) {
        // Process objects come and go as apps open and close audio streams;
        // that is the cheapest possible "something changed" trigger.
        let token = AudioProcessRegistry.observeProcessList(on: queue) { [weak self] in
            self?.evaluate()
        }
        // A default-input change invalidates the running-somewhere listener,
        // so it is re-armed against the new device.
        let deviceToken = AudioListenerToken(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultInputDevice,
            queue: queue
        ) { [weak self] in
            self?.armDeviceRunningListener(generation: generation)
            self?.evaluate()
        }
        let stored = lock.withLock { () -> Bool in
            guard isRunning, self.generation == generation else { return false }
            processListToken = token
            defaultDeviceListener = deviceToken
            return true
        }
        guard stored else {
            token?.cancel()
            deviceToken?.cancel()
            return
        }
        armDeviceRunningListener(generation: generation)
    }

    /// (Re-)arms `kAudioDevicePropertyDeviceIsRunningSomewhere` on whatever the
    /// current default input device is.
    private func armDeviceRunningListener(generation: UInt64) {
        guard let device = Self.defaultInputDevice() else {
            lock.withLock {
                guard self.generation == generation else { return }
                deviceRunningListener?.cancel()
                deviceRunningListener = nil
            }
            return
        }
        let token = AudioListenerToken(
            objectID: device,
            selector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            queue: queue
        ) { [weak self] in
            self?.evaluate()
        }
        let stored = lock.withLock { () -> Bool in
            guard isRunning, self.generation == generation else { return false }
            deviceRunningListener?.cancel()
            deviceRunningListener = token
            return true
        }
        if !stored { token?.cancel() }
    }

    // MARK: - Session scope (told to us by AgentRoutes)

    /// Records the scope of a session the Agent just started, so auto-stop can
    /// tell "the meeting I am recording ended" from "some other app's meeting
    /// ended".
    func noteSessionStarted(scopeBundleIDs: [String]?) {
        lock.withLock {
            sessionScopeBundleIDs = scopeBundleIDs
            snoozedEndKey = nil
            autoStopState = MeetingAutoStopState(armed: false,
                                                 boundSeconds: settings.autoStopBoundSeconds)
            // The user answered the prompt. Whatever end signal was hanging
            // around belongs to a previous meeting and must not arm auto-stop.
            machine.clearLastEnded()
        }
    }

    func noteSessionEnded() {
        lock.withLock {
            sessionScopeBundleIDs = nil
            snoozedEndKey = nil
            autoStopState = MeetingAutoStopState(armed: false,
                                                 boundSeconds: settings.autoStopBoundSeconds)
            machine.clearLastEnded()
        }
    }

    // MARK: - Keep recording (POST /meeting/keep)

    /// Outcome of a keep request, so the route can answer honestly instead of
    /// pretending every call disarmed something.
    enum KeepOutcome {
        /// Auto-stop was armed (or arm-able) for this end signal and is now
        /// snoozed until a new end cycle.
        case snoozed(endKey: String)
        /// Recording, but nothing was counting down — the answer is still
        /// "keep recording", there was simply nothing to disarm.
        case nothingArmed
        /// No session is running; there is no recording to keep.
        case notRecording
    }

    /// The user said "Keep recording" on the meeting-ended prompt. Disarms
    /// auto-stop for the end signal they were answering, and only that one:
    /// the meeting has to resume and end again before Talkie will stop a
    /// recording on its own.
    @discardableResult
    func keepRecording() -> KeepOutcome {
        guard MeetingSessionController.shared.status().state == "recording" else {
            return .notRecording
        }
        let outcome: KeepOutcome = lock.withLock {
            guard let end = machine.lastEnded else { return .nothingArmed }
            let key = MeetingAutoStopEvaluator.endKey(for: end)
            snoozedEndKey = key
            autoStopState = MeetingAutoStopState(armed: false,
                                                 boundSeconds: settings.autoStopBoundSeconds,
                                                 snoozedEndKey: key)
            return .snoozed(endKey: key)
        }
        switch outcome {
        case .snoozed:
            Self.log.info("Meeting auto-stop snoozed by the user",
                          detail: "keep recording until a new end signal")
        case .nothingArmed:
            Self.log.debug("Meeting keep requested with no end signal armed")
        case .notRecording:
            break
        }
        return outcome
    }

    // MARK: - Evaluation

    private func evaluate() {
        let enabled = settings.detectionEnabled
        guard lock.withLock({ isRunning }) else { return }

        guard enabled else {
            lock.withLock { machine.reset() }
            return
        }

        let snapshot = Self.sample()
        let events = lock.withLock { machine.ingest(snapshot) }

        for event in events {
            record(MeetingSignalEventRecord(event))
            switch event {
            case .candidateStarted(let candidate):
                Self.log.info("Meeting candidate detected",
                              detail: "\(candidate.displayName) [\(candidate.confidence.rawValue)]")
            case .candidateUpgraded(let candidate):
                Self.log.debug("Meeting candidate upgraded",
                               detail: "\(candidate.displayName) -> \(candidate.confidence.rawValue)")
            case .candidateEnded(let end):
                Self.log.info("Meeting signal ended",
                              detail: "\(end.candidate.displayName)")
            }
        }

        evaluateAutoStop(now: snapshot.at)
    }

    /// The only path to a recording stopping without a user action.
    private func evaluateAutoStop(now: Date) {
        let status = MeetingSessionController.shared.status()
        let isRecording = status.state == "recording"

        let (end, resumed, scope, snoozed) = lock.withLock {
            (machine.lastEnded, machine.active != nil, sessionScopeBundleIDs ?? [], snoozedEndKey)
        }
        let evaluator = MeetingAutoStopEvaluator(bound: settings.autoStopBoundSeconds)
        // The silence half of the bound (review B4). These come from the
        // controller's per-feed activity trackers, which measure level rather
        // than packet arrival: the mic engine delivers buffers of room tone for
        // as long as the session is up, so packet flow alone could never go
        // quiet and the gate would never open.
        let micSilence = status.secondsSinceMicActivity
        let systemSilence = status.secondsSinceSystemActivity
        let decision = evaluator.evaluate(MeetingAutoStopEvaluator.Input(
            isRecording: isRecording,
            recordingScopeBundleIDs: scope,
            end: end,
            signalResumed: resumed,
            snoozedEndKey: snoozed,
            secondsSinceMicActivity: micSilence,
            secondsSinceSystemActivity: systemSilence,
            now: now
        ))

        func state(armed: Bool, dueAt: Date? = nil, remaining: TimeInterval? = nil,
                   snoozedEndKey: String? = nil, waitingForSilence: Bool = false) -> MeetingAutoStopState {
            MeetingAutoStopState(armed: armed,
                                 boundSeconds: evaluator.bound,
                                 dueAt: dueAt,
                                 remainingSeconds: remaining,
                                 snoozedEndKey: snoozedEndKey,
                                 silenceWindowSeconds: evaluator.silenceWindow,
                                 waitingForSilence: waitingForSilence,
                                 secondsSinceMicActivity: micSilence,
                                 secondsSinceSystemActivity: systemSilence)
        }

        switch decision {
        case .idle:
            lock.withLock { autoStopState = state(armed: false) }
        case .armed(let dueAt, let remaining):
            lock.withLock {
                autoStopState = state(armed: true, dueAt: dueAt, remaining: remaining)
            }
        case .snoozed(let ended):
            lock.withLock {
                autoStopState = state(armed: false,
                                      snoozedEndKey: MeetingAutoStopEvaluator.endKey(for: ended))
            }
        case .waitingForSilence:
            // An end signal is held and in scope, but the Agent cannot measure
            // one of the feeds, so there is no countdown and no honest ETA.
            lock.withLock { autoStopState = state(armed: false, waitingForSilence: true) }
        case .stop(let ended):
            lock.withLock {
                autoStopState = state(armed: false)
                sessionScopeBundleIDs = nil
                snoozedEndKey = nil
                machine.clearLastEnded()
            }
            record(MeetingSignalEventRecord(
                kind: .autoStopped, at: now, bundleID: ended.candidate.bundleID,
                displayName: ended.candidate.displayName, confidence: ended.candidate.confidence))
            // Finalize does real file work. The controller serializes it on its
            // recorder-control worker, so neither this sampling queue nor an
            // AppKit actor is occupied while the detached recorder responds.
            Task(priority: .high) {
                do {
                    // The reason is an explicit input, so the manifest can carry
                    // `autoStopped` instead of the `completed` a segment-count
                    // derivation would have written (review B5).
                    let result = try await MeetingSessionController.shared.stop(reason: .autoStopped)
                    Self.log.warning("Meeting auto-stopped after end signal held for the bound",
                                     detail: "\(ended.candidate.displayName) session \(result.sessionID) "
                                         + "outcome=\(result.outcome)")
                } catch {
                    Self.log.error("Meeting auto-stop failed", detail: "\(error)")
                }
            }
        }
    }

    private func record(_ event: MeetingSignalEventRecord) {
        lock.withLock {
            recentEvents.append(event)
            if recentEvents.count > Self.recentEventLimit {
                recentEvents.removeFirst(recentEvents.count - Self.recentEventLimit)
            }
        }
    }

    // MARK: - Report (GET /meeting/signals)

    func report() -> MeetingSignalReport {
        lock.withLock {
            MeetingSignalReport(
                enabled: isRunning && settings.detectionEnabled,
                available: true,
                micInUse: machine.micInUse,
                lastEvaluatedAt: machine.lastSnapshotAt,
                startDebounceSeconds: machine.configuration.startDebounce,
                endDebounceSeconds: machine.configuration.endDebounce,
                candidate: machine.active,
                pending: machine.pending?.candidate,
                lastEnded: machine.lastEnded,
                autoStop: autoStopState,
                knownApps: machine.catalog.descriptors,
                recentEvents: recentEvents
            )
        }
    }

    // MARK: - Sampling

    /// One pass over the world: mic liveness, the audio process table, and the
    /// running-application list (for helpers like Zoom's `CptHost`).
    private static func sample() -> MeetingSignalSnapshot {
        let processes = AudioProcessRegistry.allProcesses().map {
            MeetingAudioProcessSample(bundleID: $0.bundleID, pid: $0.pid,
                                      isRunningInput: $0.isRunningInput,
                                      isRunningOutput: $0.isRunningOutput)
        }

        var bundleIDs = Set<String>()
        var executableNames = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if let bundleID = app.bundleIdentifier { bundleIDs.insert(bundleID) }
            if let executable = app.executableURL?.deletingPathExtension().lastPathComponent {
                executableNames.insert(executable)
            }
        }

        return MeetingSignalSnapshot(
            at: Date(),
            micInUse: defaultInputIsRunningSomewhere(),
            audioProcesses: processes,
            runningBundleIDs: bundleIDs,
            runningExecutableNames: executableNames
        )
    }

    private static func defaultInputDevice() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr, device != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return device
    }

    private static func defaultInputIsRunningSomewhere() -> Bool {
        guard let device = defaultInputDevice() else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running)
        return status == noErr && running != 0
    }
}

// MARK: - Listener token

/// Adds a CoreAudio property listener block and removes it exactly once, on
/// `cancel()` or `deinit`. `AudioProcessRegistry` ships one of these for the
/// process list; this is the same shape for arbitrary object/selector pairs.
final class AudioListenerToken {
    private let objectID: AudioObjectID
    private let selector: AudioObjectPropertySelector
    private let queue: DispatchQueue
    private var listener: AudioObjectPropertyListenerBlock?

    init?(objectID: AudioObjectID,
          selector: AudioObjectPropertySelector,
          queue: DispatchQueue,
          handler: @escaping () -> Void) {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        guard AudioObjectAddPropertyListenerBlock(objectID, &address, queue, block) == noErr else {
            return nil
        }
        self.objectID = objectID
        self.selector = selector
        self.queue = queue
        self.listener = block
    }

    func cancel() {
        guard let listener else { return }
        self.listener = nil
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectRemovePropertyListenerBlock(objectID, &address, queue, listener)
    }

    deinit { cancel() }
}
