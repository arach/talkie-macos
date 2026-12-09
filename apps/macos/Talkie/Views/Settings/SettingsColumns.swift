//
//  SettingsColumns.swift
//  Talkie macOS
//
//  Split Settings into sidebar and content columns for 3-column NavigationSplitView
//

import SwiftUI
import TalkieKit

// MARK: - Settings Section Enum

enum SettingsSection: String, Hashable {
    // GENERAL (first things users see)
    case account             // User account & authentication
    case appearance
    case camera              // Camera bubble & clip capture settings
    case notch               // Legacy alias → voiceIO
    case surface             // Legacy alias → voiceIO
    case home                // Legacy alias → appearance
    case extensions          // JavaScript extensions (Apps)

    // DICTATION (primary workflow)
    case voiceIO             // UX: Capture + Output
    case shortcutKeyboard    // Mac-authored companion shortcut board

    // SELECTION (reader — highlight text → process → TTS)
    case selection           // Quick Selection settings

    // MEETINGS (TLK-039: detection, prompt preferences, auto-stop)
    case meetings            // Meeting detection & recording

    // AI (how it's processed)
    case aiProviders         // API Keys & Providers
    case models              // Consolidated: STT + TTS + LLM

    // DATA (where it lives)
    case storage             // Consolidated: Database + Files + Inventory
    case sync                // iOS + iCloud

    // CONTEXT (app profiles + processing + dictionary + actions)
    case context             // Unified context settings
    case dictionary          // Legacy → context
    case rules               // Legacy → context
    case actions             // Legacy → context
    case contextRules        // Legacy → context

    // AUTOMATION (event-triggered workflows)
    case automations

    // SYSTEM (meta/admin - technical settings)
    case terminal            // Embedded terminal: shell, cwd, appearance
    case helpers             // Background services + Server + Performance
    case featureFlags        // Runtime rollout state
    case about               // App info, version, permissions
    case feedback            // User feedback submission
    case devControl          // Dev control panel (DEBUG only)

    // Legacy - redirect to consolidated views
    case quickOpen           // → context
    case permissions         // → about
    case debug               // → about
    case performance         // → helpers
    case server              // → helpers

    // Legacy - kept for URL compatibility, redirect to consolidated views
    case dictationCapture    // → voiceIO
    case dictationOutput     // → voiceIO
    case transcriptionModels // → models
    case ttsVoices           // → models
    case llmModels           // → models
    case database            // → storage
    case files               // → storage
    case iOS                 // → sync
    case quickActions        // → context
    case connections         // → debug
    case debugInfo           // → debug
    case onboarding          // → debug
    case apps                // → extensions
    case audio               // For TalkieAgent HistoryView compatibility
    case engine              // For TalkieAgent HistoryView compatibility

    /// Convert URL path segment to section (e.g., "permissions" → .permissions)
    static func from(path: String) -> SettingsSection? {
        switch path {
        // DICTATION
        case "voice-io", "voiceio": return .voiceIO
        case "dictation-capture", "capture": return .voiceIO
        case "dictation-output", "output": return .voiceIO
        case "shortcut-keyboard", "shortcut-board", "companion-shortcuts", "shortcut-mode": return .helpers

        // SELECTION
        case "selection", "reader", "quick-selection": return .selection

        // MEETINGS
        case "meetings", "meeting": return .meetings

        // CONTEXT
        case "context": return .context
        case "dictionary", "vocabulary": return .context
        case "rules", "transforms", "symbolic-mapping": return .context
        case "actions", "quick-actions", "context-actions", "quick-open": return .context
        case "context-rules": return .context

        // AI
        case "transcription", "transcription-models": return .models
        case "ai-providers", "providers", "api": return .aiProviders
        case "models": return .models
        case "tts", "tts-voices", "voices": return .models
        case "llm", "llm-models": return .models

        // DATA
        case "storage": return .storage
        case "database", "db": return .storage
        case "files": return .storage
        case "sync": return .helpers
        case "ios", "iphone", "icloud": return .helpers

        // AUTOMATION
        case "automations", "auto-run", "autorun": return .automations
        case "extensions", "apps": return .extensions

        // SYSTEM
        case "account": return .account
        case "appearance": return .appearance
        case "home", "dashboard", "widgets": return .home
        case "feedback": return .feedback
        case "terminal", "shell": return .terminal
        case "helpers", "server", "performance", "trace", "profiling": return .helpers
        case "feature-flags", "flags", "rollout": return .featureFlags
        case "about", "permissions", "debug", "debug-info", "version": return .about
        case "connections": return .about
        case "onboarding", "progress": return .about
        case "dev", "dev-control": return .devControl
        case "camera", "video", "bubble": return .camera
        case "surface", "overlay": return .voiceIO
        case "notch", "dynamic-island", "overlay-notch": return .voiceIO

        default: return nil
        }
    }

    /// URL path segment for this section
    var pathSegment: String {
        switch self {
        // Primary sections
        case .account: return "account"
        case .voiceIO: return "voice-io"
        case .shortcutKeyboard: return "helpers"
        case .selection: return "selection"
        case .meetings: return "meetings"
        case .context: return "context"
        case .dictionary: return "context"
        case .rules: return "context"
        case .actions: return "context"
        case .contextRules: return "context"
        case .aiProviders: return "ai-providers"
        case .models: return "models"
        case .storage: return "storage"
        case .sync: return "helpers"
        case .automations: return "automations"
        case .extensions: return "extensions"
        case .appearance: return "appearance"
        case .camera: return "camera"
        case .surface: return "voice-io"
        case .notch: return "voice-io"
        case .home: return "appearance"
        case .feedback: return "feedback"
        case .terminal: return "terminal"
        case .helpers: return "helpers"
        case .featureFlags: return "feature-flags"
        case .about: return "about"
        case .devControl: return "dev-control"
        // Legacy redirects
        case .quickOpen: return "context"
        case .permissions: return "about"
        case .debug: return "about"
        case .performance: return "helpers"
        case .server: return "helpers"

        // Legacy redirects
        case .dictationCapture: return "voice-io"
        case .dictationOutput: return "voice-io"
        case .transcriptionModels: return "models"
        case .ttsVoices: return "models"
        case .llmModels: return "models"
        case .database: return "storage"
        case .files: return "storage"
        case .iOS: return "sync"
        case .quickActions: return "context"
        case .connections: return "debug"
        case .debugInfo: return "debug"
        case .onboarding: return "debug"
        case .apps: return "extensions"
        case .audio: return "audio"
        case .engine: return "engine"
        }
    }

    /// Canonical section used for UI routing/visibility.
    var canonicalSection: SettingsSection {
        switch self {
        case .quickOpen, .quickActions, .actions:
            return .context
        case .dictionary, .rules, .contextRules:
            return .context
        case .home:
            return .appearance
        case .permissions, .debug, .debugInfo, .connections, .onboarding:
            return .about
        case .performance, .server, .shortcutKeyboard:
            return .helpers
        case .dictationCapture, .dictationOutput:
            return .voiceIO
        case .transcriptionModels, .ttsVoices, .llmModels:
            return .models
        case .database, .files:
            return .storage
        case .sync, .iOS:
            return .helpers
        case .apps:
            return .extensions
        case .surface, .notch:
            return .voiceIO
        default:
            return self
        }
    }

}

// MARK: - Sidebar Helper Components

struct SettingsSidebarSection<Content: View>: View {
    let title: String
    var isActive: Bool = false
    var iconsOnly: Bool = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: iconsOnly ? .center : .leading, spacing: 4) {
            if !iconsOnly {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Ink.faint)
                .padding(.leading, Gutter.column)
                .padding(.bottom, 4)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }

            content
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
    }
}

struct SettingsSidebarItem: View {
    let icon: String
    let title: String
    let isSelected: Bool
    var iconsOnly: Bool = false
    var tooltipState: SidebarTooltipState = .shared
    let action: () -> Void

    @State private var isHovered = false
    @State private var rowFrame: CGRect = .zero

    // Accent color matching native sidebar navigation
    private var accentColor: Color {
        SettingsManager.shared.accentColor.color ?? Color.accentColor
    }

    // Scope-mode foreground colors
    private var iconTint: Color {
        isSelected ? Ink.primary : Ink.faint
    }
    private var textTint: Color {
        isSelected ? Ink.primary : Ink.dim
    }

    var body: some View {
        Button(action: action) {
        HStack(spacing: 0) {
            if !iconsOnly {
                // Neutral selection marker; status colors belong to live activity.
                Rectangle()
                    .fill(isSelected ? Ink.primary : Color.clear)
                    .frame(width: 2)
                    .padding(.vertical, 1)
                    .animation(.easeOut(duration: 0.15), value: isSelected)
            }

            HStack(spacing: iconsOnly ? 0 : 8) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundColor(iconTint)
                    .frame(width: iconsOnly ? 18 : 20, height: iconsOnly ? 18 : nil, alignment: .center)

                if !iconsOnly {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(textTint)
                        .transition(.move(edge: .leading).combined(with: .opacity))

                    Spacer(minLength: 0)
                }
            }
            // The 2pt stripe sits at the pane edge; the icon starts on the gutter.
            .padding(.leading, iconsOnly ? 0 : Gutter.column - 2)
            .padding(.trailing, iconsOnly ? 0 : Gutter.column)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: iconsOnly ? .center : .leading)
        .background(
            Group {
                Rectangle()
                    .fill(
                        isSelected
                            ? Ink.washSubtle
                            : (isHovered ? Surface.canvasOverlay : Color.clear)
                    )
            }
        )
        .overlay(
            Group {
                // Scope: hairline only on hover; selection is carried by the inset stripe + tint
                Rectangle()
                    .strokeBorder(
                        Stroke.faint.opacity(isHovered && !isSelected ? 1.0 : 0),
                        lineWidth: 0.5
                    )
            }
        )
        // Bottom accent bar (compact mode only)
        .overlay(alignment: .bottom) {
            if iconsOnly {
                RoundedRectangle(cornerRadius: 1)
                    .fill(isSelected ? Ink.primary : Color.clear)
                    .frame(width: 16, height: 2)
                    .padding(.bottom, 1)
                    .animation(.easeOut(duration: 0.15), value: isSelected)
            }
        }
        .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { hovering in
            isHovered = hovering
        }
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { rowFrame = geo.frame(in: .global) }
                    .onChange(of: geo.frame(in: .global)) { _, newFrame in
                        rowFrame = newFrame
                    }
            }
        }
        .onContinuousHover { phase in
            guard iconsOnly else { return }
            switch phase {
            case .active:
                let anchor = CGPoint(x: rowFrame.maxX, y: rowFrame.midY)
                if tooltipState.label == title {
                    tooltipState.updateAnchor(anchor)
                } else {
                    tooltipState.show(label: title, anchor: anchor)
                }
            case .ended:
                tooltipState.dismiss(matching: title)
            }
        }
    }
}

/// Search for a secondary column, built on the same grid as
/// SettingsSidebarItem: the glyph sits in the 20 pt icon slot and the
/// text starts where row titles start. A hairline at rest, a wash on
/// focus. Accessories sit to the right at the field's height.
struct ColumnSearchField<Accessories: View>: View {
    let prompt: String
    @Binding var query: String
    var focus: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}
    @ViewBuilder var accessories: Accessories

    static var height: CGFloat { 26 }

    var body: some View {
        HStack(spacing: Spacing.xxs) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.faint)
                    .frame(width: 20)
                TextField(prompt, text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused(focus)
                    .onSubmit(onSubmit)
                    .onExitCommand { query = "" }
                if !query.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.faint)
                }
            }
            // 2 pt for the row's selection bar, 4 pt row inset.
            .padding(.leading, 6)
            .padding(.trailing, 6)
            .frame(height: Self.height)
            .background(focus.wrappedValue ? Surface.canvasOverlay : Color.clear)
            .overlay(
                Rectangle().strokeBorder(focus.wrappedValue ? Stroke.strong : Stroke.faint, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
            .onTapGesture { focus.wrappedValue = true }

            accessories
        }
    }
}

extension ColumnSearchField where Accessories == EmptyView {
    init(prompt: String, query: Binding<String>, focus: FocusState<Bool>.Binding, onSubmit: @escaping () -> Void = {}) {
        self.init(prompt: prompt, query: query, focus: focus, onSubmit: onSubmit) { EmptyView() }
    }
}

/// Icon button that sits beside a ColumnSearchField, square at its height.
struct ColumnSearchAccessory: View {
    let symbol: String
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(isHovered ? Ink.primary : Ink.faint)
                .frame(width: ColumnSearchField<EmptyView>.height, height: ColumnSearchField<EmptyView>.height)
                .background(isHovered ? Surface.canvasOverlay : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Settings Sidebar Column (for middle column in 3-column mode)

struct SettingsSidebarColumn: View {
    @Binding var selectedSection: SettingsSection
    var showsColumnBorders: Bool = true
    var tooltipState: SidebarTooltipState = .shared
    @Environment(SettingsManager.self) private var settingsManager
    @State private var edgeHandleHovered = false
    @State private var searchQuery = ""
    @FocusState private var searchFocused: Bool

    /// Compact mode — driven directly by the persisted preference
    private var compact: Bool { settingsManager.settingsSidebarIconsOnly }

    private var activeSection: SettingsSection {
        selectedSection.canonicalSection
    }

    @ViewBuilder
    private func sidebarItem(_ section: SettingsSection, icon: String, title: String) -> some View {
        SettingsSidebarItem(
            icon: icon,
            title: title,
            isSelected: activeSection == section,
            iconsOnly: compact,
            tooltipState: tooltipState
        ) {
            SettingsSearchNavigation.shared.destination = nil
            selectedSection = section
        }
    }

    private func openSearchResult(_ entry: SettingsSearchEntry) {
        SettingsSearchNavigation.shared.open(entry)
        selectedSection = entry.section
        searchFocused = false
    }

    private var accentColor: Color {
        SettingsManager.shared.accentColor.color ?? Color.accentColor
    }

    var body: some View {
        VStack(spacing: 0) {
            // No header row: the page header already says Settings, and
            // the edge handle toggles the compact column.
            Spacer().frame(height: Spacing.sm)

            if compact {
                Button("Search settings", systemImage: "magnifyingglass") {
                    settingsManager.settingsSidebarIconsOnly = false
                    searchFocused = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .padding(8)
            } else {
                ColumnSearchField(prompt: "Search settings", query: $searchQuery, focus: $searchFocused) {
                    if let first = SettingsSearchEntry.matching(searchQuery).first {
                        openSearchResult(first)
                    }
                }
                .padding(.horizontal, Gutter.column)
                .padding(.bottom, Spacing.xs)
            }

            // Menu Sections (secondary content starts here)
            // Order: GENERAL → DICTATION → AI → DATA → WORKFLOWS → SYSTEM
            ScrollView(.vertical, showsIndicators: false) {
                if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    SettingsSearchResults(query: searchQuery, open: openSearchResult)
                } else {
                VStack(spacing: compact ? Spacing.xs : Spacing.lg) {
                    // General items (no section header — self-explanatory)
                    VStack(spacing: 2) {
                        sidebarItem(.about, icon: "info.circle", title: "About")
                        sidebarItem(.account, icon: "person.circle", title: "Account")
                        sidebarItem(.appearance, icon: "paintbrush", title: "Appearance")
                    }

                    // INPUT (capture, voice & selection)
                    SettingsSidebarSection(title: "Input", isActive: activeSection == .camera || activeSection == .voiceIO || activeSection == .selection || activeSection == .meetings, iconsOnly: compact) {
                        sidebarItem(.camera, icon: "camera.viewfinder", title: "Capture")
                        sidebarItem(.voiceIO, icon: "mic.and.signal.meter", title: "Dictation")
                        sidebarItem(.selection, icon: "text.cursor", title: "Selection")
                        sidebarItem(.meetings, icon: "person.2.wave.2", title: "Meetings")
                    }

                    // PROCESSING (context, AI, data)
                    // Automations moved out of Settings — they're per-workflow
                    // triggers and live on the Workflows surface.
                    SettingsSidebarSection(title: "Processing", isActive: activeSection == .context || activeSection == .aiProviders || activeSection == .models, iconsOnly: compact) {
                        sidebarItem(.context, icon: "square.stack.3d.forward.dottedline", title: "Context")
                        sidebarItem(.aiProviders, icon: "key", title: "Providers")
                        sidebarItem(.models, icon: "cpu", title: "Models")
                    }

                    SettingsSidebarSection(title: "Data", isActive: activeSection == .storage, iconsOnly: compact) {
                        sidebarItem(.storage, icon: "internaldrive", title: "Storage")
                    }

                    // SYSTEM (meta/admin - technical settings).
                    // Apps is now a tab inside Helpers; no standalone entry.
                    SettingsSidebarSection(title: "System", isActive: activeSection == .terminal || activeSection == .helpers || activeSection == .featureFlags || activeSection == .feedback || activeSection == .devControl, iconsOnly: compact) {
                        if EmbeddedTerminalCapability.isEnabled {
                            sidebarItem(.terminal, icon: "apple.terminal", title: "Terminal")
                        }
                        sidebarItem(.helpers, icon: "app.connected.to.app.below.fill", title: "Helpers")
                        sidebarItem(.featureFlags, icon: "flag.fill", title: "Feature flags")
                        sidebarItem(.feedback, icon: "bubble.left.and.text.bubble.right", title: "Feedback")
                        #if DEBUG
                        sidebarItem(.devControl, icon: "hammer.fill", title: "Dev control")
                        #endif
                    }
                }
                // Rows run edge to edge; each one insets its own content.
                .padding(.horizontal, compact ? Spacing.xs : 0)
                .padding(.top, Spacing.xs)
                .padding(.bottom, Spacing.sm)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A view background, not a ShapeStyle one: the ShapeStyle form
        // bleeds into the titlebar safe area, past the page header.
        .background { Surface.canvasAlt }
        .overlay(alignment: .trailing) {
            if showsColumnBorders {
                Rectangle().fill(Stroke.faint).frame(width: 1)
            }
        }
        .overlay(alignment: .leading) {
            if showsColumnBorders {
                Rectangle().fill(Stroke.subtle).frame(width: 0.5)
            }
        }
        .overlay(alignment: .trailing) {
            // Edge handle — subtle pill on the right edge to toggle collapse
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    settingsManager.settingsSidebarIconsOnly.toggle()
                }
            } label: {
                RoundedRectangle(cornerRadius: 2)
                    .fill(
                        Ink.faint.opacity(edgeHandleHovered ? 0.45 : 0.15)
                    )
                    .frame(width: 4, height: 28)
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help(compact ? "Expand settings menu" : "Collapse settings menu")
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.15)) {
                    edgeHandleHovered = hovering
                }
            }
            .offset(x: 2)
        }
        .animation(.easeInOut(duration: 0.2), value: compact)
    }
}

// MARK: - Settings Content Column (for detail column in 3-column mode)

struct SettingsContentColumn: View {
    @Binding var selectedSection: SettingsSection
    @Environment(SettingsManager.self) private var settingsManager

    var body: some View {
        contentView
            .id(SettingsSearchNavigation.shared.revision)
            .tint(Accent.solid)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.current.background)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Theme.current.border.opacity(0.18))
                    .frame(width: 1)
            }
    }

    private var section: SettingsSection {
        selectedSection.canonicalSection
    }

    @ViewBuilder
    private var contentView: some View {
        switch section {
        // GENERAL
        case .camera:
            CameraSettingsView()

        // DICTATION
        case .voiceIO, .surface, .notch:
            VoiceIOSettingsView()

        // SELECTION
        case .selection:
            SelectionSettingsView()

        // MEETINGS
        case .meetings:
            MeetingsSettingsView()

        // CONTEXT
        case .context:
            ContextSettingsView(initialTab: ContextTab(rawValue: SettingsSearchNavigation.shared.tab(for: .context)) ?? .overview)

        // AI
        case .aiProviders:
            APISettingsView()
        case .models:
            ModelsSettingsView()

        // DATA
        case .storage:
            StorageSettingsView()

        // AUTOMATION
        case .automations:
            AutomationsSettingsView()
        case .extensions:
            AppsSettingsView()

        // SYSTEM
        case .account:
            AccountSettingsView()
        case .appearance:
            AppearanceSettingsView()
        case .feedback:
            FeedbackSettingsView()
        case .terminal:
            if EmbeddedTerminalCapability.isEnabled {
                TerminalSettingsView()
            } else {
                AppearanceSettingsView()
            }
        case .helpers:
            HelperAppsSettingsView()
        case .featureFlags:
            FeatureFlagsSettingsView()
        case .about:
            AboutSettingsView()
        case .devControl:
            #if DEBUG
            DevControlPanelView()
            #else
            Text("Dev Control is only available in DEBUG builds")
            #endif

        // Legacy/compatibility
        case .audio:
            Text("Audio settings placeholder")
        case .engine:
            Text("Engine settings placeholder")

        // Legacy aliases never reached after canonical mapping
        case .home, .quickOpen, .permissions, .debug, .performance, .server,
                .dictationCapture, .dictationOutput, .transcriptionModels,
                .ttsVoices, .llmModels, .database, .files, .iOS, .sync,
                .quickActions, .connections, .debugInfo, .onboarding, .apps, .shortcutKeyboard,
                .dictionary, .rules, .actions, .contextRules:
            EmptyView()
        }
    }
}
