// TLK-039: processing-graph types and merge contract. Contract file.
// The graph replaces a linear pipeline: publishBaseline is a terminal usable
// state independent of the annotation branch.
//
//   finalize → localTranscribe → publishBaseline
//                       ↘ annotate[feed]… → merge → publishEnriched

import Foundation

public enum MeetingProcessingNode: String, Codable, Sendable, CaseIterable {
    case finalize
    case localTranscribe
    case publishBaseline
    case annotate       // has per-feed child jobs
    case merge
    case publishEnriched
}

public enum MeetingNodeState: String, Codable, Sendable {
    case pending
    case running
    case done
    case failed
    /// Deliberately not run (annotation off / local-only setting).
    case skipped
}

/// Per-feed annotation child job. A crash after provider acceptance but before
/// `providerRequestID` persists is treated as possibly-billed: re-submit at
/// most once and set `possiblyDuplicated`.
public struct MeetingAnnotationChildJob: Codable, Sendable {
    public var feed: MeetingFeedRole
    public var providerID: String
    public var sourceSHA256: String
    public var state: MeetingNodeState
    public var providerRequestID: String?
    public var submittedAt: Date?
    public var nextRetryAt: Date?
    public var attempts: Int
    public var possiblyDuplicated: Bool
    public var billedDuration: TimeInterval?
    public var terminalError: String?

    public init(feed: MeetingFeedRole, providerID: String, sourceSHA256: String) {
        self.feed = feed
        self.providerID = providerID
        self.sourceSHA256 = sourceSHA256
        self.state = .pending
        self.attempts = 0
        self.possiblyDuplicated = false
    }
}

/// Persisted state of one meeting's processing graph. Stored per meeting;
/// node-state transitions and their DB-held outputs commit in one transaction.
/// File/sidecar outputs reconcile through the recovery matrix.
public struct MeetingProcessingRun: Codable, Sendable {
    public var sessionID: UUID
    public var nodeStates: [MeetingProcessingNode: MeetingNodeState]
    public var annotationJobs: [MeetingAnnotationChildJob]
    public var updatedAt: Date

    public init(sessionID: UUID, updatedAt: Date) {
        self.sessionID = sessionID
        self.nodeStates = Dictionary(uniqueKeysWithValues:
            MeetingProcessingNode.allCases.map { ($0, MeetingNodeState.pending) })
        self.annotationJobs = []
        self.updatedAt = updatedAt
    }

    public var baselinePublished: Bool { nodeStates[.publishBaseline] == .done }
    public var enrichedPublished: Bool { nodeStates[.publishEnriched] == .done }
}

// MARK: - Finalize contract (Lane C)

/// Result of finalizing one feed: every clock run resampled onto the canonical
/// 16 kHz mono timeline, silence inserted only for measured gaps, no captured
/// samples deleted.
public struct MeetingFinalizedTrack: Sendable {
    public var feed: MeetingFeedRole
    public var trackURL: URL
    /// Duration on the canonical timeline (== max over feeds for the session).
    public var duration: TimeInterval
    /// Intervals silence-filled because the feed was lost or gapped.
    public var filledGaps: [MeetingPauseRange]
    public init(feed: MeetingFeedRole, trackURL: URL, duration: TimeInterval,
                filledGaps: [MeetingPauseRange]) {
        self.feed = feed
        self.trackURL = trackURL
        self.duration = duration
        self.filledGaps = filledGaps
    }
}
