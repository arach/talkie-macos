//
//  TalkieShellChrome.swift
//  Talkie macOS
//
//  The pieces AppNavigation hands to HudsonShell's HudAppShell: the Hudson
//  theme built from Scope tokens, the page header, the status bar and the
//  sidebar's footer rows. Same anatomy as Lattices and Scout: a resizable
//  rail beside one rounded stage, a page header on top, a fixed-slot status
//  strip at the bottom.
//

import SwiftUI
import HudsonShell
import HudsonUI
import TalkieKit

// MARK: - Metrics

enum TalkieShellMetrics {
    static let pageHeaderHeight: CGFloat = 44
    static let statusBarHeight: CGFloat = 22
    /// Column footers (rail, Library list, inspector) share one rule line.
    static let footerHeight: CGFloat = 28
    static let stageRadius: CGFloat = 10
    static let inset: CGFloat = 16
    /// Stage-card preview: the gap between the card and the window's
    /// trailing and bottom edges, as Lattices and Scout set it.
    static let stageInset: CGFloat = 6
    /// Stage-card preview: the page title lines up with the page's own
    /// 20 pt gutter inside the card.
    static let stageGutter: CGFloat = 20

    /// Debug-only preview of the rounded stage: the content sits in a card
    /// under the titlebar row, and the header's items stay on the window
    /// chrome above it. `TALKIE_DEBUG_STAGE_CARD=1` turns it on.
    static let usesStageCard: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["TALKIE_DEBUG_STAGE_CARD"] == "1"
        #else
        false
        #endif
    }()
}

// MARK: - Theme

extension HudTheme {
    /// Hudson's slots filled with Scope's adaptive tokens, so the shell
    /// follows Talkie's light/dark setting and theme overlays like every
    /// other Scope surface.
    static var talkie: HudTheme {
        HudTheme(
            palette: HudThemePalette(
                bg: Surface.canvas,
                surface: Surface.canvasAlt,
                chrome: Surface.canvasAlt,
                ink: Ink.primary,
                muted: Ink.muted,
                dim: Ink.faint,
                border: Stroke.subtle,
                accent: Accent.solid,
                accentSoft: Accent.faint,
                statusOk: Positive.solid,
                statusWarn: Signal.solid,
                statusError: Danger.solid,
                statusInfo: Accent.solid
            ),
            hairline: HudThemeHairline(subtle: Stroke.subtle, standard: Stroke.faint),
            radius: .default,
            focus: HudThemeFocus(ring: Accent.dim, ringWidth: 2)
        )
    }
}

// MARK: - Page titles

extension NavigationSection {
    var shellTitle: String {
        switch self {
        case .home: "Home"
        case .drafts: "Compose"
        case .markdownStudio: "Editor"
        case .notes: "Notes"
        case .allMemos: "Memos"
        case .recordings: "Library"
        case .liveDashboard: "Learn"
        case .dictations: "Dictations"
        case .aiResults: "Actions"
        case .workflows: "Workflows"
        case .activityLog: "Logs"
        case .contextRules: "Dictionary"
        case .dictionary: "Dictionary"
        case .systemConsole: "Terminals"
        case .screenshots: "Library"
        case .pendingActions: "Pending"
        case .recentlyDeleted: "Recently deleted"
        case .talkieService: "Engine"
        case .talkieLiveMonitor: "Agent"
        case .models: "Models"
        case .allowedCommands: "Allowed commands"
        case .smartFolder(let name): name
        case .settings: "Settings"
        #if DEBUG
        case .designHome: "Design"
        case .designAudit: "Audit"
        case .designComponents: "Components"
        #endif
        }
    }
}

// MARK: - Page header

/// A page names what it is showing (the open settings pane) by setting this
/// preference; the page header shows it in place of the section name.
struct TalkiePageTitleKey: PreferenceKey {
    static let defaultValue: String? = nil
    static func reduce(value: inout String?, nextValue: () -> String?) {
        value = nextValue() ?? value
    }
}

extension View {
    func talkiePageTitle(_ title: String) -> some View {
        preference(key: TalkiePageTitleKey.self, value: title)
    }
}

/// Every page gets the same header: back/forward and the page name at the
/// leading edge, the chrome's own verbs (record, search) at the trailing
/// edge. The band drags the window, like a title bar.
struct TalkiePageHeader: View {
    let title: String
    let nav: NavigationState
    let isSidebarCompact: Bool
    let onToggleSidebar: () -> Void
    /// Stage-card preview: the card's leading edge in window coordinates.
    /// Nil keeps the header as it is today.
    var stageLeading: CGFloat? = nil

    private let recorder = MemoRecordingController.shared
    @Environment(\.talkieTrafficLightTrailingEdge) private var trafficLightTrailingEdge
    @State private var minX: CGFloat = 0
    @State private var width: CGFloat = 0

    private static let centeredSearchMinWidth: CGFloat = 720

    private func openPalette() {
        NotificationCenter.default.post(name: .showCommandPalette, object: nil)
    }

    /// The header shares the titlebar row, so it starts past the traffic
    /// lights when a compact sidebar lets them reach over the stage.
    private var lightsClearance: CGFloat {
        guard trafficLightTrailingEdge > 0 else { return 0 }
        return max(0, trafficLightTrailingEdge + 8 - minX)
    }

    /// Stage-card preview: room after the sidebar toggle so back, forward
    /// and the page title start on the card's leading edge. The toggle stays
    /// beside the traffic lights; when the lights reach past the card edge
    /// (a compact rail), the group simply follows the toggle.
    private var titleAlignment: CGFloat {
        guard let stageLeading else { return 0 }
        // Back button's natural x: leading padding, toggle (24), HStack spacing (4).
        let natural = minX + 8 + lightsClearance + 24 + 4
        return max(0, stageLeading - natural)
    }

    /// Stage-card preview: centre the search field over the card rather
    /// than over the whole window.
    private var searchOffset: CGFloat {
        guard let stageLeading else { return 0 }
        return (stageLeading - minX - TalkieShellMetrics.stageInset) / 2
    }

    var body: some View {
        HStack(spacing: 4) {
            headerIcon("sidebar.left", label: isSidebarCompact ? "Show sidebar labels" : "Hide sidebar labels", enabled: true, action: onToggleSidebar)
                .padding(.trailing, stageLeading == nil ? 4 : titleAlignment)
            headerIcon("chevron.left", label: "Go back", enabled: nav.canGoBack) { nav.goBack() }
            headerIcon("chevron.right", label: "Go forward", enabled: nav.canGoForward) { nav.goForward() }

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Ink.primary)
                .lineLimit(1)
                .padding(.leading, 6)

            Spacer(minLength: 12)

            TalkieHeaderButton(
                title: recorder.state.isRecording ? "Stop" : "Record",
                icon: recorder.state.isRecording ? "stop.fill" : "waveform",
                tint: recorder.state.isRecording ? Signal.solid : nil
            ) {
                toggleRecording()
            }
            if width < Self.centeredSearchMinWidth {
                TalkieHeaderButton(title: "Search", icon: "magnifyingglass", shortcut: "⌘K", action: openPalette)
            }
        }
        .padding(.leading, 8 + lightsClearance)
        // In the stage card, Record's trailing edge meets the card's.
        .padding(.trailing, stageLeading == nil ? 10 : TalkieShellMetrics.stageInset)
        .frame(height: TalkieShellMetrics.pageHeaderHeight)
        // Wide enough, search is the header's centerpiece, like a command
        // center: one field-shaped button in the middle of the bar.
        .overlay {
            if width >= Self.centeredSearchMinWidth {
                TalkieHeaderSearchField(action: openPalette)
                    .frame(width: min(360, width * 0.34))
                    .offset(x: searchOffset)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { minX = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background {
            if #available(macOS 15.0, *) {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                    .allowsWindowActivationEvents()
            }
        }
        .overlay(alignment: .bottom) {
            // The card's own edge closes the row in the stage-card preview.
            if stageLeading == nil {
                Hairline(color: Stroke.subtle)
            }
        }
    }

    /// Same rule as the old chrome pill: a take parked in the capsule comes
    /// back instead of stopping.
    private func toggleRecording() {
        if recorder.state.isRecording {
            if RecordingCompanionCoordinator.shared.isCollapsed {
                RecordingCompanionCoordinator.shared.expandRequestCount += 1
            } else {
                recorder.stopRecording()
            }
        } else {
            recorder.startRecording()
        }
    }

    private func headerIcon(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .foregroundStyle(enabled ? Ink.muted : Ink.subtle.opacity(0.6))
        .disabled(!enabled)
        .accessibilityLabel(label)
        .help(label)
    }
}

struct TalkieHeaderButton: View {
    let title: String
    let icon: String
    var shortcut: String?
    var tint: Color?
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 10))
                Text(title).font(.system(size: 12))
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.faint)
                }
            }
            .foregroundStyle(tint ?? Ink.dim)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(hovering ? Surface.paneHover : Surface.pane)
            )
            .overlay(HairlineBorder(cornerRadius: 7, color: Stroke.subtle))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .help(shortcut.map { "\(title) (\($0))" } ?? title)
    }
}

/// The header's search, drawn as a quiet field: magnifier, prompt, ⌘K.
/// It opens the command palette; nothing is typed here.
struct TalkieHeaderSearchField: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .medium))
                Text("Search or jump to…")
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("⌘K")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Ink.faint)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .overlay(HairlineBorder(cornerRadius: 3, color: Stroke.subtle))
            }
            .foregroundStyle(Ink.faint)
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(hovering ? Ink.washSubtle.opacity(1.6) : Ink.washSubtle)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .help("Search (⌘K)")
        .accessibilityLabel("Search")
    }
}

/// A 1px rule at any display scale.
struct Hairline: View {
    var color: Color = Stroke.subtle
    var axis: Axis = .horizontal
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let width = 1 / max(displayScale, 1)
        Rectangle()
            .fill(color)
            .frame(width: axis == .vertical ? width : nil, height: axis == .horizontal ? width : nil)
    }
}

// MARK: - Status bar

/// Fixed slots with the same meaning on every page, so the strip never
/// changes shape under you: agent state, the model and mic dictation uses,
/// today's issues, then the version at the trailing edge.
struct TalkieShellStatusBar: View {
    @Environment(\.navigationState) private var nav

    private let live = ServiceManager.shared.live
    private let events = SystemEventManager.shared
    private let settings = SettingsManager.shared
    @State private var micName: String?

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    private var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }

    /// Written next to the installed app by run.sh; absent in release
    /// installs, which then show only the version.
    private static let devBuild: TalkieDevBuildManifest? =
        TalkieDevBuildManifestStore.readAppManifest(for: Bundle.main.bundleURL)

    private static func builtAtLabel(_ iso: String?) -> String? {
        guard let iso, let date = ISO8601DateFormatter().date(from: iso) else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MMM d HH:mm"
        return "built \(formatter.string(from: date))"
    }

    private var agentState: (text: String, color: Color) {
        guard live.isXPCConnected else { return ("Agent offline", Ink.subtle) }
        switch live.state {
        case .listening: return ("Listening", Signal.solid)
        case .transcribing: return ("Transcribing", Signal.solid)
        default: return ("Ready", Positive.solid)
        }
    }

    private var errorCount: Int {
        events.events.filter { $0.type == .error }.count
    }

    var body: some View {
        HStack(spacing: 16) {
            // The agent's state lives here alone; it opens the helpers page.
            Button {
                nav.navigateToSettings(.helpers)
            } label: {
                slot(width: 104) {
                    HStack(spacing: 6) {
                        Circle().fill(agentState.color).frame(width: 5, height: 5)
                        Text(agentState.text)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(live.isXPCConnected ? "Agent connected" : "Agent offline")

            slot(width: 300) {
                Text([settings.liveModelDisplayName, micName].compactMap { $0 }.joined(separator: " · "))
                    .truncationMode(.middle)
            }

            if errorCount > 0 {
                Button {
                    nav.navigate(to: .activityLog)
                } label: {
                    Text(errorCount == 1 ? "1 error" : "\(errorCount) errors")
                        .foregroundStyle(Danger.text)
                }
                .buttonStyle(.plain)
                .help("Open Logs")
            }

            Spacer(minLength: 12)

            buildIdentity
        }
        .font(.system(size: 10, design: .monospaced))
        .foregroundStyle(Ink.faint)
        .padding(.horizontal, TalkieShellMetrics.inset)
        .frame(height: TalkieShellMetrics.statusBarHeight)
        .task {
            AudioDeviceManager.shared.ensureInitialized()
            micName = AudioDeviceManager.shared.resolveSelectedDevice()?.device.name
        }
    }

    /// Trailing edge: which build this is. A dev build names its branch
    /// and commit so a branch build is never mistaken for main.
    @ViewBuilder
    private var buildIdentity: some View {
        HStack(spacing: 8) {
            if let dev = Self.devBuild, !MarketingShotGenerator.isCapturing {
                Text("DEV")
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(Signal.solid)
                    .padding(.horizontal, 3)
                    .frame(height: 12)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Signal.solid.opacity(0.5)))
                if let branch = dev.gitBranch {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 9, weight: .medium))
                        Text(branch)
                            .foregroundStyle(Ink.muted)
                        if let commit = dev.gitCommit {
                            Text("@\(commit.prefix(7))")
                        }
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(dev.workspaceRoot.map { "Built from \($0)" } ?? "Dev build")
                }
                if let built = Self.builtAtLabel(dev.builtAt) {
                    Text(built)
                }
            }
            Text("v\(appVersion) (\(appBuild))")
                .fixedSize()
        }
        .monospacedDigit()
    }

    private func slot<Content: View>(
        width: CGFloat,
        alignment: Alignment = .leading,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .monospacedDigit()
            .lineLimit(1)
            .frame(width: width, alignment: alignment)
    }
}

extension SettingsManager {
    /// "parakeet:v3" → "Parakeet V3", "apple:speech-transcriber" → "Apple Speech",
    /// from the same catalogs Settings lists.
    var liveModelDisplayName: String? {
        let id = liveTranscriptionModelId
        guard !id.isEmpty else { return nil }
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return id }
        switch parts[0] {
        case "parakeet":
            if let meta = ParakeetModelCatalog.metadata.first(where: { $0.model.rawValue == parts[1] }) {
                return "Parakeet \(meta.displayName)"
            }
        case "whisper":
            if let meta = WhisperModelCatalog.metadata.first(where: { $0.model.rawValue == parts[1] }) {
                return "Whisper \(meta.displayName)"
            }
        // Vox streaming ids carry the chunk size ("unified-560ms"); the family is enough here.
        case "nemotron":
            return "Nemotron"
        case "apple":
            return "Apple Speech"
        default: break
        }
        return parts[1]
    }
}

// MARK: - Sidebar footer


/// A rail-aligned footer button that matches the nav rows' geometry and
/// color states.
struct TalkieSidebarFooterButton: View {
    let icon: String
    let label: String
    let isActive: Bool
    let isCompact: Bool
    let labelWidth: CGFloat
    var badge: Bool = false
    var help: String?
    @Environment(\.hudsonSidebarRailInset) private var railInset
    let action: () -> Void

    @State private var hovering = false

    private var tint: Color {
        if isActive { return Ink.primary }
        if hovering { return Ink.primary }
        return Ink.muted
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Image(systemName: icon)
                    .font(.system(size: HudSidebarLayout.iconSize, weight: .light))
                    .foregroundStyle(tint)
                    .overlay(alignment: .topTrailing) {
                        if badge {
                            Circle().fill(Signal.solid).frame(width: 6, height: 6).offset(x: 3, y: -2)
                        }
                    }
                    .frame(width: HudSidebarLayout.railWidth, height: HudSidebarLayout.rowHeight)
                Text(label)
                    .font(.system(size: 12, weight: isActive ? .medium : .regular))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, HudSidebarLayout.labelLeading)
                    .frame(width: isCompact ? 0 : labelWidth, alignment: .leading)
                    .clipped()
                    .opacity(isCompact ? 0 : 1)
            }
            .padding(.leading, railInset)
            .background {
                // Flat full-width wash, matching the navigation rows above.
                if hovering, !isActive {
                    Rectangle().fill(Ink.washSubtle)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .help(help ?? label)
    }
}

// MARK: - Sidebar entries

extension SidebarEntry {
    /// Talkie's entry list, in Hudson's shape.
    var hud: HudSidebarEntry<Selection> {
        switch self {
        case .item(let item):
            .item(HudSidebarItem(
                id: item.id,
                title: item.title,
                icon: item.icon,
                selectedIcon: item.selectedIcon,
                tooltipLabel: item.tooltipLabel
            ))
        case .section(let id, let title):
            .section(id: id, title: title)
        }
    }
}
