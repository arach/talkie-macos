//
//  CloudRecording.swift
//  TalkieKit
//
//  Product-level cloud recording contracts. Storage provider details and
//  credentials belong to the Talkie control plane, never the client.
//

import Foundation

public enum CloudRecordingPolicy {
    public static let segmentDurationSeconds: TimeInterval = 15 * 60
    public static let defaultRemoteCapBytes: Int64 = 200_000_000_000
}

public enum CloudRecordingAvailability: String, Codable, Sendable {
    case available
    case notEntitled
    case serviceUnavailable
}

public struct CloudRecordingStatus: Codable, Sendable, Equatable {
    public var availability: CloudRecordingAvailability
    public var enabled: Bool
    public var verifiedUsageBytes: Int64
    public var capBytes: Int64
    public var pendingSegmentCount: Int
    public var lastSuccessfulUpload: Date?
    public var lastError: String?
    public var refreshedAt: Date

    public init(
        availability: CloudRecordingAvailability,
        enabled: Bool,
        verifiedUsageBytes: Int64,
        capBytes: Int64 = CloudRecordingPolicy.defaultRemoteCapBytes,
        pendingSegmentCount: Int = 0,
        lastSuccessfulUpload: Date? = nil,
        lastError: String? = nil,
        refreshedAt: Date = Date()
    ) {
        self.availability = availability
        self.enabled = enabled
        self.verifiedUsageBytes = max(0, verifiedUsageBytes)
        self.capBytes = max(0, capBytes)
        self.pendingSegmentCount = max(0, pendingSegmentCount)
        self.lastSuccessfulUpload = lastSuccessfulUpload
        self.lastError = lastError
        self.refreshedAt = refreshedAt
    }
}

/// Optional cloud linkage for a local visual-context manifest. Object keys,
/// signed URLs, provider names, and credentials are deliberately excluded.
public struct CloudRecordingMetadata: Codable, Sendable, Equatable {
    public var localSessionID: UUID
    public var serviceSessionID: String?
    public var segmentDurationSeconds: Int
    public var remoteCapBytes: Int64

    public init(
        localSessionID: UUID,
        serviceSessionID: String? = nil,
        segmentDurationSeconds: Int = Int(CloudRecordingPolicy.segmentDurationSeconds),
        remoteCapBytes: Int64 = CloudRecordingPolicy.defaultRemoteCapBytes
    ) {
        self.localSessionID = localSessionID
        self.serviceSessionID = serviceSessionID
        self.segmentDurationSeconds = max(1, segmentDurationSeconds)
        self.remoteCapBytes = max(0, remoteCapBytes)
    }
}
