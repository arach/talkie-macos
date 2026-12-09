//
//  DocumentHistory.swift
//  TalkieKit
//
//  Version history behind a managed Markdown Studio document, as a pluggable
//  backend. The base system is SnapshotHistoryStore — plain files plus a JSON
//  index, no external dependencies, works on every Mac out of the box. Git is
//  an optional improvement over that base, not a requirement: when the git
//  CLI is actually usable (Command Line Tools installed) a fresh document
//  gets real content-addressed history instead. Callers never care which
//  backend they got; both speak this interface.
//

import Foundation

/// One saved version of a document. `versions()` returns these newest-first.
struct DocumentVersion {
    var id: String
    var subject: String
    var kind: String
    var isoDate: String
    var words: Int
}

protocol DocumentHistoryBackend {
    /// Whether the backing storage has been created yet.
    var exists: Bool { get }

    /// Create the backing storage. Idempotent.
    func initializeStorage()

    /// Record `text` as a new version. Returns false when it matches the
    /// latest saved version (nothing to record).
    @discardableResult
    func saveVersion(text: String, subject: String, kind: String) -> Bool

    /// All saved versions, newest first.
    func versions() -> [DocumentVersion]

    /// The document text at a version id, or nil if the id is unknown.
    func text(at id: String) -> String?
}

/// GitDocumentRepo speaking the backend interface. The store has already
/// written document.md to the working tree by the time `saveVersion` runs,
/// so this just stages and commits; the `text` parameter is what the base
/// backend needs, not this one.
struct GitHistoryBackend: DocumentHistoryBackend {
    let repo: GitDocumentRepo
    let documentFileName: String

    var exists: Bool { repo.isRepo }

    func initializeStorage() { repo.initialize() }

    @discardableResult
    func saveVersion(text: String, subject: String, kind: String) -> Bool {
        repo.commitAll(subject: subject, kind: kind)
    }

    func versions() -> [DocumentVersion] {
        repo.log().map { commit in
            DocumentVersion(
                id: commit.hash,
                subject: commit.subject,
                kind: commit.kind,
                isoDate: commit.isoDate,
                words: MarkdownStudioDocumentStore.wordCount(repo.blob(commit.hash, path: documentFileName) ?? "")
            )
        }
    }

    func text(at id: String) -> String? {
        repo.blob(id, path: documentFileName)
    }
}
