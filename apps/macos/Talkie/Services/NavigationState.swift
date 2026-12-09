//
//  NavigationState.swift
//  Talkie
//
//  Per-window navigation state for the app.
//  `NavigationState.shared` is an active-window proxy so legacy global
//  navigation call sites route to the focused window.
//
//  Usage:
//    NavigationState.shared.navigate(to: .settings)
//    NavigationState.shared.navigateToSettings(.context)
//    NavigationState.shared.navigateToMemo(memoID)
//

import Foundation
import SwiftUI
import TalkieKit

private let log = Log(.ui)

/// Typed payload for Library and Dictations destinations. The dictionary adapter
/// keeps existing notification, URL, and capture callers working during migration.
struct LibraryNavigationRoute: Equatable {
    var recordingID: UUID?
    var recording: TalkieObject?
    var typeFilter: RecordingTypeFilter?
    var date: Date?
    var dictationFilter: DictationFilter?

    init(
        recordingID: UUID? = nil,
        recording: TalkieObject? = nil,
        typeFilter: RecordingTypeFilter? = nil,
        date: Date? = nil,
        dictationFilter: DictationFilter? = nil
    ) {
        self.recordingID = recordingID ?? recording?.id
        self.recording = recording
        self.typeFilter = typeFilter
        self.date = date
        self.dictationFilter = dictationFilter
    }

    init(legacyParams: [String: AnyHashable]) {
        let recordingID = legacyParams["recordingId"] as? UUID
            ?? (legacyParams["recordingId"] as? String).flatMap(UUID.init(uuidString:))
            ?? legacyParams["selectedID"] as? UUID
        self.init(
            recordingID: recordingID,
            recording: legacyParams["recording"] as? TalkieObject,
            typeFilter: (legacyParams["typeFilter"] as? String).flatMap(RecordingTypeFilter.init(rawValue:)),
            date: legacyParams["dateFilter"] as? Date,
            dictationFilter: (legacyParams["dictationFilter"] as? String).flatMap { value in
                DictationFilter.allCases.first { $0.rawValue.lowercased() == value.lowercased() }
            }
        )
    }

    var legacyParams: [String: AnyHashable] {
        var params: [String: AnyHashable] = [:]
        if let recordingID { params["recordingId"] = recordingID }
        if let recording { params["recording"] = recording }
        if let typeFilter { params["typeFilter"] = typeFilter.rawValue }
        if let date { params["dateFilter"] = date }
        if let dictationFilter { params["dictationFilter"] = dictationFilter.rawValue.lowercased() }
        return params
    }
}

// MARK: - Navigation State

@MainActor
@Observable
final class NavigationState {
    nonisolated static let shared = NavigationState(isActiveWindowProxy: true)

    private static let fallbackState = NavigationState()
    private static weak var activeState: NavigationState?

    let id = UUID()

    private let isActiveWindowProxy: Bool

    init() {
        self.isActiveWindowProxy = false
        self._presentation = WindowPresentationState()
    }

    nonisolated private init(isActiveWindowProxy: Bool) {
        self.isActiveWindowProxy = isActiveWindowProxy
    }

    static var active: NavigationState {
        activeState ?? fallbackState
    }

    static var activeWindowID: UUID? {
        activeState?.id
    }

    static func activate(_ state: NavigationState, reason: String) {
        guard !state.isActiveWindowProxy else { return }
        guard activeState !== state else { return }

        activeState = state
        log.debug("Navigation active window changed", detail: "id=\(state.id.uuidString.prefix(8)) reason=\(reason)")
    }

    private var target: NavigationState {
        isActiveWindowProxy ? Self.active : self
    }

    /// Transient presentation belongs to the same window as its navigation.
    var presentation: WindowPresentationState {
        let state = target
        if let presentation = state._presentation { return presentation }
        let presentation = WindowPresentationState()
        state._presentation = presentation
        return presentation
    }

    // MARK: - Navigation State

    /// Currently selected sidebar section
    var selectedSection: NavigationSection? {
        get { target._selectedSection }
        set {
            target._selectedSection = newValue == .systemConsole && !EmbeddedTerminalCapability.isEnabled
                ? .home : newValue
        }
    }

    /// Previous section (for back navigation)
    var previousSection: NavigationSection? {
        get { target._previousSection }
        set { target._previousSection = newValue }
    }

    /// Current settings subsection
    var settingsSection: SettingsSection {
        get { target._settingsSection }
        set {
            target._settingsSection = newValue == .terminal && !EmbeddedTerminalCapability.isEnabled
                ? .appearance : newValue
        }
    }

    /// Selected memo ID (for deep linking)
    var selectedMemoID: UUID? {
        get { target._selectedMemoID }
        set { target._selectedMemoID = newValue }
    }

    /// Selected dictation ID (for deep linking)
    var selectedDictationID: UUID? {
        get { target._selectedDictationID }
        set { target._selectedDictationID = newValue }
    }

    /// Filter state for dictations
    var dictationFilter: DictationFilter {
        get { target._dictationFilter }
        set { target._dictationFilter = newValue }
    }

    /// Selected date (for navigating to date-filtered Recordings)
    var selectedDate: Date? {
        get { target._selectedDate }
        set { target._selectedDate = newValue }
    }

    /// Generic navigation params — each destination reads the keys it understands.
    /// Replaced on every `navigate(to:params:)` call (not merged).
    var params: [String: AnyHashable] {
        get { target._params }
        set { target._params = newValue }
    }

    var libraryRoute: LibraryNavigationRoute {
        LibraryNavigationRoute(legacyParams: params)
    }

    /// Consume the selection fields understood by Library once. Remove both ID
    /// aliases together so a stale legacy ID cannot override the selected item
    /// on the following observation update. Other destinations retain their keys.
    func consumeLibrarySelection() -> LibraryNavigationRoute {
        let route = libraryRoute
        var remaining = params
        if route.recording != nil { remaining.removeValue(forKey: "recording") }
        if route.typeFilter != nil { remaining.removeValue(forKey: "typeFilter") }
        if route.recordingID != nil {
            remaining.removeValue(forKey: "recordingId")
            remaining.removeValue(forKey: "selectedID")
        }
        if remaining != params { params = remaining }
        return route
    }

    /// Slide-up terminal drawer (⌃`) visibility for this window. While
    /// open, single-key navigation shortcuts stand down — the terminal
    /// owns the keyboard (see AppDelegate.setupSingleKeyShortcuts).
    var isTerminalDrawerOpen: Bool {
        get { EmbeddedTerminalCapability.isEnabled && target._isTerminalDrawerOpen }
        set { target._isTerminalDrawerOpen = EmbeddedTerminalCapability.isEnabled && newValue }
    }

    /// Compose's focus mode for this window (⌃⌘F). While on, the shell
    /// hides the rail, page header and status bar so only the page shows.
    var isComposeFocusMode: Bool {
        get { target._isComposeFocusMode }
        set { target._isComposeFocusMode = newValue }
    }

    private var _selectedSection: NavigationSection? = .home
    private var _presentation: WindowPresentationState?
    private var _isComposeFocusMode = false
    private var _previousSection: NavigationSection?
    private var _settingsSection: SettingsSection = .appearance
    private var _selectedMemoID: UUID?
    private var _selectedDictationID: UUID?
    private var _dictationFilter: DictationFilter = .all
    private var _selectedDate: Date?
    private var _params: [String: AnyHashable] = [:]
    private var _isTerminalDrawerOpen = false
    private var backStack: [NavigationSection] = []
    private var forwardStack: [NavigationSection] = []
    private let maxBackStackCount = 50
    private var isRestoringHistory = false

    // MARK: - Navigation Methods

    /// Navigate to a section with optional params dictionary
    func navigate(to section: NavigationSection, params: [String: AnyHashable] = [:]) {
        guard section != .systemConsole || EmbeddedTerminalCapability.isEnabled else {
            navigate(to: .home)
            return
        }
        guard !isActiveWindowProxy else {
            target.navigate(to: section, params: params)
            return
        }

        log.debug("Navigation route", detail: "id=\(id.uuidString.prefix(8)) section=\(String(describing: section)) params=\(params.keys.sorted().joined(separator: ","))")
        rememberCurrentSection(beforeNavigatingTo: section)
        // Set params BEFORE selectedSection — the destination view reads params
        // in onAppear, which fires as soon as selectedSection changes.
        self.params = params
        selectedSection = section

        applySectionSideEffects(for: section)
    }

    /// Route sidebar/chrome selections through the same history as deep links.
    func navigateFromUI(to section: NavigationSection) {
        guard !isActiveWindowProxy else {
            target.navigateFromUI(to: section)
            return
        }

        navigate(to: section)
    }

    func navigate(to section: NavigationSection, libraryRoute: LibraryNavigationRoute) {
        navigate(to: section, params: libraryRoute.legacyParams)
    }

    func navigateToRecording(_ recording: TalkieObject, in section: NavigationSection = .recordings) {
        navigate(to: section, libraryRoute: LibraryNavigationRoute(recording: recording))
    }

    /// Navigate to settings with a specific subsection
    func navigateToSettings(_ section: SettingsSection) {
        guard !isActiveWindowProxy else {
            target.navigateToSettings(section)
            return
        }

        log.debug("Navigation route settings", detail: "id=\(id.uuidString.prefix(8)) section=\(String(describing: section))")
        rememberCurrentSection(beforeNavigatingTo: .settings)
        settingsSection = section
        params = [:]
        selectedSection = .settings
        applySectionSideEffects(for: .settings)
    }

    /// Navigate to a specific memo — opens unified Recordings with selection + detail
    func navigateToMemo(_ id: UUID) {
        guard !isActiveWindowProxy else {
            target.navigateToMemo(id)
            return
        }

        selectedMemoID = id
        navigate(to: .recordings, libraryRoute: LibraryNavigationRoute(recordingID: id, typeFilter: .memos))
    }

    /// Navigate to a specific note — opens unified Recordings with selection + detail
    func navigateToNote(_ id: UUID) {
        guard !isActiveWindowProxy else {
            target.navigateToNote(id)
            return
        }

        navigate(to: .recordings, libraryRoute: LibraryNavigationRoute(recordingID: id, typeFilter: .notes))
    }

    /// Navigate to a specific meeting — opens unified Recordings with selection + detail
    func navigateToMeeting(_ id: UUID) {
        guard !isActiveWindowProxy else {
            target.navigateToMeeting(id)
            return
        }

        navigate(to: .recordings, libraryRoute: LibraryNavigationRoute(recordingID: id, typeFilter: .meetings))
    }

    /// Navigate to a specific dictation — opens unified Recordings with selection + detail
    func navigateToDictation(_ id: UUID) {
        guard !isActiveWindowProxy else {
            target.navigateToDictation(id)
            return
        }

        selectedDictationID = id
        navigate(to: .recordings, libraryRoute: LibraryNavigationRoute(recordingID: id, typeFilter: .dictations))
    }

    /// Navigate to dictations with pending filter
    func navigateToDictationsPending() {
        guard !isActiveWindowProxy else {
            target.navigateToDictationsPending()
            return
        }

        dictationFilter = .pending
        navigate(to: .dictations, libraryRoute: LibraryNavigationRoute(dictationFilter: .pending))
    }

    var canGoBack: Bool { !target.backStack.isEmpty || target.previousSection != nil }
    var canGoForward: Bool { !target.forwardStack.isEmpty }

    /// Go back to the previous app section.
    @discardableResult
    func goBack() -> Bool {
        guard !isActiveWindowProxy else {
            return target.goBack()
        }

        if CaptureMarkupCoordinator.shared.isSessionActive {
            NotificationCenter.default.post(name: .dismissCaptureMarkupHost, object: nil)
            return true
        }

        guard let previous = backStack.popLast() ?? previousSection,
              previous != selectedSection else {
            previousSection = backStack.last
            return false
        }

        isRestoringHistory = true
        defer { isRestoringHistory = false }

        if let current = selectedSection { forwardStack.append(current) }
        params = [:]
        selectedSection = previous
        previousSection = backStack.last
        applySectionSideEffects(for: previous)

        return true
    }

    /// Return to a section left through Back. A fresh navigation clears this path.
    @discardableResult
    func goForward() -> Bool {
        guard !isActiveWindowProxy else { return target.goForward() }
        guard let next = forwardStack.popLast() else { return false }
        isRestoringHistory = true
        defer { isRestoringHistory = false }
        if let current = selectedSection { backStack.append(current) }
        previousSection = backStack.last
        params = [:]
        selectedSection = next
        applySectionSideEffects(for: next)
        return true
    }

    private func rememberCurrentSection(beforeNavigatingTo destination: NavigationSection) {
        guard !isRestoringHistory,
              let current = selectedSection,
              current != destination else {
            return
        }

        forwardStack.removeAll()
        if backStack.last != current {
            backStack.append(current)
            if backStack.count > maxBackStackCount {
                backStack.removeFirst(backStack.count - maxBackStackCount)
            }
        }

        previousSection = current
    }

    private func applySectionSideEffects(for section: NavigationSection) {
        let recordingSections: Set<NavigationSection> = [.allMemos, .recordings, .dictations]
        if !recordingSections.contains(section) {
            selectedMemoID = nil
            selectedDictationID = nil
            dictationFilter = .all
        }
    }

    // MARK: - Convenience Methods

    func navigateToWorkflows() {
        navigate(to: .workflows)
    }

    /// Navigate to a specific file-backed workflow by its stable slug.
    func navigateToWorkflow(slug: String) {
        guard !isActiveWindowProxy else {
            target.navigateToWorkflow(slug: slug)
            return
        }

        navigate(to: .workflows, params: ["workflowSlug": slug])
    }

    func navigateToAgent() {
        navigate(to: .liveDashboard)
    }

    func navigateToLearn(articleID: String? = nil) {
        var params: [String: AnyHashable] = [:]
        if let articleID, !articleID.isEmpty {
            params["learnArticleId"] = articleID
        }
        navigate(to: .liveDashboard, params: params)
    }

    func navigateToDictations() {
        navigate(to: .dictations)
    }

    func navigateToConsole(
        profile: ManagedAgentConsoleProfile = .defaultProfile(),
        systemPrompt: String? = nil,
        prompt: String? = nil,
        notes: String? = nil,
        examples: String? = nil
    ) {
        guard EmbeddedTerminalCapability.isEnabled else { return }
        guard !isActiveWindowProxy else {
            target.navigateToConsole(
                profile: profile,
                systemPrompt: systemPrompt,
                prompt: prompt,
                notes: notes,
                examples: examples
            )
            return
        }

        ManagedAgentConsoleStore.shared.open(
            profile: profile,
            systemPrompt: systemPrompt,
            prompt: prompt,
            notes: notes,
            examples: examples
        )
    }

    @discardableResult
    func navigateToConsoleTab(
        _ tabID: String,
        createIfMissing fallbackDefinition: TabDefinition? = nil
    ) -> ManagedAgentConsoleSession? {
        guard EmbeddedTerminalCapability.isEnabled else { return nil }
        guard !isActiveWindowProxy else {
            return target.navigateToConsoleTab(tabID, createIfMissing: fallbackDefinition)
        }

        let registry = TabDefinitionRegistry.shared
        let pool = ConsoleSessionPool.shared

        registry.bootstrap()

        if registry.tab(for: tabID) == nil, let fallbackDefinition {
            registry.create(fallbackDefinition)
        }

        guard let tab = registry.tab(for: tabID) else {
            navigate(to: .systemConsole)
            return nil
        }

        let openTabs = ConsoleOpenTabs.shared
        openTabs.reconcile(with: registry.tabs)
        openTabs.open(tab.id)
        navigate(to: .systemConsole)

        let needsLaunch = if let session = pool.session(for: tab.id) {
            pool.isStale(tab.id) || !session.isRunning
        } else {
            true
        }

        if needsLaunch {
            pool.launch(tab: tab, registry: registry)
        }

        return pool.session(for: tab.id)
    }

    @discardableResult
    func navigateToTalkieShell(command: String? = nil) -> ManagedAgentConsoleSession? {
        let session = navigateToConsoleTab(
            "talkie-shell",
            createIfMissing: TabPresets.talkieShell
        )

        guard let command,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let session else {
            return session
        }

        let normalizedCommand: String
        if command.hasSuffix("\n") || command.hasSuffix("\r") {
            normalizedCommand = command
        } else {
            normalizedCommand = command + "\r"
        }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard session.isRunning else { return }
            session.send(normalizedCommand)
        }

        return session
    }

    @available(*, deprecated, renamed: "navigateToAgent")
    func navigateToLive() {
        navigateToAgent()
    }

    @available(*, deprecated, renamed: "navigateToDictations")
    func navigateToLiveRecent() {
        navigateToDictations()
    }

    func navigateToAllMemos() {
        navigate(to: .allMemos)
    }

    func navigateToHelpers() {
        navigateToSettings(.helpers)
    }

    func navigateToHome() {
        navigate(to: .home)
    }

    /// Navigate to Compose with optional initial text and source recording
    func navigateToCompose(withText text: String? = nil, sourceRecordingId: UUID? = nil) {
        var params: [String: AnyHashable] = [:]
        if let text = text, !text.isEmpty {
            params["initialText"] = text
        }
        if let sourceId = sourceRecordingId {
            params["sourceRecordingId"] = sourceId
        }
        navigate(to: .drafts, params: params)
    }

    /// Navigate to recordings filtered by a specific date
    func navigateToDate(_ date: Date) {
        selectedDate = date
        navigate(to: .recordings, libraryRoute: LibraryNavigationRoute(date: date))
    }

    // MARK: - Voice Navigation

    /// Handle voice navigation intent from TalkieAgent
    /// - Parameters:
    ///   - intent: The recognized intent string (matches VoiceIntent.rawValue)
    ///   - rawText: The original voice command text
    func handleVoiceNavigation(intent: String, rawText: String) {
        guard !isActiveWindowProxy else {
            target.handleVoiceNavigation(intent: intent, rawText: rawText)
            return
        }

        log.info("[VoiceCmd:Route] handleVoiceNavigation() intent=\(intent) rawText=\"\(rawText)\"")
        switch intent {
        // MARK: - Main Navigation
        case "navigateHome":
            log.info("[VoiceCmd:Route] → Navigating to home")
            navigate(to: .home)
        case "navigateRecordings":
            navigate(to: .recordings)
        case "navigateDictations":
            navigate(to: .dictations)
        case "navigateSettings":
            navigate(to: .settings)
        case "navigateWorkflows":
            navigate(to: .workflows)
        case "navigateModels":
            navigate(to: .models)
        case "navigateDrafts":
            navigate(to: .drafts)
        case "navigateStats":
            navigate(to: .liveDashboard)
        case "navigateActivityLog":
            navigate(to: .activityLog)
        case "navigateSystemConsole":
            navigateToConsole()
        case "navigatePendingActions":
            navigate(to: .pendingActions)
        case "navigateAIResults":
            navigate(to: .aiResults)

        // MARK: - Settings Subsections
        case "settingsAppearance":
            navigateToSettings(.appearance)
        case "settingsHelpers":
            navigateToSettings(.helpers)
        case "settingsVoiceIO":
            navigateToSettings(.voiceIO)
        case "settingsShortcutKeyboard":
            navigateToSettings(.shortcutKeyboard)
        case "settingsDictionary":
            navigateToSettings(.context)
        case "settingsAIProviders":
            navigateToSettings(.aiProviders)
        case "settingsModels":
            navigateToSettings(.models)
        case "settingsStorage":
            navigateToSettings(.storage)
        case "settingsSync":
            navigateToSettings(.helpers)
        case "settingsActions":
            navigateToSettings(.context)
        case "settingsAutomations":
            navigateToSettings(.automations)
        case "settingsExtensions":
            navigateToSettings(.extensions)
        case "settingsPermissions":
            navigateToSettings(.permissions)
        case "settingsDebug":
            navigateToSettings(.debug)

        // MARK: - Actions
        case "openSearch":
            presentation.isContentSearchPresented = true
        case "openCommandPalette":
            presentation.isCommandPalettePresented = true
        case "goBack":
            goBack()
        case "startDictation", "stopDictation":
            // Toggle dictation via TalkieAgent
            ServiceManager.shared.live.toggleRecording()

        default:
            // Unknown intent - log but don't navigate
            log.warning("[VoiceCmd:Route] Unknown intent: \(intent)")
            break
        }
        log.info("[VoiceCmd:Route] ✓ handleVoiceNavigation() complete")
    }
}

// MARK: - Dictation Filter

enum DictationFilter: String, CaseIterable {
    case all = "All"
    case pending = "Pending"
    case completed = "Completed"
    case today = "Today"
}

// MARK: - Environment Key

private struct NavigationStateKey: EnvironmentKey {
    static let defaultValue = NavigationState.shared
}

extension EnvironmentValues {
    var navigationState: NavigationState {
        get { self[NavigationStateKey.self] }
        set { self[NavigationStateKey.self] = newValue }
    }
}

// MARK: - View Extension

extension View {
    /// Inject navigation state into environment
    func withNavigationState(_ state: NavigationState) -> some View {
        environment(\.navigationState, state)
    }
}
