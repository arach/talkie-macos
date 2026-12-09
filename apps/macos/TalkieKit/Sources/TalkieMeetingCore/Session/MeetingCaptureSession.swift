// TLK-039: one meeting capture session, host-agnostic.
//
// The full wiring that used to live inside TalkieAgent's
// MeetingSessionController: two CommittedSegmentWriters over one manifest
// journal, the system-audio tap, a mic feed, the session lease, pause/resume,
// and finalize on stop. Extracted here so the detached meeting recorder can run
// a session as its own process while the agent merely supervises — the mic is
// injected through `MeetingMicSource` because each host owns its engine.
//
// A session can also RESUME: started over a directory whose manifest is still
// `recording`/`paused` (the previous owner died), it keeps the journal,
// continues segment numbering after the last committed index, and takes over
// the dead lease. Loss across the handover is bounded by the durability
// ladder: the open partial plus the writer queue.

#if os(macOS)
import AVFoundation
import Foundation

private let log = Log(.audio)

// MARK: - Mic source

/// A capture-time-stamped mic buffer. Mirrors the tap's packet: timestamps come
/// from the render callback, never from queue hand-off time.
public struct MeetingMicPacket {
    public let buffer: AVAudioPCMBuffer
    public let hostTime: UInt64
    public let sampleTime: Double
    public let formatGeneration: Int
    /// The concrete Core Audio input that produced this buffer. These values
    /// are captured when the engine binds, rather than looked up later, so a
    /// default-device route switch remains attributable in the manifest.
    public let deviceName: String
    public let deviceUID: String?

    public init(buffer: AVAudioPCMBuffer, hostTime: UInt64, sampleTime: Double,
                formatGeneration: Int, deviceName: String = "Microphone",
                deviceUID: String? = nil) {
        self.buffer = buffer
        self.hostTime = hostTime
        self.sampleTime = sampleTime
        self.formatGeneration = formatGeneration
        self.deviceName = deviceName
        self.deviceUID = deviceUID
    }
}

/// The host's microphone engine. Implementations deliver private buffer copies
/// on a background queue and bump `formatGeneration` across engine restarts
/// (device/format change) so the session sees a clock-run boundary.
public protocol MeetingMicSource: AnyObject {
    func start(_ consumer: @escaping @Sendable (MeetingMicPacket) -> Void) throws
    func stop()
    /// Route restarts are feed degradation, not a reason to throw away the
    /// surviving system track. Sources that can observe them report loss and
    /// recovery here; simpler/test sources may use the default no-op.
    func setHealthEventHandler(_ handler: (@Sendable (MeetingMicSourceHealth) -> Void)?)
}

public enum MeetingMicSourceHealth: Sendable, Equatable {
    case lost(String)
    case recovered
}

public extension MeetingMicSource {
    func setHealthEventHandler(_ handler: (@Sendable (MeetingMicSourceHealth) -> Void)?) {
        _ = handler
    }
}

// MARK: - Session vocabulary

/// Why a meeting session stopped. The stop reason is an input, never inferred
/// at finalize time (TLK-039 review B5).
public enum MeetingStopReason: String, Codable, Sendable {
    /// A person stopped it: the menu item, the bridge route, the app.
    case user
    /// The auto-stop bound elapsed with the meeting-end signal held and both
    /// feeds silent — or a runtime bound (session ceiling) closed the session.
    case autoStopped
    /// Capture integrity failed (durable manifest, segment storage, or segment
    /// validation). The recorder finalizes whatever committed, then reports a
    /// non-successful terminal result.
    case captureFailed
    /// Sleep/power transition is an automatic consent boundary. Committed
    /// capture is kept, but the session did not complete normally.
    case systemSleep
}

public enum MeetingCaptureSessionError: LocalizedError, Sendable {
    case alreadyRecording(UUID)
    case notRecording
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRecording(let id): return "A meeting session is already recording (\(id.uuidString))"
        case .notRecording: return "No meeting session is recording"
        case .captureFailed(let detail): return "Meeting capture failed: \(detail)"
        }
    }
}

/// Point-in-time session view. Codable so the detached recorder can persist it
/// as `status.json` and the agent can read the same shape back.
public struct MeetingCaptureStatus: Codable, Sendable {
    /// "idle", "recording", or "finalizing". A paused session still reports
    /// "recording": pause is a modifier on an active session, not a lifecycle
    /// state. "finalizing" remains visible after capture authority is detached
    /// and until a terminal manifest is durable.
    public var state: String
    /// Authenticated mirror of the manifest's durable stop progress. A missing
    /// value is legacy/unknown and never proves that capture has drained.
    public var finalizationPhase: MeetingFinalizationPhase?
    public var paused: Bool = false
    public var sessionID: String?
    /// Wall time since start, minus every paused stretch.
    public var durationSeconds: Double?
    public var micSegments: Int?
    public var systemSegments: Int?
    public var tapScope: String?
    /// Live microphone binding health: "bound" or "lost".
    public var micBinding: String?
    /// Arm/bind phase of the system tap: "bound", "armed", "lost".
    public var tapBinding: String?
    public var tapPacketCount: Int?
    public var micPacketCount: Int?
    public var events: Int?
    /// Seconds since each feed last carried audible audio / any packet at all.
    /// The auto-stop silence gate reads the first pair; the second pair is what
    /// distinguishes a quiet feed from a lost one.
    public var secondsSinceMicActivity: Double?
    public var secondsSinceSystemActivity: Double?
    public var secondsSinceMicPacket: Double?
    public var secondsSinceSystemPacket: Double?
    /// Last measured linear RMS per feed. Optional so older status.json
    /// files and unmeasured packets still decode.
    public var micRMS: Double?
    public var systemRMS: Double?
    /// Present between the first integrity failure and terminal finalization.
    public var captureFailure: String?

    public init(state: String) {
        self.state = state
    }
}

public struct MeetingCaptureStopResult: Codable, Sendable {
    public var sessionID: String
    public var durationSeconds: Double
    public var micSegments: Int
    public var systemSegments: Int
    public var playbackFilename: String
    public var trackFilenames: [String]
    public var outcome: String
    /// Feeds that went and never came back, derived from manifest events.
    public var lostFeeds: [String]

    public init(sessionID: String, durationSeconds: Double, micSegments: Int,
                systemSegments: Int, playbackFilename: String, trackFilenames: [String],
                outcome: String, lostFeeds: [String]) {
        self.sessionID = sessionID
        self.durationSeconds = durationSeconds
        self.micSegments = micSegments
        self.systemSegments = systemSegments
        self.playbackFilename = playbackFilename
        self.trackFilenames = trackFilenames
        self.outcome = outcome
        self.lostFeeds = lostFeeds
    }
}

// MARK: - Session

@available(macOS 14.4, *)
public final class MeetingCaptureSession: @unchecked Sendable {

    /// The narrow part of `SystemAudioTapService` a meeting session owns.
    /// Keeping this boundary here makes startup-degradation behavior testable
    /// without opening Core Audio devices or depending on TCC state.
    public protocol SystemAudioTap: AnyObject {
        var onPacket: ((MeetingCapturePacket) -> Void)? { get set }
        var onHealth: ((MeetingCaptureHealthMonitor.Health) -> Void)? { get set }
        var onFeedEvent: ((MeetingFeedEvent) -> Void)? { get set }

        func start() throws
        func stop()
        func snapshot() -> SystemAudioTapService.Snapshot
    }

    public typealias SystemAudioTapFactory = @Sendable (SystemAudioTapService.Scope) -> any SystemAudioTap
    public typealias SegmentJournalFactory = @Sendable (MeetingManifestStore, MeetingManifest) -> MeetingSegmentJournal
    public typealias WriterConfigurationFactory = @Sendable (MeetingFeedRole) -> CommittedSegmentWriterConfiguration
    public protocol Heartbeat: AnyObject, Sendable {
        func cancel()
    }
    public typealias HeartbeatFactory = @Sendable (
        @escaping @Sendable (Date) -> Void
    ) -> any Heartbeat
    public typealias Finalizer = @Sendable (
        MeetingManifest,
        MeetingStorageLayout,
        URL
    ) throws -> [MeetingFinalizedTrack]

    private final class DispatchHeartbeat: Heartbeat, @unchecked Sendable {
        private let source: DispatchSourceTimer

        init(handler: @escaping @Sendable (Date) -> Void) {
            let queue = DispatchQueue(label: "to.talkie.meeting.session.heartbeat")
            source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(
                deadline: .now() + MeetingSessionLock.heartbeatInterval,
                repeating: MeetingSessionLock.heartbeatInterval)
            source.setEventHandler { handler(Date()) }
            source.resume()
        }

        func cancel() {
            source.cancel()
        }
    }

    public struct Configuration {
        public var sessionID: UUID
        public var meetingRecordingsDirectory: URL
        /// Where the finalized playback canonical (`<uuid>.m4a`) is promoted.
        public var audioDirectory: URL
        public var scope: SystemAudioTapService.Scope
        /// Bundle IDs recorded in the manifest for a `.processes` scope.
        public var scopedBundleIDs: [String]
        public var title: String
        public var ownerBundleID: String

        public init(sessionID: UUID = UUID(),
                    meetingRecordingsDirectory: URL,
                    audioDirectory: URL,
                    scope: SystemAudioTapService.Scope,
                    scopedBundleIDs: [String],
                    title: String = "Meeting",
                    ownerBundleID: String = MeetingSessionLock.defaultBundleID) {
            self.sessionID = sessionID
            self.meetingRecordingsDirectory = meetingRecordingsDirectory
            self.audioDirectory = audioDirectory
            self.scope = scope
            self.scopedBundleIDs = scopedBundleIDs
            self.title = title
            self.ownerBundleID = ownerBundleID
        }
    }

    /// A feed that has delivered no packet at all for this long by the time the
    /// session stops was lost, not quiet. One segment interval: shorter would
    /// call ordinary writer jitter a loss, longer would let a feed die in the
    /// last half-minute and still report `completed`.
    public static let feedLossThresholdSeconds: TimeInterval = MeetingManifest.segmentInterval

    private struct Active {
        let layout: MeetingStorageLayout
        let journal: MeetingSegmentJournal
        let sessionLock: MeetingSessionLock
        let micWriter: CommittedSegmentWriter
        let systemWriter: CommittedSegmentWriter
        let tap: any SystemAudioTap
        let startedAt: Date
        let heartbeat: any Heartbeat
        var micPacketCount: Int
        var micActivity = MeetingFeedActivityTracker()
        var systemActivity = MeetingFeedActivityTracker()
        var micFeedLost = false
        /// A hard Core Audio refusal at startup is terminal for the system
        /// feed, not for the meeting. The manifest carries the durable event;
        /// this flag keeps live status honest even after the failed tap has
        /// torn its internal binding state back down to idle.
        var systemFeedStartFailed = false
        /// Startup rollback must preserve an adopted session's committed data,
        /// while a brand-new session may be discarded cleanly.
        let isResumed: Bool
        /// While paused, packets are measured but never enqueued, so nothing
        /// said during a pause reaches disk.
        var isPaused = false
    }

    public let configuration: Configuration
    private let micSource: MeetingMicSource
    private let systemAudioTapFactory: SystemAudioTapFactory
    private let segmentJournalFactory: SegmentJournalFactory
    private let writerConfigurationFactory: WriterConfigurationFactory
    private let heartbeatFactory: HeartbeatFactory
    private let finalizer: Finalizer
    private let lock = NSLock()
    private var active: Active?
    /// A stop detaches `active` before touching either capture engine so late
    /// packets cannot mutate the terminal transaction. Keep the last status
    /// separately until that transaction reaches a durable terminal manifest;
    /// otherwise status polling reports a false idle while teardown is blocked.
    private var stoppingStatus: MeetingCaptureStatus?
    private let captureFailureQueue = DispatchQueue(label: "to.talkie.meeting.session.capture-failure")
    private let captureFailureLock = NSLock()
    private var captureFailureMessage: String?
    private var captureFailureHandler: (@Sendable (Error) -> Void)?
    private var captureFailureDelivered = false
    private var captureFailureDeliveryArmed = false

    /// Fired after any state change worth persisting to the status file
    /// (start, pause, resume, stop). Hosts may also poll `status()`.
    public var onStateChange: (@Sendable () -> Void)?
    /// Fired when this capture process no longer owns `session.lock`. The host
    /// must exit without finalizing or updating status: a replacement recorder
    /// now owns the same session files.
    public var onLeaseLost: (@Sendable (Error) -> Void)?
    /// Fired once, on a serial queue, when durable capture integrity fails.
    /// Hosts must drive their one terminal stop/finalize path from this hook.
    public var onCaptureFailure: (@Sendable (Error) -> Void)? {
        get { captureFailureLock.withLock { captureFailureHandler } }
        set {
            let pending: String? = captureFailureLock.withLock {
                captureFailureHandler = newValue
                guard newValue != nil,
                      captureFailureDeliveryArmed,
                      !captureFailureDelivered,
                      let captureFailureMessage else { return nil }
                captureFailureDelivered = true
                return captureFailureMessage
            }
            if let pending, let newValue {
                dispatchCaptureFailure(pending, callback: newValue)
            }
        }
    }

    public convenience init(configuration: Configuration, micSource: MeetingMicSource) {
        self.init(
            configuration: configuration,
            micSource: micSource,
            systemAudioTapFactory: { scope in
                SystemAudioTapService(configuration: .init(scope: scope))
            },
            segmentJournalFactory: { store, manifest in
                MeetingSegmentJournal(store: store, manifest: manifest)
            },
            writerConfigurationFactory: { _ in .init() }
        )
    }

    public init(configuration: Configuration,
                micSource: MeetingMicSource,
                systemAudioTapFactory: @escaping SystemAudioTapFactory,
                segmentJournalFactory: @escaping SegmentJournalFactory = { store, manifest in
                    MeetingSegmentJournal(store: store, manifest: manifest)
                },
                writerConfigurationFactory: @escaping WriterConfigurationFactory = { _ in .init() },
                heartbeatFactory: HeartbeatFactory? = nil,
                finalizer: @escaping Finalizer = { manifest, layout, playbackURL in
                    try MeetingFinalizer().finalize(
                        manifest: manifest,
                        layout: layout,
                        playbackURL: playbackURL)
                }) {
        self.configuration = configuration
        self.micSource = micSource
        self.systemAudioTapFactory = systemAudioTapFactory
        self.segmentJournalFactory = segmentJournalFactory
        self.writerConfigurationFactory = writerConfigurationFactory
        self.heartbeatFactory = heartbeatFactory ?? { handler in
            DispatchHeartbeat(handler: handler)
        }
        self.finalizer = finalizer
    }

    public var isRecording: Bool {
        lock.withLock { active != nil }
    }

    // MARK: - Start

    /// Start capture. When the session directory already holds a manifest in a
    /// non-terminal state (the previous owner died), the session RESUMES it:
    /// same journal, segment numbering continued, dead lease taken over.
    public func start() throws {
        try lock.withLock {
            if active != nil || stoppingStatus != nil {
                throw MeetingCaptureSessionError.alreadyRecording(configuration.sessionID)
            }
            captureFailureLock.withLock {
                captureFailureMessage = nil
                captureFailureDelivered = false
                captureFailureDeliveryArmed = false
            }

            let layout = MeetingStorageLayout(
                sessionID: configuration.sessionID,
                meetingRecordingsDirectory: configuration.meetingRecordingsDirectory)
            try FileManager.default.createDirectory(at: layout.root, withIntermediateDirectories: true)

            let sessionLock = MeetingSessionLock(layout: layout, ownerBundleID: configuration.ownerBundleID)
            _ = try sessionLock.acquire()

            // Everything below must unwind on failure: a thrown start must not
            // leave a held lease, running writers, or a live tap chain.
            var cleanup: [() -> Void] = [{ sessionLock.release() }]
            func unwind() { for step in cleanup.reversed() { step() } }

            let store = MeetingManifestStore(layout: layout)
            let journal: MeetingSegmentJournal
            var resumedPaused = false
            var isResumed = false
            var micStartIndex = 0
            var systemStartIndex = 0

            let existing: MeetingManifest?
            do {
                existing = try store.load()
            } catch {
                // A corrupt existing manifest is recoverable evidence, not an
                // empty session slot. Never replace it with a fresh recording.
                unwind()
                throw error
            }

            if let existing {
                guard existing.sessionID == configuration.sessionID else {
                    // The directory UUID and manifest UUID are one identity.
                    // Treat a mismatch as corrupt evidence and never attach
                    // writers or capture sources that could mutate it.
                    unwind()
                    throw MeetingCaptureSessionError.captureFailed(
                        "session manifest identity does not match its storage directory")
                }
                guard existing.state == .recording || existing.state == .paused else {
                    // Finalizing and terminal manifests are one-way lifecycle
                    // states. A watchdog or stale launch request must never
                    // turn either back into capture and overwrite its journal.
                    unwind()
                    throw MeetingCaptureSessionError.captureFailed(
                        "session manifest is \(existing.state.rawValue) and cannot resume")
                }
                // Resume: the journal keeps everything already committed.
                isResumed = true
                resumedPaused = existing.state == .paused
                micStartIndex = (existing.segments(for: .localMic).map(\.index).max() ?? -1) + 1
                systemStartIndex = (existing.segments(for: .remoteMix).map(\.index).max() ?? -1) + 1
                journal = segmentJournalFactory(store, existing)
                log.info("Resuming interrupted meeting session",
                         detail: "\(configuration.sessionID.uuidString) mic@\(micStartIndex) system@\(systemStartIndex)")
            } else {
                let scopeKind: MeetingTapScopeKind = configuration.scope == .global ? .global : .processes
                var manifest = MeetingManifest(
                    sessionID: configuration.sessionID,
                    state: .recording,
                    createdAt: Date(),
                    epochHostSeconds: MeetingHostClock.nowSeconds,
                    feeds: [
                        MeetingFeedConfig(feed: .localMic, enabled: true),
                        MeetingFeedConfig(feed: .remoteMix, enabled: true,
                                          tappedBundleIDs: scopeKind == .global ? [] : configuration.scopedBundleIDs,
                                          scopeKind: scopeKind),
                    ]
                )
                manifest.title = configuration.title
                journal = segmentJournalFactory(store, manifest)
                try journal.save()
            }
            // Attach before either capture source starts. A synchronous tap
            // event during `start()` can fail persistence; delivery is armed
            // only after `active` is published below.
            journal.onPersistFailure = { [weak self] error in
                self?.reportCaptureFailure(error, context: "manifest persistence")
            }

            var micConfig = writerConfigurationFactory(.localMic)
            micConfig.startingSegmentIndex = micStartIndex
            var systemConfig = writerConfigurationFactory(.remoteMix)
            systemConfig.startingSegmentIndex = systemStartIndex
            var micCallbacks = CommittedSegmentWriterCallbacks()
            micCallbacks.onTerminalFailure = { [weak self] error in
                self?.reportCaptureFailure(error, context: "mic writer")
            }
            var systemCallbacks = CommittedSegmentWriterCallbacks()
            systemCallbacks.onTerminalFailure = { [weak self] error in
                self?.reportCaptureFailure(error, context: "system writer")
            }
            let micWriter = CommittedSegmentWriter(feed: .localMic, layout: layout,
                                                   configuration: micConfig,
                                                   callbacks: micCallbacks,
                                                   sink: journal)
            let systemWriter = CommittedSegmentWriter(feed: .remoteMix, layout: layout,
                                                      configuration: systemConfig,
                                                      callbacks: systemCallbacks,
                                                      sink: journal)
            do {
                try micWriter.start()
                try systemWriter.start()
            } catch {
                unwind()
                throw error
            }
            cleanup.append { micWriter.abandon(); systemWriter.abandon() }

            // System feed: the process-scoped tap ARMS when no matching process
            // is registered yet and binds on arrival. It never widens to global.
            let tap = systemAudioTapFactory(configuration.scope)
            tap.onPacket = { [weak self, weak systemWriter] packet in
                guard let self else { return }
                // Delivery only: level arrives through onHealth so it is not a
                // second pass over every buffer.
                let paused = self.noteSystemPacket(rms: nil, at: Date())
                guard !paused else { return }
                _ = systemWriter?.enqueue(
                    buffer: packet.buffer,
                    hostSeconds: packet.hostSeconds,
                    sampleTime: packet.sampleTime,
                    source: MeetingCaptureSource(
                        deviceName: "system-tap",
                        sampleRate: packet.format.sampleRate,
                        channelCount: Int(packet.format.channelCount),
                        formatGeneration: packet.formatGeneration
                    )
                )
            }
            tap.onHealth = { [weak self] health in
                _ = self?.noteSystemPacket(rms: health.lastWindow.rms, at: Date())
            }
            tap.onFeedEvent = { [weak journal] event in
                journal?.recordEvent(event)
            }
            // Stop is idempotent. Register it before start so a later mic
            // failure cleans up both a live tap and a tap that refused to open.
            cleanup.append { tap.stop() }
            var systemFeedStartFailed = false
            do {
                try tap.start()
            } catch {
                systemFeedStartFailed = true
                let tapError = error
                do {
                    try journal.update {
                        $0.events.append(MeetingFeedEvent(
                            kind: .feedLost,
                            feed: .remoteMix,
                            atHostSeconds: MeetingHostClock.nowSeconds,
                            detail: "system audio unavailable at session start; continuing mic-only: \(tapError.localizedDescription)"
                        ))
                    }
                } catch {
                    unwind()
                    throw error
                }
                log.warning(
                    "System audio tap unavailable; meeting continuing mic-only",
                    detail: configuration.sessionID.uuidString,
                    error: tapError
                )
            }

            // Mic feed.
            do {
                try micSource.start { [weak self, weak micWriter] packet in
                    guard let self else { return }
                    // Level is the only honest silence measure here: the engine
                    // delivers packets for as long as it runs.
                    let paused = self.noteMicPacket(
                        rms: MeetingFeedActivityTracker.rms(of: packet.buffer), at: Date())
                    guard !paused else { return }
                    _ = micWriter?.enqueue(
                        buffer: packet.buffer,
                        hostSeconds: MeetingHostClock.seconds(packet.hostTime),
                        sampleTime: packet.sampleTime,
                        source: MeetingCaptureSource(
                            deviceName: packet.deviceName,
                            deviceUID: packet.deviceUID,
                            sampleRate: packet.buffer.format.sampleRate,
                            channelCount: Int(packet.buffer.format.channelCount),
                            formatGeneration: packet.formatGeneration
                        )
                    )
                }
            } catch {
                unwind()
                throw error
            }

            let heartbeat = heartbeatFactory { [weak self, weak sessionLock] now in
                guard let sessionLock else { return }
                do {
                    _ = try sessionLock.heartbeat(now: now)
                } catch {
                    log.error("Meeting recorder lost its session lease",
                              detail: "\(error)")
                    self?.onLeaseLost?(error)
                }
            }

            active = Active(
                layout: layout,
                journal: journal,
                sessionLock: sessionLock,
                micWriter: micWriter,
                systemWriter: systemWriter,
                tap: tap,
                startedAt: Date(),
                heartbeat: heartbeat,
                micPacketCount: 0,
                systemFeedStartFailed: systemFeedStartFailed,
                isResumed: isResumed,
                isPaused: resumedPaused
            )
            armCaptureFailureDelivery()
            log.info("Meeting session started", detail: configuration.sessionID.uuidString)
        }
        // Register only after releasing the session lock. A mic implementation
        // may synchronously replay a route-loss state here; that callback
        // records into the session and therefore must be allowed to reacquire
        // the lock.
        micSource.setHealthEventHandler { [weak self] health in
            self?.handleMicSourceHealth(health)
        }
        onStateChange?()
    }

    // MARK: - Feed activity

    @discardableResult
    private func noteMicPacket(rms: Double?, at instant: Date) -> Bool {
        lock.withLock {
            guard active != nil else { return false }
            active?.micPacketCount += 1
            if let rms {
                active?.micActivity.note(rms: rms, at: instant)
            } else {
                active?.micActivity.notePacket(at: instant)
            }
            return active?.isPaused ?? false
        }
    }

    @discardableResult
    private func noteSystemPacket(rms: Double?, at instant: Date) -> Bool {
        lock.withLock {
            guard active != nil else { return false }
            if let rms {
                active?.systemActivity.note(rms: rms, at: instant)
            } else {
                active?.systemActivity.notePacket(at: instant)
            }
            return active?.isPaused ?? false
        }
    }

    private func handleMicSourceHealth(_ health: MeetingMicSourceHealth) {
        let update: (MeetingSegmentJournal, MeetingFeedEvent)? = lock.withLock {
            guard let current = active else { return nil }
            let kind: MeetingFeedEvent.Kind
            let detail: String
            switch health {
            case .lost(let reason):
                guard !current.micFeedLost else { return nil }
                active?.micFeedLost = true
                kind = .feedLost
                detail = "microphone route unavailable: \(reason)"
            case .recovered:
                guard current.micFeedLost else { return nil }
                active?.micFeedLost = false
                kind = .feedRecovered
                detail = "microphone route recovered"
            }
            return (current.journal, MeetingFeedEvent(
                kind: kind,
                feed: .localMic,
                atHostSeconds: MeetingHostClock.nowSeconds,
                detail: detail
            ))
        }
        guard let (journal, event) = update else { return }
        journal.recordEvent(event)
        onStateChange?()
    }

    /// Coalesces every integrity failure before leaving the writer/journal
    /// callback. Dispatching avoids asking a writer thread to synchronously
    /// stop itself (which would deadlock while `finish()` joins that thread).
    private func reportCaptureFailure(_ error: Error, context: String) {
        let detail = "\(context): \(error.localizedDescription)"
        let callback: (@Sendable (Error) -> Void)? = captureFailureLock.withLock {
            guard captureFailureMessage == nil else { return nil }
            captureFailureMessage = detail
            guard captureFailureDeliveryArmed, let captureFailureHandler else { return nil }
            captureFailureDelivered = true
            return captureFailureHandler
        }
        guard let callback else { return }
        dispatchCaptureFailure(detail, callback: callback)
    }

    private func armCaptureFailureDelivery() {
        let pending: (String, @Sendable (Error) -> Void)? = captureFailureLock.withLock {
            captureFailureDeliveryArmed = true
            guard !captureFailureDelivered,
                  let captureFailureMessage,
                  let captureFailureHandler else { return nil }
            captureFailureDelivered = true
            return (captureFailureMessage, captureFailureHandler)
        }
        if let (detail, callback) = pending {
            dispatchCaptureFailure(detail, callback: callback)
        }
    }

    private func dispatchCaptureFailure(_ detail: String,
                                        callback: @escaping @Sendable (Error) -> Void) {
        let failure = MeetingCaptureSessionError.captureFailed(detail)
        captureFailureQueue.async { [weak self] in
            self?.onStateChange?()
            callback(failure)
        }
    }

    // MARK: - Pause / resume

    /// Anchors text using the same monotonic clock as the captured audio.
    @discardableResult
    public func addUserNote(id: UUID = UUID(), text: String) throws -> MeetingUserNote {
        try lock.withLock {
            guard let session = active else { throw MeetingCaptureSessionError.notRecording }
            guard !session.isPaused else { throw MeetingUserNote.ValidationError.sessionNotRecording }
            return try session.journal.addUserNote(id: id, text: text,
                                                   atHostSeconds: MeetingHostClock.nowSeconds)
        }
    }

    /// Suspend capture without ending the session. The chain stays up; packets
    /// are dropped before any writer, the open segment is flushed so what came
    /// before the pause is durable, and the pause range goes into the manifest
    /// so finalization silence-fills it. Idempotent.
    public func pause() throws {
        let (session, didPause) = try lock.withLock { () -> (Active, Bool) in
            guard let current = active else { throw MeetingCaptureSessionError.notRecording }
            guard !current.isPaused else { return (current, false) }
            active?.isPaused = true
            return (current, true)
        }
        guard didPause else { return }

        session.micWriter.flush()
        session.systemWriter.flush()
        let offset = MeetingHostClock.nowSeconds - session.journal.manifest.epochHostSeconds
        try session.journal.update {
            $0.state = .paused
            $0.pauses.append(MeetingPauseRange(start: max(0, offset)))
        }
        log.info("Meeting session paused", detail: configuration.sessionID.uuidString)
        onStateChange?()
    }

    /// Resume a paused session, closing the open pause range. Idempotent.
    public func resume() throws {
        let (session, didResume) = try lock.withLock { () -> (Active, Bool) in
            guard let current = active else { throw MeetingCaptureSessionError.notRecording }
            guard current.isPaused else { return (current, false) }
            active?.isPaused = false
            return (current, true)
        }
        guard didResume else { return }

        let offset = MeetingHostClock.nowSeconds - session.journal.manifest.epochHostSeconds
        try session.journal.update {
            $0.state = .recording
            Self.closeOpenPause(in: &$0, at: offset)
        }
        log.info("Meeting session resumed", detail: configuration.sessionID.uuidString)
        onStateChange?()
    }

    /// Closes the last pause range if it is still open. Shared by resume and
    /// stop, so a session stopped mid-pause does not leave a range that runs to
    /// the end of time.
    public static func closeOpenPause(in manifest: inout MeetingManifest, at offset: TimeInterval) {
        guard let index = manifest.pauses.indices.last,
              manifest.pauses[index].end == nil else { return }
        manifest.pauses[index].end = max(manifest.pauses[index].start, offset)
    }

    // MARK: - Stop / finalize

    public func stop(reason: MeetingStopReason = .user) throws -> MeetingCaptureStopResult {
        guard let session = takeActiveForStop() else { throw MeetingCaptureSessionError.notRecording }
        // The heartbeat remains live through writer drain and finalization. A
        // finalizing recorder still owns the lifetime guard, and its status must
        // not age into a false idle state during a long encode.
        defer {
            session.heartbeat.cancel()
            session.sessionLock.release()
        }

        // Make the terminal transaction durable and externally visible before
        // asking Core Audio to tear down. Device teardown can block, but a
        // blocked stop must never look idle or leave the manifest recording.
        let stoppedAt = Date()
        let stoppedAtHostSeconds = MeetingHostClock.nowSeconds
        do {
            try session.journal.update {
                $0.state = .finalizing
                $0.finalizationPhase = .drainingCapture
                if session.isPaused {
                    Self.closeOpenPause(in: &$0, at: stoppedAtHostSeconds - $0.epochHostSeconds)
                }
            }
        } catch {
            // The durable state never left capture. Quiesce every producer and
            // abandon both writers before the lifetime guard is released, so a
            // recovery owner can never overlap this process's capture pipeline.
            abortDetachedCapture(session)
            throw error
        }
        onStateChange?()

        micSource.setHealthEventHandler(nil)
        micSource.stop()
        session.tap.stop()

        let micSummary = session.micWriter.finish()
        let systemSummary = session.systemWriter.finish()

        // Feed degradation is recorded as manifest events, and the stop reason
        // as the outcome — different facts about the same session (review S6).
        let lossEvents = Self.feedLossEvents(
            session: session,
            manifest: session.journal.manifest,
            micSegments: micSummary.segments,
            systemSegments: systemSummary.segments,
            stoppedAt: stoppedAt)
        if !lossEvents.isEmpty {
            try session.journal.update { $0.events.append(contentsOf: lossEvents) }
        }
        let lostFeeds = Self.lostFeeds(in: session.journal.manifest)

        // An empty meeting is a successful discard, not a finalizer failure.
        // Inspect the whole manifest rather than this process's summaries: a
        // resumed session may have durable audio from its previous owner even
        // when the new recorder received no packets.
        let hasCommittedAudio = session.journal.manifest.segments.contains {
            $0.frameCount > 0
        }
        if !hasCommittedAudio {
            try session.journal.update {
                $0.state = .discarded
                $0.captureOutcome = .discarded
                $0.recovered = false
            }
            clearStoppingStatus()
            log.info("Empty meeting session discarded", detail: configuration.sessionID.uuidString)
            onStateChange?()
            return MeetingCaptureStopResult(
                sessionID: configuration.sessionID.uuidString,
                durationSeconds: 0,
                micSegments: 0,
                systemSegments: 0,
                playbackFilename: "\(configuration.sessionID.uuidString).m4a",
                trackFilenames: [],
                outcome: MeetingCaptureOutcome.discarded.rawValue,
                lostFeeds: lostFeeds.map(\.rawValue)
            )
        }


        // Both capture sources have stopped and both writer workers have
        // joined. Persist this boundary before entering the potentially long
        // re-encode, then publish the matching status mirror. The supervisor
        // requires both records plus exact lease/process identity before it
        // extends the five-second capture-shutdown deadline.
        try session.journal.update {
            $0.finalizationPhase = .encoding
        }
        updateStoppingStatus(finalizationPhase: .encoding)
        onStateChange?()

        let outcome: MeetingCaptureOutcome
        let integrityFailed = captureFailureLock.withLock { captureFailureMessage != nil }
        switch (reason, integrityFailed) {
        case (.captureFailed, _), (_, true): outcome = .interrupted
        case (.systemSleep, false): outcome = .interrupted
        case (.autoStopped, false): outcome = .autoStopped
        case (.user, false): outcome = lostFeeds.isEmpty ? .completed : .oneFeedLost
        }
        let playbackFilename = "\(configuration.sessionID.uuidString).m4a"
        let playbackURL = configuration.audioDirectory.appendingPathComponent(playbackFilename)

        let tracks: [MeetingFinalizedTrack]
        do {
            tracks = try finalizer(
                session.journal.manifest,
                session.layout,
                playbackURL)
        } catch {
            try? session.journal.update { $0.state = .finalizing }
            log.error("Meeting finalize failed; manifest preserved for recovery", detail: "\(error)")
            onStateChange?()
            throw error
        }

        try session.journal.update {
            $0.state = .finalized
            $0.captureOutcome = outcome
            $0.recovered = false
        }

        let duration = tracks.map(\.duration).max() ?? 0
        log.info("Meeting session finalized",
                 detail: "\(configuration.sessionID.uuidString) \(String(format: "%.1fs", duration)) "
                     + "outcome=\(outcome.rawValue)"
                     + (lostFeeds.isEmpty ? "" : " lost=\(lostFeeds.map(\.rawValue).joined(separator: ","))"))
        clearStoppingStatus()
        onStateChange?()
        // Segment counts come from the manifest, not this process's writer
        // summaries: a resumed session carries segments committed by the life
        // before the crash too.
        let finalManifest = session.journal.manifest
        return MeetingCaptureStopResult(
            sessionID: configuration.sessionID.uuidString,
            durationSeconds: duration,
            micSegments: finalManifest.segments(for: .localMic).count,
            systemSegments: finalManifest.segments(for: .remoteMix).count,
            playbackFilename: playbackFilename,
            trackFilenames: tracks.map { $0.trackURL.lastPathComponent },
            outcome: outcome.rawValue,
            lostFeeds: lostFeeds.map(\.rawValue)
        )
    }

    public func discard() throws {
        guard let session = takeActive() else { throw MeetingCaptureSessionError.notRecording }
        defer { session.sessionLock.release() }
        micSource.setHealthEventHandler(nil)
        micSource.stop()
        session.tap.stop()
        session.heartbeat.cancel()
        session.micWriter.abandon()
        session.systemWriter.abandon()
        session.journal.onPersistFailure = nil
        try? session.journal.update {
            $0.state = .discarded
            $0.captureOutcome = .discarded
            $0.recovered = false
        }
        try? FileManager.default.removeItem(at: session.layout.root)
        log.info("Meeting session discarded", detail: configuration.sessionID.uuidString)
        onStateChange?()
    }

    /// Roll back capture when the detached recorder cannot finish startup. A
    /// fresh, unpublished session is discarded; an adopted session is stopped
    /// and finalized so committed data from its previous owner is preserved.
    public func rollbackStartup() throws {
        let preservesExistingSession = try lock.withLock { () -> Bool in
            guard let active else { throw MeetingCaptureSessionError.notRecording }
            return active.isResumed
        }
        if preservesExistingSession {
            _ = try stop(reason: .captureFailed)
        } else {
            try discard()
        }
    }

    // MARK: - Feed loss

    private static func feedLossEvents(session: Active,
                                       manifest: MeetingManifest,
                                       micSegments: [MeetingCommittedSegment],
                                       systemSegments: [MeetingCommittedSegment],
                                       stoppedAt: Date) -> [MeetingFeedEvent] {
        let alreadyLost = lostFeeds(in: manifest)
        let feeds: [(MeetingFeedRole, MeetingFeedActivityTracker, [MeetingCommittedSegment])] = [
            (.localMic, session.micActivity, micSegments),
            (.remoteMix, session.systemActivity, systemSegments),
        ]

        return feeds.compactMap { feed, activity, segments in
            guard !alreadyLost.contains(feed) else { return nil }
            let atHostSeconds = segments.map(\.lastHostSeconds).max() ?? manifest.epochHostSeconds

            guard activity.lastPacketAt != nil else {
                return MeetingFeedEvent(
                    kind: .feedLost, feed: feed, atHostSeconds: atHostSeconds,
                    detail: "feed delivered no audio for the whole session")
            }
            let silentFor = activity.secondsSincePacket(now: stoppedAt, sessionStart: session.startedAt)
            guard silentFor > feedLossThresholdSeconds else { return nil }
            return MeetingFeedEvent(
                kind: .feedLost, feed: feed, atHostSeconds: atHostSeconds,
                detail: String(format: "feed stopped delivering %.0fs before the session ended", silentFor))
        }
    }

    /// Feeds that went and never came back. Defined on the manifest so ingest
    /// and the UI, which are not gated to this type's availability, read the
    /// same rule.
    public static func lostFeeds(in manifest: MeetingManifest) -> [MeetingFeedRole] {
        manifest.lostFeeds
    }

    // MARK: - Status

    public func status() -> MeetingCaptureStatus {
        lock.withLock {
            if let active {
                return makeStatus(for: active, state: "recording")
            }
            return stoppingStatus ?? MeetingCaptureStatus(state: "idle")
        }
    }

    /// Recorded time, derived from the manifest so it survives a respawn: host
    /// time since the session epoch minus every pause range (the open one runs
    /// to now while paused).
    public static func elapsedSeconds(manifest: MeetingManifest, isPaused: Bool) -> TimeInterval {
        let now = MeetingHostClock.nowSeconds
        let raw = now - manifest.epochHostSeconds
        var paused: TimeInterval = 0
        for range in manifest.pauses {
            let end = range.end ?? (isPaused ? now - manifest.epochHostSeconds : range.start)
            paused += max(0, end - range.start)
        }
        return max(0, raw - paused)
    }

    private func takeActive() -> Active? {
        lock.withLock {
            let current = active
            active = nil
            return current
        }
    }

    private func takeActiveForStop() -> Active? {
        lock.withLock {
            guard let current = active else { return nil }
            stoppingStatus = makeStatus(for: current, state: "finalizing")
            stoppingStatus?.finalizationPhase = .drainingCapture
            active = nil
            return current
        }
    }

    private func updateStoppingStatus(finalizationPhase: MeetingFinalizationPhase) {
        lock.withLock {
            stoppingStatus?.finalizationPhase = finalizationPhase
        }
    }

    private func clearStoppingStatus() {
        lock.withLock { stoppingStatus = nil }
    }

    /// Used only when the first durable finalizing write fails. Callers still
    /// own `sessionLock`; this method must finish before that guard is released.
    private func abortDetachedCapture(_ session: Active) {
        micSource.setHealthEventHandler(nil)
        micSource.stop()
        session.tap.stop()
        session.journal.onPersistFailure = nil
        session.micWriter.abandon()
        session.systemWriter.abandon()
    }

    private func makeStatus(for active: Active, state: String) -> MeetingCaptureStatus {
        let snapshot = active.tap.snapshot()
        let manifest = active.journal.manifest
        let now = Date()
        var status = MeetingCaptureStatus(state: state)
        status.paused = active.isPaused
        status.sessionID = configuration.sessionID.uuidString
        status.durationSeconds = Self.elapsedSeconds(manifest: manifest, isPaused: active.isPaused)
        status.micSegments = manifest.segments(for: .localMic).count
        status.systemSegments = manifest.segments(for: .remoteMix).count
        status.tapScope = snapshot.scopeDescription
        status.micBinding = active.micFeedLost
            ? MeetingTapBinding.Phase.lost.rawValue
            : MeetingTapBinding.Phase.bound.rawValue
        status.tapBinding = active.systemFeedStartFailed
            ? MeetingTapBinding.Phase.lost.rawValue
            : snapshot.bindingPhase
        status.tapPacketCount = snapshot.packetCount
        status.micPacketCount = active.micPacketCount
        status.events = manifest.events.count
        status.secondsSinceMicActivity = active.micActivity.secondsSinceActivity(
            now: now, sessionStart: active.startedAt)
        status.secondsSinceSystemActivity = active.systemActivity.secondsSinceActivity(
            now: now, sessionStart: active.startedAt)
        status.secondsSinceMicPacket = active.micActivity.secondsSincePacket(
            now: now, sessionStart: active.startedAt)
        status.secondsSinceSystemPacket = active.systemActivity.secondsSincePacket(
            now: now, sessionStart: active.startedAt)
        status.micRMS = active.micActivity.lastRMS
        status.systemRMS = active.systemActivity.lastRMS
        status.captureFailure = captureFailureLock.withLock { captureFailureMessage }
        return status
    }
}

@available(macOS 14.4, *)
extension SystemAudioTapService: MeetingCaptureSession.SystemAudioTap {
    public func start() throws {
        try start(scope: nil)
    }
}
#endif
