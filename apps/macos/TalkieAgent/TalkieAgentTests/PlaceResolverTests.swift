import Foundation
import Testing
@testable import TalkieAgent

/// Places are resolved from the context a dictation carries. The fixtures
/// mirror real metadata shapes: iTerm reports its cwd as a document URL,
/// Chrome decorates titles, Codex reports URLs from its in-app browser.
struct PlaceResolverTests {
    private func signal(
        _ bundleID: String?,
        app: String? = nil,
        title: String? = nil,
        browserURL: String? = nil,
        documentURL: String? = nil,
        cwd: String? = nil,
        text: String = "hello there"
    ) -> PlaceSignal {
        PlaceSignal(
            bundleID: bundleID, appName: app, windowTitle: title,
            browserURL: browserURL, documentURL: documentURL, terminalWorkingDir: cwd,
            text: text, at: Date(timeIntervalSince1970: 1_000), recordingID: nil
        )
    }

    @Test("A terminal's document URL is its working folder")
    func terminalFolder() throws {
        let sighting = try #require(PlaceResolver.resolve(signal(
            "com.googlecode.iterm2", app: "iTerm2", title: "herdr --session talkie",
            documentURL: "file:///Users/example/dev/talkie/"
        )))
        #expect(sighting.kind == .folder)
        #expect(sighting.id == "folder|com.googlecode.iterm2|/Users/example/dev/talkie")
        #expect(sighting.detail == "iTerm2")
        #expect(sighting.windowTitle == "herdr --session talkie")
    }

    @Test("Browser pages key on host and path, and drop Chrome's title chrome")
    func browserPage() throws {
        let sighting = try #require(PlaceResolver.resolve(signal(
            "com.google.Chrome", app: "Google Chrome",
            title: "Talkie Voice Notes Watchface - High memory usage - 1.1 GB - Google Chrome - Arach (a@b.c)",
            browserURL: "https://www.claude.ai/design/p/cc77?file=T#top"
        )))
        #expect(sighting.kind == .page)
        #expect(sighting.id == "page|com.google.Chrome|claude.ai/design/p/cc77")
        #expect(sighting.title == "Talkie Voice Notes Watchface")
        #expect(sighting.detail == "claude.ai")
        #expect(sighting.target == "https://www.claude.ai/design/p/cc77?file=T#top")
    }

    @Test("Local dev servers keep their port")
    func localhostPort() {
        let a = PlaceResolver.pageKey("http://localhost:3500/app#focus=logo")
        let b = PlaceResolver.pageKey("http://localhost:3500/app#focus=logo&fullscreen=logo")
        #expect(a?.key == "localhost:3500/app")
        #expect(a?.key == b?.key)
    }

    @Test("A URL from a non-browser app does not make a page")
    func codexURLIsNotAPage() throws {
        let sighting = try #require(PlaceResolver.resolve(signal(
            "com.openai.codex", app: "Codex", title: "Codex",
            browserURL: "https://github.com/arach/openscout/pull/242"
        )))
        #expect(sighting.kind == .app)
        #expect(sighting.id == "app|com.openai.codex|")
    }

    @Test("Agent spinner glyphs don't split a terminal window into many places")
    func spinnerGlyphs() throws {
        let a = try #require(PlaceResolver.resolve(signal("com.googlecode.iterm2", app: "iTerm2", title: "✳ Claude Code")))
        let b = try #require(PlaceResolver.resolve(signal("com.googlecode.iterm2", app: "iTerm2", title: "⠂ Claude Code")))
        #expect(a.kind == .window)
        #expect(a.title == "Claude Code")
        #expect(a.id == b.id)
    }

    @Test("Mid-title spinners and agent state prefixes keep one session one place")
    func agentSessionTitles() throws {
        let titles = ["π > Review ASR", "π ⠹ Review ASR", "π ⠦ Review ASR"]
        let ids = try titles.map { try #require(PlaceResolver.resolve(signal("com.mitchellh.ghostty", app: "Ghostty", title: $0))).id }
        #expect(Set(ids).count == 1)

        let working = try #require(PlaceResolver.resolve(signal("com.mitchellh.ghostty", app: "Ghostty", title: "Thinking - Fix menu bar")))
        let idle = try #require(PlaceResolver.resolve(signal("com.mitchellh.ghostty", app: "Ghostty", title: "Fix menu bar")))
        #expect(working.title == "Fix menu bar")
        #expect(working.id == idle.id)
    }

    @Test("A terminal pointed at a file makes a document, not a folder")
    func terminalFile() throws {
        let sighting = try #require(PlaceResolver.resolve(signal(
            "com.mitchellh.ghostty", app: "Ghostty", documentURL: "file:///private/tmp/agentlist-status.html"
        )))
        #expect(sighting.kind == .document)
    }

    @Test("A file document keys on its path")
    func document() throws {
        let sighting = try #require(PlaceResolver.resolve(signal(
            "com.apple.TextEdit", app: "TextEdit", title: "notes.txt",
            documentURL: "file:///Users/example/Desktop/notes.txt"
        )))
        #expect(sighting.kind == .document)
        #expect(sighting.title == "notes.txt")
        #expect(sighting.id == "document|com.apple.TextEdit|/Users/example/Desktop/notes.txt")
    }

    @Test("Talkie's own apps and unknown apps are not places")
    func skipped() {
        #expect(PlaceResolver.resolve(signal("to.talkie.app.mac.dev", app: "Talkie")) == nil)
        #expect(PlaceResolver.resolve(signal(nil)) == nil)
        #expect(PlaceResolver.resolve(signal("  ")) == nil)
    }

    @Test("Empty context strings fall through to the window title")
    func emptyStrings() throws {
        let sighting = try #require(PlaceResolver.resolve(signal(
            "com.tinyspeck.slackmacgap", app: "Slack", title: "#talkie-design", documentURL: ""
        )))
        #expect(sighting.kind == .window)
        #expect(sighting.title == "#talkie-design")
    }

    @Test("The newest sighting owns the display fields; counts accumulate")
    func absorb() throws {
        var older = try #require(PlaceResolver.resolve(signal("com.googlecode.iterm2", app: "iTerm2", cwd: "/tmp/x", text: "first")))
        older.at = Date(timeIntervalSince1970: 100)
        var newer = older
        newer.at = Date(timeIntervalSince1970: 200)
        newer.snippet = "second"

        var place = Place(newer)
        place.absorb(older)
        #expect(place.dictationCount == 2)
        #expect(place.lastSnippet == "second")
        #expect(place.firstSeenAt == Date(timeIntervalSince1970: 100))
        #expect(place.lastSeenAt == Date(timeIntervalSince1970: 200))
    }
}
