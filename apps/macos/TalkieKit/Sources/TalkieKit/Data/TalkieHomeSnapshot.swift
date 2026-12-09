import Foundation
import GRDB

/// Home owns a bounded query, independent of Library pagination and filters.
/// Equality includes row content: edits must propagate even when IDs/counts do not change.
public struct TalkieHomeSnapshot: Equatable, Sendable {
    public var memos: [TalkieObject] = []
    public var dictations: [TalkieObject] = []
    public var notes: [TalkieObject] = []
    public var captures: [TalkieObject] = []
    public var meetings: [TalkieObject] = []
    public var todayCounts: [String: Int] = [:]
    public var streak = 0
    /// Dictations per local day, oldest first; the last entry is today.
    public var dailyDictations: [Int] = []
    public var todayDictationWords = 0
    /// Counts per type over the last seven local days, today included.
    public var weekCounts: [String: Int] = [:]
    public var weekDictationWords = 0
    /// Recorded seconds behind `weekDictationWords`, for words per minute.
    public var weekDictationSeconds: Double = 0

    /// Days of history `dailyDictations` covers (53 weeks). Home shows the
    /// trailing weeks that fit its inspector.
    public static let activityDays = 371
    /// Rows per type that Home's activity table can show.
    public static let recentLimits = ["memo": 8, "dictation": 24, "note": 8, "capture": 12, "meeting": 12]

    public static let empty = TalkieHomeSnapshot()

    /// Runs on GRDB's read queue. Returns at most `recentLimits` full records,
    /// scalar counts, a week of dictation text and at most a year of distinct
    /// activity days; never full history.
    public static func fetch(_ db: Database, now: Date = Date()) throws -> Self {
        func recent(_ type: String) throws -> [TalkieObject] {
            try TalkieObject.fetchAll(db, sql: """
                SELECT * FROM recordings
                WHERE deletedAt IS NULL AND type = ?
                ORDER BY createdAt DESC, id DESC LIMIT ?
                """, arguments: [type, recentLimits[type, default: 3]])
        }
        var result = Self()
        result.memos = try recent("memo")
        result.dictations = try recent("dictation")
        result.notes = try recent("note")
        result.captures = try recent("capture")
        result.meetings = try recent("meeting")

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        for row in try Row.fetchAll(db, sql: """
            SELECT type, COUNT(*) AS count FROM recordings
            WHERE deletedAt IS NULL AND createdAt >= ? AND createdAt < ?
            GROUP BY type
            """, arguments: [today, tomorrow]) {
            result.todayCounts[row["type"] as String] = row["count"]
        }
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        for row in try Row.fetchAll(db, sql: """
            SELECT type, COUNT(*) AS count FROM recordings
            WHERE deletedAt IS NULL AND createdAt >= ? AND createdAt < ?
            GROUP BY type
            """, arguments: [weekStart, tomorrow]) {
            result.weekCounts[row["type"] as String] = row["count"]
        }
        for row in try Row.fetchAll(db, sql: """
            SELECT text, duration FROM recordings
            WHERE deletedAt IS NULL AND type = 'dictation' AND createdAt >= ? AND createdAt < ?
            """, arguments: [weekStart, tomorrow]) {
            let text: String? = row["text"]
            result.weekDictationWords += (text ?? "").split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
            result.weekDictationSeconds += row["duration"] as Double? ?? 0
        }
        let windowStart = calendar.date(byAdding: .day, value: -(activityDays - 1), to: today) ?? today
        var perDay: [String: Int] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT date(createdAt, 'localtime') AS day, COUNT(*) AS count FROM recordings
            WHERE deletedAt IS NULL AND type = 'dictation' AND createdAt >= ? AND createdAt < ?
            GROUP BY day
            """, arguments: [windowStart, tomorrow]) {
            perDay[row["day"] as String] = row["count"]
        }
        let todayTexts = try String?.fetchAll(db, sql: """
            SELECT text FROM recordings
            WHERE deletedAt IS NULL AND type = 'dictation' AND createdAt >= ? AND createdAt < ?
            """, arguments: [today, tomorrow])
        result.todayDictationWords = todayTexts.reduce(0) { total, text in
            total + (text ?? "").split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        }

        let yearAgo = calendar.date(byAdding: .day, value: -365, to: today) ?? today
        let days = Set(try String.fetchAll(db, sql: """
            SELECT DISTINCT date(createdAt, 'localtime') FROM recordings
            WHERE deletedAt IS NULL AND type = 'dictation' AND createdAt >= ? AND createdAt < ?
            """, arguments: [yearAgo, tomorrow]))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        result.dailyDictations = (0..<activityDays).map { offset in
            let date = calendar.date(byAdding: .day, value: offset, to: windowStart) ?? windowStart
            return perDay[formatter.string(from: date), default: 0]
        }
        var day = today
        if !days.contains(formatter.string(from: day)) {
            day = calendar.date(byAdding: .day, value: -1, to: day) ?? day
        }
        while days.contains(formatter.string(from: day)), result.streak <= 365 {
            result.streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return result
    }
}
