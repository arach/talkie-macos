//
//  MarkdownStudioDocument.swift
//  TalkieKit
//
//  What a Markdown Studio editor is pointed at. Three kinds:
//    .managed  — a studio-owned document: its own folder under App Support
//                with a git repo, so autosave + Revisions/Compare all work.
//    .draft    — an unsaved buffer. Starts empty the instant a tab opens, no
//                name asked for; text autosaves into a studio-owned scratch
//                folder so it survives relaunch. "Save As…" turns it into an
//                external file; "Delete" throws it away. No history.
//    .external — a real markdown file somewhere on disk, edited in place.
//                The studio never creates a .git in a user's folder, so
//                history is unavailable for these; autosave writes straight
//                back to the file.
//

#if os(macOS)
import Foundation

public enum MarkdownStudioDocument: Hashable, Identifiable, Sendable {
    case managed(id: String)
    case draft(id: String)
    case external(url: URL)

    public static let homeNotes = MarkdownStudioDocument.managed(id: "home-notes")

    /// A fresh, empty, unnamed buffer.
    public static func newDraft() -> MarkdownStudioDocument {
        .draft(id: String(UUID().uuidString.prefix(8)).lowercased())
    }

    /// Stable identity — survives relaunch (used for tab persistence).
    public var id: String {
        switch self {
        case .managed(let id): return "managed:\(id)"
        case .draft(let id): return "draft:\(id)"
        case .external(let url): return "external:\(url.standardizedFileURL.path)"
        }
    }

    /// Short label for a tab. Drafts report the placeholder; the workspace
    /// swaps in a title derived from the text once there is some.
    public var tabTitle: String {
        switch self {
        case .managed: return "Home Notes"
        case .draft: return Self.draftPlaceholderTitle
        case .external(let url): return url.deletingPathExtension().lastPathComponent
        }
    }

    /// Longer hover/tooltip label.
    public var tabTooltip: String {
        switch self {
        case .managed: return "Home Notes — studio document with version history"
        case .draft: return "Unsaved draft — Save As… to put it on disk"
        case .external(let url): return url.path
        }
    }

    public var isExternal: Bool {
        if case .external = self { return true }
        return false
    }

    public var isDraft: Bool {
        if case .draft = self { return true }
        return false
    }

    /// Whether the document is a real file the user can locate (Reveal in
    /// Finder, Open in <app>). Drafts live in studio storage and are not.
    public var isOnDisk: Bool { !isDraft }

    /// Root of the studio's own storage: managed documents and draft folders.
    public static var studioDirectory: URL {
        TalkieEnvironment.current.componentAppSupportDirectory(named: "TalkieMarkdownStudio")
    }

    /// The folder a studio-owned document (managed or draft) lives in.
    /// External files have no studio folder.
    public var studioFolder: URL? {
        switch self {
        case .managed(let id):
            return Self.studioDirectory.appendingPathComponent(id, isDirectory: true)
        case .draft(let id):
            return Self.studioDirectory
                .appendingPathComponent("drafts", isDirectory: true)
                .appendingPathComponent(id, isDirectory: true)
        case .external:
            return nil
        }
    }

    /// The markdown file behind this document, for Reveal in Finder /
    /// "Open in <app>". Managed documents and drafts point at their
    /// document.md inside the studio's App Support folder.
    public var fileURL: URL {
        switch self {
        case .managed, .draft:
            return studioFolder!.appendingPathComponent("document.md")
        case .external(let url):
            return url
        }
    }

    // MARK: - Persistence (tab restore across launches)

    /// Round-trips through the same string as `id`.
    public init?(persistedID: String) {
        if persistedID.hasPrefix("managed:") {
            let id = String(persistedID.dropFirst("managed:".count))
            guard !id.isEmpty else { return nil }
            self = .managed(id: id)
        } else if persistedID.hasPrefix("draft:") {
            let id = String(persistedID.dropFirst("draft:".count))
            guard !id.isEmpty else { return nil }
            self = .draft(id: id)
        } else if persistedID.hasPrefix("external:") {
            let path = String(persistedID.dropFirst("external:".count))
            guard !path.isEmpty else { return nil }
            self = .external(url: URL(fileURLWithPath: path))
        } else {
            return nil
        }
    }

    // MARK: - File types the studio opens

    /// Extensions accepted by drop / quick-open.
    public static let openableExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mdx", "txt"]

    public static func canOpen(_ url: URL) -> Bool {
        url.isFileURL && openableExtensions.contains(url.pathExtension.lowercased())
    }

    // MARK: - Draft titles

    public static let draftPlaceholderTitle = "Untitled"

    /// A title read off the text itself, so an unnamed buffer is labelled by
    /// what it says: the first heading if there is one, otherwise the first
    /// line with words in it. Nil while the buffer is blank.
    public static func derivedTitle(from text: String, maxLength: Int = 48) -> String? {
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = Substring(rawLine).trimmingCharacters(in: .whitespaces)[...]
            // Strip leading block markers: headings, quotes, list bullets.
            while let first = line.first, "#>-*".contains(first) || first == " " {
                line = line.dropFirst()
            }
            let cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            if cleaned.count <= maxLength { return cleaned }
            // Cut at a word boundary where one exists in the tail.
            let head = cleaned.prefix(maxLength)
            if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > maxLength / 2 {
                return String(head[..<space]) + "…"
            }
            return String(head) + "…"
        }
        return nil
    }

    /// A safe default file name for Save As…, from the draft's title.
    public static func suggestedFileName(forTitle title: String?) -> String {
        let base = (title ?? draftPlaceholderTitle)
            .replacingOccurrences(of: "…", with: "")
            .map { ch -> Character in "/:\\".contains(ch) ? "-" : ch }
        let name = String(base).trimmingCharacters(in: .whitespacesAndNewlines)
        return (name.isEmpty ? draftPlaceholderTitle : name) + ".md"
    }
}
#endif
