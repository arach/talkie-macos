// TLK-039: what is actually on disk for one meeting session.
//
// The reconciler is pure decision logic, so the filesystem is read once, here,
// into a value it can reason about. Reading each segment's WAV header (a few
// dozen bytes) is what lets recovery adopt a committed file the manifest never
// heard about: the header carries the frame count the manifest lost.

import Foundation

public struct MeetingSegmentFile: Sendable, Equatable {
    public var feed: MeetingFeedRole
    public var index: Int
    public var filename: String
    public var url: URL
    public var byteCount: Int
    /// Frames per the WAV header. Zero when the file is not a readable WAV.
    public var frameCount: Int
    public var sampleRate: Double

    public var duration: TimeInterval {
        sampleRate > 0 ? TimeInterval(frameCount) / sampleRate : 0
    }

    public init(feed: MeetingFeedRole, index: Int, filename: String, url: URL,
                byteCount: Int, frameCount: Int, sampleRate: Double) {
        self.feed = feed
        self.index = index
        self.filename = filename
        self.url = url
        self.byteCount = byteCount
        self.frameCount = frameCount
        self.sampleRate = sampleRate
    }
}

public struct MeetingSessionArtifacts: Sendable, Equatable {
    public var sessionID: UUID
    public var rootExists: Bool
    public var manifestExists: Bool
    public var lockExists: Bool
    /// `segment-NNNN.wav`: passed validation before its rename, so its presence
    /// is proof of a valid segment.
    public var committedSegments: [MeetingSegmentFile]
    /// `segment-NNNN.partial`: the writer died mid-segment. Not committed audio.
    public var partialSegments: [MeetingSegmentFile]
    /// Quarantined artifacts (`.problem`), retained per TLK-032.
    public var problemArtifacts: [URL]
    /// Feeds with a finalized `tracks/<feed>.m4a`.
    public var finalizedTracks: Set<MeetingFeedRole>

    public init(sessionID: UUID,
                rootExists: Bool = false,
                manifestExists: Bool = false,
                lockExists: Bool = false,
                committedSegments: [MeetingSegmentFile] = [],
                partialSegments: [MeetingSegmentFile] = [],
                problemArtifacts: [URL] = [],
                finalizedTracks: Set<MeetingFeedRole> = []) {
        self.sessionID = sessionID
        self.rootExists = rootExists
        self.manifestExists = manifestExists
        self.lockExists = lockExists
        self.committedSegments = committedSegments
        self.partialSegments = partialSegments
        self.problemArtifacts = problemArtifacts
        self.finalizedTracks = finalizedTracks
    }

    public func committedSegments(for feed: MeetingFeedRole) -> [MeetingSegmentFile] {
        committedSegments.filter { $0.feed == feed }.sorted { $0.index < $1.index }
    }

    /// Read the session directory. Never throws: a session whose directory is
    /// half-gone still needs a reconciliation decision.
    public static func scan(layout: MeetingStorageLayout,
                            fileManager: FileManager = .default) -> MeetingSessionArtifacts {
        var artifacts = MeetingSessionArtifacts(sessionID: layout.sessionID)
        artifacts.rootExists = fileManager.fileExists(atPath: layout.root.path)
        artifacts.manifestExists = fileManager.fileExists(atPath: layout.manifestURL.path)
        artifacts.lockExists = fileManager.fileExists(atPath: layout.lockURL.path)

        for feed in MeetingFeedRole.allCases {
            let directory = layout.segmentsDirectory(for: feed)
            guard let entries = try? fileManager.contentsOfDirectory(atPath: directory.path) else { continue }
            for entry in entries.sorted() {
                let url = directory.appendingPathComponent(entry)
                if entry.hasSuffix(".problem") {
                    artifacts.problemArtifacts.append(url)
                    continue
                }
                guard entry.hasSuffix(".wav") || entry.hasSuffix(".partial"),
                      let index = segmentIndex(from: entry) else { continue }
                let info = try? MeetingWAVInspector.inspect(url)
                let file = MeetingSegmentFile(
                    feed: feed,
                    index: index,
                    filename: entry,
                    url: url,
                    byteCount: DurableFile.fileSize(of: url),
                    frameCount: info?.frameCount ?? 0,
                    sampleRate: info?.format.sampleRate ?? MeetingWAVFormat.canonical.sampleRate
                )
                if entry.hasSuffix(".wav") {
                    artifacts.committedSegments.append(file)
                } else {
                    artifacts.partialSegments.append(file)
                }
            }

            if fileManager.fileExists(atPath: layout.trackURL(for: feed).path) {
                artifacts.finalizedTracks.insert(feed)
            }
        }

        artifacts.committedSegments.sort { ($0.feed.rawValue, $0.index) < ($1.feed.rawValue, $1.index) }
        artifacts.partialSegments.sort { ($0.feed.rawValue, $0.index) < ($1.feed.rawValue, $1.index) }
        return artifacts
    }

    /// "segment-0007.wav" → 7
    public static func segmentIndex(from filename: String) -> Int? {
        let stem = (filename as NSString).deletingPathExtension
        guard stem.hasPrefix("segment-") else { return nil }
        return Int(stem.dropFirst("segment-".count))
    }
}
