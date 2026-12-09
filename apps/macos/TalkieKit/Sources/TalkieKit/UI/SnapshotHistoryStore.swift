//
//  SnapshotHistoryStore.swift
//  TalkieKit
//
//  The base history system: every saved version is a plain markdown file in
//  a `history/` folder next to the document, described by a JSON index. No
//  git, no external binaries, no Command Line Tools — it works on any Mac,
//  which is the point: git is an optional improvement over this, chosen at
//  store init only when the CLI is actually usable.
//
//  Layout:
//    <docFolder>/history/index.json   — versions, newest first
//    <docFolder>/history/<id>.md      — full text of one version
//
//  Word counts are computed once at save time and stored in the index, so
//  reading the revisions timeline never has to open the snapshots at all.
//

import CryptoKit
import Foundation

final class SnapshotHistoryStore: DocumentHistoryBackend {
    private let directory: URL
    private let indexURL: URL
    private var cachedEntries: [Entry]?

    private struct Entry: Codable {
        var id: String
        var subject: String
        var kind: String
        var iso: String
        var words: Int
        var hash: String
    }

    private struct Index: Codable {
        var versions: [Entry]
    }

    init(directory: URL) {
        self.directory = directory
        indexURL = directory.appendingPathComponent("index.json")
    }

    // MARK: - DocumentHistoryBackend

    var exists: Bool {
        FileManager.default.fileExists(atPath: indexURL.path)
    }

    func initializeStorage() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !exists { writeIndex([]) }
    }

    @discardableResult
    func saveVersion(text: String, subject: String, kind: String) -> Bool {
        initializeStorage()
        var entries = loadEntries()
        let digest = Self.contentHash(text)
        // Mirror git's clean-tree no-op: identical content is not a version.
        if let newest = entries.first, newest.hash == digest { return false }

        let id = Self.newId()
        do {
            try Data(text.utf8).write(to: snapshotURL(for: id), options: .atomic)
        } catch {
            return false
        }
        entries.insert(
            Entry(
                id: id,
                subject: subject,
                kind: kind,
                iso: Self.isoFormatter.string(from: Date()),
                words: MarkdownStudioDocumentStore.wordCount(text),
                hash: digest
            ),
            at: 0
        )
        writeIndex(entries)
        return true
    }

    func versions() -> [DocumentVersion] {
        loadEntries().map {
            DocumentVersion(id: $0.id, subject: $0.subject, kind: $0.kind, isoDate: $0.iso, words: $0.words)
        }
    }

    func text(at id: String) -> String? {
        // Ids cross the JS bridge; only our own hex ids may become paths.
        guard Self.isValidId(id) else { return nil }
        guard let data = try? Data(contentsOf: snapshotURL(for: id)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Index I/O

    private func loadEntries() -> [Entry] {
        if let cachedEntries { return cachedEntries }
        guard let data = try? Data(contentsOf: indexURL),
              let index = try? JSONDecoder().decode(Index.self, from: data) else {
            cachedEntries = []
            return []
        }
        cachedEntries = index.versions
        return index.versions
    }

    private func writeIndex(_ entries: [Entry]) {
        cachedEntries = entries
        guard let data = try? JSONEncoder().encode(Index(versions: entries)) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func snapshotURL(for id: String) -> URL {
        directory.appendingPathComponent("\(id).md")
    }

    // MARK: - Helpers

    static func isValidId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy(\.isHexDigit)
    }

    private static func newId() -> String {
        String(format: "%012llx", UInt64.random(in: 0...0xFFFF_FFFF_FFFF))
    }

    private static func contentHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
