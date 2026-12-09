// TLK-039 (Durability ladder, layer 1): the committed-segment writer.
//
// One instance per feed. The audio callback calls `enqueue` and returns; a
// writer thread converts to the canonical 16 kHz mono Int16 format, streams
// into `segment-NNNN.partial`, and every 30 s runs the two-phase commit:
//
//   close → decode + duration validation → F_FULLFSYNC → atomic rename to
//   segment-NNNN.wav → parent directory fsync → manifest rewrite (via the sink)
//
// Only after that sequence does a segment exist as far as the rest of the
// system is concerned. A `kill -9` at any point leaves either a fully valid
// `.wav` or a `.partial` the recovery sweep can discard.

import Foundation
import AVFoundation

private let log = Log(.audio)

// MARK: - Sink

/// Where committed segments, clock runs, and health events go. `MeetingSegmentJournal`
/// is the production implementation (it rewrites the manifest); tests stub it.
/// All calls arrive serially on the writer thread.
public protocol MeetingSegmentSink: AnyObject {
    /// Atomically allocates and reserves one session-scoped clock run. Allocation
    /// cannot be separate from insertion because mic and system writers start
    /// concurrently against the same flat `MeetingManifest.clockRuns` list.
    func reserveClockRun(feed: MeetingFeedRole,
                         source: MeetingCaptureSource,
                         firstHostSeconds: TimeInterval,
                         firstSampleTime: Double) -> MeetingClockRun
    func upsertClockRun(_ run: MeetingClockRun)
    /// Called only after the segment file is durably in place.
    func commitSegment(_ segment: MeetingCommittedSegment)
    func recordEvent(_ event: MeetingFeedEvent)
}

// MARK: - Gaps

/// A stretch of capture time with no samples on disk: backlog overflow, a
/// writer stall, or a silent feed. Finalization silence-fills exactly these.
public struct MeetingWriterGap: Sendable, Equatable {
    public var feed: MeetingFeedRole
    public var startHostSeconds: TimeInterval
    public var endHostSeconds: TimeInterval
    public var droppedPackets: Int
    public var reason: String

    public var duration: TimeInterval { max(0, endHostSeconds - startHostSeconds) }
}

// MARK: - Configuration

public struct CommittedSegmentWriterConfiguration: Sendable {
    public enum DrainMode: Sendable {
        /// Production: a dedicated writer thread drains the queue.
        case dedicatedThread
        /// Tests: nothing drains until `drainPending()` is called.
        case manual
    }

    /// TLK-039 fixes the meeting segment interval at 30 s.
    public var segmentInterval: TimeInterval = MeetingManifest.segmentInterval
    /// Backlog bound in capture seconds (see `MeetingWriterQueue.backlogSeconds`).
    /// Sized to ride out a disk saturated for tens of seconds by other work (a
    /// parallel build, a near-full volume) — the 2026-08-28 session dropped
    /// ~1.1 s of the system feed at the old 4 s bound while a build ran.
    public var backlogSeconds: TimeInterval = 30
    public var backlogPackets: Int = 8192
    /// A hole in capture time larger than this is treated as a measured gap and
    /// closes the current segment so finalization can silence-fill it.
    /// Comfortably above normal callback jitter (a tap buffer is ~10 ms).
    public var gapTolerance: TimeInterval = 0.5
    /// Where segment numbering resumes (non-zero when recovering a session).
    public var startingSegmentIndex: Int = 0
    public var drainMode: DrainMode = .dedicatedThread
    /// The validation gate. Throwing here means the `.partial` is quarantined
    /// and never renamed. Injectable so tests can force the failure path.
    public var validate: @Sendable (URL, Int) throws -> Void = { url, frames in
        _ = try MeetingSegmentValidator().validate(url, expectedFrameCount: frames)
    }
    /// Segment-file factory. Injectable so tests can simulate a full volume
    /// without one.
    public var makeSegmentFile: @Sendable (URL) throws -> MeetingWAVWriter = { url in
        try MeetingWAVWriter(url: url, format: .canonical)
    }

    public init() {}
}

public struct CommittedSegmentWriterCallbacks: Sendable {
    public var onSegmentCommitted: (@Sendable (MeetingCommittedSegment) -> Void)?
    public var onGap: (@Sendable (MeetingWriterGap) -> Void)?
    public var onEvent: (@Sendable (MeetingFeedEvent) -> Void)?
    /// The volume filled. Capture has stopped at the last committed segment.
    public var onStorageExhausted: (@Sendable (DurableFileError) -> Void)?
    public var onValidationFailure: (@Sendable (Int, Error) -> Void)?
    /// Every failure that invalidates continued capture converges here. Legacy
    /// detail callbacks above remain useful for telemetry, while the session
    /// uses this one path to stop and finalize exactly once.
    public var onTerminalFailure: (@Sendable (Error) -> Void)?
    public init() {}
}

public struct MeetingWriterSummary: Sendable {
    public var feed: MeetingFeedRole
    public var segments: [MeetingCommittedSegment]
    public var clockRuns: [MeetingClockRun]
    public var gaps: [MeetingWriterGap]
    public var telemetry: MeetingWriterTelemetry
    public var stoppedByStorageExhaustion: Bool
}

// MARK: - Writer

public final class CommittedSegmentWriter: @unchecked Sendable {

    public enum State: Sendable, Equatable { case idle, running, stopped, failed, storageExhausted }

    public let feed: MeetingFeedRole
    private let layout: MeetingStorageLayout
    private let configuration: CommittedSegmentWriterConfiguration
    private let callbacks: CommittedSegmentWriterCallbacks
    private weak var sink: MeetingSegmentSink?

    private let queue: MeetingWriterQueue
    private let converter: MeetingPCMConverter
    private let stateLock = NSLock()

    private var worker: Thread?
    private let workerFinished = DispatchSemaphore(value: 0)

    private var state: State = .idle
    private var nextSegmentIndex: Int
    private var openSegment: OpenSegment?
    private var currentSource: MeetingCaptureSource?
    private var clockRun: MeetingClockRun?
    private var localClockRunCounter = 0
    private var lastPacketEndHostSeconds: TimeInterval?
    private var pendingDrops = MeetingWriterDropReport()

    private var committedSegments: [MeetingCommittedSegment] = []
    private var clockRuns: [MeetingClockRun] = []
    private var gaps: [MeetingWriterGap] = []
    private var telemetryStorage = MeetingWriterTelemetry()

    private struct OpenSegment {
        var index: Int
        var partialURL: URL
        var writer: MeetingWAVWriter
        var clockRunID: Int
        var firstHostSeconds: TimeInterval
        var lastHostSeconds: TimeInterval
    }

    private enum CommitReason: String {
        case rotation, sourceChanged, gap, stop
    }

    public init(feed: MeetingFeedRole,
                layout: MeetingStorageLayout,
                configuration: CommittedSegmentWriterConfiguration = .init(),
                callbacks: CommittedSegmentWriterCallbacks = .init(),
                sink: MeetingSegmentSink? = nil) {
        self.feed = feed
        self.layout = layout
        self.configuration = configuration
        self.callbacks = callbacks
        self.sink = sink
        self.nextSegmentIndex = configuration.startingSegmentIndex
        self.queue = MeetingWriterQueue(backlogSeconds: configuration.backlogSeconds,
                                        backlogPackets: configuration.backlogPackets)
        self.converter = MeetingPCMConverter()
    }

    // MARK: Lifecycle

    /// Create the segment directory and start draining. Idempotent.
    public func start() throws {
        stateLock.lock()
        guard state == .idle else { stateLock.unlock(); return }
        state = .running
        stateLock.unlock()

        try FileManager.default.createDirectory(at: layout.segmentsDirectory(for: feed),
                                                withIntermediateDirectories: true)
        // A previous run of this session may have left uncommitted partials.
        // They are not recoverable audio, and leaving them behind would confuse
        // the reconciler's crash-window scan.
        sweepStalePartials()

        if configuration.drainMode == .dedicatedThread {
            let thread = Thread { [weak self] in self?.runWorker() }
            thread.name = "to.talkie.meeting.writer.\(feed.rawValue)"
            thread.qualityOfService = .userInitiated
            worker = thread
            thread.start()
        }
    }

    /// Copy one capture callback's audio into the bounded queue. Never blocks on
    /// I/O; returns false when the packet was dropped (backlog overflow).
    @discardableResult
    public func enqueue(_ packet: MeetingWriterPacket) -> Bool {
        queue.enqueue(packet) == .accepted
    }

    @discardableResult
    public func enqueue(buffer: AVAudioPCMBuffer, hostSeconds: TimeInterval,
                        sampleTime: Double, source: MeetingCaptureSource) -> Bool {
        enqueue(MeetingWriterPacket(buffer: buffer, hostSeconds: hostSeconds,
                                    sampleTime: sampleTime, source: source))
    }

    /// Process everything currently queued. Manual-drain mode only.
    public func drainPending() {
        let batch = queue.takeBatch()
        process(batch: batch)
        queue.finishBatch()
    }

    /// Block until the queue is empty and the writer is idle.
    public func flush() {
        switch configuration.drainMode {
        case .dedicatedThread: queue.waitUntilQuiet()
        case .manual: drainPending()
        }
    }

    /// Commit the open segment and stop. Committed segments survive regardless
    /// of how this returns.
    @discardableResult
    public func finish() -> MeetingWriterSummary {
        queue.close()
        if configuration.drainMode == .dedicatedThread, worker != nil {
            workerFinished.wait()
            worker = nil
        } else {
            drainPending()
        }

        stateLock.lock()
        let canCommitFinalSegment = state == .running
        stateLock.unlock()

        if canCommitFinalSegment {
            do {
                try commitOpenSegment(reason: .stop)
            } catch let error as DurableFileError where error.isStorageExhausted {
                handleStorageExhaustion(error, at: lastPacketEndHostSeconds ?? 0)
            } catch {
                handleWriterFailure(error, at: lastPacketEndHostSeconds ?? 0,
                                    detail: "final segment commit failed: \(error)")
            }
        }
        closeClockRun()

        stateLock.lock()
        if state == .running { state = .stopped }
        let finalState = state
        stateLock.unlock()

        return MeetingWriterSummary(
            feed: feed,
            segments: committedSegments,
            clockRuns: clockRuns,
            gaps: gaps,
            telemetry: telemetry,
            stoppedByStorageExhaustion: finalState == .storageExhausted
        )
    }

    /// Stop without committing the open segment (session discarded).
    public func abandon() {
        queue.close()
        if configuration.drainMode == .dedicatedThread, worker != nil {
            workerFinished.wait()
            worker = nil
        }
        abandonOpenSegment()
        stateLock.lock()
        state = .stopped
        stateLock.unlock()
    }

    // MARK: Telemetry

    public var telemetry: MeetingWriterTelemetry {
        var snapshot = telemetryStorage
        snapshot.queuedPackets = queue.depth
        snapshot.highWaterPackets = queue.highWaterPackets
        snapshot.highWaterSeconds = queue.highWaterSeconds
        snapshot.droppedPackets = queue.totalDroppedPackets
        snapshot.droppedSeconds = queue.totalDroppedSeconds
        snapshot.committedSegments = committedSegments.count
        snapshot.gaps = gaps.count
        return snapshot
    }

    public var currentState: State {
        stateLock.lock()
        defer { stateLock.unlock() }
        return state
    }

    public var committed: [MeetingCommittedSegment] { committedSegments }
    public var recordedGaps: [MeetingWriterGap] { gaps }

    // MARK: Worker

    private func runWorker() {
        while let batch = queue.waitForBatch() {
            process(batch: batch)
            queue.finishBatch()
        }
        workerFinished.signal()
    }

    private func process(batch: [MeetingWriterPacket]) {
        defer {
            // Consumed *after* the batch: a drop happens because the queue was
            // already full, so it belongs after everything currently queued and
            // before whatever arrives next.
            let drops = queue.consumeDropReport()
            if !drops.isEmpty {
                pendingDrops.packets += drops.packets
                pendingDrops.seconds += drops.seconds
            }
        }
        for packet in batch {
            guard currentState == .running else { return }
            do {
                try ingest(packet)
            } catch let error as DurableFileError where error.isStorageExhausted {
                handleStorageExhaustion(error, at: packet.hostSeconds)
                return
            } catch {
                handleWriterFailure(error, at: packet.hostSeconds,
                                    detail: "write failed: \(error)")
                return
            }
        }
    }

    // MARK: Ingest

    private func ingest(_ packet: MeetingWriterPacket) throws {
        if let current = currentSource, current != packet.source {
            try commitOpenSegment(reason: .sourceChanged)
            closeClockRun()
            emitEvent(.deviceSwitched, at: packet.hostSeconds,
                      detail: "\(current.deviceName) → \(packet.source.deviceName)")
            converter.reset()
        }
        if clockRun == nil {
            startClockRun(with: packet)
        }

        try applyPendingGap(before: packet)

        let samples = try converter.convert(packet.buffer)
        if let peak = converter.lastPeakAmplitude, peak > telemetryStorage.peakAmplitude {
            telemetryStorage.peakAmplitude = peak
        }
        guard !samples.isEmpty else {
            noteTiming(packet)
            return
        }

        if openSegment == nil {
            try openNewSegment(firstHostSeconds: packet.hostSeconds)
        }
        guard var segment = openSegment else { return }

        try segment.writer.append(samples)
        segment.lastHostSeconds = packet.hostSeconds + packet.duration
        openSegment = segment
        noteTiming(packet)

        if segment.lastHostSeconds - segment.firstHostSeconds >= configuration.segmentInterval {
            try commitOpenSegment(reason: .rotation)
        }
    }

    private func noteTiming(_ packet: MeetingWriterPacket) {
        lastPacketEndHostSeconds = packet.hostSeconds + packet.duration
        clockRun?.lastHostSeconds = packet.hostSeconds
        clockRun?.lastSampleTime = packet.sampleTime
    }

    /// Close the open segment when capture time was lost, so the hole lands
    /// *between* two segments where finalization can measure and silence-fill it.
    private func applyPendingGap(before packet: MeetingWriterPacket) throws {
        var reason: String?
        var droppedPackets = 0

        if !pendingDrops.isEmpty {
            droppedPackets = pendingDrops.packets
            reason = String(format: "backlog overflow: %d packets (%.2fs) dropped",
                            pendingDrops.packets, pendingDrops.seconds)
            pendingDrops = MeetingWriterDropReport()
        } else if let expectedNext = lastPacketEndHostSeconds,
                  packet.hostSeconds - expectedNext > configuration.gapTolerance {
            reason = String(format: "capture gap of %.2fs", packet.hostSeconds - expectedNext)
        }

        guard let reason else { return }
        let gapStart = openSegment?.lastHostSeconds
            ?? lastPacketEndHostSeconds
            ?? committedSegments.last?.lastHostSeconds
            ?? packet.hostSeconds
        try commitOpenSegment(reason: .gap)

        let gap = MeetingWriterGap(feed: feed,
                                   startHostSeconds: gapStart,
                                   endHostSeconds: packet.hostSeconds,
                                   droppedPackets: droppedPackets,
                                   reason: reason)
        gaps.append(gap)
        emitEvent(.writerStalled, at: gapStart, detail: reason)
        callbacks.onGap?(gap)
        log.warning("Meeting feed gap recorded",
                    detail: "\(feed.rawValue): \(reason) — \(String(format: "%.2f", gap.duration))s")
    }

    // MARK: Clock runs

    private func startClockRun(with packet: MeetingWriterPacket) {
        let run: MeetingClockRun
        if let sink {
            run = sink.reserveClockRun(
                feed: feed,
                source: packet.source,
                firstHostSeconds: packet.hostSeconds,
                firstSampleTime: packet.sampleTime
            )
        } else {
            localClockRunCounter += 1
            run = MeetingClockRun(
                id: localClockRunCounter,
                feed: feed,
                deviceName: packet.source.deviceName,
                deviceUID: packet.source.deviceUID,
                sampleRate: packet.source.sampleRate,
                channelCount: packet.source.channelCount,
                firstHostSeconds: packet.hostSeconds,
                firstSampleTime: packet.sampleTime,
                lastHostSeconds: packet.hostSeconds,
                lastSampleTime: packet.sampleTime
            )
        }
        clockRun = run
        currentSource = packet.source
        clockRuns.append(run)
    }

    private func closeClockRun() {
        guard let run = clockRun else { return }
        if let index = clockRuns.firstIndex(where: { $0.id == run.id }) {
            clockRuns[index] = run
        }
        sink?.upsertClockRun(run)
        clockRun = nil
        currentSource = nil
    }

    // MARK: Segments

    private func openNewSegment(firstHostSeconds: TimeInterval) throws {
        let index = nextSegmentIndex
        let partialURL = layout.partialSegmentURL(feed: feed, index: index)
        try? FileManager.default.removeItem(at: partialURL)
        let writer = try configuration.makeSegmentFile(partialURL)
        openSegment = OpenSegment(index: index,
                                  partialURL: partialURL,
                                  writer: writer,
                                  clockRunID: clockRun?.id ?? 0,
                                  firstHostSeconds: firstHostSeconds,
                                  lastHostSeconds: firstHostSeconds)
    }

    /// The two-phase commit. Any failure before the rename leaves the file as a
    /// `.partial` (or a quarantined `.problem`) and emits nothing to the sink.
    private func commitOpenSegment(reason: CommitReason) throws {
        // A rotation is mid-stream: the resampler's tail belongs to the next
        // segment. Every other reason ends the stream, so flush it here.
        if reason != .rotation { try flushConverterTail() }
        guard let segment = openSegment else { return }
        openSegment = nil

        let frames = segment.writer.frameCount
        guard frames > 0 else {
            segment.writer.close()
            try? FileManager.default.removeItem(at: segment.partialURL)
            return
        }

        // 1. Close the data chunk (header patched; descriptor still ours).
        do {
            try segment.writer.finishWriting()
        } catch {
            segment.writer.close()
            DurableFile.quarantine(segment.partialURL)
            nextSegmentIndex += 1
            throw error
        }

        // 2. Decode + duration validation. Failing here is terminal for this
        //    segment: it is never renamed, so no invalid `segment-NNNN.wav`
        //    can exist.
        do {
            try configuration.validate(segment.partialURL, frames)
        } catch {
            segment.writer.close()
            telemetryStorage.validationFailures += 1
            DurableFile.quarantine(segment.partialURL)
            nextSegmentIndex += 1
            callbacks.onValidationFailure?(segment.index, error)
            handleWriterFailure(
                error,
                at: segment.lastHostSeconds,
                detail: "segment \(segment.index) failed validation: \(error)"
            )
            return
        }

        // 3. F_FULLFSYNC, then 4. atomic rename, then 5. parent directory sync.
        do {
            try segment.writer.sync()
            segment.writer.close()
            let finalURL = layout.segmentURL(feed: feed, index: segment.index)
            try DurableFile.rename(from: segment.partialURL, to: finalURL)
            try DurableFile.syncDirectory(layout.segmentsDirectory(for: feed))
        } catch {
            segment.writer.close()
            DurableFile.quarantine(segment.partialURL)
            nextSegmentIndex += 1
            throw error
        }

        nextSegmentIndex += 1

        let finalURL = layout.segmentURL(feed: feed, index: segment.index)
        let committed = MeetingCommittedSegment(
            feed: feed,
            index: segment.index,
            filename: finalURL.lastPathComponent,
            frameCount: frames,
            byteCount: DurableFile.fileSize(of: finalURL),
            clockRunID: segment.clockRunID,
            firstHostSeconds: segment.firstHostSeconds,
            lastHostSeconds: segment.lastHostSeconds
        )
        committedSegments.append(committed)
        telemetryStorage.committedFrames += frames

        // 6. Manifest rewrite. The clock run goes in first so the manifest never
        //    references a run it does not contain.
        if let run = clockRun { sink?.upsertClockRun(run) }
        sink?.commitSegment(committed)
        callbacks.onSegmentCommitted?(committed)

        log.info("Committed meeting segment",
                 detail: "\(feed.rawValue) #\(segment.index) \(frames) frames (\(reason.rawValue))")
    }

    private func flushConverterTail() throws {
        guard var segment = openSegment else {
            converter.reset()
            return
        }
        let tail = try converter.drain()
        guard !tail.isEmpty else { return }
        try segment.writer.append(tail)
        segment.lastHostSeconds += TimeInterval(tail.count) / MeetingWAVFormat.canonical.sampleRate
        openSegment = segment
    }

    private func abandonOpenSegment() {
        guard let segment = openSegment else { return }
        openSegment = nil
        segment.writer.close()
        try? FileManager.default.removeItem(at: segment.partialURL)
    }

    private func sweepStalePartials() {
        let directory = layout.segmentsDirectory(for: feed)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for entry in entries where entry.hasSuffix(".partial") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(entry))
        }
    }

    // MARK: Failure handling

    private func handleStorageExhaustion(_ error: DurableFileError, at hostSeconds: TimeInterval) {
        stateLock.lock()
        guard state == .running else { stateLock.unlock(); return }
        state = .storageExhausted
        stateLock.unlock()

        abandonOpenSegment()
        queue.close()
        emitEvent(.storageExhausted, at: hostSeconds, detail: error.description)
        callbacks.onStorageExhausted?(error)
        callbacks.onTerminalFailure?(error)
        log.error("Meeting capture stopped: storage exhausted",
                  detail: "\(feed.rawValue) — \(committedSegments.count) segments remain recoverable")
    }

    private func handleWriterFailure(_ error: Error, at hostSeconds: TimeInterval,
                                     detail: String) {
        stateLock.lock()
        guard state == .running else { stateLock.unlock(); return }
        state = .failed
        stateLock.unlock()

        abandonOpenSegment()
        queue.close()
        emitEvent(.writerStalled, at: hostSeconds, detail: detail)
        callbacks.onTerminalFailure?(error)
        log.error("Meeting capture writer failed",
                  detail: "\(feed.rawValue): \(detail)")
    }

    private func emitEvent(_ kind: MeetingFeedEvent.Kind, at hostSeconds: TimeInterval, detail: String) {
        let event = MeetingFeedEvent(kind: kind, feed: feed, atHostSeconds: hostSeconds, detail: detail)
        sink?.recordEvent(event)
        callbacks.onEvent?(event)
    }
}

// MARK: - Conversion

/// Float32-at-device-rate → canonical 16 kHz mono Int16. One converter per clock
/// run: `AVAudioConverter` carries resampler state, so it must be reset when the
/// device or format changes.
final class MeetingPCMConverter {
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private(set) var lastPeakAmplitude: Float?

    let targetFormat: AVAudioFormat = {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                         sampleRate: MeetingWAVFormat.canonical.sampleRate,
                                         channels: 1,
                                         interleaved: true) else {
            fatalError("canonical meeting audio format is not representable")
        }
        return format
    }()

    enum ConversionError: Error, CustomStringConvertible {
        case unsupportedSource(AVAudioFormat)
        case allocationFailed
        case failed(String)

        var description: String {
            switch self {
            case .unsupportedSource(let format): return "cannot convert from \(format)"
            case .allocationFailed: return "conversion buffer allocation failed"
            case .failed(let reason): return "conversion failed: \(reason)"
            }
        }
    }

    func reset() {
        converter = nil
        sourceFormat = nil
    }

    /// Flush the resampler's tail. A 48 kHz → 16 kHz conversion holds ~70 ms
    /// inside the converter; TLK-039 says drift correction never deletes
    /// captured samples, so the tail is written out whenever the stream ends —
    /// session stop, device switch, or a measured gap.
    func drain() throws -> [Int16] {
        guard let converter else { return [] }
        defer { reset() }
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: 8_192) else {
            throw ConversionError.allocationFailed
        }
        var samples: [Int16] = []
        while true {
            var conversionError: NSError?
            output.frameLength = 0
            let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if status == .error {
                throw ConversionError.failed(conversionError?.localizedDescription ?? "unknown")
            }
            if output.frameLength > 0, let channel = output.int16ChannelData {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel[0],
                                                               count: Int(output.frameLength)))
            }
            if status == .endOfStream || output.frameLength == 0 { break }
        }
        return samples
    }

    func convert(_ buffer: AVAudioPCMBuffer) throws -> [Int16] {
        guard buffer.frameLength > 0 else { return [] }

        if buffer.format.sampleRate == targetFormat.sampleRate,
           buffer.format.channelCount == 1,
           buffer.format.commonFormat == .pcmFormatInt16,
           let channel = buffer.int16ChannelData {
            let samples = Array(UnsafeBufferPointer(start: channel[0], count: Int(buffer.frameLength)))
            notePeak(samples)
            return samples
        }

        if converter == nil || sourceFormat != buffer.format {
            guard let made = AVAudioConverter(from: buffer.format, to: targetFormat) else {
                throw ConversionError.unsupportedSource(buffer.format)
            }
            made.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            converter = made
            sourceFormat = buffer.format
        }
        guard let converter else { throw ConversionError.unsupportedSource(buffer.format) }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            throw ConversionError.allocationFailed
        }

        var provided = false
        var samples: [Int16] = []
        while true {
            var conversionError: NSError?
            output.frameLength = 0
            let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return buffer
            }
            if status == .error {
                throw ConversionError.failed(conversionError?.localizedDescription ?? "unknown")
            }
            if output.frameLength > 0, let channel = output.int16ChannelData {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel[0],
                                                               count: Int(output.frameLength)))
            }
            if status != .haveData || output.frameLength == 0 { break }
        }

        notePeak(samples)
        return samples
    }

    private func notePeak(_ samples: [Int16]) {
        var peak: Int16 = 0
        for sample in samples {
            let magnitude = sample == Int16.min ? Int16.max : abs(sample)
            if magnitude > peak { peak = magnitude }
        }
        lastPeakAmplitude = Float(peak) / Float(Int16.max)
    }
}
