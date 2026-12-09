//
//  TalkieMediaIndex.swift
//  TalkieKit
//
//  Cached, off-main presentation metadata for TalkieObject media.
//

import Foundation

/// One decoded and resolved view of a TalkieObject's media metadata.
///
/// The raw JSON and filesystem are deliberately absent from row rendering:
/// callers ask `TalkieMediaIndex` for this value before publishing rows.
public struct TalkieObjectMediaSnapshot: Sendable {
    public let assets: TalkieObjectAssets?
    public let metadata: RecordingMetadata?
    public let primaryMedia: CaptureMediaAsset?
    public let primaryAttachment: RecordingAttachment?
    public let primaryDraggableFileURL: URL?

    public init(
        assets: TalkieObjectAssets?,
        metadata: RecordingMetadata?,
        primaryMedia: CaptureMediaAsset?,
        primaryAttachment: RecordingAttachment?,
        primaryDraggableFileURL: URL?
    ) {
        self.assets = assets
        self.metadata = metadata
        self.primaryMedia = primaryMedia
        self.primaryAttachment = primaryAttachment
        self.primaryDraggableFileURL = primaryDraggableFileURL
    }
}

/// Stable inputs for the main Library's lazy list and no-selection digest.
///
/// Grouping and latest-day selection run on `TalkieMediaIndex`'s actor rather
/// than while SwiftUI evaluates `body`. The contained media snapshots are the
/// same cached values used by rows and highlight cards.
public struct TalkieLibraryPresentationSnapshot: Sendable {
    public let mediaSnapshots: [UUID: TalkieObjectMediaSnapshot]
    public let groups: [LibraryDateBucket.Group]
    public let latestDay: Date?
    public let latestDayItems: [TalkieObject]
    /// Item counts for the seven days ending on `latestDay`, oldest first,
    /// each row 24 hours long. Drives the overview's activity grid.
    public let weekActivity: [TalkieDayActivity]

    public static let empty = TalkieLibraryPresentationSnapshot(
        mediaSnapshots: [:],
        groups: [],
        latestDay: nil,
        latestDayItems: [],
        weekActivity: []
    )

    public init(
        mediaSnapshots: [UUID: TalkieObjectMediaSnapshot],
        groups: [LibraryDateBucket.Group],
        latestDay: Date?,
        latestDayItems: [TalkieObject],
        weekActivity: [TalkieDayActivity] = []
    ) {
        self.mediaSnapshots = mediaSnapshots
        self.groups = groups
        self.latestDay = latestDay
        self.latestDayItems = latestDayItems
        self.weekActivity = weekActivity
    }
}

/// One day of the activity grid: its start and an item count per hour.
public struct TalkieDayActivity: Sendable, Equatable {
    public let day: Date
    public let hours: [Int]

    public init(day: Date, hours: [Int]) {
        self.day = day
        self.hours = hours
    }

    /// The seven days ending on `lastDay`, oldest first.
    public static func week(ending lastDay: Date, dates: [Date], calendar: Calendar = .current) -> [TalkieDayActivity] {
        let end = calendar.startOfDay(for: lastDay)
        let days = (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: end) }
        guard let first = days.first,
              let limit = calendar.date(byAdding: .day, value: 1, to: end) else { return [] }
        var counts = Array(repeating: Array(repeating: 0, count: 24), count: days.count)
        for date in dates where date >= first && date < limit {
            guard let row = days.firstIndex(of: calendar.startOfDay(for: date)) else { continue }
            counts[row][calendar.component(.hour, from: date)] += 1
        }
        return zip(days, counts).map { TalkieDayActivity(day: $0, hours: $1) }
    }
}

/// Lightweight directory entry used by Home's recent-capture cache.
public struct ScreenshotFileSnapshot: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let date: Date
    public let dimensions: String?

    public init(url: URL, date: Date, dimensions: String?) {
        self.url = url
        self.date = date
        self.dimensions = dimensions
    }
}

/// Serializes asset decoding and media resolution away from the main actor.
///
/// Object entries invalidate automatically when either JSON blob changes.
/// Filesystem-only changes are intentionally explicit: call with
/// `refreshFileSystem: true`, or invalidate the corresponding object. This
/// avoids repeated `fileExists` searches on every SwiftUI body evaluation
/// while still giving sync/import and app-activation paths a correctness hook.
public actor TalkieMediaIndex {
    public static let shared = TalkieMediaIndex()

    private struct ObjectSignature: Equatable {
        let assetsJSON: String?
        let metadataJSON: String?
    }

    private struct ObjectEntry {
        let signature: ObjectSignature
        let snapshot: TalkieObjectMediaSnapshot
    }

    struct Diagnostics: Equatable, Sendable {
        var assetDecodeCount = 0
        var metadataDecodeCount = 0
        var mediaProbeCount = 0
        var directoryScanCount = 0
    }

    private var objectEntries: [UUID: ObjectEntry] = [:]
    private var screenshotDirectories: [URL: [ScreenshotFileSnapshot]] = [:]
    private var indexDiagnostics = Diagnostics()

    public init() {}

    /// Build all stable, media-aware inputs consumed by the main Library.
    /// This removes collection grouping, sorting, JSON decoding, and media
    /// filesystem probes from SwiftUI body evaluation.
    /// `activityDates` are the creation times behind the week grid. The
    /// list is paged, so callers pass the full week from the database;
    /// without them the grid counts only the loaded objects.
    public func libraryPresentation(
        for objects: [TalkieObject],
        activityDates: [Date]? = nil,
        refreshFileSystem: Bool = false
    ) -> TalkieLibraryPresentationSnapshot {
        let mediaSnapshots = objectSnapshots(
            for: objects,
            refreshFileSystem: refreshFileSystem
        )
        let calendar = Calendar.current
        let latestDay = objects.lazy
            .map { calendar.startOfDay(for: $0.createdAt) }
            .max()
        let latestDayItems: [TalkieObject]
        if let latestDay {
            latestDayItems = objects
                .filter { calendar.isDate($0.createdAt, inSameDayAs: latestDay) }
                .sorted { $0.createdAt < $1.createdAt }
        } else {
            latestDayItems = []
        }

        return TalkieLibraryPresentationSnapshot(
            mediaSnapshots: mediaSnapshots,
            groups: LibraryDateBucket.grouped(objects),
            latestDay: latestDay,
            latestDayItems: latestDayItems,
            weekActivity: latestDay.map {
                TalkieDayActivity.week(
                    ending: $0,
                    dates: activityDates ?? objects.map(\.createdAt),
                    calendar: calendar
                )
            } ?? []
        )
    }

    /// Return snapshots for `objects`, reusing decoded JSON and resolved paths
    /// while the object's JSON signature is unchanged.
    public func objectSnapshots(
        for objects: [TalkieObject],
        refreshFileSystem: Bool = false
    ) -> [UUID: TalkieObjectMediaSnapshot] {
        var result: [UUID: TalkieObjectMediaSnapshot] = [:]
        result.reserveCapacity(objects.count)

        for object in objects {
            let signature = ObjectSignature(
                assetsJSON: object.assetsJSON,
                metadataJSON: object.metadataJSON
            )

            if !refreshFileSystem,
               let entry = objectEntries[object.id],
               entry.signature == signature {
                result[object.id] = entry.snapshot
                continue
            }

            let existing = objectEntries[object.id]
            let signatureIsUnchanged = existing?.signature == signature
            let assets: TalkieObjectAssets?
            let metadata: RecordingMetadata?

            if signatureIsUnchanged, let existing {
                assets = existing.snapshot.assets
                metadata = existing.snapshot.metadata
            } else {
                assets = TalkieObjectAssets.from(json: object.assetsJSON)
                metadata = RecordingMetadata.from(json: object.metadataJSON)
                if object.assetsJSON != nil { indexDiagnostics.assetDecodeCount += 1 }
                if object.metadataJSON != nil { indexDiagnostics.metadataDecodeCount += 1 }
            }

            let primaryMedia = CaptureMediaFileResolver.primaryMedia(in: assets)
            let attachments = assets?.attachments ?? []
            let primaryAttachment = attachments.first
            let draggableURL = primaryMedia?.url ?? attachments.lazy
                .compactMap { CaptureMediaFileResolver.attachmentURL(filename: $0.filename) }
                .first
            indexDiagnostics.mediaProbeCount += 1

            let snapshot = TalkieObjectMediaSnapshot(
                assets: assets,
                metadata: metadata,
                primaryMedia: primaryMedia,
                primaryAttachment: primaryAttachment,
                primaryDraggableFileURL: draggableURL
            )
            objectEntries[object.id] = ObjectEntry(signature: signature, snapshot: snapshot)
            result[object.id] = snapshot
        }

        return result
    }

    public func invalidateObject(id: UUID) {
        objectEntries.removeValue(forKey: id)
    }

    public func invalidateObjects() {
        objectEntries.removeAll(keepingCapacity: true)
    }

    /// Enumerate standalone PNG captures once, then return the cached snapshot
    /// until a caller explicitly refreshes or invalidates the directory.
    public func screenshotFiles(
        in directory: URL,
        refreshFileSystem: Bool = false
    ) -> [ScreenshotFileSnapshot] {
        let directory = directory.standardizedFileURL
        if !refreshFileSystem, let cached = screenshotDirectories[directory] {
            return cached
        }

        indexDiagnostics.directoryScanCount += 1
        let keys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .creationDateKey,
            .isRegularFileKey,
        ]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        )) ?? []

        let snapshot = files.compactMap { url -> ScreenshotFileSnapshot? in
            guard url.pathExtension.localizedCaseInsensitiveCompare("png") == .orderedSame else {
                return nil
            }
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile != false else {
                return nil
            }
            return ScreenshotFileSnapshot(
                url: url,
                date: values.contentModificationDate ?? values.creationDate ?? .distantPast,
                dimensions: Self.dimensions(from: url)
            )
        }
        .sorted {
            if $0.date == $1.date { return $0.url.path < $1.url.path }
            return $0.date > $1.date
        }

        screenshotDirectories[directory] = snapshot
        return snapshot
    }

    public func invalidateScreenshotDirectory(_ directory: URL) {
        screenshotDirectories.removeValue(forKey: directory.standardizedFileURL)
    }

    public func invalidateAll() {
        objectEntries.removeAll(keepingCapacity: true)
        screenshotDirectories.removeAll(keepingCapacity: true)
    }

    func diagnostics() -> Diagnostics {
        indexDiagnostics
    }

    private static func dimensions(from url: URL) -> String? {
        let stem = url.deletingPathExtension().lastPathComponent
        let dimensionPart = stem.components(separatedBy: " - ").first { part in
            let pieces = part.split(separator: "x")
            guard pieces.count == 2 else { return false }
            return pieces.allSatisfy { piece in
                !piece.isEmpty && piece.allSatisfy(\.isNumber)
            }
        }
        return dimensionPart?.replacing("x", with: "×")
    }
}
