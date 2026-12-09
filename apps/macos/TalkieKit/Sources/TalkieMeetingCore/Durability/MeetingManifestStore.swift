// TLK-039 (Durability ladder, layer 1): manifest persistence.
//
// The manifest is capture's source of truth, so it is rewritten through the
// same synced-temp-file-and-rename protocol as a segment: a reader either sees
// the previous manifest whole or the new one whole, never a half-written file.
//
// Decoding is deliberately tolerant. A manifest is the only record that a
// meeting happened; a single unknown enum raw value written by a newer build,
// or one malformed event, must never take the whole recording down with it.
// `MeetingManifest` is a contract file and cannot carry custom Codable, so the
// repair happens here, on the JSON, before decoding.

import Foundation

private let log = Log(.audio)

public enum MeetingManifestStoreError: Error, CustomStringConvertible {
    case notJSONObject(URL)
    case missingSessionID(URL)
    case undecodable(URL, reason: String)

    public var description: String {
        switch self {
        case .notJSONObject(let url): return "\(url.lastPathComponent) is not a JSON object"
        case .missingSessionID(let url): return "\(url.lastPathComponent) has no usable sessionID"
        case .undecodable(let url, let reason): return "\(url.lastPathComponent) could not be decoded: \(reason)"
        }
    }
}

/// A load that succeeded, with whatever had to be repaired to get there.
public struct MeetingManifestLoad: Sendable {
    public var manifest: MeetingManifest
    /// Human-readable repairs. Non-empty means the on-disk manifest was written
    /// by a different schema or was partially damaged.
    public var repairs: [String]
    public var wasRepaired: Bool { !repairs.isEmpty }
}

public struct MeetingManifestStore: Sendable {
    public let manifestURL: URL

    public init(layout: MeetingStorageLayout) {
        self.manifestURL = layout.manifestURL
    }

    public init(manifestURL: URL) {
        self.manifestURL = manifestURL
    }

    public var exists: Bool {
        FileManager.default.fileExists(atPath: manifestURL.path)
    }

    // MARK: - Save

    /// Write atomically and durably. Called after every committed segment.
    public func save(_ manifest: MeetingManifest) throws {
        var updated = manifest
        updated.updatedAt = Date()
        let data = try Self.encoder.encode(updated)
        try FileManager.default.createDirectory(at: manifestURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try DurableFile.writeAtomicSynced(data, to: manifestURL)
    }

    // MARK: - Load

    /// Nil when no manifest exists. Throws only when the file exists but holds
    /// nothing recoverable.
    public func load() throws -> MeetingManifest? {
        try loadDiagnostic()?.manifest
    }

    public func loadDiagnostic() throws -> MeetingManifestLoad? {
        guard exists else { return nil }
        let data = try Data(contentsOf: manifestURL)
        return try Self.decodeTolerantly(data, sourceURL: manifestURL,
                                         fallbackDate: fileModificationDate())
    }

    private func fileModificationDate() -> Date {
        let attributes = try? FileManager.default.attributesOfItem(atPath: manifestURL.path)
        return (attributes?[.modificationDate] as? Date) ?? Date()
    }

    // MARK: - Coding

    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }()

    /// Accepts ISO-8601 strings (what we write) and raw numbers (what an older
    /// or foreign encoder might have written) so a strategy change never
    /// orphans a manifest.
    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                if let date = iso8601WithFraction.date(from: text) { return date }
                if let date = iso8601Plain.date(from: text) { return date }
                throw DecodingError.dataCorruptedError(in: container,
                                                       debugDescription: "unrecognized date \(text)")
            }
            let seconds = try container.decode(Double.self)
            // Values below the 2001 reference epoch are Unix seconds.
            return seconds > 978_307_200
                ? Date(timeIntervalSince1970: seconds)
                : Date(timeIntervalSinceReferenceDate: seconds)
        }
        return decoder
    }()

    private static let iso8601WithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso8601Plain = ISO8601DateFormatter()

    // MARK: - Tolerant decode

    /// Repair-then-decode. Unknown top-level keys are ignored by `Codable`;
    /// unknown enum raw values and missing required keys are handled here.
    public static func decodeTolerantly(_ data: Data, sourceURL: URL,
                                        fallbackDate: Date = Date()) throws -> MeetingManifestLoad {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              var root = object as? [String: Any] else {
            throw MeetingManifestStoreError.notJSONObject(sourceURL)
        }
        var repairs: [String] = []

        // sessionID is the shared identity across every store; without it the
        // manifest cannot be reconciled with anything.
        guard let sessionText = root["sessionID"] as? String, UUID(uuidString: sessionText) != nil else {
            throw MeetingManifestStoreError.missingSessionID(sourceURL)
        }

        if let version = root["schemaVersion"] as? Int {
            if version > MeetingManifest.currentSchemaVersion {
                repairs.append("manifest written by a newer schema (v\(version))")
            }
        } else {
            root["schemaVersion"] = MeetingManifest.currentSchemaVersion
            repairs.append("schemaVersion defaulted")
        }

        if let state = root["state"] as? String, MeetingSessionState(rawValue: state) != nil {
            // fine
        } else {
            // An unrecognized state means "we don't know how far this got".
            // `.finalizing` is the conservative answer: the recovery sweep
            // finalizes whatever segments committed instead of discarding them.
            root["state"] = MeetingSessionState.finalizing.rawValue
            repairs.append("unknown session state coerced to finalizing")
        }

        // This is optional and backward compatible, but a future phase must
        // fail closed instead of making the whole recoverable manifest
        // undecodable or accidentally earning a long stop allowance.
        if let phase = root["finalizationPhase"],
           MeetingFinalizationPhase(rawValue: phase as? String ?? "") == nil {
            root["finalizationPhase"] = nil
            repairs.append("unknown finalizationPhase dropped")
        }

        let fallbackDateText = iso8601WithFraction.string(from: fallbackDate)
        for key in ["createdAt", "updatedAt"] where root[key] == nil {
            root[key] = fallbackDateText
            repairs.append("\(key) defaulted to the manifest file's timestamp")
        }
        if (root["epochHostSeconds"] as? Double) == nil {
            root["epochHostSeconds"] = 0
            repairs.append("epochHostSeconds defaulted")
        }

        // `captureOutcome` is optional, so an absent key is already fine — but
        // a raw value a newer build invented would throw the whole manifest
        // away. Unknown means "we don't know how it ended", not "unreadable".
        if let outcome = root["captureOutcome"], MeetingCaptureOutcome(rawValue: outcome as? String ?? "") == nil {
            root["captureOutcome"] = nil
            repairs.append("unknown captureOutcome dropped")
        }

        // `scopeKind` is newer than the rest of the feed config and optional, so
        // an unknown raw value written by a newer build must cost the scope, not
        // the whole feed entry — the element filter below would otherwise drop
        // the feed and take its bundle IDs with it.
        if var feeds = root["feeds"] as? [Any] {
            var dropped = 0
            for index in feeds.indices {
                guard var feed = feeds[index] as? [String: Any],
                      let raw = feed["scopeKind"],
                      MeetingTapScopeKind(rawValue: raw as? String ?? "") == nil else { continue }
                feed["scopeKind"] = nil
                feeds[index] = feed
                dropped += 1
            }
            if dropped > 0 {
                root["feeds"] = feeds
                repairs.append("dropped \(dropped) unknown feed scopeKind values")
            }
        }

        // Every array is filtered element-by-element: one bad element (unknown
        // feed role, unknown event kind, missing field) is dropped, the rest of
        // the recording survives.
        root["feeds"] = filter(root["feeds"], as: MeetingFeedConfig.self, key: "feeds", repairs: &repairs)
        root["clockRuns"] = filter(root["clockRuns"], as: MeetingClockRun.self, key: "clockRuns", repairs: &repairs)
        root["segments"] = filter(root["segments"], as: MeetingCommittedSegment.self, key: "segments", repairs: &repairs)
        root["pauses"] = filter(root["pauses"], as: MeetingPauseRange.self, key: "pauses", repairs: &repairs)
        root["events"] = filter(root["events"], as: MeetingFeedEvent.self, key: "events", repairs: &repairs)
        if let notes = root["userNotes"], !(notes is NSNull) {
            root["userNotes"] = filter(notes, as: MeetingUserNote.self, key: "userNotes", repairs: &repairs)
        }

        do {
            let repaired = try JSONSerialization.data(withJSONObject: root)
            let manifest = try decoder.decode(MeetingManifest.self, from: repaired)
            if !repairs.isEmpty {
                log.warning("Repaired meeting manifest on load",
                            detail: "\(sourceURL.lastPathComponent): \(repairs.joined(separator: "; "))")
            }
            return MeetingManifestLoad(manifest: manifest, repairs: repairs)
        } catch {
            throw MeetingManifestStoreError.undecodable(sourceURL, reason: "\(error)")
        }
    }

    /// The contract structs use synthesized `Codable`, so a key a newer or older
    /// build omitted would throw. Backfilling the non-optional keys with their
    /// zero values is the `decodeIfPresent` behaviour the contract cannot declare.
    private static let elementDefaults: [String: [String: Any]] = [
        "feeds": ["enabled": true, "tappedBundleIDs": [String]()],
        "clockRuns": ["deviceName": "", "sampleRate": 0, "channelCount": 1,
                      "firstHostSeconds": 0, "firstSampleTime": 0,
                      "lastHostSeconds": 0, "lastSampleTime": 0],
        "segments": ["frameCount": 0, "byteCount": 0, "clockRunID": 0,
                     "firstHostSeconds": 0, "lastHostSeconds": 0],
        "pauses": [:],
        "events": ["atHostSeconds": 0, "detail": ""],
    ]

    private static func filter<T: Decodable>(_ value: Any?, as type: T.Type, key: String,
                                             repairs: inout [String]) -> [Any] {
        guard let elements = value as? [Any] else {
            if value != nil { repairs.append("\(key) was not an array; dropped") }
            return []
        }
        let defaults = elementDefaults[key] ?? [:]
        var kept: [Any] = []
        var dropped = 0
        var backfilled = 0
        for element in elements {
            var candidate = element
            if var object = element as? [String: Any] {
                var didBackfill = false
                for (defaultKey, defaultValue) in defaults where object[defaultKey] == nil {
                    object[defaultKey] = defaultValue
                    didBackfill = true
                }
                if didBackfill { backfilled += 1 }
                candidate = object
            }
            guard JSONSerialization.isValidJSONObject([candidate]),
                  let elementData = try? JSONSerialization.data(withJSONObject: candidate),
                  (try? decoder.decode(type, from: elementData)) != nil else {
                dropped += 1
                continue
            }
            kept.append(candidate)
        }
        if backfilled > 0 { repairs.append("backfilled defaults on \(backfilled) \(key) entries") }
        if dropped > 0 { repairs.append("dropped \(dropped) unreadable \(key) entries") }
        return kept
    }
}
