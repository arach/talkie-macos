import Foundation
import AVFoundation
import TalkieKit

private let log = Log(.audio)

/// A capture-time-stamped mic buffer for packet consumers (TLK-039 meetings).
/// `hostTime`/`sampleTime` come from the render callback's AVAudioTime, never
/// from when a downstream queue receives the buffer. `formatGeneration`
/// increments on every engine restart (device/format change): a clock-run
/// boundary for consumers that align feeds.
struct MicCapturePacket {
    let buffer: AVAudioPCMBuffer
    let hostTime: UInt64
    let sampleTime: Double
    let formatGeneration: Int
}

final class MicCaptureService: @unchecked Sendable {
    /// One engine per process: dictation sessions and meeting packet consumers
    /// share it so two capture clients never contend for the input HAL
    /// (TLK-025's single-capture-client rule).
    static let shared = MicCaptureService()

    private let lock = NSLock()
    private let resolver = MicDeviceResolver()
    private let fanOutQueue = DispatchQueue(label: "to.talkie.agent.mic.fanout", qos: .userInitiated)

    private let maxSessionDuration: TimeInterval = 7200  // 2 hour hard ceiling (bridge sessions only; packet consumers manage their own policy)
    private let sessionSweepInterval: TimeInterval = 30

    private var engine: AVAudioEngine?
    private var sessions: [String: MicSession] = [:]
    private var sessionSweepTimer: Timer?
    private var packetConsumers: [String: @Sendable (MicCapturePacket) -> Void] = [:]
    private var formatGeneration: Int = 0
    private var configChangeObserver: NSObjectProtocol?

    var activeSessionCount: Int {
        lock.withLock { sessions.count }
    }

    private var activeConsumerCount: Int {
        lock.withLock { packetConsumers.count }
    }

    var isEngineRunning: Bool {
        lock.withLock { engine?.isRunning == true }
    }

    var sessionStats: [[String: Any]] {
        lock.withLock {
            sessions.values.map { $0.stats }
        }
    }

    init() {
        Task { @MainActor in
            self.startSessionSweep()
        }
    }

    func startSession(
        clientId: String,
        persist: Bool,
        label: String?,
        segmentDuration: TimeInterval = 600
    ) async throws -> String {
        let sessionId = UUID().uuidString
        let outputURL = try makeOutputURL(sessionId: sessionId)

        try ensureEngineRunning()

        let session = MicSession(
            sessionId: sessionId,
            clientId: clientId,
            persist: persist,
            label: label,
            outputURL: outputURL,
            segmentDuration: segmentDuration
        )

        lock.withLock {
            sessions[sessionId] = session
        }

        log.info("Bridge mic started session", detail: "\(sessionId) client=\(clientId)")
        return sessionId
    }

    func stopSession(sessionId: String) async throws -> MicSessionFinalizedFile {
        guard let session = removeSession(sessionId: sessionId) else {
            throw MicSessionError.alreadyFinished
        }

        let result = try await session.finalize()
        stopEngineIfIdle()

        return result
    }

    func cancelSession(sessionId: String) async throws {
        guard let session = removeSession(sessionId: sessionId) else {
            throw MicSessionError.alreadyFinished
        }

        await session.cancel()
        stopEngineIfIdle()

    }

    // MARK: - Packet consumers (TLK-039 meeting capture)

    /// Subscribe to capture-time-stamped mic packets. The consumer owns its
    /// duration policy, durability, and zero-signal health detection; the
    /// engine only guarantees timestamps from the render callback and a
    /// `formatGeneration` bump across engine restarts. The handler runs on the
    /// fan-out queue with a private buffer copy.
    func addPacketConsumer(id: String, handler: @escaping @Sendable (MicCapturePacket) -> Void) throws {
        try ensureEngineRunning()
        lock.withLock {
            packetConsumers[id] = handler
        }
        log.info("Mic packet consumer added", detail: id)
    }

    func removePacketConsumer(id: String) {
        lock.withLock {
            _ = packetConsumers.removeValue(forKey: id)
        }
        stopEngineIfIdle()
        log.info("Mic packet consumer removed", detail: id)
    }

    /// Current input format generation. Consumers compare against packet
    /// generations to detect clock-run boundaries they may have missed.
    var currentFormatGeneration: Int {
        lock.withLock { formatGeneration }
    }

    func shutdown() {
        sessionSweepTimer?.invalidate()
        sessionSweepTimer = nil

        let sessionsToCancel = lock.withLock {
            let values = Array(sessions.values)
            sessions.removeAll()
            return values
        }

        Task {
            for session in sessionsToCancel {
                await session.cancel()
            }
        }

        stopEngine()
    }

    private func ensureEngineRunning() throws {
        if isEngineRunning {
            return
        }

        let selection = try resolver.resolveSelection()
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, when in
            self?.fanOutBuffer(buffer, capturedAt: when)
        }

        engine.prepare()
        try engine.start()

        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.handleEngineConfigurationChange()
        }

        lock.withLock {
            self.engine = engine
            self.configChangeObserver = observer
        }

        log.info("Bridge mic engine started", detail: selection.name)
    }

    /// Route/format churn (AirPods connect, device switch) invalidates the
    /// engine. Restart it and bump the format generation so packet consumers
    /// see a clock-run boundary instead of silently dying at the change
    /// (TLK-039 spike finding 12).
    private func handleEngineConfigurationChange() {
        let hasWork = lock.withLock { !sessions.isEmpty || !packetConsumers.isEmpty }
        log.warning("Mic engine configuration changed", detail: "restarting=\(hasWork)")
        stopEngine()
        lock.withLock { formatGeneration += 1 }
        guard hasWork else { return }
        do {
            try ensureEngineRunning()
        } catch {
            log.error("Mic engine restart after configuration change failed", detail: "\(error)")
        }
    }

    private func stopEngineIfIdle() {
        guard activeSessionCount == 0, activeConsumerCount == 0 else { return }
        stopEngine()
    }

    private func stopEngine() {
        let (engineToStop, observerToRemove) = lock.withLock {
            let current = engine
            let observer = configChangeObserver
            engine = nil
            configChangeObserver = nil
            return (current, observer)
        }

        if let observerToRemove {
            NotificationCenter.default.removeObserver(observerToRemove)
        }
        guard let engineToStop else { return }

        engineToStop.inputNode.removeTap(onBus: 0)
        engineToStop.stop()
        log.info("Bridge mic engine stopped")
    }

    private func removeSession(sessionId: String) -> MicSession? {
        lock.withLock {
            sessions.removeValue(forKey: sessionId)
        }
    }

    /// Called on the real-time audio thread — must not allocate or block.
    /// We take a single deep copy on the audio thread (unavoidable for data
    /// capture) and hand it to a background queue that fans out per-session
    /// copies without blocking the audio render callback.
    private func fanOutBuffer(_ buffer: AVAudioPCMBuffer, capturedAt when: AVAudioTime) {
        // Lock-free read: snapshot session list pointer on the audio thread.
        // os_unfair_lock would be ideal but NSLock is acceptable for the
        // sub-microsecond hold time of a dictionary snapshot.
        let (activeSessions, consumers, generation) = lock.withLock {
            (Array(sessions.values), Array(packetConsumers.values), formatGeneration)
        }

        guard !activeSessions.isEmpty || !consumers.isEmpty else { return }

        // Capture-time timestamps, read on the render thread. Zero host time
        // (some routes) falls back to now — still render-side, never queue-side.
        let hostTime = when.isHostTimeValid ? when.hostTime : mach_absolute_time()
        let sampleTime = when.isSampleTimeValid ? Double(when.sampleTime) : 0

        // Single copy on the audio thread — subsequent per-session copies
        // happen on fanOutQueue to keep the render callback fast.
        guard let primaryCopy = buffer.deepCopy() else { return }

        fanOutQueue.async {
            var handedOff = false
            for (index, session) in activeSessions.enumerated() {
                if index == 0 {
                    session.write(primaryCopy)
                    handedOff = true
                } else {
                    guard let copy = primaryCopy.deepCopy() else { continue }
                    session.write(copy)
                }
            }
            for consumer in consumers {
                let bufferForConsumer: AVAudioPCMBuffer?
                if !handedOff {
                    bufferForConsumer = primaryCopy
                    handedOff = true
                } else {
                    bufferForConsumer = primaryCopy.deepCopy()
                }
                guard let bufferForConsumer else { continue }
                consumer(MicCapturePacket(
                    buffer: bufferForConsumer,
                    hostTime: hostTime,
                    sampleTime: sampleTime,
                    formatGeneration: generation
                ))
            }
        }
    }

    @MainActor
    private func startSessionSweep() {
        sessionSweepTimer?.invalidate()
        sessionSweepTimer = Timer.scheduledTimer(withTimeInterval: sessionSweepInterval, repeats: true) { [weak self] _ in
            Task {
                await self?.expireStaleSessions()
            }
        }
    }

    private func expireStaleSessions() async {
        let expired = lock.withLock {
            sessions.values
                .filter { Date().timeIntervalSince($0.startedAt) >= maxSessionDuration }
                .map(\.sessionId)
        }

        guard !expired.isEmpty else { return }

        for sessionId in expired {
            try? await cancelSession(sessionId: sessionId)
            log.warning("Bridge mic expired stale session", detail: sessionId)
        }
    }

    private func makeOutputURL(sessionId: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TalkieAgentMic", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: nil
        )
        return directory.appendingPathComponent("bridge-\(sessionId).wav")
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
                  let destinationData = destinationBuffers[index].mData else {
                continue
            }

            memcpy(destinationData, sourceData, Int(sourceBuffers[index].mDataByteSize))
            destinationBuffers[index].mDataByteSize = sourceBuffers[index].mDataByteSize
        }

        return copy
    }
}
