//
//  MarkdownStudioWorkspace.swift
//  TalkieKit
//
//  Multi-document shell around the Markdown Studio: a native tab strip over a
//  stack of studio editors. Each open tab keeps its own live editor (cursor,
//  scroll, undo stack survive tab switches); only the active one is visible
//  and hit-testable. Tabs are the managed Home Notes document, external
//  markdown files opened via ⌘O / the + menu / drag-and-drop, or drafts —
//  unnamed buffers that open instantly (⇧⌘N) and only become files when the
//  user asks (Save As…). The open set persists across launches, drafts
//  included.
//
//  Talkie is a companion, not a dedicated editor — but where that boundary
//  falls is the user's call, not ours. The workspace never gates or nudges;
//  it just keeps the exit ramp one right-click away (every tab's context
//  menu offers "Open in <default markdown app>" and "Reveal in Finder").
//

#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model

@MainActor
public final class MarkdownStudioWorkspaceModel: ObservableObject {
    @Published public private(set) var tabs: [MarkdownStudioDocument] = []
    @Published public private(set) var activeID: String?
    /// Tabs whose editor has been instantiated. Restored-but-never-visited
    /// tabs stay unloaded so a relaunch with many tabs doesn't spin up a
    /// WKWebView per tab before any is looked at.
    @Published public private(set) var loadedIDs: Set<String> = []
    /// Live titles for draft tabs, derived from their text by the editor.
    @Published public private(set) var draftTitles: [String: String] = [:]

    private static let defaultsKey = "markdownStudio.workspace.v1"

    public init() {
        restore()
        if tabs.isEmpty { tabs = [.homeNotes] }
        if activeID == nil || !tabs.contains(where: { $0.id == activeID }) {
            activeID = tabs.first?.id
        }
        if let activeID { loadedIDs.insert(activeID) }
    }

    public var activeDocument: MarkdownStudioDocument? {
        tabs.first { $0.id == activeID }
    }

    public func activate(_ id: String) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        activeID = id
        loadedIDs.insert(id)
        persist()
    }

    public func open(_ document: MarkdownStudioDocument) {
        if !tabs.contains(where: { $0.id == document.id }) {
            tabs.append(document)
        }
        activate(document.id)
    }

    public func open(urls: [URL]) {
        for url in urls where MarkdownStudioDocument.canOpen(url) {
            open(.external(url: url.standardizedFileURL))
        }
    }

    /// A new tab is a blank buffer, not a file: nothing to name, nowhere to
    /// put it, just somewhere to start typing.
    @discardableResult
    public func newDraft() -> MarkdownStudioDocument {
        let draft = MarkdownStudioDocument.newDraft()
        open(draft)
        return draft
    }

    public func title(for document: MarkdownStudioDocument) -> String {
        if document.isDraft, let title = draftTitles[document.id] { return title }
        return document.tabTitle
    }

    public func setTitle(_ title: String, for id: String) {
        guard draftTitles[id] != title else { return }
        draftTitles[id] = title
    }

    /// Whether a draft has anything in it. Reads the live editor when there
    /// is one, the scratch file otherwise (a restored-but-unvisited tab).
    public func isDraftBlank(_ id: String) -> Bool {
        guard let doc = tabs.first(where: { $0.id == id }), doc.isDraft else { return false }
        if let store = MarkdownStudioDocumentStore.live[id] { return store.isBlank }
        guard let text = try? String(contentsOf: doc.fileURL, encoding: .utf8) else { return true }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the tab's document can be deleted from here: drafts and
    /// external files, never the managed home document.
    public func canDelete(_ document: MarkdownStudioDocument) -> Bool {
        switch document {
        case .managed: return false
        case .draft, .external: return true
        }
    }

    /// Closes a tab. For a draft this throws the buffer away — callers
    /// confirm (or save) first when there is text in it.
    public func close(_ id: String) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if case .draft = tabs[index] { retireDraftStorage(tabs[index]) }
        tabs.remove(at: index)
        loadedIDs.remove(id)
        draftTitles[id] = nil
        if tabs.isEmpty {
            // The studio always shows something; an emptied strip falls back
            // to the managed home document.
            tabs = [.homeNotes]
        }
        if activeID == id || !tabs.contains(where: { $0.id == activeID }) {
            let neighbor = min(index, tabs.count - 1)
            activeID = tabs[neighbor].id
            loadedIDs.insert(tabs[neighbor].id)
        }
        persist()
    }

    /// Closes every other tab that can go quietly. Drafts with text in them
    /// stay open rather than being thrown away by a bulk gesture.
    public func closeOthers(keeping id: String) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        let victims = tabs.filter { $0.id != id && !($0.isDraft && !isDraftBlank($0.id)) }
        for doc in victims {
            if doc.isDraft { retireDraftStorage(doc) }
            draftTitles[doc.id] = nil
        }
        let victimIDs = Set(victims.map(\.id))
        tabs.removeAll { victimIDs.contains($0.id) }
        loadedIDs.subtract(victimIDs)
        activeID = id
        loadedIDs.insert(id)
        persist()
    }

    // MARK: Draft lifecycle

    /// Turns a draft into a real file at `destination`: writes the text
    /// there, carries any bound assets across, drops the scratch folder and
    /// swaps the tab for the external document in place. The editor is
    /// recreated against the file (the caret does not survive; the words do).
    @discardableResult
    public func saveDraft(_ id: String, to destination: URL) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == id }),
              case .draft = tabs[index] else { return false }
        let draft = tabs[index]
        let store = MarkdownStudioDocumentStore.live[id]
        let text = store?.text ?? ((try? String(contentsOf: draft.fileURL, encoding: .utf8)) ?? "")
        let target = destination.standardizedFileURL

        do {
            try text.data(using: .utf8)?.write(to: target, options: .atomic)
        } catch {
            Log(.ui).error("Markdown Studio: failed to save draft \(id) to \(target.path): \(error)")
            return false
        }

        if let folder = draft.studioFolder {
            let assets = folder.appendingPathComponent("assets", isDirectory: true)
            if let items = try? FileManager.default.contentsOfDirectory(at: assets, includingPropertiesForKeys: nil),
               !items.isEmpty {
                let destAssets = target.deletingLastPathComponent().appendingPathComponent("assets", isDirectory: true)
                try? FileManager.default.createDirectory(at: destAssets, withIntermediateDirectories: true)
                for item in items {
                    let dest = destAssets.appendingPathComponent(item.lastPathComponent)
                    try? FileManager.default.removeItem(at: dest)
                    try? FileManager.default.moveItem(at: item, to: dest)
                }
            }
        }
        retireDraftStorage(draft)

        let saved = MarkdownStudioDocument.external(url: target)
        draftTitles[id] = nil
        loadedIDs.remove(id)
        if let existing = tabs.firstIndex(where: { $0.id == saved.id }), existing != index {
            // Saved over a file already open in another tab: fold into it.
            tabs.remove(at: index)
        } else {
            tabs[index] = saved
        }
        activate(saved.id)
        return true
    }

    /// Moves an external file to the Trash and closes its tab. Returns false
    /// (tab left open) if the system refused.
    @discardableResult
    public func trashFile(_ id: String) -> Bool {
        guard let doc = tabs.first(where: { $0.id == id }), case .external(let url) = doc else { return false }
        let store = MarkdownStudioDocumentStore.live[id]
        store?.discard()
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            Log(.ui).error("Markdown Studio: failed to trash \(url.path): \(error)")
            return false
        }
        close(id)
        return true
    }

    /// Drops a draft's scratch folder and stops its editor from writing again.
    private func retireDraftStorage(_ draft: MarkdownStudioDocument) {
        MarkdownStudioDocumentStore.live[draft.id]?.discard()
        if let folder = draft.studioFolder {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Persistence

    private struct Persisted: Codable {
        var tabs: [String]
        var active: String?
    }

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let persisted = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        tabs = persisted.tabs.compactMap { id in
            guard let doc = MarkdownStudioDocument(persistedID: id) else { return nil }
            // A file renamed or deleted since last launch doesn't come back
            // as a tab of nothing; neither does a draft nobody typed into.
            switch doc {
            case .external(let url):
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            case .draft:
                guard let text = try? String(contentsOf: doc.fileURL, encoding: .utf8),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            case .managed:
                break
            }
            return doc
        }
        activeID = persisted.active
    }

    private func persist() {
        let persisted = Persisted(tabs: tabs.map(\.id), active: activeID)
        if let data = try? JSONEncoder().encode(persisted) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

// MARK: - Workspace view

public struct MarkdownStudioWorkspaceView: View {
    private let dictation: MarkdownStudioDictating?
    private let palette: MarkdownStudioPalette

    @StateObject private var model = MarkdownStudioWorkspaceModel()
    @State private var isStripDropTargeted = false

    public init(
        dictation: MarkdownStudioDictating? = nil,
        palette: MarkdownStudioPalette = .manuscript
    ) {
        self.dictation = dictation
        self.palette = palette
    }

    public var body: some View {
        VStack(spacing: 0) {
            MarkdownStudioTabStrip(
                model: model,
                palette: palette,
                isDropTargeted: $isStripDropTargeted,
                onOpenRequest: presentOpenPanel,
                onNewTabRequest: { model.newDraft() },
                onOpenURLs: { model.open(urls: $0) },
                onCloseRequest: closeTab,
                onSaveAsRequest: { presentSavePanel(for: $0, completion: nil) },
                onDeleteRequest: deleteTab
            )
            editors
        }
        .background(palette.canvas)
    }

    /// Every loaded tab keeps its editor alive; visibility follows the strip.
    private var editors: some View {
        ZStack {
            ForEach(model.tabs.filter { model.loadedIDs.contains($0.id) }, id: \.id) { doc in
                MarkdownStudioView(
                    document: doc,
                    dictation: dictation,
                    palette: palette,
                    onOpenFiles: { urls in model.open(urls: urls) },
                    onTitleChange: doc.isDraft ? { model.setTitle($0, for: doc.id) } : nil
                )
                .opacity(doc.id == model.activeID ? 1 : 0)
                .allowsHitTesting(doc.id == model.activeID)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Open / new

    private func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Markdown File"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = MarkdownStudioDocument.openableExtensions
            .compactMap { UTType(filenameExtension: $0) }
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in model.open(urls: urls) }
        }
    }

    // MARK: Draft lifecycle (save / delete / close)

    /// Save As… for a draft: the moment it gets a name and a place. The
    /// suggested name comes from the text, so a buffer that starts with a
    /// heading already knows what it wants to be called.
    private func presentSavePanel(for document: MarkdownStudioDocument, completion: ((Bool) -> Void)? = nil) {
        guard document.isDraft else { completion?(false); return }
        let panel = NSSavePanel()
        panel.title = "Save Draft"
        panel.prompt = "Save"
        panel.nameFieldStringValue = MarkdownStudioDocument.suggestedFileName(forTitle: model.title(for: document))
        panel.allowedContentTypes = [UTType(filenameExtension: "md")].compactMap { $0 }
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { completion?(false); return }
            Task { @MainActor in
                let saved = model.saveDraft(document.id, to: url)
                completion?(saved)
            }
        }
    }

    /// Delete for whatever the tab holds: a draft is discarded outright, a
    /// file goes to the Trash. Both ask first; neither touches Home Notes.
    private func deleteTab(_ document: MarkdownStudioDocument) {
        guard model.canDelete(document) else { return }
        let title = model.title(for: document)
        let alert = NSAlert()
        alert.alertStyle = .warning
        if document.isDraft {
            alert.messageText = "Delete the draft “\(title)”?"
            alert.informativeText = "This draft has never been saved. Deleting it can't be undone."
            alert.addButton(withTitle: "Delete Draft")
        } else {
            alert.messageText = "Move “\(title)” to the Trash?"
            alert.informativeText = "The file will be moved to the Trash and its tab closed."
            alert.addButton(withTitle: "Move to Trash")
        }
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if document.isDraft {
            model.close(document.id)
        } else {
            model.trashFile(document.id)
        }
    }

    /// Closing a tab with an unsaved draft in it is the one place the studio
    /// stops to ask: save it, throw it away, or keep going. Blank drafts and
    /// files just close.
    private func closeTab(_ document: MarkdownStudioDocument) {
        guard document.isDraft, !model.isDraftBlank(document.id) else {
            model.close(document.id)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Save the draft “\(model.title(for: document))”?"
        alert.informativeText = "It hasn't been saved as a file yet. If you don't save, the text is gone."
        alert.addButton(withTitle: "Save…")
        alert.addButton(withTitle: "Cancel")
        let dontSave = alert.addButton(withTitle: "Don't Save")
        dontSave.hasDestructiveAction = true
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = .command
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            presentSavePanel(for: document)   // saved tab stays open as the file
        case .alertThirdButtonReturn:
            model.close(document.id)
        default:
            break
        }
    }

    // MARK: External editor lookup

    static func defaultEditorApp(for url: URL) -> (name: String, appURL: URL)? {
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        var name = FileManager.default.displayName(atPath: appURL.path)
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        return (name, appURL)
    }
}

// MARK: - Tab strip

private struct MarkdownStudioTabStrip: View {
    @ObservedObject var model: MarkdownStudioWorkspaceModel
    let palette: MarkdownStudioPalette
    @Binding var isDropTargeted: Bool
    let onOpenRequest: () -> Void
    let onNewTabRequest: () -> Void
    let onOpenURLs: ([URL]) -> Void
    let onCloseRequest: (MarkdownStudioDocument) -> Void
    let onSaveAsRequest: (MarkdownStudioDocument) -> Void
    let onDeleteRequest: (MarkdownStudioDocument) -> Void

    @State private var hoveredID: String?

    static let stripHeight: CGFloat = 34

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(model.tabs, id: \.id) { doc in
                        StudioTab(
                            document: doc,
                            title: model.title(for: doc),
                            palette: palette,
                            isActive: doc.id == model.activeID,
                            isHovered: doc.id == hoveredID,
                            canDelete: model.canDelete(doc),
                            onActivate: { model.activate(doc.id) },
                            onClose: { onCloseRequest(doc) },
                            onCloseOthers: { model.closeOthers(keeping: doc.id) },
                            onSaveAs: { onSaveAsRequest(doc) },
                            onDelete: { onDeleteRequest(doc) },
                            onHover: { inside in
                                hoveredID = inside ? doc.id : (hoveredID == doc.id ? nil : hoveredID)
                            }
                        )
                    }
                }
            }

            Spacer(minLength: 0)

            addMenu
                .padding(.horizontal, 6)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .leading) {
                    Rectangle().fill(palette.edge.opacity(0.14)).frame(width: 1)
                }
        }
        .frame(height: Self.stripHeight)
        // Hairline first (drawn in front of the wash, behind the tabs), so
        // the active tab's fill covers it and the tab runs straight into the
        // toolbar below, as in a code editor.
        .background(alignment: .bottom) {
            Rectangle().fill(palette.edge.opacity(0.14)).frame(height: 1)
        }
        // The strip sits a shade below the toolbar so the open tab, which
        // takes the toolbar's fill, reads without an accent bar.
        .background(palette.edge.opacity(0.16))
        .background(palette.status)
        .overlay {
            if isDropTargeted {
                Rectangle().strokeBorder(palette.accent.opacity(0.8), lineWidth: 1.5)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .animation(.easeOut(duration: 0.15), value: model.activeID)
        .animation(.easeOut(duration: 0.15), value: hoveredID)
    }

    private var addMenu: some View {
        Menu {
            Button(action: onNewTabRequest) {
                Label("New Tab", systemImage: "plus.square")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Button(action: onOpenRequest) {
                Label("Open File…", systemImage: "folder")
            }
            .keyboardShortcut("o", modifiers: .command)
            if let active = model.activeDocument, active.isDraft || model.canDelete(active) {
                Divider()
                if active.isDraft {
                    Button(action: { onSaveAsRequest(active) }) {
                        Label("Save As…", systemImage: "square.and.arrow.down")
                    }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                }
                if model.canDelete(active) {
                    Button(role: .destructive, action: { onDeleteRequest(active) }) {
                        Label(active.isDraft ? "Delete Draft…" : "Move to Trash…", systemImage: "trash")
                    }
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.inkDim)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("New tab or open a markdown file (⇧⌘N / ⌘O)")
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else { return false }
        // Providers resolve asynchronously; collect the whole batch before
        // handing it over, so a many-file drop triggers one open request (and
        // at most one "that's a lot of tabs" conversation), not one per file.
        let collector = DropURLCollector(expected: fileProviders.count, onOpenURLs: onOpenURLs)
        for provider in fileProviders {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                collector.add(url)
            }
        }
        return true
    }
}

/// Gathers the URLs of one drop's providers as they resolve, then delivers
/// them to the main actor in a single batch.
private final class DropURLCollector: @unchecked Sendable {
    private let queue = DispatchQueue(label: "to.talkie.studio.drop-collect")
    private var urls: [URL] = []
    private var remaining: Int
    private let onOpenURLs: ([URL]) -> Void

    init(expected: Int, onOpenURLs: @escaping ([URL]) -> Void) {
        remaining = expected
        self.onOpenURLs = onOpenURLs
    }

    func add(_ url: URL?) {
        queue.async {
            if let url { self.urls.append(url) }
            self.remaining -= 1
            guard self.remaining == 0, !self.urls.isEmpty else { return }
            let batch = self.urls
            let deliver = self.onOpenURLs
            DispatchQueue.main.async { deliver(batch) }
        }
    }
}

// MARK: - Single tab

private struct StudioTab: View {
    let document: MarkdownStudioDocument
    let title: String
    let palette: MarkdownStudioPalette
    let isActive: Bool
    let isHovered: Bool
    let canDelete: Bool
    let onActivate: () -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void
    let onSaveAs: () -> Void
    let onDelete: () -> Void
    let onHover: (Bool) -> Void

    /// Drafts wear an empty sheet: there is no file behind them yet.
    private var icon: String {
        switch document {
        case .managed: return "text.book.closed"
        case .draft: return "doc"
        case .external: return "doc.text"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(isActive ? palette.inkDim : palette.inkFaint)

            Text(title)
                .font(.system(size: 12, weight: .regular))
                .italic(document.isDraft)
                .foregroundStyle(isActive ? palette.ink : palette.inkDim)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 150, alignment: .leading)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(palette.inkFaint)
                    .frame(width: 14, height: 14)
                    .background(RoundedRectangle(cornerRadius: 3).fill(palette.edge.opacity(isHovered ? 0.08 : 0)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isActive ? 1 : 0)
            .scaleEffect(isHovered || isActive ? 1 : 0.6)
            .help("Close tab")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: MarkdownStudioTabStrip.stripHeight)
        // Square tabs split by hairlines. The active tab takes the toolbar's
        // fill and drops the strip's bottom rule, so it opens into the page.
        .background(tabFill)
        .overlay(alignment: .trailing) {
            Rectangle().fill(palette.edge.opacity(0.14)).frame(width: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onActivate)
        .onHover(perform: onHover)
        .help(document.tabTooltip)
        .contextMenu { contextMenu }
    }

    private var tabFill: Color {
        if isActive { return palette.panel }
        return isHovered ? palette.edge.opacity(0.06) : .clear
    }

    @ViewBuilder
    private var contextMenu: some View {
        if document.isDraft {
            Button("Save As…", action: onSaveAs)
        }
        if document.isOnDisk {
            if let editor = MarkdownStudioWorkspaceView.defaultEditorApp(for: document.fileURL) {
                Button("Open in \(editor.name)") {
                    NSWorkspace.shared.open(
                        [document.fileURL],
                        withApplicationAt: editor.appURL,
                        configuration: NSWorkspace.OpenConfiguration()
                    )
                }
            }
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([document.fileURL])
            }
        }
        if canDelete {
            Divider()
            Button(document.isDraft ? "Delete Draft…" : "Move to Trash…", role: .destructive, action: onDelete)
        }
        Divider()
        Button("Close Tab", action: onClose)
        Button("Close Other Tabs", action: onCloseOthers)
    }
}
#endif
