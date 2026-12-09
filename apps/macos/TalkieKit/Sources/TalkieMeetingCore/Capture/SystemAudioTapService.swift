//
//  SystemAudioTapService.swift
//  TalkieKit
//
//  TLK-039 capture: the system-audio feed (`MeetingFeedRole.remoteMix`).
//
//  Production port of `Spikes/MeetingTapSpike`. The chain, in order:
//    CATapDescription → AudioHardwareCreateProcessTap → aggregate device with
//    kAudioAggregateDeviceTapListKey → AudioDeviceCreateIOProcIDWithBlock →
//    AudioDeviceStart.
//
//  Load-bearing findings from the spike:
//  - FINDINGS 5/7/16: a denied tap delivers full-cadence digital zeros and no
//    error. Silence is surfaced through `MeetingCaptureHealthMonitor`, never
//    inferred from an OSStatus.
//  - FINDINGS 6: first-buffer host-time anchors drift run to run, so every
//    packet carries the callback's own AudioTimeStamp.
//  - FINDINGS 11: a silent process has no audio process object; scope is
//    resolved at tap time and tolerates absence. A scoped start with no live
//    process *arms* (see `MeetingTapBinding`) and binds when the process
//    appears — it never widens to a global tap.
//  - FINDINGS 13: one Chrome helper carries every tab — a bundle-ID scope can
//    resolve to several process objects, and consent copy must say so.
//  - FINDINGS 3: format identity matters downstream; the writer is told about
//    format changes through `formatGeneration` rather than guessing.
//
//  Threading: `AudioDeviceCreateIOProcIDWithBlock` is given a dispatch queue,
//  so the block runs on that queue and not on the hard realtime IO thread —
//  buffer allocation and a short lock are acceptable there. Callbacks are
//  invoked with no lock held, on the IO queue (packets/health) or the control
//  queue (feed events for rebinds).
//

#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation

// MARK: - Errors

public enum SystemAudioTapError: Error, CustomStringConvertible {
    case alreadyRunning
    case noMatchingProcesses(bundleIDs: [String])
    case tapCreationFailed(OSStatus)
    case tapFormatUnavailable(OSStatus)
    case unsupportedTapFormat(String)
    case aggregateDeviceCreationFailed(OSStatus)
    case ioProcCreationFailed(OSStatus)
    case deviceStartFailed(OSStatus)

    public var description: String {
        switch self {
        case .alreadyRunning:
            return "System audio tap is already running"
        case .noMatchingProcesses(let bundleIDs):
            // Retained for API compatibility. A process-scoped start no longer
            // throws this: it arms and waits (see `MeetingTapBinding`).
            return "No audio process object matches \(bundleIDs.joined(separator: ", ")) — the app may be running but silent"
        case .tapCreationFailed(let status):
            return "AudioHardwareCreateProcessTap failed (\(status)). System audio recording permission may be missing."
        case .tapFormatUnavailable(let status):
            return "Could not read the tap format (\(status))"
        case .unsupportedTapFormat(let detail):
            return "Unsupported tap format: \(detail)"
        case .aggregateDeviceCreationFailed(let status):
            return "AudioHardwareCreateAggregateDevice failed (\(status))"
        case .ioProcCreationFailed(let status):
            return "AudioDeviceCreateIOProcIDWithBlock failed (\(status))"
        case .deviceStartFailed(let status):
            return "AudioDeviceStart failed (\(status))"
        }
    }
}

// MARK: - Service

@available(macOS 14.4, *)
public final class SystemAudioTapService: @unchecked Sendable {

    /// What the tap covers.
    ///
    /// Scope honesty (TLK-039): a tap binds processes, not tabs. `.processes`
    /// may carry audio from unrelated tabs sharing the same helper (FINDINGS 13).
    public enum Scope: Sendable, Equatable {
        case processes(bundleIDs: [String])
        /// Everything but this process. Off by default; "record everything" only.
        case global
    }

    public struct Configuration {
        public var scope: Scope
        public var tapName: String
        public var isPrivate: Bool
        public var muteBehavior: CATapMuteBehavior
        /// macOS 26+ only: let Core Audio restore tapped processes by bundle ID
        /// when they exit and come back. Off by default — restore on a fresh
        /// tap throws `resumeRequiresFreshUserAction` from the helper process,
        /// which has no user-click in its call stack. The manual rebind path
        /// below stays the guaranteed mechanism.
        public var processRestoreEnabled: Bool
        /// Backstop poll for scope changes the process-list listener misses.
        public var rebindCheckInterval: TimeInterval
        public var healthWindowDuration: TimeInterval
        public var sustainedZeroDuration: TimeInterval

        public init(scope: Scope,
                    tapName: String = "Talkie Meeting",
                    isPrivate: Bool = true,
                    muteBehavior: CATapMuteBehavior = .unmuted,
                    processRestoreEnabled: Bool = false,
                    rebindCheckInterval: TimeInterval = 2.0,
                    healthWindowDuration: TimeInterval = MeetingCaptureHealthMonitor.defaultWindowDuration,
                    sustainedZeroDuration: TimeInterval = MeetingCaptureHealthMonitor.defaultSustainedZeroDuration) {
            self.scope = scope
            self.tapName = tapName
            self.isPrivate = isPrivate
            self.muteBehavior = muteBehavior
            self.processRestoreEnabled = processRestoreEnabled
            self.rebindCheckInterval = rebindCheckInterval
            self.healthWindowDuration = healthWindowDuration
            self.sustainedZeroDuration = sustainedZeroDuration
        }
    }

    /// Point-in-time view for the HUD and the manifest.
    public struct Snapshot: Sendable {
        public var isRunning: Bool
        public var scopeDescription: String
        public var tappedBundleIDs: [String]
        public var tappedPIDs: [pid_t]
        public var formatGeneration: Int
        public var clockRuns: [MeetingClockRun]
        public var packetCount: Int
        public var frameCount: Int
        public var rebindCount: Int
        public var health: MeetingCaptureHealthMonitor.Health?
        /// Arm/bind phase for a process-scoped tap ("bound", "armed", "lost").
        /// A `.global` tap reports "bound" as soon as it is running.
        public var bindingPhase: String
        /// True while the scope is armed or lost — the tap is running but no
        /// process object is available to bind to, so no audio is arriving and
        /// that is expected rather than a fault.
        public var isWaitingForProcess: Bool
    }

    public static let feed: MeetingFeedRole = .remoteMix

    // MARK: Callbacks

    /// Every captured buffer. Invoked on the IO queue; the receiver must return
    /// promptly (spec: the callback only copies into a bounded ring buffer).
    public var onPacket: ((MeetingCapturePacket) -> Void)?
    /// A new clock run opened. The run carries the manifest-shaped range.
    public var onClockRun: ((MeetingClockRun, MeetingCaptureRunTracker.Boundary) -> Void)?
    /// Windowed level accounting, including sustained digital-zero detection.
    public var onHealth: ((MeetingCaptureHealthMonitor.Health) -> Void)?
    /// Manifest-shaped feed events (rebind, feed loss/recovery, device switch).
    public var onFeedEvent: ((MeetingFeedEvent) -> Void)?

    // MARK: State

    private let log = Log(.audio)
    private let controlQueue = DispatchQueue(label: "com.talkie.meeting.tap.control")
    private let ioQueue = DispatchQueue(label: "com.talkie.meeting.tap.io", qos: .userInitiated)
    private let stateLock = NSLock()

    public private(set) var configuration: Configuration

    // Core Audio handles — control queue only.
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var tapUUID: UUID?
    private var processListToken: AudioProcessRegistry.ObservationToken?
    private var tapFormatToken: AudioProcessRegistry.ObservationToken?
    private var rebindTimer: DispatchSourceTimer?
    private var running = false

    /// Arm-and-rebind state machine. Control queue only — `start`, the
    /// process-list listener and the backstop poll all run there. Its phase is
    /// mirrored into `bindingPhase` under `stateLock` for `snapshot()`.
    private var binding = MeetingTapBinding(feed: SystemAudioTapService.feed, bundleIDs: [])

    // Shared with the IO block — guarded by stateLock.
    private var acceptingPackets = false
    private var tapFormat: AVAudioFormat?
    private var deviceName = ""
    private var deviceUID: String?
    private var tappedObjectIDs: [AudioObjectID] = []
    private var tappedPIDs: [pid_t] = []
    private var runTracker = MeetingCaptureRunTracker(feed: SystemAudioTapService.feed)
    private var healthMonitor = MeetingCaptureHealthMonitor()
    private var fallbackSampleTime: Double = 0
    private var lastPacketHostTime: UInt64 = 0
    private var pendingRebindGapStart: UInt64?
    private var packetCount = 0
    private var frameCount = 0
    private var rebindCount = 0
    private var bindingPhase: MeetingTapBinding.Phase = .idle

    public init(configuration: Configuration) {
        self.configuration = configuration
        self.healthMonitor = MeetingCaptureHealthMonitor(
            windowDuration: configuration.healthWindowDuration,
            sustainedZeroDuration: configuration.sustainedZeroDuration)
    }

    public convenience init(scope: Scope) {
        self.init(configuration: Configuration(scope: scope))
    }

    // No other reference can exist by deinit, so tear down directly rather than
    // hopping onto the control queue (which would deadlock if we are on it).
    deinit { performStop() }

    // MARK: Lifecycle

    public var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running
    }

    public func snapshot() -> Snapshot {
        stateLock.lock(); defer { stateLock.unlock() }
        return Snapshot(isRunning: running,
                        scopeDescription: Self.describe(configuration.scope),
                        tappedBundleIDs: Self.bundleIDs(of: configuration.scope),
                        tappedPIDs: tappedPIDs,
                        formatGeneration: runTracker.formatGeneration,
                        clockRuns: runTracker.runs,
                        packetCount: packetCount,
                        frameCount: frameCount,
                        rebindCount: rebindCount,
                        health: healthMonitor.health,
                        bindingPhase: bindingPhase.rawValue,
                        isWaitingForProcess: bindingPhase == .armed || bindingPhase == .lost)
    }

    /// Start the feed.
    ///
    /// `.global` builds the chain immediately and throws when it cannot.
    /// `.processes` **arms**: it resolves the scope, binds when a matching
    /// audio process object exists, and otherwise starts running with no chain
    /// and binds the moment one appears (FINDINGS 11). It never widens to a
    /// global tap — a scoped meeting that silently records the whole machine
    /// is worse than a scoped meeting that records nothing.
    ///
    /// - Parameter scope: overrides the configured scope when given.
    public func start(scope: Scope? = nil) throws {
        try controlQueue.sync {
            guard !isRunning else { throw SystemAudioTapError.alreadyRunning }
            if let scope { configuration.scope = scope }

            stateLock.lock()
            runTracker.reset()
            healthMonitor.reset()
            fallbackSampleTime = 0
            lastPacketHostTime = 0
            pendingRebindGapStart = nil
            packetCount = 0
            frameCount = 0
            rebindCount = 0
            bindingPhase = .idle
            stateLock.unlock()

            switch configuration.scope {
            case .global:
                // Exclude ourselves so the tap never records Talkie's own
                // output. An absent object means we produce no audio right
                // now; an empty exclusion list is fine (FINDINGS 11).
                var exclusions: [AudioObjectID] = []
                if let own = AudioProcessRegistry.currentProcessObject() { exclusions = [own] }
                try buildChain(processObjects: exclusions, pids: [])
                stateLock.lock(); running = true; bindingPhase = .bound; stateLock.unlock()

            case .processes(let bundleIDs):
                binding.reset(bundleIDs: bundleIDs)
                // Running before the observers go in, so a process arriving
                // between resolution and installation is not dropped.
                stateLock.lock(); running = true; stateLock.unlock()
                installProcessListObserver()
                startRebindTimer()

                let resolved = AudioProcessRegistry.processes(matching: bundleIDs)
                let transition = binding.observe(resolved: resolved.map(\.objectID),
                                                 at: MeetingHostClock.nowSeconds,
                                                 trigger: "start")
                do {
                    try apply(transition, pids: resolved.map(\.pid), propagateBuildFailure: true)
                } catch {
                    // A hard Core Audio refusal at start (no TCC grant, tap
                    // creation denied) is still a start failure — unwind.
                    performStop()
                    throw error
                }
            }

            log.info("System audio tap started",
                     detail: "\(Self.describe(configuration.scope)) [\(bindingPhaseText)]")
        }
    }

    private var bindingPhaseText: String {
        stateLock.lock(); defer { stateLock.unlock() }
        return bindingPhase.rawValue
    }

    /// Tear the chain down. Idempotent.
    public func stop() {
        controlQueue.sync { performStop() }
    }

    private func performStop() {
        stateLock.lock()
        guard running else { stateLock.unlock(); return }
        running = false
        stateLock.unlock()

        rebindTimer?.cancel()
        rebindTimer = nil
        processListToken?.cancel()
        processListToken = nil
        binding.unbind()

        teardownChain()
        stateLock.lock(); bindingPhase = .idle; stateLock.unlock()
        log.info("System audio tap stopped")
    }

    // MARK: Chain construction

    /// Control queue only. `processObjects` are the tapped processes for a
    /// `.processes` scope and the *excluded* processes for `.global`.
    private func buildChain(processObjects: [AudioObjectID], pids: [pid_t]) throws {
        let description: CATapDescription
        switch configuration.scope {
        case .processes:
            description = CATapDescription(stereoMixdownOfProcesses: processObjects)
        case .global:
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: processObjects)
        }
        let uuid = UUID()
        description.uuid = uuid
        description.name = configuration.tapName
        description.isPrivate = configuration.isPrivate
        description.muteBehavior = configuration.muteBehavior
        if #available(macOS 26.0, *), case .processes = configuration.scope {
            description.isProcessRestoreEnabled = configuration.processRestoreEnabled
        }

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
            throw SystemAudioTapError.tapCreationFailed(tapStatus)
        }
        tapID = newTapID
        tapUUID = uuid

        // FINDINGS 3: the delivered format is the tap's own ASBD; everything
        // downstream (buffer allocation, file settings) must match it exactly.
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = CoreAudioProperty.address(kAudioTapPropertyFormat)
        let formatStatus = AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &asbdSize, &asbd)
        guard formatStatus == noErr else {
            teardownChain()
            throw SystemAudioTapError.tapFormatUnavailable(formatStatus)
        }
        guard asbd.mBytesPerFrame > 0, asbd.mChannelsPerFrame > 0, asbd.mSampleRate > 0,
              let format = AVAudioFormat(streamDescription: &asbd) else {
            teardownChain()
            throw SystemAudioTapError.unsupportedTapFormat(
                "\(asbd.mSampleRate) Hz, \(asbd.mChannelsPerFrame) ch, \(asbd.mBytesPerFrame) bytes/frame")
        }

        let aggregateUID = "com.talkie.meeting.tap.\(uuid.uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "Talkie Meeting Tap",
            kAudioAggregateDeviceUIDKey as String: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceSubDeviceListKey as String: [] as [[String: Any]],
            kAudioAggregateDeviceTapListKey as String: [
                [kAudioSubTapUIDKey as String: uuid.uuidString]
            ],
        ]
        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary, &newAggregateID)
        guard aggregateStatus == noErr, newAggregateID != AudioObjectID(kAudioObjectUnknown) else {
            teardownChain()
            throw SystemAudioTapError.aggregateDeviceCreationFailed(aggregateStatus)
        }
        aggregateID = newAggregateID

        stateLock.lock()
        tapFormat = format
        deviceName = Self.describe(configuration.scope)
        deviceUID = aggregateUID
        tappedObjectIDs = processObjects
        tappedPIDs = pids
        acceptingPackets = true
        stateLock.unlock()

        var newProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&newProcID, aggregateID, ioQueue) {
            [weak self] _, inputData, inputTime, _, _ in
            self?.handleIO(inputData: inputData, inputTime: inputTime)
        }
        guard procStatus == noErr, let newProcID else {
            teardownChain()
            throw SystemAudioTapError.ioProcCreationFailed(procStatus)
        }
        ioProcID = newProcID

        let startStatus = AudioDeviceStart(aggregateID, newProcID)
        guard startStatus == noErr else {
            teardownChain()
            throw SystemAudioTapError.deviceStartFailed(startStatus)
        }

        installTapFormatObserver()
    }

    /// Reverse order, idempotent. Control queue only.
    private func teardownChain() {
        stateLock.lock()
        acceptingPackets = false
        stateLock.unlock()

        tapFormatToken?.cancel()
        tapFormatToken = nil

        if let ioProcID, aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil

        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        tapUUID = nil

        stateLock.lock()
        tapFormat = nil
        stateLock.unlock()
    }

    // MARK: IO

    private func handleIO(inputData: UnsafePointer<AudioBufferList>,
                          inputTime: UnsafePointer<AudioTimeStamp>) {
        stateLock.lock()
        guard acceptingPackets, let format = tapFormat else { stateLock.unlock(); return }
        let currentDeviceName = deviceName
        let currentDeviceUID = deviceUID
        stateLock.unlock()

        let asbd = format.streamDescription.pointee
        let bytesPerFrame = Int(asbd.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return }

        let sourceList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard let firstBuffer = sourceList.first else { return }
        let frames = Int(firstBuffer.mDataByteSize) / bytesPerFrame
        guard frames > 0 else { return }

        // Capture-time stamps, straight from the callback (spec; FINDINGS 6).
        let stamp = inputTime.pointee
        let hostTime = stamp.mFlags.contains(.hostTimeValid) && stamp.mHostTime != 0
            ? stamp.mHostTime
            : MeetingHostClock.now
        let hasSampleTime = stamp.mFlags.contains(.sampleTimeValid)

        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        copy.frameLength = AVAudioFrameCount(frames)
        let destinationList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        let bufferCount = min(sourceList.count, destinationList.count)
        for index in 0..<bufferCount {
            let byteCount = min(Int(sourceList[index].mDataByteSize), Int(destinationList[index].mDataByteSize))
            if let source = sourceList[index].mData, let destination = destinationList[index].mData {
                memcpy(destination, source, byteCount)
            }
        }
        copy.frameLength = AVAudioFrameCount(frames)

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0

        // Everything below mutates shared state; compute under the lock, fire
        // callbacks after releasing it so a consumer calling stop() cannot deadlock.
        stateLock.lock()
        let sampleTime = hasSampleTime ? stamp.mSampleTime : fallbackSampleTime
        fallbackSampleTime = sampleTime + Double(frames)

        let boundary = runTracker.observe(MeetingCaptureRunTracker.Observation(
            hostSeconds: MeetingHostClock.seconds(hostTime),
            sampleTime: sampleTime,
            frameCount: frames,
            sampleRate: asbd.mSampleRate,
            channelCount: Int(asbd.mChannelsPerFrame),
            deviceName: currentDeviceName,
            deviceUID: currentDeviceUID))
        let run = runTracker.currentRun
        let generation = runTracker.formatGeneration
        let runID = runTracker.currentRunID

        var healthUpdate: MeetingCaptureHealthMonitor.Health?
        var sustainedZeroEvent: MeetingFeedEvent?
        if isFloat {
            for index in 0..<bufferCount {
                guard let data = sourceList[index].mData?.assumingMemoryBound(to: Float.self) else { continue }
                let count = Int(sourceList[index].mDataByteSize) / MemoryLayout<Float>.size
                let closed = healthMonitor.ingest(UnsafeBufferPointer(start: data, count: count),
                                                  sampleRate: asbd.mSampleRate,
                                                  channelCount: Int(asbd.mChannelsPerFrame))
                if !closed.isEmpty { healthUpdate = healthMonitor.health }
                if healthMonitor.didJustBecomeSustainedZero, let health = healthMonitor.health {
                    sustainedZeroEvent = MeetingFeedEvent(
                        kind: .feedLost,
                        feed: Self.feed,
                        atHostSeconds: MeetingHostClock.seconds(hostTime),
                        detail: String(format: "system feed silent for %.0f s (%d zero windows) — permission denied or no audio from the tapped processes",
                                       health.zeroWindowSeconds, health.consecutiveZeroWindows))
                }
            }
        }

        var rebindEvent: MeetingFeedEvent?
        if boundary != nil, let gapStart = pendingRebindGapStart {
            pendingRebindGapStart = nil
            let gapSeconds = max(0, MeetingHostClock.seconds(hostTime) - MeetingHostClock.seconds(gapStart))
            rebindCount += 1
            rebindEvent = MeetingFeedEvent(
                kind: .tapRebound,
                feed: Self.feed,
                atHostSeconds: MeetingHostClock.seconds(gapStart),
                detail: String(format: "tap rebound after %.0f ms gap; pids %@", gapSeconds * 1000,
                               tappedPIDs.map(String.init).joined(separator: ",")))
        }

        lastPacketHostTime = hostTime
        packetCount += 1
        frameCount += frames
        stateLock.unlock()

        if let boundary, let run { onClockRun?(run, boundary) }
        if let rebindEvent { onFeedEvent?(rebindEvent) }
        onPacket?(MeetingCapturePacket(feed: Self.feed, buffer: copy, hostTime: hostTime,
                                       sampleTime: sampleTime, formatGeneration: generation,
                                       clockRunID: runID))
        if let healthUpdate { onHealth?(healthUpdate) }
        if let sustainedZeroEvent { onFeedEvent?(sustainedZeroEvent) }
    }

    // MARK: Rebind

    private func installProcessListObserver() {
        guard case .processes = configuration.scope else { return }
        processListToken = AudioProcessRegistry.observeProcessList(on: controlQueue) { [weak self] in
            self?.checkForRebind(trigger: "process-list")
        }
    }

    private func installTapFormatObserver() {
        guard tapID != AudioObjectID(kAudioObjectUnknown) else { return }
        var formatAddress = CoreAudioProperty.address(kAudioTapPropertyFormat)
        let observedTapID = tapID
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.rebuildForFormatChange()
        }
        let status = AudioObjectAddPropertyListenerBlock(observedTapID, &formatAddress, controlQueue, listener)
        guard status == noErr else {
            log.warning("Could not observe tap format", detail: "status \(status)")
            return
        }
        tapFormatToken = AudioProcessRegistry.ObservationToken(
            objectID: observedTapID, selector: kAudioTapPropertyFormat,
            queue: controlQueue, listener: listener)
    }

    private func startRebindTimer() {
        guard case .processes = configuration.scope, configuration.rebindCheckInterval > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(deadline: .now() + configuration.rebindCheckInterval,
                       repeating: configuration.rebindCheckInterval)
        timer.setEventHandler { [weak self] in self?.checkForRebind(trigger: "poll") }
        timer.resume()
        rebindTimer = timer
    }

    /// Control queue only. Re-resolves the scope and hands it to the arm/bind
    /// machine, then applies whatever effect comes back (FINDINGS 11: a
    /// restarted helper is a *new* process object and may be briefly absent).
    private func checkForRebind(trigger: String) {
        guard isRunning, case .processes(let bundleIDs) = configuration.scope else { return }
        let resolved = AudioProcessRegistry.processes(matching: bundleIDs)
        let transition = binding.observe(resolved: resolved.map(\.objectID),
                                         at: lastActivityHostSeconds(),
                                         trigger: trigger)
        guard !transition.isInert else { return }
        try? apply(transition, pids: resolved.map(\.pid), propagateBuildFailure: false)
    }

    /// Applies one binding transition to the Core Audio chain, then emits the
    /// transition's manifest event. Control queue only.
    ///
    /// - Parameter propagateBuildFailure: `true` only during `start()`, where a
    ///   Core Audio refusal is a start failure the caller must see. Afterwards
    ///   a failed bind is a feed event, never a thrown error: the scope stays
    ///   armed and the next process-list change tries again.
    private func apply(_ transition: MeetingTapBinding.Transition,
                       pids: [pid_t],
                       propagateBuildFailure: Bool) throws {
        stateLock.lock(); bindingPhase = transition.phase; stateLock.unlock()

        switch transition.effect {
        case .none:
            break

        case .unbind:
            let gapStart = gapStartHostTime()
            teardownChain()
            stateLock.lock(); pendingRebindGapStart = gapStart; stateLock.unlock()
            log.warning("Tapped processes vanished; tap unbound but scope stays armed",
                        detail: Self.describe(configuration.scope))

        case .bind, .rebind:
            let gapStart = gapStartHostTime()
            if transition.effect == .rebind {
                teardownChain()
                stateLock.lock()
                runTracker.markBoundary(.tapRebuilt)
                pendingRebindGapStart = gapStart
                stateLock.unlock()
            }
            do {
                try buildChain(processObjects: transition.objectIDs, pids: pids)
                binding.bindSucceeded()
                log.info("Bound system audio tap",
                         detail: "\(transition.effect == .rebind ? "rebind" : "bind"); "
                               + "\(transition.objectIDs.count) process object(s)")
            } catch {
                stateLock.lock(); pendingRebindGapStart = nil; stateLock.unlock()
                let failure = binding.bindFailed(at: MeetingHostClock.seconds(gapStart),
                                                 reason: "\(error)")
                stateLock.lock(); bindingPhase = failure.phase; stateLock.unlock()
                if propagateBuildFailure { throw error }
                log.error("Could not bind system audio tap",
                          detail: Self.describe(configuration.scope), error: error)
                if let event = failure.event { onFeedEvent?(event) }
                return
            }
        }

        if let event = transition.event { onFeedEvent?(event) }
    }

    /// Where a capture gap starts: the last packet we saw, or now when the tap
    /// has not delivered anything yet (armed from session start).
    private func gapStartHostTime() -> UInt64 {
        stateLock.lock(); defer { stateLock.unlock() }
        return lastPacketHostTime == 0 ? MeetingHostClock.now : lastPacketHostTime
    }

    private func lastActivityHostSeconds() -> TimeInterval {
        MeetingHostClock.seconds(gapStartHostTime())
    }

    /// The tap's own format moved under us. Rebuild over the same processes.
    /// Control queue only.
    private func rebuildForFormatChange() {
        guard isRunning else { return }
        let objectIDs: [AudioObjectID]
        let pids: [pid_t]
        switch configuration.scope {
        case .processes:
            guard binding.phase == .bound else { return }
            objectIDs = binding.boundObjectIDs
            stateLock.lock(); pids = tappedPIDs; stateLock.unlock()
        case .global:
            objectIDs = AudioProcessRegistry.currentProcessObject().map { [$0] } ?? []
            pids = []
        }

        let gapStart = gapStartHostTime()
        teardownChain()
        stateLock.lock()
        runTracker.markBoundary(.formatChanged)
        pendingRebindGapStart = gapStart
        stateLock.unlock()

        do {
            try buildChain(processObjects: objectIDs, pids: pids)
            log.info("Rebuilt system audio tap", detail: "formatChanged")
        } catch {
            stateLock.lock(); pendingRebindGapStart = nil; stateLock.unlock()
            log.error("Could not rebuild system audio tap after a format change", error: error)
            if case .processes = configuration.scope {
                let failure = binding.bindFailed(at: MeetingHostClock.seconds(gapStart),
                                                 reason: "format-change rebuild: \(error)")
                stateLock.lock(); bindingPhase = failure.phase; stateLock.unlock()
                if let event = failure.event { onFeedEvent?(event) }
            } else {
                onFeedEvent?(MeetingFeedEvent(kind: .feedLost, feed: Self.feed,
                                              atHostSeconds: MeetingHostClock.seconds(gapStart),
                                              detail: "format-change rebuild failed: \(error)"))
            }
        }
    }

    // MARK: Scope description

    /// Human-readable scope, used as the clock run's device name and as the
    /// basis for disclosure copy (spec: scope honesty).
    public static func describe(_ scope: Scope) -> String {
        switch scope {
        case .global: return "System audio (all processes except Talkie)"
        case .processes(let bundleIDs):
            return bundleIDs.isEmpty
                ? "System audio (no scope)"
                : "System audio (\(bundleIDs.joined(separator: ", ")))"
        }
    }

    public static func bundleIDs(of scope: Scope) -> [String] {
        switch scope {
        case .global: return []
        case .processes(let bundleIDs): return bundleIDs
        }
    }
}
#endif
