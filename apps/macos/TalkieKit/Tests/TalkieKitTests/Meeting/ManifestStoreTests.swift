import Foundation
import XCTest
@testable import TalkieKit

/// TLK-039 Lane A: the manifest is the only record that a meeting happened, so
/// saving is atomic and loading is tolerant.
final class MeetingManifestStoreTests: XCTestCase {

    private func writeRaw(_ object: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
        try data.write(to: url)
    }

    private func baseJSON(sessionID: UUID) -> [String: Any] {
        [
            "schemaVersion": 1,
            "sessionID": sessionID.uuidString,
            "state": "recording",
            "createdAt": "2026-08-23T10:00:00Z",
            "updatedAt": "2026-08-23T10:05:00Z",
            "epochHostSeconds": 1234.5,
            "feeds": [
                ["feed": "mic", "enabled": true, "tappedBundleIDs": [String]()],
                ["feed": "system", "enabled": true, "tappedBundleIDs": ["com.google.Chrome"]],
            ],
            "clockRuns": [[
                "id": 1, "feed": "mic", "deviceName": "Yeti", "sampleRate": 48_000,
                "channelCount": 1, "firstHostSeconds": 1234.5, "firstSampleTime": 0,
                "lastHostSeconds": 1264.5, "lastSampleTime": 1_440_000,
            ]],
            "segments": [[
                "feed": "mic", "index": 0, "filename": "segment-0000.wav",
                "frameCount": 480_000, "byteCount": 960_044, "clockRunID": 1,
                "firstHostSeconds": 1234.5, "lastHostSeconds": 1264.5,
            ]],
            "pauses": [["start": 10.0, "end": 12.0]],
            "events": [["kind": "feedLost", "feed": "system", "atHostSeconds": 20.0, "detail": "tap died"]],
        ]
    }

    // MARK: - Round trip

    func testSaveAndLoadRoundTrip() throws {
        let scratch = MeetingScratch()
        let store = MeetingManifestStore(layout: scratch.layout)
        XCTAssertNil(try store.load())

        var manifest = makeMeetingTestManifest(sessionID: scratch.sessionID)
        manifest.clockRuns = [MeetingClockRun(id: 1, feed: .localMic, deviceName: "Yeti", deviceUID: "yeti",
                                              sampleRate: 48_000, channelCount: 1,
                                              firstHostSeconds: 100, firstSampleTime: 0,
                                              lastHostSeconds: 130, lastSampleTime: 1_440_000)]
        manifest.segments = [MeetingCommittedSegment(feed: .localMic, index: 0, filename: "segment-0000.wav",
                                                     frameCount: 480_000, byteCount: 960_044, clockRunID: 1,
                                                     firstHostSeconds: 100, lastHostSeconds: 130)]
        manifest.pauses = [MeetingPauseRange(start: 5, end: 8)]
        manifest.events = [MeetingFeedEvent(kind: .tapRebound, feed: .remoteMix,
                                            atHostSeconds: 12, detail: "chrome restarted")]
        manifest.title = "Standup"
        manifest.sourceApp = "com.google.Chrome"

        try store.save(manifest)
        let loaded = try XCTUnwrap(try store.loadDiagnostic())

        XCTAssertFalse(loaded.wasRepaired, "a manifest we wrote must load without repair: \(loaded.repairs)")
        XCTAssertEqual(loaded.manifest.sessionID, scratch.sessionID)
        XCTAssertEqual(loaded.manifest.state, .recording)
        XCTAssertEqual(loaded.manifest.segments, manifest.segments)
        XCTAssertEqual(loaded.manifest.clockRuns, manifest.clockRuns)
        XCTAssertEqual(loaded.manifest.pauses, manifest.pauses)
        XCTAssertEqual(loaded.manifest.events, manifest.events)
        XCTAssertEqual(loaded.manifest.title, "Standup")
        XCTAssertEqual(loaded.manifest.epochHostSeconds, 100)
    }

    func testSaveLeavesNoTemporaryFilesBehind() throws {
        let scratch = MeetingScratch()
        let store = MeetingManifestStore(layout: scratch.layout)
        let manifest = makeMeetingTestManifest(sessionID: scratch.sessionID)

        for _ in 0..<5 { try store.save(manifest) }

        let entries = scratch.contents(of: scratch.layout.root)
        XCTAssertEqual(entries, ["manifest.json"],
                       "the synced-temp-and-rename protocol must not leak temp files")
        XCTAssertNotNil(try store.load())
    }

    func testRepeatedSavesAlwaysLeaveADecodableManifest() throws {
        let scratch = MeetingScratch()
        let store = MeetingManifestStore(layout: scratch.layout)
        var manifest = makeMeetingTestManifest(sessionID: scratch.sessionID)

        for index in 0..<20 {
            manifest.segments.append(MeetingCommittedSegment(
                feed: .localMic, index: index, filename: String(format: "segment-%04d.wav", index),
                frameCount: 480_000, byteCount: 960_044, clockRunID: 1,
                firstHostSeconds: Double(index) * 30, lastHostSeconds: Double(index + 1) * 30))
            try store.save(manifest)
            let reloaded = try XCTUnwrap(try store.load())
            XCTAssertEqual(reloaded.segments.count, index + 1)
        }
    }

    // MARK: - Tolerant decode

    func testUnknownEnumRawValuesDoNotDiscardTheManifest() throws {
        let scratch = MeetingScratch()
        var json = baseJSON(sessionID: scratch.sessionID)
        json["state"] = "hibernating"
        var feeds = json["feeds"] as! [[String: Any]]
        feeds.append(["feed": "hologram", "enabled": true, "tappedBundleIDs": [String]()])
        json["feeds"] = feeds
        var segments = json["segments"] as! [[String: Any]]
        segments.append(["feed": "hologram", "index": 1, "filename": "segment-0001.wav",
                         "frameCount": 1, "byteCount": 1, "clockRunID": 1,
                         "firstHostSeconds": 0, "lastHostSeconds": 1])
        json["segments"] = segments
        var events = json["events"] as! [[String: Any]]
        events.append(["kind": "quantumFlux", "feed": "mic", "atHostSeconds": 1.0, "detail": "?"])
        json["events"] = events
        try writeRaw(json, to: scratch.layout.manifestURL)

        let loaded = try XCTUnwrap(try MeetingManifestStore(layout: scratch.layout).loadDiagnostic())

        XCTAssertEqual(loaded.manifest.sessionID, scratch.sessionID)
        XCTAssertEqual(loaded.manifest.state, .finalizing, "an unknown state must be recovered, not discarded")
        XCTAssertEqual(loaded.manifest.feeds.count, 2, "only the unreadable feed is dropped")
        XCTAssertEqual(loaded.manifest.segments.count, 1)
        XCTAssertEqual(loaded.manifest.segments.first?.filename, "segment-0000.wav")
        XCTAssertEqual(loaded.manifest.events.count, 1)
        XCTAssertTrue(loaded.wasRepaired)
    }

    func testUnknownKeysAreIgnored() throws {
        let scratch = MeetingScratch()
        var json = baseJSON(sessionID: scratch.sessionID)
        json["futureBranch"] = ["mode": "hybrid", "weights": [1, 2, 3]]
        var segments = json["segments"] as! [[String: Any]]
        segments[0]["futurePerSegmentField"] = "whatever"
        json["segments"] = segments
        try writeRaw(json, to: scratch.layout.manifestURL)

        let loaded = try XCTUnwrap(try MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(loaded.segments.count, 1)
        XCTAssertEqual(loaded.feeds.count, 2)
    }

    func testMissingRequiredKeysAreBackfilledRatherThanDroppingTheEntry() throws {
        let scratch = MeetingScratch()
        var json = baseJSON(sessionID: scratch.sessionID)
        json.removeValue(forKey: "schemaVersion")
        json.removeValue(forKey: "epochHostSeconds")
        json.removeValue(forKey: "createdAt")
        // A feed written before `tappedBundleIDs` existed.
        json["feeds"] = [["feed": "mic", "enabled": true]]
        // A segment written before byte accounting existed.
        json["segments"] = [["feed": "mic", "index": 0, "filename": "segment-0000.wav",
                             "clockRunID": 1, "firstHostSeconds": 0, "lastHostSeconds": 30]]
        try writeRaw(json, to: scratch.layout.manifestURL)

        let loaded = try XCTUnwrap(try MeetingManifestStore(layout: scratch.layout).loadDiagnostic())
        XCTAssertEqual(loaded.manifest.schemaVersion, MeetingManifest.currentSchemaVersion)
        XCTAssertEqual(loaded.manifest.epochHostSeconds, 0)
        XCTAssertEqual(loaded.manifest.feeds.count, 1)
        XCTAssertEqual(loaded.manifest.feeds.first?.tappedBundleIDs, [])
        XCTAssertEqual(loaded.manifest.segments.count, 1)
        XCTAssertEqual(loaded.manifest.segments.first?.frameCount, 0)
        XCTAssertTrue(loaded.wasRepaired)
    }

    func testNumericDatesFromAnotherEncoderStillDecode() throws {
        let scratch = MeetingScratch()
        var json = baseJSON(sessionID: scratch.sessionID)
        json["createdAt"] = 1_755_000_000.0        // Unix seconds
        json["updatedAt"] = 745_000_000.0          // reference-date seconds
        try writeRaw(json, to: scratch.layout.manifestURL)

        let loaded = try XCTUnwrap(try MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(loaded.createdAt.timeIntervalSince1970, 1_755_000_000, accuracy: 1)
        XCTAssertEqual(loaded.updatedAt.timeIntervalSinceReferenceDate, 745_000_000, accuracy: 1)
    }

    func testManifestWithoutASessionIDIsUnusable() throws {
        let scratch = MeetingScratch()
        var json = baseJSON(sessionID: scratch.sessionID)
        json.removeValue(forKey: "sessionID")
        try writeRaw(json, to: scratch.layout.manifestURL)

        XCTAssertThrowsError(try MeetingManifestStore(layout: scratch.layout).load()) { error in
            guard case MeetingManifestStoreError.missingSessionID = error else {
                return XCTFail("expected missingSessionID, got \(error)")
            }
        }
    }

    func testTruncatedManifestIsReportedNotSilentlyEmpty() throws {
        let scratch = MeetingScratch()
        try FileManager.default.createDirectory(at: scratch.layout.root, withIntermediateDirectories: true)
        try Data("{\"sessionID\": \"".utf8).write(to: scratch.layout.manifestURL)

        XCTAssertThrowsError(try MeetingManifestStore(layout: scratch.layout).load()) { error in
            guard case MeetingManifestStoreError.notJSONObject = error else {
                return XCTFail("expected notJSONObject, got \(error)")
            }
        }
    }

    // MARK: - Capture outcome (TLK-039 Lane A)

    func testCaptureOutcomeRoundTrips() throws {
        let scratch = MeetingScratch()
        let store = MeetingManifestStore(layout: scratch.layout)
        var manifest = makeMeetingTestManifest(sessionID: scratch.sessionID)
        manifest.state = .finalized
        manifest.captureOutcome = .interrupted
        manifest.recovered = true
        try store.save(manifest)

        let reloaded = try XCTUnwrap(try store.load())
        XCTAssertEqual(reloaded.captureOutcome, .interrupted)
        XCTAssertEqual(reloaded.recovered, true)
    }

    func testManifestWithoutAnOutcomeStillDecodes() throws {
        // Every manifest written before the field existed. "No outcome" means
        // unknown, not unreadable.
        let scratch = MeetingScratch()
        try writeRaw(baseJSON(sessionID: scratch.sessionID), to: scratch.layout.manifestURL)

        let manifest = try XCTUnwrap(try MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertNil(manifest.captureOutcome)
        XCTAssertNil(manifest.recovered)
    }

    func testUnknownOutcomeIsDroppedRatherThanFailingTheLoad() throws {
        let scratch = MeetingScratch()
        var raw = baseJSON(sessionID: scratch.sessionID)
        raw["state"] = "finalized"
        raw["captureOutcome"] = "quantumCollapsed"
        raw["recovered"] = true
        try writeRaw(raw, to: scratch.layout.manifestURL)

        let load = try XCTUnwrap(try MeetingManifestStore(layout: scratch.layout).loadDiagnostic())
        XCTAssertNil(load.manifest.captureOutcome)
        XCTAssertEqual(load.manifest.recovered, true, "the rest of the record survives")
        XCTAssertTrue(load.repairs.contains { $0.contains("captureOutcome") })
    }

    // MARK: - Tap scope provenance (review S6)

    func testTapScopeKindRoundTrips() throws {
        let scratch = MeetingScratch()
        let store = MeetingManifestStore(layout: scratch.layout)
        var manifest = makeMeetingTestManifest(sessionID: scratch.sessionID)
        manifest.feeds = [
            MeetingFeedConfig(feed: .localMic, enabled: true),
            MeetingFeedConfig(feed: .remoteMix, enabled: true, tappedBundleIDs: [],
                              scopeKind: .global),
        ]
        try store.save(manifest)

        let reloaded = try XCTUnwrap(try store.load())
        XCTAssertEqual(reloaded.feeds.first { $0.feed == .remoteMix }?.scopeKind, .global)
    }

    /// Every manifest written before the field existed. Absent means "infer
    /// from the bundle IDs", which is what every reader did before.
    func testFeedWithoutAScopeKindStillDecodes() throws {
        let scratch = MeetingScratch()
        try writeRaw(baseJSON(sessionID: scratch.sessionID), to: scratch.layout.manifestURL)

        let manifest = try XCTUnwrap(try MeetingManifestStore(layout: scratch.layout).load())
        let system = try XCTUnwrap(manifest.feeds.first { $0.feed == .remoteMix })
        XCTAssertNil(system.scopeKind)
        XCTAssertEqual(system.tappedBundleIDs, ["com.google.Chrome"])
    }

    /// A scope kind a newer build invented must cost the scope, not the feed:
    /// dropping the whole entry would take the tapped bundle IDs with it and
    /// leave the manifest claiming there was no system feed at all.
    func testUnknownScopeKindIsDroppedWithoutLosingTheFeed() throws {
        let scratch = MeetingScratch()
        var raw = baseJSON(sessionID: scratch.sessionID)
        raw["feeds"] = [
            ["feed": "mic", "enabled": true, "tappedBundleIDs": [String]()],
            ["feed": "system", "enabled": true, "tappedBundleIDs": ["com.google.Chrome"],
             "scopeKind": "perWindow"],
        ]
        try writeRaw(raw, to: scratch.layout.manifestURL)

        let load = try XCTUnwrap(try MeetingManifestStore(layout: scratch.layout).loadDiagnostic())
        let system = try XCTUnwrap(load.manifest.feeds.first { $0.feed == .remoteMix })
        XCTAssertNil(system.scopeKind)
        XCTAssertEqual(system.tappedBundleIDs, ["com.google.Chrome"], "the feed itself survives")
        XCTAssertTrue(load.repairs.contains { $0.contains("scopeKind") })
    }

    // MARK: - Journal

    func testJournalAllocatesClockRunIDsAcrossFeeds() throws {
        let scratch = MeetingScratch()
        let journal = MeetingSegmentJournal(layout: scratch.layout,
                                            manifest: makeMeetingTestManifest(sessionID: scratch.sessionID))
        let micRun = journal.reserveClockRun(
            feed: .localMic,
            source: MeetingCaptureSource(deviceName: "Yeti", sampleRate: 48_000, channelCount: 1),
            firstHostSeconds: 0,
            firstSampleTime: 0
        )
        let systemRun = journal.reserveClockRun(
            feed: .remoteMix,
            source: MeetingCaptureSource(deviceName: "System", sampleRate: 48_000, channelCount: 2),
            firstHostSeconds: 0,
            firstSampleTime: 0
        )

        XCTAssertEqual(micRun.id, 1)
        XCTAssertEqual(systemRun.id, 2, "clock-run ids are session-scoped, not feed-scoped")

        let reloaded = try XCTUnwrap(try MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(reloaded.clockRuns.count, 2)
    }

    func testJournalBlockedSaveCannotLandAfterANewerMutation() throws {
        let firstSaveEntered = DispatchSemaphore(value: 0)
        let releaseFirstSave = DispatchSemaphore(value: 0)
        let secondMutationEntered = DispatchSemaphore(value: 0)
        let savedTitles = MeetingLockedValue<[String]>([])
        let journal = MeetingSegmentJournal(
            manifest: makeMeetingTestManifest(sessionID: UUID()),
            saveManifest: { manifest in
                if manifest.title == "first" {
                    firstSaveEntered.signal()
                    XCTAssertEqual(releaseFirstSave.wait(timeout: .now() + 2), .success)
                }
                savedTitles.mutate { $0.append(manifest.title ?? "") }
            }
        )
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "meeting-journal-interleaving", attributes: .concurrent)

        group.enter()
        queue.async {
            try? journal.update { $0.title = "first" }
            group.leave()
        }
        XCTAssertEqual(firstSaveEntered.wait(timeout: .now() + 2), .success)

        group.enter()
        queue.async {
            secondMutationEntered.signal()
            try? journal.update { $0.title = "second" }
            group.leave()
        }
        XCTAssertEqual(secondMutationEntered.wait(timeout: .now() + 2), .success)
        releaseFirstSave.signal()
        XCTAssertEqual(group.wait(timeout: .now() + 2), .success)

        XCTAssertEqual(savedTitles.value, ["first", "second"])
        XCTAssertEqual(journal.manifest.title, "second")
    }

    func testJournalConcurrentlyReservesUniqueClockRuns() {
        let journal = MeetingSegmentJournal(
            manifest: makeMeetingTestManifest(sessionID: UUID()),
            saveManifest: { _ in }
        )
        let ids = MeetingLockedValue<[Int]>([])
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "meeting-clock-reservation", attributes: .concurrent)

        for index in 0..<64 {
            group.enter()
            queue.async {
                let feed: MeetingFeedRole = index.isMultiple(of: 2) ? .localMic : .remoteMix
                let run = journal.reserveClockRun(
                    feed: feed,
                    source: MeetingCaptureSource(
                        deviceName: "source-\(index)", sampleRate: 48_000, channelCount: 1),
                    firstHostSeconds: Double(index),
                    firstSampleTime: Double(index * 480)
                )
                ids.mutate { $0.append(run.id) }
                group.leave()
            }
        }

        XCTAssertEqual(group.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(Set(ids.value), Set(1...64))
        XCTAssertEqual(journal.manifest.clockRuns.count, 64)
    }
}
