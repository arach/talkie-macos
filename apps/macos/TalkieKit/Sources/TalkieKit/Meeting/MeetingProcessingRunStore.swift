// TLK-039: GRDB persistence for MeetingProcessingRun (table
// meeting_processing_runs, migration v33). The run document is the pipeline's
// source of truth; callers wrap node-state transitions and their DB-held
// outputs in one database transaction.

import Foundation
import GRDB

public enum MeetingProcessingRunStore {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Binding a `UUID` directly hands SQLite a 16-byte blob, which never
    /// compares equal to the uppercase string `recordings.id` holds — so the
    /// foreign key on `sessionId` could not resolve. Migration v36 normalizes
    /// the rows this already wrote.
    private static func key(_ id: UUID) -> String { id.uuidString.uppercased() }

    public static func fetch(_ db: Database, sessionID: UUID) throws -> MeetingProcessingRun? {
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT runJSON FROM meeting_processing_runs WHERE sessionId = ?",
            arguments: [Self.key(sessionID)]
        ) else { return nil }
        let json: String = row["runJSON"]
        guard let data = json.data(using: .utf8) else { return nil }
        return try decoder.decode(MeetingProcessingRun.self, from: data)
    }

    public static func upsert(_ db: Database, run: MeetingProcessingRun) throws {
        let data = try encoder.encode(run)
        guard let json = String(data: data, encoding: .utf8) else { return }
        try db.execute(
            sql: """
                INSERT INTO meeting_processing_runs (sessionId, runJSON, updatedAt)
                VALUES (?, ?, ?)
                ON CONFLICT(sessionId) DO UPDATE SET runJSON = excluded.runJSON, updatedAt = excluded.updatedAt
                """,
            arguments: [Self.key(run.sessionID), json, run.updatedAt]
        )
    }

    /// Runs with any node in `running` state: candidates for stuck-job recovery
    /// on launch (the process that owned them may have died).
    public static func fetchAllUnfinished(_ db: Database) throws -> [MeetingProcessingRun] {
        let rows = try Row.fetchAll(db, sql: "SELECT runJSON FROM meeting_processing_runs")
        return rows.compactMap { row in
            let json: String = row["runJSON"]
            guard let data = json.data(using: .utf8),
                  let run = try? decoder.decode(MeetingProcessingRun.self, from: data) else { return nil }
            let states = run.nodeStates.values
            let unfinished = states.contains(.running) || states.contains(.pending)
            return unfinished && !(run.baselinePublished && run.enrichedPublished) ? run : nil
        }
    }
}
