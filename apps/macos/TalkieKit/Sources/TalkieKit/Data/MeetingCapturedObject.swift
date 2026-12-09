import Foundation

/// The local baseline used by meeting ingest before optional AI annotation.
/// Kept in TalkieKit so synthetic fixtures exercise the same object creation.
public enum MeetingCapturedObject {
    public enum IngestError: Error { case notFinalized, sessionMismatch, invalidAssets, invalidMetadata }

    public static func make(from manifest: MeetingManifest) throws -> TalkieObject {
        guard manifest.state == .finalized else { throw IngestError.notFinalized }
        let duration = MeetingFeedRole.allCases
            .map { manifest.committedDuration(for: $0) }.max() ?? 0
        var object = TalkieObject(
            id: manifest.sessionID, type: .meeting, text: nil,
            title: manifest.title ?? "Meeting", duration: duration,
            audioFilename: "\(manifest.sessionID.uuidString).m4a",
            createdAt: manifest.createdAt, transcriptionStatus: .pending
        )
        try copyUserNotes(from: manifest, to: &object)
        try copyCaptureInfo(from: manifest, to: &object)
        return object
    }

    /// Backfills absent provenance and repairs the exact legacy recovery marker.
    /// Existing metadata is preserved unless its capture information needs repair.
    @discardableResult
    public static func copyCaptureInfo(from manifest: MeetingManifest,
                                       to object: inout TalkieObject) throws -> Bool {
        guard manifest.state == .finalized else { throw IngestError.notFinalized }
        guard object.id == manifest.sessionID, object.type == .meeting else {
            throw IngestError.sessionMismatch
        }
        if object.metadataJSON != nil, object.metadata == nil { throw IngestError.invalidMetadata }
        var metadata = object.metadata ?? RecordingMetadata()
        guard metadata.meeting == nil || manifest.events.contains(where: \.isLegacyGuardedRecoveryMarker)
        else { return false }
        let info = captureInfo(from: manifest)
        guard metadata.meeting != info else { return false }
        metadata.meeting = info
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(metadata)
        object.metadataJSON = String(decoding: data, as: UTF8.self)
        return true
    }

    /// Shared derivation for new recordings and legacy capture-info repair.
    public static func captureInfo(from manifest: MeetingManifest) -> MeetingCaptureInfo {
        // TLK-039 review S6: prefer the scope the tap actually opened over an
        // inference from the bundle-ID list. Manifests written before
        // `scopeKind` existed keep the old inference.
        let tapScope = manifest.feeds
            .first { $0.feed == .remoteMix }
            .map { feed -> [String] in
                switch feed.scopeKind {
                case .global:
                    return ["global"]
                case .processes, nil:
                    return feed.tappedBundleIDs.isEmpty ? ["global"] : feed.tappedBundleIDs
                }
            }

        // One note per distinct event kind *and feed*, with a count. A meeting
        // that rebound forty times reads as "tapRebound (system) ×40" rather
        // than forty lines — and naming the feed is what lets the detail view
        // say which half of the conversation survived (review S3).
        struct NoteKey: Hashable {
            var kind: MeetingFeedEvent.Kind
            var feed: MeetingFeedRole
        }
        var order: [NoteKey] = []
        var counts: [NoteKey: Int] = [:]
        for event in manifest.events where !event.isLegacyGuardedRecoveryMarker {
            let key = NoteKey(kind: event.kind, feed: event.feed)
            if counts[key] == nil { order.append(key) }
            counts[key, default: 0] += 1
        }
        let feedNotes = order.map { key -> String in
            let count = counts[key] ?? 0
            let base = "\(key.kind.rawValue) (\(key.feed.rawValue))"
            return count > 1 ? "\(base) ×\(count)" : base
        }

        let lost = manifest.lostFeeds

        return MeetingCaptureInfo(
            outcome: manifest.captureOutcome?.rawValue,
            recovered: manifest.recovered,
            tapScope: tapScope,
            feedNotes: feedNotes.isEmpty ? nil : feedNotes,
            lostFeeds: lost.isEmpty ? nil : lost.map(\.rawValue)
        )
    }

    /// Backfills existing meetings before annotation's early exits. Does not
    /// replace an existing note or unrelated assets when ingest runs again.
    @discardableResult
    public static func copyUserNotes(from manifest: MeetingManifest,
                                     to object: inout TalkieObject) throws -> Bool {
        guard manifest.state == .finalized else { throw IngestError.notFinalized }
        guard object.id == manifest.sessionID, object.type == .meeting else {
            throw IngestError.sessionMismatch
        }
        guard let notes = manifest.userNotes, !notes.isEmpty else { return false }
        if object.assetsJSON != nil, object.assets == nil { throw IngestError.invalidAssets }
        var assets = object.assets ?? TalkieObjectAssets()
        var saved = assets.meetingUserNotes ?? []
        var ids = Set(saved.map(\.id))
        for note in notes where ids.insert(note.id).inserted { saved.append(note) }
        guard saved != assets.meetingUserNotes else { return false }
        assets.meetingUserNotes = saved
        // Notes can be inspected before annotation supplies timeline context.
        if assets.pauses == nil { assets.pauses = manifest.pauses }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(assets)
        object.assetsJSON = String(decoding: data, as: UTF8.self)
        return true
    }
}
