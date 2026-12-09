// The recorder's microphone feed: one AVAudioEngine input tap, one deep copy
// on the render thread, fan-out on a background queue. A trimmed port of
// TalkieAgent's MicCaptureService packet-consumer path — the recorder has no
// bridge sessions, no sweep timers, exactly one consumer.

import AVFoundation
import CoreAudio
import Foundation
import TalkieMeetingCore

private let log = Log(.audio)

final class EngineMicSource: MeetingMicSource, @unchecked Sendable {

    private struct InputDeviceIdentity: Equatable, Sendable {
        let name: String
        let uid: String
    }

    private struct InputRouteSnapshot: Equatable, Sendable {
        let transportDeviceID: AudioDeviceID
        let identityDeviceID: AudioDeviceID
        let identity: InputDeviceIdentity
    }

    private final class RouteIdentityBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storedIdentity: InputDeviceIdentity?

        func publish(_ identity: InputDeviceIdentity) {
            lock.withLock { storedIdentity = identity }
        }

        var identity: InputDeviceIdentity? {
            lock.withLock { storedIdentity }
        }
    }

    private final class EngineResources: @unchecked Sendable {
        let engine: AVAudioEngine
        let observer: NSObjectProtocol
        let deliveryGate: MeetingMicRouteDeliveryGate
        let observationGate: MeetingMicRouteObservationGate

        private let cleanupLock = NSLock()
        private var didTearDown = false

        init(
            engine: AVAudioEngine,
            observer: NSObjectProtocol,
            deliveryGate: MeetingMicRouteDeliveryGate,
            observationGate: MeetingMicRouteObservationGate
        ) {
            self.engine = engine
            self.observer = observer
            self.deliveryGate = deliveryGate
            self.observationGate = observationGate
        }

        func invalidate() {
            observationGate.cancel()
            deliveryGate.invalidate()
        }

        func tearDown() {
            invalidate()
            let shouldTearDown = cleanupLock.withLock {
                guard !didTearDown else { return false }
                didTearDown = true
                return true
            }
            guard shouldTearDown else { return }
            NotificationCenter.default.removeObserver(observer)
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    enum MicSourceError: Error, CustomStringConvertible {
        case engineStartFailed(Error)
        case inputAudioUnitUnavailable
        case selectedInputDeviceUnavailable(String)
        case inputDeviceSetFailed(uid: String, status: OSStatus)
        case inputDeviceBindingFailed(expected: AudioDeviceID, actual: AudioDeviceID?)
        case inputDeviceIdentityUnavailable(AudioDeviceID)
        case inputRouteChangedDuringStartup
        case operationCancelled
        case invalidInputFormat(sampleRate: Double, channelCount: AVAudioChannelCount)

        var description: String {
            switch self {
            case .engineStartFailed(let error): return "mic engine failed to start: \(error)"
            case .inputAudioUnitUnavailable: return "mic input audio unit is unavailable"
            case .selectedInputDeviceUnavailable(let uid):
                return "selected mic input is unavailable: \(uid)"
            case .inputDeviceSetFailed(let uid, let status):
                return "could not bind selected mic input \(uid): Core Audio status \(status)"
            case .inputDeviceBindingFailed(let expected, let actual):
                let actualDescription = actual.map { String($0) } ?? "unavailable"
                return "mic input device binding failed: expected \(expected), got \(actualDescription)"
            case .inputDeviceIdentityUnavailable(let deviceID):
                return "mic input device identity is unavailable: \(deviceID)"
            case .inputRouteChangedDuringStartup:
                return "mic input route changed while the engine was starting"
            case .operationCancelled:
                return "mic engine operation was cancelled"
            case .invalidInputFormat(let sampleRate, let channelCount):
                return "mic input format is invalid: \(sampleRate)Hz/\(channelCount)ch"
            }
        }
    }

    /// Optional input-device pin (Core Audio device UID). `nil` follows the
    /// system default input. A fixed pin never silently migrates to another
    /// microphone; route recovery reports it lost and retries until it returns.
    private let preferredDeviceUID: String?

    private let fanOutQueue = DispatchQueue(label: "to.talkie.recorder.mic.fanout", qos: .userInitiated)
    private let restartQueue = DispatchQueue(label: "to.talkie.recorder.mic.restart", qos: .userInitiated)
    private let teardownQueue = DispatchQueue(
        label: "to.talkie.recorder.mic.teardown",
        qos: .utility,
        attributes: .concurrent)
    private let restartQueueKey = DispatchSpecificKey<Void>()
    private let restartGate = MeetingMicRestartGate()
    private let lock = NSLock()
    private var activeEngine: EngineResources?
    private var formatGeneration = 0
    private var consumer: (@Sendable (MeetingMicPacket) -> Void)?
    private var healthEventHandler: (@Sendable (MeetingMicSourceHealth) -> Void)?
    private var restartWorkItem: DispatchWorkItem?
    private var isRestarting = false
    private var isStopping = false
    private var isRouteLost = false
    private var lastRouteLossDetail: String?
    private var pendingConfigurationChange = false

    init(preferredDeviceUID: String?) {
        self.preferredDeviceUID = preferredDeviceUID
        restartQueue.setSpecific(key: restartQueueKey, value: ())
    }

    // MARK: - MeetingMicSource

    func start(_ consumer: @escaping @Sendable (MeetingMicPacket) -> Void) throws {
        try onRestartQueue {
            let ticket = lock.withLock {
                restartWorkItem?.cancel()
                restartWorkItem = nil
                isRestarting = false
                isStopping = false
                isRouteLost = false
                lastRouteLossDetail = nil
                pendingConfigurationChange = false
                self.consumer = consumer
                return restartGate.begin()
            }
            stopEngine()
            do {
                try startEngine(ticket: ticket)
                guard isCurrent(ticket: ticket) else {
                    stopEngine()
                    return
                }
            } catch {
                lock.withLock {
                    if restartGate.isCurrent(ticket) {
                        restartGate.cancel()
                        self.consumer = nil
                        isStopping = true
                    }
                }
                stopEngine()
                throw error
            }
        }
    }

    func stop() {
        let resources = lock.withLock {
            restartGate.cancel()
            restartWorkItem?.cancel()
            restartWorkItem = nil
            isRestarting = false
            isStopping = true
            isRouteLost = false
            lastRouteLossDetail = nil
            pendingConfigurationChange = false
            consumer = nil
            healthEventHandler = nil
            let current = activeEngine
            activeEngine = nil
            return current
        }
        resources?.invalidate()
        if let resources {
            teardownQueue.async {
                resources.tearDown()
            }
        }
    }

    func setHealthEventHandler(_ handler: (@Sendable (MeetingMicSourceHealth) -> Void)?) {
        let replay: (handler: @Sendable (MeetingMicSourceHealth) -> Void, detail: String)? = lock.withLock {
            healthEventHandler = handler
            guard let handler, !isStopping, isRouteLost, let lastRouteLossDetail else { return nil }
            return (handler, lastRouteLossDetail)
        }
        if let replay {
            replay.handler(.lost(replay.detail))
        }
    }

    // MARK: - Engine

    private func startEngine(ticket: MeetingMicRestartGate.Ticket) throws {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        guard let inputAudioUnit = inputNode.audioUnit else {
            throw MicSourceError.inputAudioUnitUnavailable
        }

        try Self.bindPreferredInputDeviceIfNeeded(
            inputAudioUnit,
            preferredDeviceUID: preferredDeviceUID)

        // A nil format can negotiate a stale aggregate output format while a
        // route is changing, and installTap raises an Objective-C exception
        // that Swift cannot catch. Prepare, then bind the tap to the current
        // input side exactly as Talkie's hardened dictation path does.
        engine.prepare()
        let tapFormat = inputNode.inputFormat(forBus: 0)
        guard tapFormat.sampleRate > 0, tapFormat.channelCount > 0 else {
            throw MicSourceError.invalidInputFormat(
                sampleRate: tapFormat.sampleRate,
                channelCount: tapFormat.channelCount)
        }
        let packetGeneration = lock.withLock { formatGeneration }
        let deliveryGate = MeetingMicRouteDeliveryGate()
        let observationGate = MeetingMicRouteObservationGate()
        let routeIdentity = RouteIdentityBox()
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: tapFormat) { [weak self] buffer, when in
            guard let inputIdentity = routeIdentity.identity else { return }
            self?.deliver(
                buffer,
                capturedAt: when,
                formatGeneration: packetGeneration,
                inputIdentity: inputIdentity,
                deliveryGate: deliveryGate,
                ticket: ticket)
        }

        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw MicSourceError.engineStartFailed(error)
        }

        // Verify after start, then install the observer and verify again before
        // opening observation. AVAudioEngine's own startup notifications are
        // suppressed while the gate is closed; the revision ticket ensures a
        // real transition cannot hide between the second check and gate open.
        let startedRoute: InputRouteSnapshot
        do {
            startedRoute = try Self.captureInputRoute(
                for: inputAudioUnit,
                preferredDeviceUID: preferredDeviceUID)
        } catch {
            engine.stop()
            inputNode.removeTap(onBus: 0)
            throw error
        }
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            observationGate.configurationChanged {
                deliveryGate.invalidate()
                self?.handleConfigurationChange()
            }
        }
        let resources = EngineResources(
            engine: engine,
            observer: observer,
            deliveryGate: deliveryGate,
            observationGate: observationGate)

        do {
            guard let verificationTicket = observationGate.makeVerificationTicket() else {
                throw MicSourceError.operationCancelled
            }
            let verifiedRoute = try Self.captureInputRoute(
                for: inputAudioUnit,
                preferredDeviceUID: preferredDeviceUID)
            guard verifiedRoute == startedRoute else {
                throw MicSourceError.inputRouteChangedDuringStartup
            }
            guard observationGate.open(ifUnchangedSince: verificationTicket) else {
                throw MicSourceError.inputRouteChangedDuringStartup
            }

            let didPublish = lock.withLock {
                guard restartGate.isCurrent(ticket), consumer != nil, !isStopping else {
                    return false
                }
                activeEngine = resources
                return true
            }
            guard didPublish else {
                throw MicSourceError.operationCancelled
            }

            routeIdentity.publish(verifiedRoute.identity)
            guard deliveryGate.open() else {
                throw MicSourceError.inputRouteChangedDuringStartup
            }
        } catch {
            _ = removeActiveEngine(resources)
            resources.tearDown()
            throw error
        }
        log.info("Recorder mic engine started")
    }

    /// Route/format churn (AirPods connect, device switch) invalidates the
    /// engine. Restart and bump the format generation so the session sees a
    /// clock-run boundary instead of a silently dead feed.
    private func handleConfigurationChange() {
        let ticket: MeetingMicRestartGate.Ticket? = lock.withLock {
            guard consumer != nil, !isStopping else { return nil }
            if isRestarting {
                pendingConfigurationChange = true
                return nil
            }
            guard let ticket = restartGate.advance() else { return nil }
            isRestarting = true
            return ticket
        }
        guard let ticket else { return }
        log.warning("Recorder mic engine configuration changed", detail: "restarting=true")
        restartQueue.async { [weak self] in
            self?.restartEngine(ticket: ticket, firstAttempt: true)
        }
    }

    /// A route can be temporarily unavailable while Bluetooth renegotiates.
    /// Keep the meeting's system track alive, report the mic degradation, and
    /// retry until the selected/default input is usable again.
    private func restartEngine(ticket: MeetingMicRestartGate.Ticket, firstAttempt: Bool) {
        guard isCurrent(ticket: ticket) else { return }
        if firstAttempt {
            stopEngine()
            lock.withLock { formatGeneration += 1 }
            guard isCurrent(ticket: ticket) else { return }
        }

        do {
            try startEngine(ticket: ticket)
            guard isCurrent(ticket: ticket) else {
                stopEngine()
                return
            }
            let completion: (
                nextTicket: MeetingMicRestartGate.Ticket?,
                handler: (@Sendable (MeetingMicSourceHealth) -> Void)?,
                wasCancelled: Bool
            ) = lock.withLock {
                guard restartGate.isCurrent(ticket), consumer != nil, !isStopping else {
                    return (nil, nil, true)
                }
                restartWorkItem = nil
                if pendingConfigurationChange {
                    pendingConfigurationChange = false
                    return (restartGate.advance(), nil, false)
                }
                isRestarting = false
                guard isRouteLost else { return (nil, nil, false) }
                isRouteLost = false
                lastRouteLossDetail = nil
                return (nil, healthEventHandler, false)
            }
            if completion.wasCancelled {
                stopEngine()
                return
            }
            if let nextTicket = completion.nextTicket {
                log.warning("Recorder mic route changed again during restart", detail: "restarting=true")
                restartQueue.async { [weak self] in
                    self?.restartEngine(ticket: nextTicket, firstAttempt: true)
                }
                return
            }
            log.info("Recorder mic engine recovered after route change")
            if isCurrent(ticket: ticket) {
                completion.handler?(.recovered)
            }
        } catch {
            guard isCurrent(ticket: ticket) else { return }
            let detail = String(describing: error)
            let handler: (@Sendable (MeetingMicSourceHealth) -> Void)? = lock.withLock {
                guard restartGate.isCurrent(ticket), consumer != nil, !isStopping else { return nil }
                lastRouteLossDetail = detail
                guard !isRouteLost else { return nil }
                isRouteLost = true
                return healthEventHandler
            }
            if firstAttempt {
                log.error("Recorder mic engine restart failed; retrying", detail: detail)
            } else {
                log.debug("Recorder mic engine route still unavailable", detail: detail)
            }
            if isCurrent(ticket: ticket) {
                handler?(.lost(detail))
            }
            scheduleRestart(ticket: ticket)
        }
    }

    private func scheduleRestart(ticket: MeetingMicRestartGate.Ticket) {
        let workItem = DispatchWorkItem { [weak self] in
            self?.restartEngine(ticket: ticket, firstAttempt: false)
        }
        let shouldSchedule = lock.withLock {
            guard restartGate.isCurrent(ticket), consumer != nil, !isStopping else { return false }
            restartWorkItem?.cancel()
            restartWorkItem = workItem
            return true
        }
        guard shouldSchedule else { return }
        restartQueue.asyncAfter(deadline: .now() + 1, execute: workItem)
    }

    private func isCurrent(ticket: MeetingMicRestartGate.Ticket) -> Bool {
        lock.withLock {
            restartGate.isCurrent(ticket) && consumer != nil && !isStopping
        }
    }

    private func onRestartQueue<T>(_ work: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: restartQueueKey) != nil {
            return try work()
        }
        return try restartQueue.sync(execute: work)
    }

    private func stopEngine() {
        let resources = lock.withLock {
            let current = activeEngine
            activeEngine = nil
            return current
        }
        resources?.tearDown()
    }

    @discardableResult
    private func removeActiveEngine(_ resources: EngineResources) -> Bool {
        lock.withLock {
            guard activeEngine === resources else { return false }
            activeEngine = nil
            return true
        }
    }

    /// Render-thread side: one deep copy, capture-time timestamps, hand off.
    private func deliver(_ buffer: AVAudioPCMBuffer, capturedAt when: AVAudioTime,
                         formatGeneration: Int, inputIdentity: InputDeviceIdentity,
                         deliveryGate: MeetingMicRouteDeliveryGate,
                         ticket: MeetingMicRestartGate.Ticket) {
        guard isCurrent(ticket: ticket) else { return }

        let hostTime = when.isHostTimeValid ? when.hostTime : mach_absolute_time()
        let sampleTime = when.isSampleTimeValid ? Double(when.sampleTime) : 0
        guard let copy = buffer.deepCopy() else { return }

        deliveryGate.performIfOpen {
            fanOutQueue.async { [weak self] in
                guard let self else { return }
                let consumer: (@Sendable (MeetingMicPacket) -> Void)? = self.lock.withLock {
                    guard self.restartGate.isCurrent(ticket), !self.isStopping else { return nil }
                    return self.consumer
                }
                guard let consumer else { return }
                consumer(MeetingMicPacket(
                    buffer: copy,
                    hostTime: hostTime,
                    sampleTime: sampleTime,
                    formatGeneration: formatGeneration,
                    deviceName: inputIdentity.name,
                    deviceUID: inputIdentity.uid
                ))
            }
        }
    }

    // MARK: - Device lookup

    private static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                             &address, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &address, 0, nil, &size, &devices) == noErr else { return nil }

        for device in devices {
            var uidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceUID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            var deviceUID: CFString = "" as CFString
            var uidSize = UInt32(MemoryLayout<CFString>.size)
            let status = withUnsafeMutablePointer(to: &deviceUID) { pointer in
                AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &uidSize, pointer)
            }
            if status == noErr, (deviceUID as String) == uid {
                return device
            }
        }
        return nil
    }

    private static func bindPreferredInputDeviceIfNeeded(
        _ audioUnit: AudioUnit,
        preferredDeviceUID: String?
    ) throws {
        guard let preferredDeviceUID else { return }
        guard let selectedDeviceID = audioDeviceID(forUID: preferredDeviceUID) else {
            throw MicSourceError.selectedInputDeviceUnavailable(preferredDeviceUID)
        }

        if let currentDeviceID = currentInputDeviceID(for: audioUnit) {
            let currentMatch = fixedSelectionMatch(
                selectedDeviceID: selectedDeviceID,
                selectedDeviceUID: preferredDeviceUID,
                engineDeviceID: currentDeviceID)
            if currentMatch != .mismatch {
                let detail = currentMatch == .appleDefaultAggregate
                    ? "Apple default aggregate resolves to selected UID \(preferredDeviceUID)"
                    : "engine already uses selected UID \(preferredDeviceUID)"
                log.info("Recorder mic input binding already valid", detail: detail)
                return
            }
        }

        var mutableDeviceID = selectedDeviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else {
            // The system default may have changed to the fixed device while
            // the setter was in flight. Accept only the exact aggregate route.
            if (try? captureInputRoute(
                for: audioUnit,
                preferredDeviceUID: preferredDeviceUID)) != nil {
                log.info(
                    "Recorder mic concrete binding was unnecessary",
                    detail: "status=\(status), selectedUID=\(preferredDeviceUID)")
                return
            }
            throw MicSourceError.inputDeviceSetFailed(uid: preferredDeviceUID, status: status)
        }

        _ = try captureInputRoute(
            for: audioUnit,
            preferredDeviceUID: preferredDeviceUID)
    }

    /// Resolve the durable selected identity represented by the engine's
    /// transport. Apple's default aggregate is transport only; packets retain
    /// the concrete default device name and UID for later merge/recovery.
    private static func captureInputRoute(
        for audioUnit: AudioUnit,
        preferredDeviceUID: String?
    ) throws -> InputRouteSnapshot {
        guard let currentDeviceID = currentInputDeviceID(for: audioUnit) else {
            throw MicSourceError.inputDeviceBindingFailed(expected: 0, actual: nil)
        }
        if let preferredDeviceUID {
            guard let selectedDeviceID = audioDeviceID(forUID: preferredDeviceUID) else {
                throw MicSourceError.selectedInputDeviceUnavailable(preferredDeviceUID)
            }
            let match = fixedSelectionMatch(
                selectedDeviceID: selectedDeviceID,
                selectedDeviceUID: preferredDeviceUID,
                engineDeviceID: currentDeviceID)
            guard match != .mismatch else {
                throw MicSourceError.inputDeviceBindingFailed(
                    expected: selectedDeviceID,
                    actual: currentDeviceID)
            }
            return InputRouteSnapshot(
                transportDeviceID: currentDeviceID,
                identityDeviceID: selectedDeviceID,
                identity: try inputDeviceIdentity(for: selectedDeviceID))
        }
        guard let defaultDeviceID = defaultInputDeviceID() else {
            throw MicSourceError.inputDeviceIdentityUnavailable(currentDeviceID)
        }
        let match = MeetingMicInputRoutePolicy.systemDefaultMatch(
            defaultDeviceID: defaultDeviceID,
            engineDeviceID: currentDeviceID,
            engineIsAppleDefaultAggregate: isAppleDefaultInputAggregate(currentDeviceID))
        guard match != .mismatch else {
            throw MicSourceError.inputDeviceBindingFailed(
                expected: defaultDeviceID,
                actual: currentDeviceID)
        }
        return InputRouteSnapshot(
            transportDeviceID: currentDeviceID,
            identityDeviceID: defaultDeviceID,
            identity: try inputDeviceIdentity(for: defaultDeviceID))
    }

    private static func fixedSelectionMatch(
        selectedDeviceID: AudioDeviceID,
        selectedDeviceUID: String,
        engineDeviceID: AudioDeviceID
    ) -> MeetingMicInputRoutePolicy.Match {
        let defaultDeviceID = defaultInputDeviceID()
        let defaultDeviceUID = defaultDeviceID.flatMap {
            stringProperty(kAudioDevicePropertyDeviceUID, of: $0)
        }
        return MeetingMicInputRoutePolicy.fixedSelectionMatch(
            selectedDeviceID: selectedDeviceID,
            selectedDeviceUID: selectedDeviceUID,
            engineDeviceID: engineDeviceID,
            engineIsAppleDefaultAggregate: isAppleDefaultInputAggregate(engineDeviceID),
            defaultDeviceID: defaultDeviceID,
            defaultDeviceUID: defaultDeviceUID)
    }

    private static func currentInputDeviceID(for audioUnit: AudioUnit) -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0,
            &deviceID, &size)
        return status == noErr && deviceID != 0 ? deviceID : nil
    }

    private static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &size, &deviceID)
        return status == noErr && deviceID != 0 ? deviceID : nil
    }

    private static func inputDeviceIdentity(for deviceID: AudioDeviceID) throws -> InputDeviceIdentity {
        guard let uid = stringProperty(
            kAudioDevicePropertyDeviceUID,
            of: deviceID) else {
            throw MicSourceError.inputDeviceIdentityUnavailable(deviceID)
        }
        let name = stringProperty(kAudioDevicePropertyDeviceNameCFString, of: deviceID) ?? uid
        return InputDeviceIdentity(name: name, uid: uid)
    }

    private static func isAppleDefaultInputAggregate(_ deviceID: AudioDeviceID) -> Bool {
        let name = stringProperty(kAudioDevicePropertyDeviceNameCFString, of: deviceID) ?? ""
        let uid = stringProperty(kAudioDevicePropertyDeviceUID, of: deviceID) ?? ""
        return "\(name) \(uid)".localizedCaseInsensitiveContains("DefaultDeviceAggregate")
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector,
                                       of deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(
            deviceID, &address, 0, nil, &size, &value)
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

private extension AVAudioPCMBuffer {
    func deepCopy() -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength) else {
            return nil
        }
        copy.frameLength = frameLength
        let sourcePointer = UnsafeMutablePointer<AudioBufferList>(mutating: audioBufferList)
        let sourceBuffers = UnsafeMutableAudioBufferListPointer(sourcePointer)
        let destinationBuffers = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for index in 0..<Int(sourceBuffers.count) {
            guard let sourceData = sourceBuffers[index].mData,
                  let destinationData = destinationBuffers[index].mData else { continue }
            memcpy(destinationData, sourceData, Int(sourceBuffers[index].mDataByteSize))
            destinationBuffers[index].mDataByteSize = sourceBuffers[index].mDataByteSize
        }
        return copy
    }
}
