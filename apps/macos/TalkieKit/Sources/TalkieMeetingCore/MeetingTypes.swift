// TLK-039 meeting note taker: core shared types.
// Contract file — lanes implement against these; changes go through the integrator.

import Foundation

/// Which capture feed a track, segment, or annotation request belongs to.
public enum MeetingFeedRole: String, Codable, Sendable, CaseIterable {
    /// The local microphone. M3 assumes a single local speaker ("You (mic)").
    case localMic = "mic"
    /// The system-audio tap over the classified meeting processes.
    case remoteMix = "system"
}

/// Lifecycle of a meeting capture session. Persisted in the manifest.
public enum MeetingSessionState: String, Codable, Sendable {
    case recording
    case paused
    case finalizing
    case finalized
    case discarded
}

/// Durable progress inside `.finalizing`. A stop is still under the short
/// capture-shutdown deadline until both capture sources and segment writers
/// have drained. Only `.encoding` proves that the long re-encode has begun.
public enum MeetingFinalizationPhase: String, Codable, Sendable {
    case drainingCapture
    case encoding
}

/// How capture ended. Structured metadata on the TalkieObject (metadataJSON),
/// distinct from transcription status.
public enum MeetingCaptureOutcome: String, Codable, Sendable {
    case completed
    case interrupted
    case oneFeedLost
    case autoStopped
    case discarded
}

/// A user-initiated pause range on the session timeline (seconds from session epoch).
public struct MeetingPauseRange: Codable, Sendable, Equatable {
    public var start: TimeInterval
    public var end: TimeInterval?
    public init(start: TimeInterval, end: TimeInterval? = nil) {
        self.start = start
        self.end = end
    }
}

/// A feed-level health event recorded in the manifest (feed loss, writer stall,
/// tap rebind, device switch). `detail` is human-readable diagnostics.
public struct MeetingFeedEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case feedLost
        case feedRecovered
        case deviceSwitched
        case tapRebound
        case writerStalled
        case storageExhausted
    }
    /// Guarded recovery used to append a synthetic `feedLost` on the mic to
    /// mark an interrupted session. That is a session-level fact, not a feed
    /// health event, and it made every recovered meeting claim its microphone
    /// was lost. Recovery no longer writes it; manifests written before the
    /// fix still carry it, so the derivations below skip it by detail.
    public static let legacyGuardedRecoveryDetail =
        "session interrupted; recovered by guarded finalization"

    public var isLegacyGuardedRecoveryMarker: Bool {
        kind == .feedLost && feed == .localMic && detail == Self.legacyGuardedRecoveryDetail
    }

    public var kind: Kind
    public var feed: MeetingFeedRole
    public var atHostSeconds: TimeInterval
    public var detail: String
    public init(kind: Kind, feed: MeetingFeedRole, atHostSeconds: TimeInterval, detail: String) {
        self.kind = kind
        self.feed = feed
        self.atHostSeconds = atHostSeconds
        self.detail = detail
    }
}

/// On-disk layout for one meeting session. The session UUID IS the TalkieObject UUID.
/// Segments and the manifest live under the meeting folder; the playback canonical
/// (centered mix) is promoted to the shared Audio/ directory at finalize.
public struct MeetingStorageLayout: Sendable {
    public let sessionID: UUID
    public let root: URL

    public init(sessionID: UUID, meetingRecordingsDirectory: URL) {
        self.sessionID = sessionID
        self.root = meetingRecordingsDirectory.appendingPathComponent(sessionID.uuidString, isDirectory: true)
    }

    public var manifestURL: URL { root.appendingPathComponent("manifest.json") }
    public var lockURL: URL { root.appendingPathComponent("session.lock") }
    public func segmentsDirectory(for feed: MeetingFeedRole) -> URL {
        root.appendingPathComponent(feed.rawValue, isDirectory: true)
    }
    public func segmentURL(feed: MeetingFeedRole, index: Int) -> URL {
        segmentsDirectory(for: feed).appendingPathComponent(String(format: "segment-%04d.wav", index))
    }
    public func partialSegmentURL(feed: MeetingFeedRole, index: Int) -> URL {
        segmentsDirectory(for: feed).appendingPathComponent(String(format: "segment-%04d.partial", index))
    }
    public var tracksDirectory: URL { root.appendingPathComponent("tracks", isDirectory: true) }
    public func trackURL(for feed: MeetingFeedRole) -> URL {
        tracksDirectory.appendingPathComponent("\(feed.rawValue).m4a")
    }
}

/// Contents of `session.lock`: the capture/recovery lease. TalkieAgent is the
/// sole owner; Talkie only reads. A lease is dead when the PID is gone or the
/// heartbeat is older than `staleAfter`.
public struct MeetingSessionLease: Codable, Sendable {
    public static let staleAfter: TimeInterval = 30
    public var ownerPID: Int32
    public var ownerBundleID: String
    /// Unique acquisition identity. Optional so leases written by Talkie
    /// versions before owner fencing continue to decode during recovery.
    public var ownerToken: UUID?
    public var heartbeatAt: Date
    public init(ownerPID: Int32,
                ownerBundleID: String,
                ownerToken: UUID? = nil,
                heartbeatAt: Date) {
        self.ownerPID = ownerPID
        self.ownerBundleID = ownerBundleID
        self.ownerToken = ownerToken
        self.heartbeatAt = heartbeatAt
    }
}
