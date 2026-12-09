//
//  CommandPaletteView.swift
//  Talkie macOS
//
//  The ⌘K command menu. One field for commands, recordings, settings and
//  voice. Rows sit in fixed groups by intent; the current screen supplies
//  the suggestions (⌘1–⌘5). When nothing matches, the text becomes a
//  request: an edit in Compose, a Talkie agent task elsewhere.
//
//  Voice lives inside the field. Hold ⌥ (or click the mic) to speak; the
//  field shows the live state with a level line along its bottom edge and
//  a timer. When you stop, the words land in the field and act exactly like
//  typed text. This replaces the separate VoiceCommandOverlay inside the
//  menu; ⇧⌘V still opens that overlay on its own.
//
//  Studio: .studio/app/command-menu (treatment "A + C").
//

import SwiftUI
import AppKit
import TalkieKit

private let log = Log(.ui)

// MARK: - Style

/// Everything that differs between studio treatments, kept in one place.
/// The app ships A + C; `.harness` is treatment B for comparison
/// (DEBUG: TALKIE_COMMAND_MENU_STYLE=harness).
struct CommandMenuStyle {
    let width: CGFloat
    let listHeight: CGFloat
    let cornerRadius: CGFloat
    let fieldSize: CGFloat
    let fieldHeight: CGFloat
    let rowHeight: CGFloat
    let rowTitleSize: CGFloat
    let iconTiles: Bool
    let keyPills: Bool

    static let affectVoice = CommandMenuStyle(
        width: 600, listHeight: 360, cornerRadius: 12,
        fieldSize: 15, fieldHeight: 52, rowHeight: 40, rowTitleSize: 13,
        iconTiles: true, keyPills: true
    )

    static let harness = CommandMenuStyle(
        width: 720, listHeight: 380, cornerRadius: 6,
        fieldSize: 13, fieldHeight: 40, rowHeight: 28, rowTitleSize: 12,
        iconTiles: false, keyPills: false
    )

    static var current: CommandMenuStyle {
        #if DEBUG
        if ProcessInfo.processInfo.environment["TALKIE_COMMAND_MENU_STYLE"] == "harness" { return .harness }
        #endif
        return .affectVoice
    }
}

// MARK: - Model

enum CommandMenuGroup: Int, CaseIterable {
    case suggestions, goto, recordings, actions, settings, fallback, request, debug

    var title: String {
        switch self {
        case .suggestions: return "Suggestions"
        case .goto: return "Go to"
        case .recordings: return "Recordings"
        case .actions: return "Actions"
        case .settings: return "Settings"
        case .fallback: return "No match"
        case .request: return "Or as a request"
        case .debug: return "Debug & report"
        }
    }
}

enum CommandMenuPage: Equatable {
    case settings
    case workflows
    case sendTo(TalkieObject)
    case answer(String)

    var title: String {
        switch self {
        case .settings: return "Settings"
        case .workflows: return "Workflows"
        case .sendTo: return "Send to"
        case .answer: return "Talkie agent"
        }
    }
}

struct CommandMenuItem: Identifiable {
    enum Effect {
        /// Close the menu, then run once the window has its focus back.
        case run(@MainActor () -> Void)
        /// Run with the menu still open.
        case stay(@MainActor () -> Void)
        case push(CommandMenuPage)
    }

    let id: String
    var group: CommandMenuGroup
    let title: String
    var hint: String? = nil
    let icon: String
    var shortcut: String? = nil
    var keywords: String = ""
    var recording: TalkieObject? = nil
    let effect: Effect

    var opensPage: Bool {
        if case .push = effect { return true }
        return false
    }
}

@MainActor @Observable
final class CommandMenuModel {
    /// `note` says who answered when the first choice failed:
    /// "OpenAI key failed; answered on-device".
    enum AnswerState: Equatable { case idle, asking, answered(String, note: String?), failed(String) }
    enum VoiceState: Equatable { case idle, listening, transcribing, failed(String) }

    var query = "" {
        didSet {
            guard query != oldValue else { return }
            selection = 0
            scheduleRecordingSearch()
        }
    }
    var selection = 0
    private(set) var pages: [CommandMenuPage] = []
    private(set) var recent: [TalkieObject] = []
    private(set) var latestMeeting: TalkieObject?
    private(set) var matchedRecordings: [TalkieObject] = []
    private(set) var answer: AnswerState = .idle
    private(set) var voice: VoiceState = .idle
    private(set) var voiceStartedAt: Date?
    /// Live words from the streaming preview, shown dim in the field until the
    /// precise transcript of the whole clip replaces them.
    private(set) var heard = ""

    /// Set by the view; closes the menu.
    @ObservationIgnored var close: () -> Void = {}

    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var askTask: Task<Void, Never>?
    @ObservationIgnored private var voiceTask: Task<Void, Never>?
    @ObservationIgnored private var preview: StreamingPreviewFeed?
    /// Bumped on each capture and cancel, so a late result can't land.
    @ObservationIgnored private var voiceToken = 0

    var screen: NavigationSection { NavigationState.shared.selectedSection ?? .home }
    var page: CommandMenuPage? { pages.last }
    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isVoiceActive: Bool { voice == .listening || voice == .transcribing }

    // MARK: Lifecycle

    func load() {
        Task {
            let rows = (try? await TalkieObjectRepository().searchRecordings(query: "", limit: 40)) ?? []
            recent = Array(rows.prefix(4))
            latestMeeting = rows.first { $0.type == .meeting }
        }
    }

    func tearDown() {
        searchTask?.cancel()
        askTask?.cancel()
        if isVoiceActive { cancelVoice() }
    }

    // MARK: Pages

    func push(_ page: CommandMenuPage) {
        pages.append(page)
        query = ""
        selection = 0
        if case .answer(let text) = page { ask(text) }
    }

    func pop() {
        guard !pages.isEmpty else { return }
        if case .answer = pages.last { askTask?.cancel(); answer = .idle }
        pages.removeLast()
        query = ""
        selection = 0
    }

    // MARK: Items

    var items: [CommandMenuItem] {
        let q = trimmedQuery
        switch page {
        case .settings?: return settingsPageItems(q)
        case .workflows?: return workflowItems(q)
        case .sendTo(let recording)?: return sendToItems(q, recording)
        case .answer(let asked)?: return answerItems(asked)
        case nil: return q.isEmpty ? rootItems() : searchItems(q)
        }
    }

    private func rootItems() -> [CommandMenuItem] {
        let suggestions = suggestionItems()
        let taken = Set(suggestions.compactMap { suggestionSection[$0.id] })
        let goto = gotoItems().filter {
            guard let section = gotoSection[$0.id] else { return false }
            return Self.primaryGoto.contains(section) && section != screen && !taken.contains(section)
        }
        return suggestions
            + goto
            + recent.map(recordingItem)
            + Array(actionItems().prefix(3))
            + [settingsRootItem]
    }

    private func searchItems(_ q: String) -> [CommandMenuItem] {
        var pool = gotoItems() + actionItems() + [settingsRootItem] + debugItems()
        pool = pool.filter { Self.matches(q, $0.title, $0.hint, $0.keywords) }
        let settings = SettingsSearchEntry.matching(q).prefix(4).map(settingsEntryItem)
        let recordings = matchedRecordings.map(recordingItem)
        let hits = (pool + settings + recordings).sorted { $0.group.rawValue < $1.group.rawValue }
        if hits.isEmpty { return fallbackItems(q) }
        // A sentence that happens to match a recording is still likely a
        // request; keep that path one arrow away at the end of the list.
        guard Self.words(q).count >= 3 else { return hits }
        let asRequest = fallbackItems(q).map { item -> CommandMenuItem in
            var item = item
            item.group = .request
            item.shortcut = nil
            return item
        }
        return hits.filter { $0.group != .debug } + asRequest + hits.filter { $0.group == .debug }
    }

    // MARK: Suggestions

    @ObservationIgnored private var suggestionSection: [String: NavigationSection] = [:]

    private func suggestionItems() -> [CommandMenuItem] {
        var items: [CommandMenuItem] = []
        suggestionSection = [:]
        switch screen {
        case .drafts:
            items = [
                composeItem("dictate", "Dictate", hint: "⇧⌘D", icon: "mic", name: .composeDictate),
                composeItem("quick-edit", "Quick edit", hint: "⌥⇧⌘D", icon: "text.badge.checkmark", name: .composeSpeakEdit),
                composeItem("focus", "Focus mode", hint: "⌥⌘F", icon: "arrow.up.left.and.arrow.down.right", name: .toggleComposeFocusMode),
                composeItem("copy-md", "Copy as Markdown", hint: nil, icon: "doc.on.doc", name: .composeCopyMarkdown),
            ]
        case .recordings:
            let filters: [(RecordingTypeFilter, String)] = [
                (.meetings, "person.2"), (.memos, "waveform"), (.dictations, "mic"), (.notes, "note.text"), (.captures, "camera"),
            ]
            items = filters.map { filter, icon in
                CommandMenuItem(
                    id: "filter-\(filter.rawValue)", group: .suggestions,
                    title: "Show \(filter.label.lowercased())", hint: "Filter", icon: icon
                ) .run {
                    NavigationState.shared.navigate(to: .recordings, params: ["typeFilter": filter.rawValue])
                }
            }
        default:
            if let latest = recent.first {
                items.append(CommandMenuItem(
                    id: "open-latest", group: .suggestions,
                    title: "Open “\(Self.title(of: latest))”", hint: "Latest",
                    icon: Self.icon(for: latest.type), recording: latest
                ) .run { Self.open(latest) })
            }
            items.append(newDraftItem(id: "suggest-draft", group: .suggestions))
            suggestionSection["suggest-draft"] = .drafts
            items.append(voiceItem(id: "suggest-voice", group: .suggestions))
            if let meeting = latestMeeting, let summary = Self.workflow(named: "Quick Summary") {
                items.append(CommandMenuItem(
                    id: "summarize-meeting", group: .suggestions,
                    title: "Summarize latest meeting", hint: summary.name, icon: "wand.and.stars"
                ) .run { Self.run(summary, on: meeting) })
            }
            items.append(CommandMenuItem(id: "suggest-library", group: .suggestions, title: "Library", icon: "books.vertical")
                .run { NavigationState.shared.navigate(to: .recordings) })
            suggestionSection["suggest-library"] = .recordings
        }
        return items.prefix(5).enumerated().map { index, item in
            var item = item
            item.shortcut = "⌘\(index + 1)"
            return item
        }
    }

    private func composeItem(_ id: String, _ title: String, hint: String?, icon: String, name: Notification.Name) -> CommandMenuItem {
        CommandMenuItem(id: "compose-\(id)", group: .suggestions, title: title, hint: hint, icon: icon)
            .run { NotificationCenter.default.post(name: name, object: nil) }
    }

    // MARK: Go to

    private static let primaryGoto: Set<NavigationSection> = [.home, .recordings, .drafts, .workflows]
    @ObservationIgnored private var gotoSection: [String: NavigationSection] = [:]

    private func gotoItems() -> [CommandMenuItem] {
        NavigationSection.paletteEntries.compactMap { section in
            guard section != .settings, section.paletteSubtitle == "Navigation", !section.paletteTitle.isEmpty else { return nil }
            let id = "goto-\(section.paletteTitle)"
            gotoSection[id] = section
            let title = section.paletteTitle.replacingOccurrences(of: "Go to ", with: "")
            return CommandMenuItem(
                id: id, group: .goto, title: title, icon: section.paletteIcon,
                keywords: (["go", "to", "open"] + section.paletteKeywords).joined(separator: " ")
            ) .run { NavigationState.shared.navigate(to: section) }
        }
    }

    // MARK: Actions

    private func actionItems() -> [CommandMenuItem] {
        var items = [
            voiceItem(id: "action-voice", group: .actions),
            newDraftItem(id: "action-draft", group: .actions),
            CommandMenuItem(
                id: "action-workflows", group: .actions, title: "Run a workflow…",
                icon: "wand.and.stars", keywords: "automation summary action items",
                effect: .push(.workflows)
            ),
        ]
        // Registry actions keep their own logic (sidebar, shortcuts, capture).
        for command in CommandRegistry.shared.commands where ["View", "Help", "Capture"].contains(command.subtitle) {
            items.append(CommandMenuItem(
                id: "registry-\(command.id)", group: .actions, title: command.title,
                icon: command.icon, shortcut: command.shortcut,
                keywords: command.keywords.joined(separator: " ")
            ) .run(command.action))
        }
        return items
    }

    private func voiceItem(id: String, group: CommandMenuGroup) -> CommandMenuItem {
        CommandMenuItem(
            id: id, group: group, title: "Voice command", hint: "Hold ⌥", icon: "mic",
            keywords: "speak say talk listen",
            effect: .stay { [weak self] in self?.startVoice() }
        )
    }

    private func newDraftItem(id: String, group: CommandMenuGroup) -> CommandMenuItem {
        CommandMenuItem(id: id, group: group, title: "New draft", icon: "square.and.pencil", keywords: "compose write")
            .run { NavigationState.shared.navigateToCompose() }
    }

    private func debugItems() -> [CommandMenuItem] {
        var items = CommandRegistry.shared.commands
            .filter { ["Help & Feedback", "Debug"].contains($0.subtitle) }
            .map { command in
                CommandMenuItem(
                    id: "registry-\(command.id)", group: .debug, title: command.title,
                    hint: command.subtitle == "Debug" ? nil : command.subtitle,
                    icon: command.icon, shortcut: command.shortcut,
                    keywords: (command.keywords + ["debug"]).joined(separator: " ")
                ) .run(command.action)
            }
        #if DEBUG
        for section in [NavigationSection.designHome, .designAudit, .designComponents] {
            items.append(CommandMenuItem(
                id: "debug-\(section.paletteTitle)", group: .debug, title: section.paletteTitle,
                icon: section.paletteIcon, keywords: (["debug", "design"] + section.paletteKeywords).joined(separator: " ")
            ) .run { NavigationState.shared.navigate(to: section) })
        }
        #endif
        return items
    }

    // MARK: Recordings

    private func recordingItem(_ recording: TalkieObject) -> CommandMenuItem {
        CommandMenuItem(
            id: "rec-\(recording.id.uuidString)", group: .recordings,
            title: Self.title(of: recording),
            hint: "\(recording.type.displayName) · \(Self.when(recording.createdAt))",
            icon: Self.icon(for: recording.type), recording: recording
        ) .run { Self.open(recording) }
    }

    private func scheduleRecordingSearch() {
        searchTask?.cancel()
        let q = trimmedQuery
        guard page == nil, !q.isEmpty else {
            matchedRecordings = []
            return
        }
        let words = Self.words(q)
        // LIKE matches a phrase; query the longest word, then require all.
        guard let anchor = words.max(by: { $0.count < $1.count }) else {
            matchedRecordings = []
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let rows = (try? await TalkieObjectRepository().searchRecordings(query: anchor, limit: 30)) ?? []
            guard !Task.isCancelled else { return }
            matchedRecordings = Array(rows.filter {
                Self.matches(q, $0.title, $0.text, $0.notes, $0.type.displayName)
            }.prefix(6))
        }
    }

    // MARK: Settings

    private var settingsRootItem: CommandMenuItem {
        CommandMenuItem(
            id: "settings-root", group: .settings, title: "Settings…", icon: "gearshape",
            shortcut: "⌘,", keywords: "preferences config options",
            effect: .push(.settings)
        )
    }

    private static let settingsSections: [(SettingsSection, String, String)] = [
        (.appearance, "Appearance", "Theme, fonts, transparency"),
        (.voiceIO, "Dictation", "Shortcut, microphone, delivery"),
        (.camera, "Capture", "Screenshots, camera bubble"),
        (.selection, "Selection", "Read and edit selected text"),
        (.meetings, "Meetings", "Detection, auto-stop"),
        (.context, "Context", "App profiles, cleanup, dictionary"),
        (.aiProviders, "Providers", "API keys"),
        (.models, "Models", "Transcription, voices, language models"),
        (.storage, "Storage", "Retention, local files"),
        (.helpers, "Helpers", "Background services"),
        (.featureFlags, "Feature flags", "Experiments"),
        (.account, "Account", "Sign-in and plan"),
        (.about, "About", "Version, permissions"),
    ]

    private func settingsPageItems(_ q: String) -> [CommandMenuItem] {
        if !q.isEmpty {
            let deep = SettingsSearchEntry.matching(q).map(settingsEntryItem)
            if !deep.isEmpty { return deep }
        }
        return Self.settingsSections
            .filter { q.isEmpty || Self.matches(q, $0.1, $0.2) }
            .map { section, title, hint in
                CommandMenuItem(id: "settings-\(title)", group: .settings, title: title, hint: hint, icon: "gearshape")
                    .run { NavigationState.shared.navigateToSettings(section) }
            }
    }

    private func settingsEntryItem(_ entry: SettingsSearchEntry) -> CommandMenuItem {
        CommandMenuItem(
            id: "settings-entry-\(entry.id)", group: .settings, title: entry.title, hint: entry.page,
            icon: "gearshape", keywords: entry.keywords
        ) .run {
            SettingsSearchNavigation.shared.open(entry)
            NavigationState.shared.navigateToSettings(entry.section)
        }
    }

    // MARK: Workflows

    private func workflowItems(_ q: String) -> [CommandMenuItem] {
        let target = recent.first
        return WorkflowService.shared.workflows
            .filter { $0.isEnabled && (q.isEmpty || Self.matches(q, $0.name, $0.description)) }
            .sorted { ($0.isPinned ? 0 : 1, $0.sortOrder) < ($1.isPinned ? 0 : 1, $1.sortOrder) }
            .map { workflow in
                CommandMenuItem(
                    id: "workflow-\(workflow.id)", group: .actions, title: workflow.name,
                    hint: target.map { "on “\(Self.title(of: $0))”" } ?? "Open",
                    icon: workflow.icon.isEmpty ? "wand.and.stars" : workflow.icon
                ) .run {
                    if let target {
                        Self.run(workflow, on: target)
                    } else {
                        NavigationState.shared.navigateToWorkflow(slug: workflow.slug)
                    }
                }
            }
    }

    // MARK: Send to

    private func sendToItems(_ q: String, _ recording: TalkieObject) -> [CommandMenuItem] {
        let content = recording.text ?? ""
        var items = QuickOpenService.shared.enabledTargets.map { target in
            CommandMenuItem(
                id: "send-\(target.id)", group: .actions, title: target.name, hint: "Paste transcript",
                icon: "paperplane", shortcut: target.keyboardShortcut.map { "⌘\($0)" }
            ) .run { QuickOpenService.shared.open(content: content, in: target) }
        }
        items.append(CommandMenuItem(
            id: "send-compose", group: .actions, title: "Compose", hint: "Start a draft from it", icon: "square.and.pencil"
        ) .run { NavigationState.shared.navigateToCompose(withText: content, sourceRecordingId: recording.id) })
        return items.filter { q.isEmpty || Self.matches(q, $0.title) }
    }

    // MARK: Fallback

    private func fallbackItems(_ q: String) -> [CommandMenuItem] {
        if screen == .drafts {
            return [
                CommandMenuItem(
                    id: "fallback-edit", group: .fallback, title: "Edit the draft: “\(q)”", hint: "Compose",
                    icon: "text.badge.checkmark", shortcut: "↵"
                ) .run {
                    NotificationCenter.default.post(name: .composeRequestEdit, object: nil, userInfo: ["text": q])
                },
                CommandMenuItem(id: "fallback-new-draft", group: .fallback, title: "Start a new draft with “\(q)”", icon: "square.and.pencil")
                    .run { NavigationState.shared.navigateToCompose(withText: q) },
            ]
        }
        return [
            CommandMenuItem(
                id: "fallback-ask", group: .fallback, title: "Run as a request: “\(q)”", hint: "Talkie agent",
                icon: "sparkle", shortcut: "↵", effect: .push(.answer(q))
            ),
            CommandMenuItem(id: "fallback-draft", group: .fallback, title: "Start a draft with “\(q)”", icon: "square.and.pencil")
                .run { NavigationState.shared.navigateToCompose(withText: q) },
        ]
    }

    // MARK: Ask

    private func ask(_ text: String) {
        askTask?.cancel()
        answer = .asking
        askTask = Task {
            do {
                let result = try await ServiceManager.shared.agent.runAgentTask(TalkieAgentTask(kind: "ask", prompt: text))
                guard !Task.isCancelled else { return }
                answer = .answered(result.text.trimmingCharacters(in: .whitespacesAndNewlines), note: result.routing.note)
            } catch {
                guard !Task.isCancelled else { return }
                log.warning("[CommandMenu] ask failed: \(error.localizedDescription)")
                answer = .failed(Self.describe(error))
            }
        }
    }

    static let agentOffline = "Talkie Agent isn't running, so the request can't run. Start it in Settings › Helpers."

    static func describe(_ error: Error) -> String {
        if case AgentServiceState.AgentTaskError.notConnected = error { return agentOffline }
        let message = error.localizedDescription
        if message.contains("401") || message.localizedCaseInsensitiveContains("unauthorized") {
            return "The language model rejected the request (401). The provider key may have expired. Replace it in Settings › Providers, then ask again."
        }
        return message
    }

    private func answerItems(_ asked: String) -> [CommandMenuItem] {
        switch answer {
        case .answered(let text, _):
            return [
                CommandMenuItem(id: "answer-copy", group: .actions, title: "Copy answer", icon: "doc.on.doc").run {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                },
                CommandMenuItem(id: "answer-draft", group: .actions, title: "Start a draft with the answer", icon: "square.and.pencil")
                    .run { NavigationState.shared.navigateToCompose(withText: text) },
            ]
        case .failed(let message):
            let fix = message == Self.agentOffline
                ? CommandMenuItem(id: "answer-helpers", group: .settings, title: "Open Helpers settings", hint: "Start Talkie Agent", icon: "gearshape.2")
                    .run { NavigationState.shared.navigateToSettings(.helpers) }
                : CommandMenuItem(id: "answer-providers", group: .settings, title: "Open Providers settings", hint: "Check the key", icon: "key")
                    .run { NavigationState.shared.navigateToSettings(.aiProviders) }
            return [
                fix,
                CommandMenuItem(id: "answer-retry", group: .actions, title: "Ask again", icon: "arrow.clockwise",
                                effect: .stay { [weak self] in self?.ask(asked) }),
                CommandMenuItem(id: "answer-draft", group: .actions, title: "Start a draft instead", icon: "square.and.pencil")
                    .run { NavigationState.shared.navigateToCompose(withText: asked) },
            ]
        case .idle, .asking:
            return [
                CommandMenuItem(id: "answer-draft", group: .actions, title: "Start a draft instead", icon: "square.and.pencil")
                    .run { NavigationState.shared.navigateToCompose(withText: asked) },
            ]
        }
    }

    // MARK: Voice

    func toggleVoice() {
        switch voice {
        case .listening: stopVoice(commit: true)
        case .transcribing: break
        case .idle, .failed: startVoice()
        }
    }

    func startVoice() {
        guard !isVoiceActive else { return }
        voiceToken += 1
        let token = voiceToken
        let feed = StreamingPreviewFeed()
        feed.onText = { [weak self] text in
            guard let self, self.voiceToken == token, self.isVoiceActive else { return }
            self.heard = text
        }
        do {
            try VoiceCommandService.shared.startCapture(stream: feed.sink)
            preview = feed
            heard = ""
            query = ""
            voiceStartedAt = Date()
            voice = .listening
        } catch {
            feed.cancel()
            fail(voice: "Couldn't start the microphone. \(error.localizedDescription)")
        }
    }

    /// Esc, or another key while ⌥ is held: drop the capture at any stage.
    func cancelVoice() {
        guard isVoiceActive else { return }
        voiceToken += 1
        voiceTask?.cancel()
        voiceTask = nil
        preview?.cancel()
        preview = nil
        if voice == .listening { VoiceCommandService.shared.cancel() }
        voiceStartedAt = nil
        heard = ""
        voice = .idle
    }

    func stopVoice(commit: Bool) {
        guard voice == .listening else { return }
        guard commit else { cancelVoice(); return }
        voiceStartedAt = nil
        voice = .transcribing
        let token = voiceToken
        let feed = preview
        voiceTask = Task {
            var outcome: Result<String, Error>
            do {
                let result = try await withThrowingTaskGroup(of: IntentResult.self) { group in
                    group.addTask {
                        // The preview flushes and frees the model before the clip is decoded.
                        try await VoiceCommandService.shared.stopAndRecognize { await feed?.finish(within: 2) }
                    }
                    group.addTask {
                        try await Task.sleep(for: .seconds(12))
                        throw VoiceCommandError.recognitionFailed("Timed out waiting for the speech engine")
                    }
                    guard let first = try await group.next() else { throw VoiceCommandError.decodeFailed }
                    group.cancelAll()
                    return first
                }
                outcome = .success(result.rawText.trimmingCharacters(in: .whitespacesAndNewlines))
            } catch {
                outcome = .failure(error)
            }
            #if DEBUG
            let env = ProcessInfo.processInfo.environment
            if env["TALKIE_DEBUG_COMMAND_MENU_FAIL_FINAL"] == "1" {
                outcome = .failure(VoiceCommandError.recognitionFailed("debug: final pass failed"))
            }
            if let hold = env["TALKIE_DEBUG_COMMAND_MENU_HOLD_FINAL"].flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(hold))
            }
            #endif
            guard voiceToken == token, voice == .transcribing else { return }
            feed?.cancel()
            preview = nil
            let partial = heard.trimmingCharacters(in: .whitespacesAndNewlines)
            heard = ""
            voice = .idle
            switch outcome {
            case .success(let text) where !text.isEmpty:
                // The precise transcript replaces the live words and acts like typed text.
                query = text
            case .success:
                if partial.isEmpty { fail(voice: "Didn't catch that. Hold ⌥ while you speak.") }
                else { query = partial }
            case .failure(let error):
                // Keep what the preview heard; say quietly why it isn't the precise pass.
                if !partial.isEmpty { query = partial }
                let message = error.localizedDescription
                if message.contains("too short") || message.contains("audioTooShort") {
                    fail(voice: "Too short. Hold ⌥ while you speak.")
                } else if message.contains("XPC") || message.contains("helper application") {
                    fail(voice: "Talkie Agent isn't running, so speech is unavailable.")
                } else {
                    fail(voice: "Voice didn't work: \(message)")
                }
            }
        }
    }

    private func fail(voice message: String) {
        voice = .failed(message)
        Task {
            try? await Task.sleep(for: .seconds(4))
            if case .failed(message) = voice { voice = .idle }
        }
    }

    // MARK: Running

    func activate(_ item: CommandMenuItem, alternate: Bool = false) {
        if alternate, let recording = item.recording {
            push(.sendTo(recording))
            return
        }
        switch item.effect {
        case .push(let page): push(page)
        case .stay(let action): action()
        case .run(let action):
            close()
            // Compose and other handlers act only in the key window; give
            // the overlay a beat to leave before posting.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                action()
            }
        }
    }

    // MARK: Helpers

    private static let stopWords: Set<String> = ["a", "an", "the", "for", "with", "to", "of", "about", "on", "in", "my"]

    static func words(_ query: String) -> [String] {
        query.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !stopWords.contains($0) }
    }

    /// Every word must appear somewhere; a plural also matches its singular.
    static func matches(_ query: String, _ fields: String?...) -> Bool {
        let haystack = fields.compactMap { $0 }.joined(separator: " ").lowercased()
        let words = words(query)
        guard !words.isEmpty else { return false }
        return words.allSatisfy { word in
            if haystack.contains(word) { return true }
            if word.count > 3, word.hasSuffix("s") { return haystack.contains(String(word.dropLast())) }
            return false
        }
    }

    static func title(of recording: TalkieObject) -> String {
        let raw: String
        if let title = recording.title, !title.isEmpty { raw = title }
        else if let preview = recording.transcriptPreview { raw = preview }
        else { raw = recording.displayTitle }
        // Notes keep their Markdown heading marks; the menu shows plain text.
        return raw.replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
    }

    static func icon(for type: TalkieObjectType) -> String {
        switch type {
        case .meeting: return "person.2"
        case .dictation: return "mic"
        case .note: return "note.text"
        case .capture: return "camera"
        case .selection: return "text.cursor"
        case .memo, .segment: return "waveform"
        }
    }

    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "Today \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday \(time)" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func open(_ recording: TalkieObject) {
        let navigation = NavigationState.shared
        switch recording.type {
        case .dictation, .selection: navigation.navigateToDictation(recording.id)
        case .meeting: navigation.navigateToMeeting(recording.id)
        case .note: navigation.navigateToNote(recording.id)
        case .memo, .capture, .segment: navigation.navigateToMemo(recording.id)
        }
    }

    static func workflow(named name: String) -> Workflow? {
        WorkflowService.shared.workflows.first { $0.isEnabled && $0.name == name }
    }

    static func run(_ workflow: Workflow, on recording: TalkieObject) {
        let title = title(of: recording)
        ToastService.shared.showInfo("Running \(workflow.name) on “\(title)”")
        open(recording)
        Task {
            do {
                _ = try await WorkflowExecutor.shared.executeWorkflow(workflow.definition, for: recording)
                ToastService.shared.showSuccess("\(workflow.name) finished")
            } catch {
                ToastService.shared.showError("\(workflow.name) failed: \(describe(error))")
            }
        }
    }
}

private extension CommandMenuItem {
    func run(_ action: @escaping @MainActor () -> Void) -> CommandMenuItem {
        CommandMenuItem(
            id: id, group: group, title: title, hint: hint, icon: icon, shortcut: shortcut,
            keywords: keywords, recording: recording, effect: .run(action)
        )
    }

    init(
        id: String, group: CommandMenuGroup, title: String, hint: String? = nil, icon: String,
        shortcut: String? = nil, keywords: String = "", recording: TalkieObject? = nil
    ) {
        self.init(
            id: id, group: group, title: title, hint: hint, icon: icon, shortcut: shortcut,
            keywords: keywords, recording: recording, effect: .stay {}
        )
    }
}

// MARK: - View

struct CommandPaletteView: View {
    @Binding var isPresented: Bool
    @State private var model = CommandMenuModel()
    @State private var hoveredID: String?
    @State private var keyMonitor: Any?
    @State private var appeared = false
    @FocusState private var fieldFocused: Bool
    /// ⌥ went down with nothing else held; release commits the speech.
    @State private var optionHold = false

    private let style = CommandMenuStyle.current

    var body: some View {
        let items = model.items

        VStack(spacing: 0) {
            field
            if model.page == nil, model.trimmedQuery.isEmpty, !model.isVoiceActive {
                spokenExample
            }
            if case .answer(let asked)? = model.page {
                answerPanel(asked)
            }
            list(items)
                .frame(height: model.page.map { if case .answer = $0 { return style.listHeight - 150 } else { return style.listHeight } } ?? style.listHeight)
            footer
        }
        .frame(width: style.width)
        .background(Surface.surface)
        .clipShape(RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                .strokeBorder(Stroke.faint, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.20), radius: 32, x: 0, y: 16)
        .shadow(color: .black.opacity(0.08), radius: 3, x: 0, y: 1)
        .scaleEffect(appeared ? 1 : 0.97)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            model.close = { withAnimation(.easeOut(duration: 0.12)) { isPresented = false } }
            model.load()
            installKeyMonitor()
            applyDebugState()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                fieldFocused = true
            }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { appeared = true }
        }
        .onDisappear {
            removeKeyMonitor()
            model.tearDown()
            appeared = false
        }
        .onChange(of: fieldFocused) { _, focused in
            guard !focused else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                if appeared { fieldFocused = true }
            }
        }
    }

    // MARK: Field

    private var field: some View {
        HStack(spacing: 10) {
            if let page = model.page {
                Button { model.pop() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                        Text(page.title).font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Ink.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Surface.canvasAlt))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Stroke.subtle, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to \(model.pages.count > 1 ? model.pages[model.pages.count - 2].title : "all commands")")
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: style.fieldSize, weight: .regular))
                    .foregroundStyle(Ink.faint)
            }

            ZStack(alignment: .leading) {
                TextField("", text: $model.query, prompt: Text(placeholder).foregroundStyle(Ink.subtle))
                    .textFieldStyle(.plain)
                    .font(.system(size: style.fieldSize))
                    .foregroundStyle(Ink.primary)
                    .focused($fieldFocused)
                    .opacity(model.isVoiceActive ? 0 : 1)
                    .accessibilityLabel("Command")
                if model.isVoiceActive {
                    // Live words sit dim where the text will land; the precise
                    // transcript replaces them in place, in ink.
                    Text(model.heard.isEmpty ? (model.voice == .listening ? "Listening…" : "Transcribing…") : model.heard)
                        .font(.system(size: style.fieldSize))
                        .foregroundStyle(Ink.faint)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .accessibilityLabel(model.heard.isEmpty ? (model.voice == .listening ? "Listening" : "Transcribing") : "Heard so far: \(model.heard)")
                }
            }
            .animation(.easeOut(duration: 0.14), value: model.isVoiceActive)

            if model.voice == .transcribing, !model.heard.isEmpty {
                Text("transcribing")
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.faint)
            }

            if model.voice == .listening, let started = model.voiceStartedAt {
                TimelineView(.periodic(from: started, by: 1)) { context in
                    let seconds = max(0, Int(context.date.timeIntervalSince(started)))
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Ink.faint)
                }
            }

            Button { model.toggleVoice() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "mic")
                        .font(.system(size: style.fieldSize - 1, weight: .regular))
                        .foregroundStyle(Accent.solid)
                    if !model.isVoiceActive {
                        KeyCap(text: "⌥", pill: style.keyPills)
                    }
                }
                .padding(.leading, model.isVoiceActive ? 4 : 8)
                .padding(.trailing, model.isVoiceActive ? 4 : 6)
                .frame(height: 26)
                .background(Capsule().fill(model.isVoiceActive ? Color.clear : Accent.glow))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Hold ⌥ to speak")
            .accessibilityLabel(model.voice == .listening ? "Stop and use what you said" : "Speak a command")
        }
        .padding(.horizontal, 14)
        .frame(height: style.fieldHeight)
        .overlay(alignment: .bottom) {
            ZStack {
                Rectangle().fill(Stroke.subtle).frame(height: 0.5)
                if model.voice == .listening {
                    VoiceLevelLine()
                        .padding(.horizontal, 14)
                }
            }
        }
    }

    /// One spoken example under the empty field, so the voice half reads at rest.
    private var spokenExample: some View {
        HStack(spacing: 6) {
            Image(systemName: "mic")
                .font(.system(size: 11))
                .foregroundStyle(Accent.solid)
            Text("Try saying")
                .foregroundStyle(Ink.faint)
            Text("“\(spokenExampleText)”")
                .foregroundStyle(Ink.muted)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 30)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Stroke.subtle).frame(height: 0.5)
        }
    }

    private var spokenExampleText: String {
        switch model.screen {
        case .drafts: return "make the second paragraph shorter"
        case .recordings: return "meetings about speech"
        default: return "open yesterday's meeting"
        }
    }

    private var placeholder: String {
        switch model.page {
        case .sendTo?: return "Send to…"
        case .settings?: return "Search settings…"
        case .workflows?: return "Search workflows…"
        case .answer?: return "Pick an action…"
        case nil: return "Type or speak a command…"
        }
    }

    // MARK: Answer

    private func answerPanel(_ asked: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("“\(asked)”")
                .font(.system(size: 12))
                .foregroundStyle(Ink.muted)
                .lineLimit(2)
            switch model.answer {
            case .idle, .asking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Asking the Talkie agent…")
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.faint)
                }
            case .answered(let text, let note):
                ScrollView {
                    Text(text)
                        .font(.system(size: 13))
                        .foregroundStyle(Ink.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                if let note {
                    HStack(spacing: 5) {
                        Image(systemName: "cpu")
                            .font(.system(size: 10, weight: .semibold))
                        Text(note)
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(Ink.faint)
                    .accessibilityElement(children: .combine)
                }
            case .failed(let message):
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Danger.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Danger.tint))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Danger.edge, lineWidth: 0.5))
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Stroke.subtle).frame(height: 0.5) }
    }

    // MARK: List

    private func list(_ items: [CommandMenuItem]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if model.page == nil, index == 0 || items[index - 1].group != item.group {
                            Text(item.group.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(item.group == .fallback || item.group == .request ? Accent.solid : Ink.faint)
                                .padding(.horizontal, 14)
                                .padding(.top, index == 0 ? 8 : 12)
                                .padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                        }
                        CommandMenuRow(
                            item: item,
                            style: style,
                            isSelected: index == model.selection,
                            isHovered: hoveredID == item.id
                        )
                        .id(item.id)
                        .onTapGesture {
                            model.selection = index
                            model.activate(item)
                        }
                        .onHover { hovering in
                            if hovering { hoveredID = item.id } else if hoveredID == item.id { hoveredID = nil }
                        }
                    }
                    if items.isEmpty {
                        Text(model.page == nil ? "Nothing here yet." : "No matches on this page.")
                            .font(.system(size: 12))
                            .foregroundStyle(Ink.faint)
                            .padding(14)
                    }
                }
                .padding(.bottom, 6)
            }
            .scrollIndicators(.never)
            .onChange(of: model.selection) { _, newValue in
                guard items.indices.contains(newValue) else { return }
                proxy.scrollTo(items[newValue].id, anchor: nil)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 14) {
            hint("↑↓", "Navigate")
            hint("↵", "Run")
            hint("Tab", "Next group")
            hint("esc", model.query.isEmpty ? (model.page == nil ? "Close" : "Back") : "Clear")
            Spacer(minLength: 8)
            voiceHint
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Surface.canvas)
        .overlay(alignment: .top) { Rectangle().fill(Stroke.subtle).frame(height: 0.5) }
    }

    @ViewBuilder private var voiceHint: some View {
        switch model.voice {
        case .listening:
            HStack(spacing: 5) {
                Text("Release to use it ·").foregroundStyle(Accent.solid)
                KeyCap(text: "esc", pill: style.keyPills)
                Text("cancel").foregroundStyle(Accent.solid)
            }
            .font(.system(size: 11))
        case .transcribing:
            Text("Transcribing…").font(.system(size: 11)).foregroundStyle(Ink.faint)
        case .failed(let message):
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(Danger.text)
                .lineLimit(1)
                .truncationMode(.tail)
        case .idle:
            HStack(spacing: 5) {
                Text("Hold")
                KeyCap(text: "⌥", pill: style.keyPills)
                Text("to speak")
            }
            .font(.system(size: 11))
            .foregroundStyle(Ink.faint)
        }
    }

    private func hint(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            KeyCap(text: keys, pill: style.keyPills)
            Text(label).font(.system(size: 11)).foregroundStyle(Ink.faint)
        }
    }

    // MARK: Keys

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            handle(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Returns true when the menu consumed the event.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.type == .flagsChanged {
            let isOption = event.keyCode == 58 || event.keyCode == 61
            guard isOption else { return false }
            if flags == .option, !optionHold, !model.isVoiceActive {
                optionHold = true
                model.startVoice()
            } else if !flags.contains(.option), optionHold {
                optionHold = false
                model.stopVoice(commit: true)
            }
            return false
        }

        // A key pressed while ⌥ is held for speech means ⌥ was a modifier
        // after all (⌥-typing, ⌥⇧⌘D…): drop the capture, let the key through.
        if optionHold {
            optionHold = false
            model.stopVoice(commit: false)
            return false
        }

        let items = model.items
        let command = flags.contains(.command) || flags.contains(.control)

        switch event.keyCode {
        case 53: // Esc
            if model.isVoiceActive { model.cancelVoice() }
            else if !model.query.isEmpty { model.query = "" }
            else if model.page != nil { model.pop() }
            else { model.close() }
            return true
        case 125: // ↓
            if model.selection < items.count - 1 { model.selection += 1 }
            return true
        case 126: // ↑
            if model.selection > 0 { model.selection -= 1 }
            return true
        case 48: // Tab
            jumpGroup(items, backwards: flags.contains(.shift))
            return true
        case 36, 76: // Return
            if model.voice == .listening { model.stopVoice(commit: true); return true }
            guard items.indices.contains(model.selection) else { return true }
            model.activate(items[model.selection], alternate: flags.contains(.command))
            return true
        case 51: // Delete
            if model.query.isEmpty, model.page != nil { model.pop(); return true }
            return false
        default:
            break
        }

        if command, let digit = Int(event.charactersIgnoringModifiers ?? ""), (1...9).contains(digit) {
            // Suggestions on the root, and send-to targets, carry ⌘1–⌘9.
            let target = model.trimmedQuery.isEmpty || model.page != nil
                ? items.first { $0.shortcut == "⌘\(digit)" }
                : nil
            if let target {
                model.activate(target)
                return true
            }
        }
        return false
    }

    private func jumpGroup(_ items: [CommandMenuItem], backwards: Bool) {
        let starts = items.indices.filter { $0 == 0 || items[$0 - 1].group != items[$0].group }
        guard !starts.isEmpty else { return }
        let current = starts.lastIndex { $0 <= model.selection } ?? 0
        let next = backwards
            ? (current == 0 ? starts.count - 1 : current - 1)
            : (current + 1) % starts.count
        model.selection = starts[next]
    }

    // MARK: Debug

    /// DEBUG only: TALKIE_DEBUG_COMMAND_MENU_QUERY fills the field and
    /// TALKIE_DEBUG_COMMAND_MENU_PAGE=settings opens a sub-page, for captures.
    private func applyDebugState() {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["TALKIE_DEBUG_COMMAND_MENU_PAGE"] == "settings" { model.push(.settings) }
        if env["TALKIE_DEBUG_COMMAND_MENU_PAGE"] == "workflows" { model.push(.workflows) }
        if let query = env["TALKIE_DEBUG_COMMAND_MENU_QUERY"] {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                model.query = query
                if env["TALKIE_DEBUG_COMMAND_MENU_RUN"] == "1" {
                    try? await Task.sleep(for: .milliseconds(400))
                    let items = model.items
                    if let first = items.first { model.activate(first) }
                }
            }
        }
        if env["TALKIE_DEBUG_COMMAND_MENU_VOICE"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                model.startVoice()
                // TALKIE_DEBUG_COMMAND_MENU_VOICE_RELEASE=seconds lets go of ⌥ for captures.
                if let release = env["TALKIE_DEBUG_COMMAND_MENU_VOICE_RELEASE"].flatMap(Double.init) {
                    try? await Task.sleep(for: .seconds(release))
                    model.stopVoice(commit: true)
                }
            }
        }
        #endif
    }
}

// MARK: - Pieces

private struct CommandMenuRow: View {
    let item: CommandMenuItem
    let style: CommandMenuStyle
    let isSelected: Bool
    let isHovered: Bool

    var body: some View {
        HStack(spacing: 10) {
            icon
            Text(item.title)
                .font(.system(size: style.rowTitleSize, weight: .medium))
                .foregroundStyle(Ink.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if let hint = item.hint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.faint)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if item.opensPage {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Ink.subtle)
            }
            if let shortcut = item.shortcut {
                KeyCap(text: shortcut, pill: style.keyPills)
            }
        }
        .padding(.horizontal, style.iconTiles ? 8 : 14)
        .frame(height: style.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: style.iconTiles ? 8 : 0, style: .continuous)
                .fill(isSelected ? Surface.paneHover : (isHovered ? Surface.paneHover.opacity(0.5) : .clear))
        )
        .overlay(alignment: .leading) {
            if isSelected, !style.iconTiles {
                Rectangle().fill(Accent.solid).frame(width: 2)
            }
        }
        .padding(.horizontal, style.iconTiles ? 6 : 0)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var icon: some View {
        let tint = isSelected ? Accent.solid : Ink.muted
        if style.iconTiles {
            Image(systemName: item.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Surface.canvasAlt))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Stroke.subtle, lineWidth: 0.5))
        } else {
            Image(systemName: item.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 16)
        }
    }
}

private struct KeyCap: View {
    let text: String
    let pill: Bool

    var body: some View {
        Text(text)
            .font(pill ? .system(size: 11, weight: .medium) : TypeScale.mono(size: 11))
            .foregroundStyle(Ink.faint)
            .padding(.horizontal, pill ? 6 : 0)
            .padding(.vertical, pill ? 1 : 0)
            .background {
                if pill {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Surface.canvasAlt)
                }
            }
            .overlay {
                if pill {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Stroke.subtle, lineWidth: 0.5)
                }
            }
    }
}

/// A thin line along the field's bottom edge that follows the mic level.
private struct VoiceLevelLine: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            let level = CGFloat(min(1, max(0, VoiceCommandService.shared.audioLevel * 4)))
            GeometryReader { geometry in
                Capsule()
                    .fill(Accent.solid.opacity(0.85))
                    .frame(width: geometry.size.width * (0.08 + level * 0.92), height: 2)
                    .frame(maxWidth: .infinity)
                    .animation(.linear(duration: 0.09), value: level)
            }
            .frame(height: 2)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Overlay

struct CommandPaletteOverlay: View {
    @Binding var isPresented: Bool

    var body: some View {
        Group { content }
            .task {
                #if DEBUG
                guard ProcessInfo.processInfo.environment["TALKIE_DEBUG_OPEN_COMMAND_MENU"] == "1" else { return }
                try? await Task.sleep(for: .seconds(2))
                isPresented = true
                #endif
            }
    }

    @ViewBuilder private var content: some View {
        if isPresented {
            ZStack(alignment: .top) {
                Rectangle()
                    .fill(.black.opacity(0.18))
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.12)) { isPresented = false }
                    }

                CommandPaletteView(isPresented: $isPresented)
                    .padding(.top, 80)
            }
        }
    }
}
