import Foundation
import TalkieKit

private let adoptionLog = Log(.workflow)

/// Durable receipts for the one-time adoption of editor-era behavior folders.
/// A receipt remains after domain deletion so a retained workspace is never
/// rediscovered as a new workflow.
struct WorkflowLegacyAdoptionStore {
    struct Candidate: Decodable {
        let id: String
        let name: String
        let path: String
        let createdAt: String?
        let updatedAt: String?

        var createdDate: Date? { createdAt.flatMap(Self.parseDate) }
        var updatedDate: Date? { updatedAt.flatMap(Self.parseDate) }

        private static func parseDate(_ value: String) -> Date? {
            let ordinary = ISO8601DateFormatter()
            if let date = ordinary.date(from: value) { return date }
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return fractional.date(from: value)
        }
    }

    struct Receipt: Codable, Equatable {
        enum State: String, Codable { case adopted, deleted }
        let legacyBehaviorID: String
        let workflowID: UUID
        var state: State
        var adoptedAt: Date
        var deletedAt: Date?
    }

    struct Ledger: Codable, Equatable {
        var version = 1
        var receipts: [String: Receipt] = [:]
    }

    let editorDirectory: URL
    let ledgerURL: URL

    init(appSupportDirectory: URL = TalkieEnvironment.current.appSupportDirectory) {
        editorDirectory = appSupportDirectory.appending(path: "Editor", directoryHint: .isDirectory)
        ledgerURL = appSupportDirectory
            .appending(path: "workflows", directoryHint: .isDirectory)
            .appending(path: "editor-adoption.json")
    }

    func candidates() -> [Candidate] {
        let directory = editorDirectory.appending(path: "behaviors", directoryHint: .isDirectory)
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return children.compactMap { child in
            let metadataURL = child.appending(path: "behavior.json")
            guard let data = try? Data(contentsOf: metadataURL),
                  let candidate = try? JSONDecoder().decode(Candidate.self, from: data),
                  candidate.id == child.lastPathComponent else { return nil }
            return candidate
        }
    }

    func load() throws -> Ledger {
        guard FileManager.default.fileExists(atPath: ledgerURL.path) else { return Ledger() }
        let data = try Data(contentsOf: ledgerURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Ledger.self, from: data)
    }

    func save(_ ledger: Ledger) throws {
        try FileManager.default.createDirectory(
            at: ledgerURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(ledger).write(to: ledgerURL, options: .atomic)
    }

    func markDeleted(workflowID: UUID) {
        guard var ledger = try? load() else {
            adoptionLog.error("Editor adoption ledger is unreadable; refusing to replace its tombstones")
            return
        }
        guard let key = ledger.receipts.first(where: { $0.value.workflowID == workflowID })?.key else { return }
        ledger.receipts[key]?.state = .deleted
        ledger.receipts[key]?.deletedAt = Date()
        do {
            try save(ledger)
        } catch {
            adoptionLog.error("Failed to save editor adoption tombstone: \(error.localizedDescription)")
        }
    }
}
