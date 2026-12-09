// TLK-039: the per-meeting manifest — capture's source of truth.
// Rewritten atomically (synced temp file + rename) after every committed segment.
// Only committed segments appear here. Contract file.

import Foundation

/// One continuous clock run on a feed: same device, same format, uninterrupted
/// callbacks. A device or format change closes the run and starts a new one.
/// Finalization fits an affine sampleTime→hostTime mapping per run.
public struct MeetingClockRun: Codable, Sendable, Equatable {
    public var id: Int
    public var feed: MeetingFeedRole
    public var deviceName: String
    public var deviceUID: String?
    public var sampleRate: Double
    public var channelCount: Int
    /// Host time (seconds, mach-derived) of the first buffer in the run.
    public var firstHostSeconds: TimeInterval
    /// Device sample time of the first buffer in the run.
    public var firstSampleTime: Double
    /// Host time of the most recent buffer (updated as segments commit).
    public var lastHostSeconds: TimeInterval
    /// Device sample time of the most recent buffer.
    public var lastSampleTime: Double

    public init(id: Int, feed: MeetingFeedRole, deviceName: String, deviceUID: String?,
                sampleRate: Double, channelCount: Int,
                firstHostSeconds: TimeInterval, firstSampleTime: Double,
                lastHostSeconds: TimeInterval, lastSampleTime: Double) {
        self.id = id
        self.feed = feed
        self.deviceName = deviceName
        self.deviceUID = deviceUID
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.firstHostSeconds = firstHostSeconds
        self.firstSampleTime = firstSampleTime
        self.lastHostSeconds = lastHostSeconds
        self.lastSampleTime = lastSampleTime
    }
}

/// One committed segment: closed, validated, F_FULLFSYNCed, atomically renamed,
/// parent directory synced — in that order, before it may appear here.
public struct MeetingCommittedSegment: Codable, Sendable, Equatable {
    public var feed: MeetingFeedRole
    public var index: Int
    public var filename: String
    public var frameCount: Int
    public var byteCount: Int
    public var clockRunID: Int
    public var firstHostSeconds: TimeInterval
    public var lastHostSeconds: TimeInterval
    /// Device sample time of the first/last source buffer in this segment
    /// (optional; when present, finalization uses them instead of inferring
    /// sample correspondence from host times and the run's nominal rate).
    public var firstSampleTime: Double?
    public var lastSampleTime: Double?
    /// Stored (on-disk) format when it differs from the capture format —
    /// e.g. the writer's pre-resampled 16 kHz mono WAV.
    public var storedSampleRate: Double?
    public var storedChannelCount: Int?

    public init(feed: MeetingFeedRole, index: Int, filename: String, frameCount: Int,
                byteCount: Int, clockRunID: Int,
                firstHostSeconds: TimeInterval, lastHostSeconds: TimeInterval,
                firstSampleTime: Double? = nil, lastSampleTime: Double? = nil,
                storedSampleRate: Double? = nil, storedChannelCount: Int? = nil) {
        self.feed = feed
        self.index = index
        self.filename = filename
        self.frameCount = frameCount
        self.byteCount = byteCount
        self.clockRunID = clockRunID
        self.firstHostSeconds = firstHostSeconds
        self.lastHostSeconds = lastHostSeconds
        self.firstSampleTime = firstSampleTime
        self.lastSampleTime = lastSampleTime
        self.storedSampleRate = storedSampleRate
        self.storedChannelCount = storedChannelCount
    }
}

/// How the system-audio tap was actually scoped for a feed.
///
/// TLK-039 review S6: the bundle-ID list cannot carry this distinction on its
/// own. A session started with an explicit `.global` override still knows which
/// apps it *would* have scoped to, and writing those IDs beside a global tap
/// reads downstream as process scope — the manifest then claims a narrower
/// capture than the one that happened. The scope kind is written from the tap's
/// own configuration so provenance says what was recorded, not what was
/// intended.
public enum MeetingTapScopeKind: String, Codable, Sendable {
    /// Every process on the machine reached the tap.
    case global
    /// Only the processes in `tappedBundleIDs` reached the tap.
    case processes
}

/// Static configuration of one feed at session start (or reconfiguration).
public struct MeetingFeedConfig: Codable, Sendable, Equatable {
    public var feed: MeetingFeedRole
    public var enabled: Bool
    /// remoteMix: bundle IDs of the tapped processes. localMic: empty.
    public var tappedBundleIDs: [String]
    /// remoteMix: the tap's actual scope. Optional so manifests written before
    /// the field existed still decode; `nil` means "infer from
    /// `tappedBundleIDs`", which is what every reader did before.
    public var scopeKind: MeetingTapScopeKind?

    public init(feed: MeetingFeedRole, enabled: Bool, tappedBundleIDs: [String] = [],
                scopeKind: MeetingTapScopeKind? = nil) {
        self.feed = feed
        self.enabled = enabled
        self.tappedBundleIDs = tappedBundleIDs
        self.scopeKind = scopeKind
    }
}

/// The manifest. Schema is versioned; decode must tolerate unknown future keys.
public struct MeetingManifest: Codable, Sendable {
    public static let currentSchemaVersion = 1
    /// Meeting segment rotation interval (spec: 30 s).
    public static let segmentInterval: TimeInterval = 30

    public var schemaVersion: Int
    /// == TalkieObject UUID.
    public var sessionID: UUID
    public var state: MeetingSessionState
    /// Narrow progress marker within `.finalizing`. Optional for manifests
    /// written before stop-progress fencing existed. A missing value never
    /// authorizes an extended finalization deadline.
    public var finalizationPhase: MeetingFinalizationPhase?
    public var createdAt: Date
    public var updatedAt: Date
    /// Host time (seconds) of session start: the session epoch.
    public var epochHostSeconds: TimeInterval
    public var feeds: [MeetingFeedConfig]
    public var clockRuns: [MeetingClockRun]
    public var segments: [MeetingCommittedSegment]
    public var pauses: [MeetingPauseRange]
    public var events: [MeetingFeedEvent]
    /// User-authored timestamped notes. Absent on older manifests.
    public var userNotes: [MeetingUserNote]?
    /// Detection provenance / meeting context (app bundle ID, URL), display title.
    public var sourceApp: String?
    public var sourceURL: String?
    public var title: String?
    /// How capture ended. Written on the stop / discard / recovery paths;
    /// `nil` while a session is still recording, and `nil` on manifests
    /// written by builds that predate the field (optional, so the tolerant
    /// decode treats an absent key as "unknown" rather than a failure).
    public var captureOutcome: MeetingCaptureOutcome?
    /// True when the session was finalized by the launch-time recovery sweep
    /// rather than a clean stop — i.e. the capture owner died mid-meeting.
    public var recovered: Bool?

    public init(sessionID: UUID, state: MeetingSessionState, createdAt: Date,
                epochHostSeconds: TimeInterval, feeds: [MeetingFeedConfig]) {
        self.schemaVersion = Self.currentSchemaVersion
        self.sessionID = sessionID
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.epochHostSeconds = epochHostSeconds
        self.feeds = feeds
        self.clockRuns = []
        self.segments = []
        self.pauses = []
        self.events = []
    }

    public func segments(for feed: MeetingFeedRole) -> [MeetingCommittedSegment] {
        segments.filter { $0.feed == feed }.sorted { $0.index < $1.index }
    }

    /// Total committed duration for a feed, from segment host-time ranges.
    public func committedDuration(for feed: MeetingFeedRole) -> TimeInterval {
        segments(for: feed).reduce(0) { $0 + max(0, $1.lastHostSeconds - $1.firstHostSeconds) }
    }

    /// Feeds with an unresolved loss, excluding the legacy session-recovery marker.
    /// A later recovery event clears the corresponding feed's loss.
    public var lostFeeds: [MeetingFeedRole] {
        var lost: [MeetingFeedRole] = []
        for event in events where !event.isLegacyGuardedRecoveryMarker {
            switch event.kind {
            case .feedLost:
                if !lost.contains(event.feed) { lost.append(event.feed) }
            case .feedRecovered:
                lost.removeAll { $0 == event.feed }
            default:
                break
            }
        }
        return lost
    }
}
