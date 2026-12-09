import Foundation
import GRDB
import Testing
@testable import TalkieKit

@Suite("Home bounded snapshot")
struct TalkieHomeSnapshotTests {
    @Test("Busy capture days do not evict other categories, and counts exceed the display window")
    func independentWindows() throws {
        let database = try makeDatabase()
        let today = Calendar.current.startOfDay(for: Date())
        try database.write { db in
            for index in 0..<90 {
                var object = TalkieObject.newMemo(text: "Item \(index)")
                object.type = index < 10 ? .memo : .capture
                object.createdAt = today.addingTimeInterval(Double(index))
                try object.insert(db)
            }
            var deleted = TalkieObject.newMemo(text: "Deleted")
            deleted.deletedAt = today
            try deleted.insert(db)
        }
        let result = try database.read { try TalkieHomeSnapshot.fetch($0) }
        #expect(result.memos.count == TalkieHomeSnapshot.recentLimits["memo"])
        #expect(result.captures.count == 12)
        #expect(result.memos.first?.text == "Item 9")
        #expect(result.todayCounts["memo"] == 10)
        #expect(result.todayCounts["capture"] == 80)
    }

    @Test("Same-count edits and deletions change the snapshot; unchanged reads compare equal")
    func editsAndDeletes() throws {
        let database = try makeDatabase()
        let object = TalkieObject.newMemo(text: "Before")
        try database.write { try object.insert($0) }
        let before = try database.read { try TalkieHomeSnapshot.fetch($0) }
        #expect(try database.read { try TalkieHomeSnapshot.fetch($0) } == before)
        try database.write { db in
            try db.execute(sql: "UPDATE recordings SET text = 'After' WHERE id = ?", arguments: [object.id.databaseKey])
        }
        let edited = try database.read { try TalkieHomeSnapshot.fetch($0) }
        #expect(edited != before)
        #expect(edited.memos.first?.text == "After")
        try database.write { db in
            try db.execute(sql: "UPDATE recordings SET deletedAt = ? WHERE id = ?", arguments: [Date(), object.id.databaseKey])
        }
        #expect(try database.read { try TalkieHomeSnapshot.fetch($0) }.memos.isEmpty)
    }

    @Test("Day rollover updates counts and streak without a new recording")
    func dayRollover() throws {
        let database = try makeDatabase()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var object = TalkieObject.newDictation(text: "Today")
        object.createdAt = today.addingTimeInterval(60)
        let saved = object
        try database.write { try saved.insert($0) }
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: today))
        let later = try #require(calendar.date(byAdding: .day, value: 2, to: today))
        let first = try database.read { try TalkieHomeSnapshot.fetch($0, now: today) }
        let second = try database.read { try TalkieHomeSnapshot.fetch($0, now: tomorrow) }
        let third = try database.read { try TalkieHomeSnapshot.fetch($0, now: later) }
        #expect(first.todayCounts["dictation"] == 1)
        #expect(second.todayCounts["dictation"] == nil)
        #expect(second.streak == 1)
        #expect(third.streak == 0)
    }

    @Test("Daily history covers fifteen weeks ending today, and today's words are summed")
    func dailyHistory() throws {
        let database = try makeDatabase()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let threeDaysAgo = try #require(calendar.date(byAdding: .day, value: -3, to: today))
        let tooOld = try #require(calendar.date(byAdding: .day, value: -TalkieHomeSnapshot.activityDays, to: today))
        try database.write { db in
            for (text, date) in [("one two three", today), ("four  five", today), ("old", threeDaysAgo), ("ancient", tooOld)] {
                var object = TalkieObject.newDictation(text: text)
                object.createdAt = date.addingTimeInterval(60)
                try object.insert(db)
            }
        }
        let result = try database.read { try TalkieHomeSnapshot.fetch($0) }
        #expect(result.dailyDictations.count == TalkieHomeSnapshot.activityDays)
        #expect(result.dailyDictations.last == 2)
        #expect(result.dailyDictations[TalkieHomeSnapshot.activityDays - 4] == 1)
        #expect(result.dailyDictations.reduce(0, +) == 3)
        #expect(result.todayDictationWords == 5)
        #expect(result.weekCounts["dictation"] == 3)
        #expect(result.weekDictationWords == 6)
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

}
