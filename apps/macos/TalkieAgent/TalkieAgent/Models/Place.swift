//
//  Place.swift
//  TalkieAgent
//
//  A place is somewhere the user dictates into: a browser page, a terminal
//  folder, a document, or an app window. Places are learned from where
//  dictations land, never by scanning the machine, and back Agent Home's
//  "jump back in" surfaces.
//

import Foundation

struct Place: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case page       // a browser URL
        case folder     // a terminal working directory, or a folder document
        case document   // a file open in an app
        case window     // an app window known only by its title
        case app        // the app itself, when nothing finer is known
    }

    /// Stable identity, derived by `PlaceResolver`. Two dictations share a
    /// place exactly when they resolve to the same id.
    let id: String
    var kind: Kind
    var bundleID: String
    var appName: String
    var title: String
    var detail: String?
    /// URL to reopen (web or file URL); nil when the place can only be
    /// reached by bringing its app or window forward.
    var target: String?
    /// Latest raw window title, used to raise the exact window on return.
    var windowTitle: String?
    var firstSeenAt: Date
    var lastSeenAt: Date
    var dictationCount: Int
    var lastSnippet: String
    var lastRecordingID: UUID?
    /// CGWindowID of the window last dictated into, when it was seen live.
    /// Window ids die with the window; navigation checks it is still alive.
    var windowID: UInt32?
    /// When the place's screenshot was taken; nil when it has none.
    var shotAt: Date?

    init(_ sighting: PlaceSighting) {
        id = sighting.id
        kind = sighting.kind
        bundleID = sighting.bundleID
        appName = sighting.appName
        title = sighting.title
        detail = sighting.detail
        target = sighting.target
        windowTitle = sighting.windowTitle
        firstSeenAt = sighting.at
        lastSeenAt = sighting.at
        dictationCount = 1
        lastSnippet = sighting.snippet
        lastRecordingID = sighting.recordingID
    }

    /// Fold another dictation at this place in. The newest sighting owns the
    /// display fields; sightings may arrive out of order during backfill.
    mutating func absorb(_ sighting: PlaceSighting) {
        dictationCount += 1
        firstSeenAt = min(firstSeenAt, sighting.at)
        guard sighting.at >= lastSeenAt else { return }
        lastSeenAt = sighting.at
        appName = sighting.appName
        title = sighting.title
        detail = sighting.detail
        target = sighting.target ?? target
        windowTitle = sighting.windowTitle ?? windowTitle
        lastSnippet = sighting.snippet
        lastRecordingID = sighting.recordingID
    }
}

/// One dictation, resolved to the place it landed in.
struct PlaceSighting: Equatable, Sendable {
    var id: String
    var kind: Place.Kind
    var bundleID: String
    var appName: String
    var title: String
    var detail: String?
    var target: String?
    var windowTitle: String?
    var at: Date
    var snippet: String
    var recordingID: UUID?
}

/// The dictation context a place is resolved from.
struct PlaceSignal: Equatable, Sendable {
    var bundleID: String?
    var appName: String?
    var windowTitle: String?
    var browserURL: String?
    var documentURL: String?
    var terminalWorkingDir: String?
    var text: String
    var at: Date
    var recordingID: UUID?
}

enum PlaceResolver {
    static let browserBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser",
        "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.vivaldi.Vivaldi", "com.kagi.kagimacOS", "app.zen-browser.zen",
    ]

    static let terminalBundleIDs: Set<String> = [
        "com.googlecode.iterm2", "com.apple.Terminal", "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable", "co.zeit.hyper", "com.github.wez.wezterm",
        "net.kovidgoyal.kitty", "org.alacritty",
    ]

    /// Talkie's own apps are where dictations are reviewed, not places.
    static func isOwnApp(_ bundleID: String) -> Bool {
        bundleID.hasPrefix("to.talkie.")
    }

    static let snippetLimit = 240

    static func resolve(_ signal: PlaceSignal) -> PlaceSighting? {
        guard let bundleID = signal.bundleID?.placeTrimmed, !isOwnApp(bundleID) else { return nil }
        let appName = signal.appName?.placeTrimmed ?? bundleID
        let rawTitle = signal.windowTitle?.placeTrimmed
        let isTerminal = terminalBundleIDs.contains(bundleID)
        let title = rawTitle.map {
            cleanTitle($0, appName: appName, isBrowser: browserBundleIDs.contains(bundleID), isTerminal: isTerminal)
        }?.placeTrimmed
        let snippet = String(signal.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(snippetLimit))

        func sighting(_ kind: Place.Kind, key: String, title: String, detail: String?, target: String?) -> PlaceSighting {
            PlaceSighting(
                id: "\(kind.rawValue)|\(bundleID)|\(key)",
                kind: kind, bundleID: bundleID, appName: appName,
                title: title, detail: detail, target: target, windowTitle: rawTitle,
                at: signal.at, snippet: snippet, recordingID: signal.recordingID
            )
        }

        // Only real browsers own a page. Other apps (Codex's in-app browser)
        // can report a URL that isn't where the user was typing.
        if browserBundleIDs.contains(bundleID),
           let raw = signal.browserURL?.placeTrimmed ?? signal.documentURL?.placeTrimmed,
           let page = pageKey(raw) {
            return sighting(.page, key: page.key, title: title ?? page.host, detail: page.host, target: raw)
        }

        // A terminal reports its cwd as a document URL; a URL with an
        // extension is a file it was pointed at, not where it sits.
        let folderPath = signal.terminalWorkingDir?.placeTrimmed.map(standardizedPath)
            ?? fileURL(signal.documentURL).flatMap { url in
                (url.hasDirectoryPath || (isTerminal && url.pathExtension.isEmpty)) ? standardizedPath(url.path) : nil
            }
        if let folderPath {
            return sighting(.folder, key: folderPath, title: abbreviated(folderPath), detail: appName,
                            target: URL(fileURLWithPath: folderPath, isDirectory: true).absoluteString)
        }

        if let url = fileURL(signal.documentURL) {
            let path = standardizedPath(url.path)
            let parent = (path as NSString).deletingLastPathComponent
            return sighting(.document, key: path, title: (path as NSString).lastPathComponent,
                            detail: abbreviated(parent), target: url.absoluteString)
        }

        if let title, title.caseInsensitiveCompare(appName) != .orderedSame {
            return sighting(.window, key: windowKey(title), title: title, detail: appName, target: nil)
        }

        return sighting(.app, key: "", title: appName, detail: nil, target: nil)
    }

    // MARK: - Normalization

    /// Status words agent CLIs prefix onto the session title while working.
    static let agentStatePrefixes = ["Thinking - ", "Responding - ", "Working - "]

    /// Strip status glyphs agents paint into terminal titles ("✳ Claude
    /// Code", braille spinners) and browser chrome ("… - Google Chrome - Arach").
    static func cleanTitle(_ raw: String, appName: String, isBrowser: Bool, isTerminal: Bool = false) -> String {
        var title = Substring(raw)
        let keepLeading = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "~/#@.([\"'"))
        while let first = title.unicodeScalars.first, !keepLeading.contains(first) {
            title = title.dropFirst()
        }
        // Braille spinners also sit mid-title ("π ⠹ Review…").
        var result = String(String.UnicodeScalarView(title.unicodeScalars.filter { !(0x2800...0x28FF).contains($0.value) }))
            .replacingOccurrences(of: "  ", with: " ")
        if isTerminal, let prefix = agentStatePrefixes.first(where: { result.hasPrefix($0) }) {
            result.removeFirst(prefix.count)
        }
        if isBrowser {
            for marker in [" - \(appName)", " — \(appName)", " - High memory usage"] {
                if let range = result.range(of: marker) {
                    result = String(result[..<range.lowerBound])
                }
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Identity of a window title: its words, case-folded. Spinners and
    /// prompt glyphs mid-title ("π ⠹ Review…", "π > Review…") change while
    /// the window stays the same.
    static func windowKey(_ title: String) -> String {
        title
            .split(whereSeparator: \.isWhitespace)
            .filter { word in word.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) && !(0x2800...0x28FF).contains($0.value) } }
            .joined(separator: " ")
            .lowercased()
    }

    /// Host plus path identifies a page; query and fragment are view state.
    /// Bare hosts and `/watch` keep their query, since that is where the
    /// identity lives.
    static func pageKey(_ raw: String) -> (key: String, host: String)? {
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              var host = components.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if let port = components.port { host += ":\(port)" }
        var path = components.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if path == "/" { path = "" }
        var key = host + path
        if (path.isEmpty || path == "/watch"), let query = components.query?.placeTrimmed {
            key += "?" + query
        }
        return (key, host)
    }

    static func fileURL(_ raw: String?) -> URL? {
        guard let raw = raw?.placeTrimmed, let url = URL(string: raw), url.isFileURL, !url.path.isEmpty else { return nil }
        return url
    }

    static func standardizedPath(_ path: String) -> String {
        var standardized = (path as NSString).expandingTildeInPath
        standardized = (standardized as NSString).standardizingPath
        while standardized.count > 1, standardized.hasSuffix("/") { standardized.removeLast() }
        return standardized
    }

    static func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

private extension String {
    var placeTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
