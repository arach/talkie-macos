//
//  MarkdownStudioDocumentStore.swift
//  TalkieKit
//
//  Local persistence for a Talkie Markdown document. Each managed document
//  lives in its own folder:
//    <base>/<docId>/document.md   — the working draft (autosaved)
//    <base>/<docId>/assets/       — embedded audio / screenshots (block assets)
//    <base>/<docId>/.git/ or history/ — version history (see below)
//  Drafts (unsaved buffers) use the same folder shape under <base>/drafts/
//  but carry no history: they are scratch until Save As… makes them a file.
//  Autosave writes the draft file; "Save version" / dictation record a
//  version through a DocumentHistoryBackend. The base backend is the
//  snapshot store (plain files + JSON index — works on every Mac); git is
//  an optional improvement chosen only when the CLI is usable. Everything
//  is local — "Local only · no cloud" is literally true.
//

import Foundation

@MainActor
public final class MarkdownStudioDocumentStore {
    public private(set) var text: String = ""
    public private(set) var title: String = "Home screen — redesign notes" {
        didSet { if title != oldValue { onTitleChange?(title) } }
    }
    /// Fires when a draft's derived title changes as its text does, so the
    /// tab strip and the page header can follow along.
    public var onTitleChange: ((String) -> Void)?

    /// What this store is persisting.
    public let document: MarkdownStudioDocument
    /// The document's folder. Managed: contains document.md, assets/, .git/.
    /// External: the folder the file lives in (never touched beyond the file
    /// itself and, if a dictation block binds audio, an assets/ subfolder).
    public let documentDirectory: URL
    /// Folder for embedded block assets (audio, screenshots).
    public let assetsDirectory: URL

    /// Whether Revisions/Compare are available. Managed documents own a
    /// history backend; external files are edited in place and get none (the
    /// studio must not create version storage inside arbitrary user folders).
    public var supportsHistory: Bool { history != nil }

    private let docURL: URL
    private let history: DocumentHistoryBackend?
    private var autosaveWork: DispatchWorkItem?
    private var loaded = false
    /// Set once the document has been deleted or moved out from under this
    /// store: every later write is dropped, so a teardown flush can't
    /// resurrect a file the user just threw away.
    private var discarded = false

    /// Stores currently backing a live editor, by document id. Lets the
    /// workspace flush or retire a buffer it does not own (the editor's
    /// coordinator does) when the tab's lifecycle changes underneath it.
    public private(set) static var live: [String: MarkdownStudioDocumentStore] = [:]

    public func register() { Self.live[document.id] = self }
    public func unregister() {
        if Self.live[document.id] === self { Self.live[document.id] = nil }
    }

    private static let documentFileName = "document.md"

    public convenience init(documentId: String = "home-notes") {
        self.init(document: .managed(id: documentId))
    }

    public init(document: MarkdownStudioDocument) {
        self.document = document
        switch document {
        case .managed:
            documentDirectory = document.studioFolder!
            assetsDirectory = documentDirectory.appendingPathComponent("assets", isDirectory: true)
            docURL = documentDirectory.appendingPathComponent(Self.documentFileName)
            history = Self.chooseHistoryBackend(for: documentDirectory)
        case .draft:
            documentDirectory = document.studioFolder!
            assetsDirectory = documentDirectory.appendingPathComponent("assets", isDirectory: true)
            docURL = documentDirectory.appendingPathComponent(Self.documentFileName)
            history = nil
            title = MarkdownStudioDocument.draftPlaceholderTitle
        case .external(let url):
            docURL = url.standardizedFileURL
            documentDirectory = docURL.deletingLastPathComponent()
            assetsDirectory = documentDirectory.appendingPathComponent("assets", isDirectory: true)
            history = nil
            title = url.deletingPathExtension().lastPathComponent
        }
    }

    /// Continuity first, then capability: a document that already has one
    /// kind of history keeps it; a fresh document gets git when the CLI is
    /// usable, and the snapshot base otherwise. Git is an optional
    /// improvement, never a requirement — a Mac without the Command Line
    /// Tools gets full version history from the snapshot store.
    private static func chooseHistoryBackend(for documentDirectory: URL) -> DocumentHistoryBackend {
        let gitBackend = GitHistoryBackend(
            repo: GitDocumentRepo(dir: documentDirectory),
            documentFileName: documentFileName
        )
        let snapshotBackend = SnapshotHistoryStore(
            directory: documentDirectory.appendingPathComponent("history", isDirectory: true)
        )
        if gitBackend.exists && GitDocumentRepo.isAvailable { return gitBackend }
        if snapshotBackend.exists || !GitDocumentRepo.isAvailable { return snapshotBackend }
        return gitBackend
    }

    // MARK: - Load / seed

    public func load() {
        guard !loaded else { return }
        loaded = true

        guard let history else {
            // External file: read what's there. A missing file (renamed or
            // deleted since the tab was persisted) opens empty and comes back
            // into being on the first autosave. A draft: same, in its own
            // scratch folder, which exists from here on.
            if document.isDraft {
                try? FileManager.default.createDirectory(at: documentDirectory, withIntermediateDirectories: true)
            }
            if let data = try? Data(contentsOf: docURL), let onDisk = String(data: data, encoding: .utf8) {
                text = onDisk
            } else {
                text = ""
            }
            refreshDraftTitle()
            return
        }

        try? FileManager.default.createDirectory(at: documentDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)

        if !history.exists {
            history.initializeStorage()
            try? Self.seedMarkdown.data(using: .utf8)?.write(to: docURL, options: .atomic)
            history.saveVersion(text: Self.seedMarkdown, subject: "Created by dictation", kind: "created")
        }

        if let data = try? Data(contentsOf: docURL), let onDisk = String(data: data, encoding: .utf8) {
            text = onDisk
        } else {
            text = Self.seedMarkdown
            try? text.data(using: .utf8)?.write(to: docURL, options: .atomic)
        }
    }

    // MARK: - Text updates (debounced autosave — writes the working tree, no commit)

    public func updateText(_ newText: String, onSaved: @escaping () -> Void) {
        text = newText
        refreshDraftTitle()
        autosaveWork?.cancel()
        guard !discarded else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.writeDraft()
            onSaved()
        }
        autosaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Writes any pending autosave immediately. Called when the hosting view
    /// is torn down (tab closed, navigated away) so keystrokes typed inside
    /// the debounce window are not lost with the coordinator.
    public func flush() {
        guard loaded, let work = autosaveWork else { return }
        work.cancel()
        autosaveWork = nil
        writeDraft()
    }

    /// Retires the store: the document has been deleted or moved elsewhere,
    /// so nothing pending is written and nothing later will be either.
    public func discard() {
        autosaveWork?.cancel()
        autosaveWork = nil
        discarded = true
    }

    /// Whether there is anything worth keeping. Blank drafts get thrown away
    /// without a conversation.
    public var isBlank: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func writeDraft() {
        guard !discarded else { return }
        try? text.data(using: .utf8)?.write(to: docURL, options: .atomic)
    }

    private func refreshDraftTitle() {
        guard document.isDraft else { return }
        title = MarkdownStudioDocument.derivedTitle(from: text) ?? MarkdownStudioDocument.draftPlaceholderTitle
    }

    // MARK: - Versions

    /// Records the current working draft as a new version. No-op if nothing changed.
    @discardableResult
    public func saveVersion(reason: String) -> Bool {
        guard let history, !discarded else { return false }
        let kind = normalizeKind(reason)
        writeDraft()
        return history.saveVersion(text: text, subject: Self.title(for: kind), kind: kind)
    }

    /// Restores a version's document as the working draft and records a
    /// restore version. `id` is a version id from `revisionsPayload`.
    public func restore(id: String) -> String? {
        guard let history, !discarded, let restored = history.text(at: id) else { return nil }
        text = restored
        writeDraft()
        history.saveVersion(text: text, subject: "Restored from \(String(id.prefix(7)))", kind: "restore")
        return text
    }

    // MARK: - Dictation blocks (bound assets + explicit-text commits)

    /// Moves a recorded audio file into the document's assets folder and returns
    /// the doc-relative path (e.g. `assets/tkd_9f3a2c.m4a`). The source is
    /// consumed. Used to bind a dictation block to its captured audio.
    public func importAudio(from url: URL, id: String) -> String? {
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
        let dest = assetsDirectory.appendingPathComponent("\(id).\(ext)")
        try? FileManager.default.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            try? FileManager.default.removeItem(at: url)
            return "assets/\(id).\(ext)"
        } catch {
            return nil
        }
    }

    /// Sets the working draft to an explicit text and commits it as a version.
    /// Used when the caller already holds the authoritative post-edit text
    /// (e.g. a dictation block inserted through the editor) and must not race
    /// the debounced autosave. No-op commit if nothing changed.
    @discardableResult
    public func commit(text newText: String, reason: String) -> Bool {
        autosaveWork?.cancel()
        text = newText
        refreshDraftTitle()
        writeDraft()
        guard let history, !discarded else { return false }   // external/draft: the write is the whole save
        let kind = normalizeKind(reason)
        return history.saveVersion(text: newText, subject: Self.title(for: kind), kind: kind)
    }

    // MARK: - Compare (diff two revisions)

    /// The document's text at a given version (id from `revisionsPayload`).
    /// `"working"` returns the current working draft.
    public func documentText(at id: String) -> String? {
        if id == "working" { return text }
        return history?.text(at: id)
    }

    /// Block-aware diff payload for `window.TalkieStudio.setCompare(...)`.
    /// `fromId` is the older (A) side, `toId` the newer (B) side; either may be
    /// `"working"` for the live draft.
    public func comparePayload(fromId: String, toId: String) -> [String: Any]? {
        guard let old = documentText(at: fromId), let new = documentText(at: toId) else { return nil }
        var payload = MarkdownDiff.comparePayload(old: old, new: new)
        payload["from"] = fromId
        payload["to"] = toId
        return payload
    }

    // MARK: - JS payload

    /// Payload for `window.TalkieStudio.setRevisions(...)`.
    public func revisionsPayload() -> [String: Any] {
        guard let history else { return ["current": "v1", "total": 1, "items": [[String: Any]]()] }
        let versions = history.versions()
        let count = versions.count

        let items: [[String: Any]] = versions.enumerated().map { index, version in
            let versionNumber = count - index
            let olderWords = index + 1 < count ? versions[index + 1].words : 0
            let deltaValue = version.words - olderWords
            var delta = ""
            var deltaTone = "muted"
            if deltaValue > 0 { delta = "+\(deltaValue) w"; deltaTone = "green" }
            else if deltaValue < 0 { delta = "\u{2212}\(abs(deltaValue)) w" }
            return [
                "v": "v\(versionNumber)",
                "id": version.id,
                "kind": version.kind,
                "title": version.subject,
                "time": Self.relativeTime(fromISO: version.isoDate),
                "delta": delta,
                "deltaTone": deltaTone,
            ]
        }

        return [
            "current": "v\(count + 1)",
            "total": count + 1,
            "items": items,
        ]
    }

    // MARK: - Helpers

    private func normalizeKind(_ reason: String) -> String {
        switch reason {
        case "dictation", "voice", "restore", "autoclean", "created": return reason
        default: return "manual"
        }
    }

    private static func title(for kind: String) -> String {
        switch kind {
        case "dictation": return "Dictation inserted"
        case "voice": return "Voice edit"
        case "restore": return "Restored"
        case "autoclean": return "Auto-clean"
        default: return "Manual save"
        }
    }

    nonisolated static func wordCount(_ s: String) -> Int {
        s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).count
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func relativeTime(fromISO iso: String) -> String {
        guard let date = isoFormatter.date(from: iso) else { return "" }
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 45 { return "just now" }
        if seconds < 3600 { return "\(max(1, seconds / 60))m ago" }
        if seconds < 86_400 { return "\(seconds / 3600)h ago" }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter.string(from: date)
    }

    // MARK: - Seed

    static let seedMarkdown = """
    # Home screen — redesign notes

    Captured by voice · May 27 · cleaned up with Talkie

    ## What's working

    The **agent bar** finally reads like an instrument — the amber trace draws the eye first.

    ::: dictation title="shelf-and-sheet" duration="0:24" words="61"
    I like the shelf and the sheet — basically the sheet with the list of names, and room to breathe on the right.
    :::

    - Empty states feel *inviting*, not empty
    - Recent has room to breathe
    - Waveforms are duration-accurate now

    ## Still open

    1. Should the console live in its own tab?
    2. Tighten the tips row on small windows

    > "Talk, it moves." Keep the whole thing this quiet

    Reference the [style guide](#) first. Then run:

    ```bash
    talkie export --home > notes.md
    ```

    ## Next steps

    - [x] Ship the agent bar
    - [x] Warm up the empty states
    - [ ] Decide console-in-tab
    - [ ] Tips row responsive pass

    ---

    ### Signal check

    How the redesign scored, screen by screen.

    | Screen | Before | After |
    | --- | --- | --- |
    | Home | 3.1 | 4.6 |
    | Editor | — | 4.8 |
    """
}
