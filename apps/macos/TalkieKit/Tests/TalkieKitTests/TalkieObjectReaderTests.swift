import Foundation
import GRDB
import Testing
@testable import TalkieKit

@Suite("Talkie object reader")
struct TalkieObjectReaderTests {
    @Test("memo listing filters, sorts, and paginates")
    func memoListing() throws {
        let database = try makeDatabase()
        let cutoff = Date(timeIntervalSince1970: 2_000)
        let oldMemoID = try #require(UUID(uuidString: "10000000-0000-0000-0000-000000000001"))
        let firstMemoID = try #require(UUID(uuidString: "20000000-0000-0000-0000-000000000002"))
        let secondMemoID = try #require(UUID(uuidString: "30000000-0000-0000-0000-000000000003"))
        let deletedMemoID = try #require(UUID(uuidString: "40000000-0000-0000-0000-000000000004"))
        let dictationID = try #require(UUID(uuidString: "50000000-0000-0000-0000-000000000005"))

        let oldMemo = TalkieObject.newMemo(
            id: oldMemoID,
            text: "Old memo"
        )
        let firstMemo = TalkieObject.newMemo(
            id: firstMemoID,
            text: "First memo"
        )
        let secondMemo = TalkieObject.newMemo(
            id: secondMemoID,
            text: "Second memo"
        )
        var deletedMemo = TalkieObject.newMemo(
            id: deletedMemoID,
            text: "Deleted memo"
        )
        let dictation = TalkieObject.newDictation(
            id: dictationID,
            text: "Not a memo"
        )

        try insert(oldMemo, createdAt: Date(timeIntervalSince1970: 1_000), into: database)
        try insert(firstMemo, createdAt: Date(timeIntervalSince1970: 3_000), into: database)
        try insert(secondMemo, createdAt: Date(timeIntervalSince1970: 4_000), into: database)
        deletedMemo.deletedAt = Date(timeIntervalSince1970: 4_500)
        try insert(deletedMemo, createdAt: Date(timeIntervalSince1970: 4_500), into: database)
        try insert(dictation, createdAt: Date(timeIntervalSince1970: 5_000), into: database)

        let reader = TalkieObjectReader(reader: database)
        let page = try reader.fetchMemos(limit: 1, offset: 1, since: cutoff)

        #expect(page.map(\.id) == [firstMemo.id])
    }

    @Test("memo lookup accepts text and blob UUID prefixes")
    func memoPrefixLookup() throws {
        let database = try makeDatabase()
        let blobID = try #require(UUID(uuidString: "ABCDEF01-0000-0000-0000-000000000001"))
        let textID = try #require(UUID(uuidString: "12345678-0000-0000-0000-000000000002"))
        let blobMemo = TalkieObject.newMemo(id: blobID, text: "Blob identifier")
        let textMemo = TalkieObject.newMemo(id: textID, text: "Text identifier")

        try insert(blobMemo, createdAt: Date(timeIntervalSince1970: 1_000), into: database)
        try insert(textMemo, createdAt: Date(timeIntervalSince1970: 2_000), into: database)
        var rawBlobID = blobID.uuid
        let blobData = withUnsafeBytes(of: &rawBlobID) { Data($0) }
        try database.write { db in
            try db.execute(
                sql: "UPDATE recordings SET id = ? WHERE text = ?",
                arguments: [blobData, "Blob identifier"]
            )
            try db.execute(
                sql: "UPDATE recordings SET id = ? WHERE text = ?",
                arguments: [textID.uuidString, "Text identifier"]
            )
        }

        let reader = TalkieObjectReader(reader: database)

        #expect(try reader.fetchMemo(idPrefix: "abcdef01")?.id == blobID)
        #expect(try reader.fetchMemo(idPrefix: "12345678")?.id == textID)
        #expect(try reader.fetchMemo(idPrefix: blobID.uuidString)?.id == blobID)
        #expect(try reader.fetchMemo(idPrefix: textID.uuidString)?.id == textID)
        #expect(try reader.fetchMemo(idPrefix: "not-an-id") == nil)
    }

    @Test("memo lookup rejects short and ambiguous UUID prefixes")
    func memoPrefixValidation() throws {
        let database = try makeDatabase()
        let blobID = try #require(UUID(uuidString: "DEADBEEF-0000-0000-0000-000000000001"))
        let textID = try #require(UUID(uuidString: "DEADBEEF-1111-0000-0000-000000000002"))
        let blobMemo = TalkieObject.newMemo(id: blobID, text: "Blob collision")
        let textMemo = TalkieObject.newMemo(id: textID, text: "Text collision")

        try insert(blobMemo, createdAt: Date(timeIntervalSince1970: 1_000), into: database)
        try insert(textMemo, createdAt: Date(timeIntervalSince1970: 2_000), into: database)
        var rawBlobID = blobID.uuid
        let blobData = withUnsafeBytes(of: &rawBlobID) { Data($0) }
        try database.write { db in
            try db.execute(
                sql: "UPDATE recordings SET id = ? WHERE text = ?",
                arguments: [blobData, "Blob collision"]
            )
            try db.execute(
                sql: "UPDATE recordings SET id = ? WHERE text = ?",
                arguments: [textID.uuidString, "Text collision"]
            )
        }

        let reader = TalkieObjectReader(reader: database)

        #expect(
            throws: TalkieObjectReaderError.memoIDPrefixTooShort(minimumLength: 8)
        ) {
            try reader.fetchMemo(idPrefix: "deadbee")
        }
        #expect(
            throws: TalkieObjectReaderError.ambiguousMemoIDPrefix("DEADBEEF")
        ) {
            try reader.fetchMemo(idPrefix: "deadbeef")
        }
        #expect(try reader.fetchMemo(idPrefix: blobID.uuidString)?.id == blobID)
        #expect(try reader.fetchMemo(idPrefix: textID.uuidString)?.id == textID)
    }

    private func makeDatabase() throws -> DatabaseQueue {
        let database = try DatabaseQueue()
        try database.write { db in
            try db.create(table: "recordings") { table in
                table.column("id", .text).primaryKey()
                table.column("type", .text).notNull().defaults(to: "dictation")
                table.column("text", .text)
                table.column("title", .text)
                table.column("notes", .text)
                table.column("duration", .double).notNull().defaults(to: 0)
                table.column("audioFilename", .text)
                table.column("createdAt", .datetime).notNull()
                table.column("lastModified", .datetime)
                table.column("deletedAt", .datetime)
                table.column("pinnedAt", .datetime)
                table.column("starredAt", .datetime)
                table.column("source", .text).notNull()
                table.column("sourceDeviceId", .text)
                table.column("promotedAt", .datetime)
                table.column("transcriptionStatus", .text).defaults(to: "success")
                table.column("transcriptionError", .text)
                table.column("transcriptionModel", .text)
                table.column("summary", .text)
                table.column("tasks", .text)
                table.column("reminders", .text)
                table.column("isProcessingSummary", .boolean).notNull().defaults(to: false)
                table.column("isProcessingTasks", .boolean).notNull().defaults(to: false)
                table.column("isProcessingReminders", .boolean).notNull().defaults(to: false)
                table.column("autoProcessed", .boolean).notNull().defaults(to: false)
                table.column("cloudSyncedAt", .datetime)
                table.column("pendingWorkflowIds", .text)
                table.column("metadataJSON", .text)
                table.column("assetsJSON", .text)
                table.column("parentId", .text)
                table.column("segmentIndex", .integer)
            }
        }
        return database
    }

    private func insert(
        _ object: TalkieObject,
        createdAt: Date,
        into database: DatabaseQueue
    ) throws {
        var object = object
        object.createdAt = createdAt
        let storedObject = object
        try database.write { db in
            try storedObject.insert(db)
        }
    }
}
