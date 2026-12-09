//
//  PlaceStore.swift
//  TalkieAgent
//
//  Durable index of the places the user dictates into. Folds dictations in
//  incrementally from a watermark, so the index outlives dictation pruning
//  and a refresh costs only what landed since the last one.
//

import Foundation
import TalkieKit

private let logger = Log(.database)

/// What the store persists: the places plus how far into the dictation
/// history they have been folded.
struct PlaceLedger: Codable, Sendable {
    static let currentVersion = 3

    var version = PlaceLedger.currentVersion
    var places: [String: Place] = [:]
    /// createdAt of the newest dictation folded in.
    var watermark: Date?
    /// Dictations at exactly `watermark` already folded in; the next read is
    /// inclusive of the boundary.
    var watermarkIDs: Set<UUID> = []
    /// Places the user asked to forget; later dictations there are dropped.
    var forgotten: Set<String> = []
}

struct PlacePage: Sendable {
    let places: [Place]
    let index: Int
    let pageCount: Int
    let total: Int
}

struct PlaceAppSummary: Identifiable, Hashable, Sendable {
    var id: String { bundleID }
    let bundleID: String
    let appName: String
    let placeCount: Int
}

@MainActor
@Observable
final class PlaceStore {
    static let shared = PlaceStore()

    /// Upper bound on remembered places; the least recently used fall off.
    static let capacity = 2000
    private static let batchSize = 1000

    /// All places, most recently used first.
    private(set) var places: [Place] = []
    private(set) var isIngesting = false

    @ObservationIgnored private var ledger: PlaceLedger
    @ObservationIgnored private var needsAnotherPass = false
    @ObservationIgnored private let fileURL: URL

    init(fileURL: URL = PlaceStore.defaultFileURL) {
        self.fileURL = fileURL
        self.ledger = Self.load(from: fileURL)
        self.places = Self.sorted(ledger.places)
    }

    nonisolated static var defaultFileURL: URL {
        TalkieEnvironment.current.appSupportDirectory
            .appending(path: "Places", directoryHint: .isDirectory)
            .appending(path: "places.json")
    }

    // MARK: - Queries

    /// Places used since `date`, most recent first.
    func recent(since date: Date, limit: Int = 12) -> [Place] {
        Array(places.lazy.filter { $0.lastSeenAt >= date }.prefix(limit))
    }

    /// One page of places, optionally narrowed to one app.
    func page(_ index: Int, size: Int, bundleID: String? = nil, offset: Int = 0) -> PlacePage {
        let pool = bundleID.map { id in places.filter { $0.bundleID == id } } ?? places
        let remaining = Array(pool.dropFirst(offset))
        let pageCount = max(1, Int((Double(remaining.count) / Double(max(size, 1))).rounded(.up)))
        let clamped = min(max(index, 0), pageCount - 1)
        let slice = remaining.dropFirst(clamped * size).prefix(size)
        return PlacePage(places: Array(slice), index: clamped, pageCount: pageCount, total: remaining.count)
    }

    /// Apps with at least one place, busiest first.
    var apps: [PlaceAppSummary] {
        var counts: [String: (name: String, count: Int)] = [:]
        for place in places {
            counts[place.bundleID, default: (place.appName, 0)].count += 1
        }
        return counts
            .map { PlaceAppSummary(bundleID: $0.key, appName: $0.value.name, placeCount: $0.value.count) }
            .sorted { ($0.placeCount, $1.appName) > ($1.placeCount, $0.appName) }
    }

    // MARK: - Mutations

    /// Remove a place and stop tracking it.
    func forget(_ place: Place) {
        ledger.places.removeValue(forKey: place.id)
        ledger.forgotten.insert(place.id)
        let id = place.id
        Task.detached(priority: .utility) { PlaceShots.remove(placeIDs: [id]) }
        places = Self.sorted(ledger.places)
        let snapshot = ledger
        let url = fileURL
        Task.detached(priority: .utility) { Self.save(snapshot, to: url) }
    }

    /// Fold in every dictation stored since the last pass. Cheap to call
    /// often: concurrent calls coalesce into one follow-up pass.
    func ingestNew() {
        guard !isIngesting else {
            needsAnotherPass = true
            return
        }
        isIngesting = true
        let snapshot = ledger
        let url = fileURL
        Task.detached(priority: .utility) {
            let started = Date()
            let (updated, folded) = Self.fold(snapshot)
            if folded > 0 {
                Self.save(updated, to: url)
            }
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
            await MainActor.run {
                self.finishIngest(updated, folded: folded, elapsedMs: elapsedMs)
            }
        }
    }

    private func finishIngest(_ updated: PlaceLedger, folded: Int, elapsedMs: Int) {
        // A forget that landed mid-pass must win over the pass's snapshot.
        var merged = updated
        merged.forgotten.formUnion(ledger.forgotten)
        for id in merged.forgotten { merged.places.removeValue(forKey: id) }
        let claimed = claimShots(into: &merged, previous: ledger)
        ledger = merged
        if claimed {
            let snapshot = ledger
            let url = fileURL
            Task.detached(priority: .utility) { Self.save(snapshot, to: url) }
        }
        if folded > 0 || claimed {
            places = Self.sorted(ledger.places)
            logger.info("Places: folded \(folded) dictations in \(elapsedMs)ms, \(self.places.count) places")
        }
        isIngesting = false
        if needsAnotherPass {
            needsAnotherPass = false
            ingestNew()
        }
    }

    /// Places that just took a live dictation pick up the window it started
    /// in (and its screenshot). Backfilled history has none to pick up.
    private func claimShots(into ledger: inout PlaceLedger, previous: PlaceLedger) -> Bool {
        var claimed = false
        for (id, place) in ledger.places where place.lastRecordingID != previous.places[id]?.lastRecordingID {
            guard let shot = PlaceShots.shared.claim(bundleID: place.bundleID, at: place.lastSeenAt, placeID: id) else { continue }
            ledger.places[id]?.windowID = shot.windowID
            if let shotAt = shot.shotAt { ledger.places[id]?.shotAt = shotAt }
            claimed = true
        }
        return claimed
    }

    // MARK: - Folding (off the main actor)

    nonisolated static func fold(_ start: PlaceLedger) -> (PlaceLedger, Int) {
        var ledger = start
        var folded = 0
        while true {
            let batch = UnifiedDatabase.dictations(since: ledger.watermark, limit: batchSize)
            let fresh = batch.filter { !ledger.watermarkIDs.contains($0.id) }
            for recording in fresh {
                fold(recording, into: &ledger)
                folded += 1
            }
            guard let last = batch.last else { break }
            if last.createdAt != ledger.watermark {
                ledger.watermark = last.createdAt
                ledger.watermarkIDs = []
            }
            for recording in batch where recording.createdAt == last.createdAt {
                ledger.watermarkIDs.insert(recording.id)
            }
            // A short batch is the end of history; a full batch that added
            // nothing means one timestamp holds more rows than a batch.
            if batch.count < batchSize || fresh.isEmpty { break }
        }
        if folded > 0 {
            trim(&ledger)
        }
        return (ledger, folded)
    }

    nonisolated static func fold(_ recording: LiveRecording, into ledger: inout PlaceLedger) {
        guard let sighting = PlaceResolver.resolve(signal(from: recording)),
              !ledger.forgotten.contains(sighting.id) else { return }
        if ledger.places[sighting.id] != nil {
            ledger.places[sighting.id]?.absorb(sighting)
        } else {
            ledger.places[sighting.id] = Place(sighting)
        }
    }

    /// Read the place-relevant context out of a recording's metadata JSON.
    nonisolated static func signal(from recording: LiveRecording) -> PlaceSignal {
        var signal = PlaceSignal(text: recording.text, at: recording.createdAt, recordingID: recording.id)
        guard let json = recording.metadataJSON,
              let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return signal
        }
        if let app = dict["app"] as? [String: Any] {
            signal.bundleID = app["bundleId"] as? String
            signal.appName = app["name"] as? String
            signal.windowTitle = app["windowTitle"] as? String
        }
        if let context = dict["context"] as? [String: Any] {
            signal.browserURL = context["browserURL"] as? String
            signal.documentURL = context["documentURL"] as? String
            signal.terminalWorkingDir = context["terminalWorkingDir"] as? String
        }
        return signal
    }

    nonisolated private static func trim(_ ledger: inout PlaceLedger) {
        guard ledger.places.count > capacity else { return }
        let ordered = sorted(ledger.places)
        let keep = ordered.prefix(capacity)
        PlaceShots.remove(placeIDs: ordered.dropFirst(capacity).filter { $0.shotAt != nil }.map(\.id))
        ledger.places = Dictionary(uniqueKeysWithValues: keep.map { ($0.id, $0) })
    }

    nonisolated private static func sorted(_ places: [String: Place]) -> [Place] {
        places.values.sorted { ($0.lastSeenAt, $0.id) > ($1.lastSeenAt, $1.id) }
    }

    // MARK: - Persistence

    nonisolated private static func load(from url: URL) -> PlaceLedger {
        guard let data = try? Data(contentsOf: url) else { return PlaceLedger() }
        do {
            let ledger = try JSONDecoder().decode(PlaceLedger.self, from: data)
            // A version bump means the resolver changed; rebuild from history.
            guard ledger.version == PlaceLedger.currentVersion else {
                logger.info("Places: ledger v\(ledger.version) is stale, rebuilding")
                return PlaceLedger(forgotten: ledger.forgotten)
            }
            return ledger
        } catch {
            logger.error("Places: failed to read \(url.path): \(error.localizedDescription)")
            return PlaceLedger()
        }
    }

    nonisolated private static func save(_ ledger: PlaceLedger, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(ledger)
            try data.write(to: url, options: .atomic)
        } catch {
            logger.error("Places: failed to write \(url.path): \(error.localizedDescription)")
        }
    }
}
