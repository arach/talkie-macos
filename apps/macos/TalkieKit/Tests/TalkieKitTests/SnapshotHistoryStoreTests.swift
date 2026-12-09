//
//  SnapshotHistoryStoreTests.swift
//  TalkieKitTests
//
//  The snapshot store is the base history system — the one every Mac gets
//  regardless of whether git/CLT is installed — so its contract (save,
//  dedup, ordering, read-back) is what Revisions/Restore actually rely on.
//

import Foundation
import Testing
@testable import TalkieKit

@Suite("SnapshotHistoryStore")
struct SnapshotHistoryStoreTests {
    private func makeStore() throws -> (SnapshotHistoryStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapshot-history-tests-\(UUID().uuidString)", isDirectory: true)
        let store = SnapshotHistoryStore(directory: dir.appendingPathComponent("history", isDirectory: true))
        return (store, dir)
    }

    @Test("save, read back, newest first")
    func saveAndReadBack() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(!store.exists)
        #expect(store.saveVersion(text: "one two three", subject: "Created", kind: "created"))
        #expect(store.exists)
        #expect(store.saveVersion(text: "one two three four five", subject: "Manual save", kind: "manual"))

        let versions = store.versions()
        #expect(versions.count == 2)
        #expect(versions[0].subject == "Manual save")
        #expect(versions[0].words == 5)
        #expect(versions[1].subject == "Created")
        #expect(versions[1].words == 3)
        #expect(store.text(at: versions[1].id) == "one two three")
        #expect(store.text(at: versions[0].id) == "one two three four five")
    }

    @Test("identical content is not a new version")
    func dedupesUnchangedContent() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(store.saveVersion(text: "same", subject: "Created", kind: "created"))
        #expect(!store.saveVersion(text: "same", subject: "Manual save", kind: "manual"))
        #expect(store.versions().count == 1)
    }

    @Test("index survives a fresh instance")
    func persistsAcrossInstances() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(store.saveVersion(text: "draft", subject: "Created", kind: "created"))
        let reopened = SnapshotHistoryStore(directory: dir.appendingPathComponent("history", isDirectory: true))
        #expect(reopened.exists)
        let versions = reopened.versions()
        #expect(versions.count == 1)
        #expect(reopened.text(at: versions[0].id) == "draft")
    }

    @Test("ids from the bridge cannot become arbitrary paths")
    func rejectsNonHexIds() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(store.saveVersion(text: "draft", subject: "Created", kind: "created"))
        #expect(store.text(at: "../document") == nil)
        #expect(store.text(at: "..%2f..%2fetc") == nil)
        #expect(store.text(at: "") == nil)
        #expect(store.text(at: "deadbeef0000") == nil)   // valid shape, unknown id
    }
}
