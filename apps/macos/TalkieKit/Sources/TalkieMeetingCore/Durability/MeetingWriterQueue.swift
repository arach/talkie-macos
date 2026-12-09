// TLK-039 ("Writer backpressure contract"): the bounded hand-off between the
// audio callback and the writer thread.
//
// The callback's only job is to copy a packet in and return. It never waits on
// a disk, a validator, or a manifest rewrite. When the backlog bound is hit the
// packet is dropped and counted — the session records a measured gap rather
// than blocking capture.

import Foundation
import AVFoundation

/// The device/format identity a packet was captured under. A change here closes
/// the current clock run (TLK-039, "Timestamps, synchronization, and drift").
/// Devices are pinned by UID because meeting apps follow the system default and
/// retarget live (FINDINGS 18).
public struct MeetingCaptureSource: Sendable, Equatable {
    public var deviceName: String
    public var deviceUID: String?
    public var sampleRate: Double
    public var channelCount: Int
    /// Bumped by the capture service whenever it rebinds the tap or engine.
    public var formatGeneration: Int

    public init(deviceName: String, deviceUID: String? = nil, sampleRate: Double,
                channelCount: Int, formatGeneration: Int = 0) {
        self.deviceName = deviceName
        self.deviceUID = deviceUID
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.formatGeneration = formatGeneration
    }
}

/// One capture callback's worth of audio with its capture-time clock reading.
/// The timestamps come from the audio callback, never from when the writer got
/// around to it (TLK-039, drift section, point 1).
public struct MeetingWriterPacket: @unchecked Sendable {
    public var buffer: AVAudioPCMBuffer
    public var hostSeconds: TimeInterval
    public var sampleTime: Double
    public var source: MeetingCaptureSource

    public init(buffer: AVAudioPCMBuffer, hostSeconds: TimeInterval, sampleTime: Double,
                source: MeetingCaptureSource) {
        self.buffer = buffer
        self.hostSeconds = hostSeconds
        self.sampleTime = sampleTime
        self.source = source
    }

    /// Duration of this packet on its own device clock.
    public var duration: TimeInterval {
        let rate = buffer.format.sampleRate > 0 ? buffer.format.sampleRate : source.sampleRate
        guard rate > 0 else { return 0 }
        return TimeInterval(buffer.frameLength) / rate
    }
}

/// Backlog telemetry for the health meter and the manifest's writer events.
public struct MeetingWriterTelemetry: Sendable, Equatable {
    public var queuedPackets: Int = 0
    public var highWaterPackets: Int = 0
    public var highWaterSeconds: TimeInterval = 0
    public var droppedPackets: Int = 0
    public var droppedSeconds: TimeInterval = 0
    public var committedSegments: Int = 0
    public var committedFrames: Int = 0
    public var validationFailures: Int = 0
    public var gaps: Int = 0
    /// Peak absolute sample seen this session, 0...1. A committed session that
    /// never leaves 0 is the silent-zero failure from FINDINGS 5/16.
    public var peakAmplitude: Float = 0

    public init() {}
}

/// Packets dropped since the last poll, and the span they covered.
struct MeetingWriterDropReport: Equatable {
    var packets: Int = 0
    var seconds: TimeInterval = 0
    var isEmpty: Bool { packets == 0 }
}

/// Bounded FIFO with an `NSCondition` so the writer thread can sleep when idle
/// and `flush()` can wait for quiescence. The enqueue path takes a short,
/// essentially uncontended mutex and performs no I/O and no allocation beyond
/// the array append.
final class MeetingWriterQueue: @unchecked Sendable {
    enum EnqueueResult { case accepted, dropped, closed }

    private let condition = NSCondition()
    private var packets: [MeetingWriterPacket] = []
    private var queuedSeconds: TimeInterval = 0
    private var processing = false
    private var closed = false

    private var drops = MeetingWriterDropReport()
    private(set) var highWaterPackets = 0
    private(set) var highWaterSeconds: TimeInterval = 0
    private(set) var totalDroppedPackets = 0
    private(set) var totalDroppedSeconds: TimeInterval = 0

    /// Backlog bound expressed as capture time. TLK-039 fixes the behaviour
    /// (bounded, telemetered, gap-on-overflow) but not the number; thirty
    /// seconds is ~12 MB of 48 kHz stereo float and rides out a disk stalled
    /// by a parallel build without letting a wedged writer eat memory.
    let backlogSeconds: TimeInterval
    /// Hard packet ceiling so pathologically small buffers cannot blow the bound.
    let backlogPackets: Int

    init(backlogSeconds: TimeInterval, backlogPackets: Int) {
        self.backlogSeconds = backlogSeconds
        self.backlogPackets = backlogPackets
    }

    var depth: Int {
        condition.lock()
        defer { condition.unlock() }
        return packets.count
    }

    @discardableResult
    func enqueue(_ packet: MeetingWriterPacket) -> EnqueueResult {
        let duration = packet.duration
        condition.lock()
        defer { condition.unlock() }

        if closed { return .closed }
        if packets.count >= backlogPackets || queuedSeconds + duration > backlogSeconds {
            drops.packets += 1
            drops.seconds += duration
            totalDroppedPackets += 1
            totalDroppedSeconds += duration
            return .dropped
        }

        packets.append(packet)
        queuedSeconds += duration
        if packets.count > highWaterPackets { highWaterPackets = packets.count }
        if queuedSeconds > highWaterSeconds { highWaterSeconds = queuedSeconds }
        condition.signal()
        return .accepted
    }

    /// Take everything queued. Returns nil once the queue is closed and drained,
    /// which is the writer thread's exit signal.
    func waitForBatch() -> [MeetingWriterPacket]? {
        condition.lock()
        defer { condition.unlock() }
        while packets.isEmpty && !closed {
            condition.wait()
        }
        if packets.isEmpty && closed {
            processing = false
            condition.broadcast()
            return nil
        }
        let batch = packets
        packets.removeAll(keepingCapacity: true)
        queuedSeconds = 0
        processing = true
        return batch
    }

    /// Non-blocking variant used by manual-drain mode and by `finish()`.
    func takeBatch() -> [MeetingWriterPacket] {
        condition.lock()
        defer { condition.unlock() }
        let batch = packets
        packets.removeAll(keepingCapacity: true)
        queuedSeconds = 0
        processing = !batch.isEmpty
        return batch
    }

    func finishBatch() {
        condition.lock()
        processing = false
        condition.broadcast()
        condition.unlock()
    }

    /// Consume the drop tally accumulated since the last call.
    func consumeDropReport() -> MeetingWriterDropReport {
        condition.lock()
        defer { condition.unlock() }
        let report = drops
        drops = MeetingWriterDropReport()
        return report
    }

    /// Wait until the queue is empty and no batch is in flight. Only valid when
    /// a writer thread is draining; manual mode drains inline instead.
    func waitUntilQuiet() {
        condition.lock()
        while !packets.isEmpty || processing {
            condition.wait()
        }
        condition.unlock()
    }

    func close() {
        condition.lock()
        closed = true
        condition.broadcast()
        condition.unlock()
    }
}
