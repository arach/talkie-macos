//
//  ConsoleScreen.swift
//  Talkie
//
//  Sidebar console surface for managed agent sessions.
//

import AppKit
import Observation
import SwiftUI
import TalkieKit

struct ConsoleScreen: View {
    @State private var registry = TabDefinitionRegistry.shared
    @State private var pool = ConsoleSessionPool.shared
    @State private var openTabs = ConsoleOpenTabs.shared
    @State private var popoutManager = ConsolePopoutManager.shared
    @Environment(SettingsManager.self) private var settingsManager
    @State private var showSettings = false
    @State private var showTabEditor = false
    @State private var editingTab: TabDefinition?
    @State private var didBootstrap = false

    /// Open tabs in strip order. The registry holds every definition on
    /// disk; `ConsoleOpenTabs` says which of them are tabs right now.
    private var tabs: [TabDefinition] {
        openTabs.openTabs(from: registry.tabs)
    }

    private var activeTab: TabDefinition? {
        guard let id = openTabs.activeId, openTabs.isOpen(id) else { return nil }
        return registry.tab(for: id)
    }

    private var activeSession: ManagedAgentConsoleSession? {
        activeTab.flatMap { pool.session(for: $0.id) }
    }

    private var activePhase: ConsoleTabPhase {
        activeTab.map { ConsoleTabPhase(state: pool.state(for: $0.id)) } ?? .idle
    }

    var body: some View {
        ConsoleTerminalBezel(
            chrome: activeTab.map(ConsoleBezelChrome.from(tab:)) ?? .newSession(),
            statusText: activePhase.label,
            statusColor: activePhase.tint,
            footer: bezelFooter,
            tabStrip: AnyView(tabStrip),
            openSettings: { showSettings = true },
            popout: activeSession.map { session in
                { openPopout(session) }
            }
        ) {
            stage
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.top, Spacing.lg)
        .padding(.bottom, Spacing.sm)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Surface.canvas)
        .task {
            bootstrapIfNeeded()
        }
        .onChange(of: registry.revision) { _, _ in
            pool.checkForStaleDefinitions(registry: registry)
            openTabs.reconcile(with: registry.tabs)
        }
        .sheet(isPresented: $showSettings) {
            settingsSheet
        }
        .sheet(isPresented: $showTabEditor) {
            tabEditorSheet
        }
        .consoleTabShortcuts(
            tabCount: tabs.count,
            selectIndex: { index in
                let tabs = self.tabs
                guard index < tabs.count else { return }
                select(tabs[index])
            },
            cycle: { offset in
                guard let activeId = openTabs.activeId,
                      let nextId = openTabs.id(offsetFrom: activeId, by: offset),
                      let next = registry.tab(for: nextId) else { return }
                select(next)
            }
        )
    }

    // MARK: - Stage

    /// What the bezel shows for the active tab: the terminal while a
    /// session exists (live or ended — the transcript stays readable), the
    /// launch-failure view, or the idle card. With no open tab, the
    /// starter picker.
    @ViewBuilder
    private var stage: some View {
        if let tab = activeTab {
            let state = pool.state(for: tab.id)
            Group {
                if let session = state.session {
                    ConsoleTerminalSurface(
                        session: session,
                        phase: ConsoleTabPhase(state: state),
                        isStale: state.isStale,
                        isPoppedOut: popoutManager.isPoppedOut(session.id),
                        restart: { restart(tab) },
                        close: { closeTab(tab) },
                        focusPopout: { openPopout(session) }
                    )
                } else if let error = state.launchError {
                    ConsoleTabLaunchFailureView(
                        tab: tab,
                        message: error,
                        openSettings: { showSettings = true },
                        retry: { pool.launch(tab: tab, registry: registry) }
                    )
                } else {
                    ConsoleStateStage(accent: Theme.current.accent) {
                        ConsoleTabReadyCard(
                            tab: tab,
                            launch: { pool.launch(tab: tab, registry: registry) },
                            openSettings: { showSettings = true }
                        )
                    }
                }
            }
            .id(tab.id)
        } else {
            ConsoleStarter(onLaunch: openFromTemplate)
        }
    }

    private var tabStrip: some View {
        ConsoleTabStrip(
            tabs: tabs,
            activeId: openTabs.activeId,
            closedTabs: openTabs.closedTabs(from: registry.tabs),
            templates: TabPresets.templates,
            errors: registry.errors,
            pool: pool,
            actions: ConsoleTabStripActions(
                select: select,
                close: closeTab,
                endSession: { pool.close(tabId: $0.id) },
                restart: restart,
                move: { openTabs.move($0.id, by: $1) },
                edit: { tab in
                    editingTab = tab
                    showTabEditor = true
                },
                duplicate: duplicate,
                reveal: reveal,
                deleteDefinition: deleteDefinition,
                openClosed: openExisting,
                newFromTemplate: createTab(from:),
                newCustom: {
                    editingTab = nil
                    showTabEditor = true
                }
            )
        )
    }

    private var bezelFooter: ConsoleBezelFooter {
        let phase = activePhase
        return ConsoleBezelFooter(
            statusLabel: phase.label,
            statusColor: phase.tint,
            primary: activeTab?.harness.displayName,
            secondary: activeSession?.workspace.rootURL.path
                ?? activeTab.flatMap { $0.cwd.isEmpty ? nil : $0.cwd },
            trailing: activeTab?.model
        )
    }

    // MARK: - Sheets

    @ViewBuilder
    private var settingsSheet: some View {
        if let tab = activeTab {
            ConsoleTabSettingsSheet(
                tab: tab,
                hasRunningSession: pool.session(for: tab.id)?.isRunning ?? false,
                hasSession: pool.hasSession(tab.id),
                relaunch: {
                    showSettings = false
                    restart(tab)
                },
                quitSession: {
                    pool.close(tabId: tab.id)
                    showSettings = false
                },
                onEdit: {
                    showSettings = false
                    editingTab = tab
                    showTabEditor = true
                }
            )
            .frame(minWidth: 580, minHeight: 480)
        }
    }

    private var tabEditorSheet: some View {
        ConsoleTabEditor(
            mode: editingTab.map { .edit($0) } ?? .create,
            onSave: { definition in
                if editingTab != nil {
                    registry.update(definition.id, definition)
                } else {
                    registry.create(definition)
                    openTabs.open(definition.id)
                }
                showTabEditor = false
                editingTab = nil
            },
            onCancel: {
                showTabEditor = false
                editingTab = nil
            }
        )
    }

    // MARK: - Tab actions

    private func bootstrapIfNeeded() {
        guard !didBootstrap else { return }
        didBootstrap = true
        registry.bootstrap()
        openTabs.reconcile(with: registry.tabs)
    }

    /// Selecting a tab with nothing running launches it — a tab is a
    /// terminal, not a bookmark.
    private func select(_ tab: TabDefinition) {
        openTabs.activate(tab.id)
        launchIfIdle(tab)
    }

    private func launchIfIdle(_ tab: TabDefinition) {
        let state = pool.state(for: tab.id)
        guard state.session == nil, state.launchError == nil else { return }
        pool.launch(tab: tab, registry: registry)
    }

    private func restart(_ tab: TabDefinition) {
        pool.restart(tab: tab, registry: registry)
    }

    /// Ends the session and drops the tab from the strip. The `.talkierc`
    /// stays on disk and is offered again under `+` › Open.
    private func closeTab(_ tab: TabDefinition) {
        pool.close(tabId: tab.id)
        openTabs.close(tab.id)
    }

    private func openExisting(_ tab: TabDefinition) {
        openTabs.open(tab.id)
        launchIfIdle(tab)
    }

    /// Starter cards reopen a closed definition of the same family before
    /// minting another file — picking "Claude" twice used to leave
    /// claude-2, claude-3, … behind on disk.
    private func openFromTemplate(_ template: TabDefinition) {
        if let existing = openTabs.closedTabs(from: registry.tabs)
            .first(where: { existingMatchesTemplate($0, template) }) {
            openExisting(existing)
        } else {
            createTab(from: template)
        }
    }

    /// `+` › New …: always a fresh definition, so "3× Claude" stays possible.
    private func createTab(from template: TabDefinition) {
        // UUID prefix instead of a second-resolution timestamp — two
        // quick picks within one second used to collide and silently
        // overwrite the first tab's `.talkierc`.
        let newId = "\(template.harness.rawValue)-\(UUID().uuidString.prefix(8).lowercased())"
        let newTab = TabDefinition(
            id: newId,
            label: nextContextualTabLabel(for: template),
            icon: template.icon,
            order: (registry.tabs.map(\.order).max() ?? 0) + 10,
            harness: template.harness,
            model: template.model,
            provider: template.provider,
            systemPrompt: template.systemPrompt,
            cwd: template.cwd,
            launchArgs: template.launchArgs,
            readOnly: template.readOnly,
            useTmux: template.useTmux,
            tmuxSessionName: template.tmuxSessionName,
            env: template.env,
            shell: template.shell,
            sourceURL: nil
        )
        registry.create(newTab)
        openTabs.open(newId)
        pool.launch(tab: newTab, registry: registry)
    }

    private func duplicate(_ tab: TabDefinition) {
        guard let copy = registry.duplicate(tab.id) else { return }
        openTabs.open(copy.id)
    }

    private func reveal(_ tab: TabDefinition) {
        let url = tab.sourceURL ?? registry.tabsDirectoryURL.appending(path: "\(tab.id).talkierc")
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Explicit delete: end the session, drop the tab, and remove the
    /// `.talkierc` from disk.
    private func deleteDefinition(_ tab: TabDefinition) {
        pool.close(tabId: tab.id)
        openTabs.close(tab.id)
        registry.delete(tab.id)
    }

    private func openPopout(_ session: ManagedAgentConsoleSession) {
        ConsolePopoutManager.shared.openOrFocus(session: session, settingsManager: settingsManager)
    }

    private func nextContextualTabLabel(for template: TabDefinition) -> String {
        let base = template.familyLabel
        let matchingCount = registry.tabs.filter { existing in
            existing.familyLabel == base && existingMatchesTemplate(existing, template)
        }.count
        return matchingCount == 0 ? base : "\(base) \(matchingCount + 1)"
    }

    private func existingMatchesTemplate(_ existing: TabDefinition, _ template: TabDefinition) -> Bool {
        existing.harness == template.harness &&
        existing.icon == template.icon &&
        existing.shell?.program == template.shell?.program &&
        existing.shell?.initScript == template.shell?.initScript
    }
}

// MARK: - Session notice

/// Bottom pill over the terminal for "this session is not running any more"
/// and "the definition changed underneath this session". The transcript
/// stays readable behind it, so an exit status can be read in context.
struct ConsoleSessionNotice {
    struct Action {
        let title: String
        let perform: () -> Void
    }

    let symbol: String
    let title: String
    let detail: String?
    let tint: Color
    let primary: Action
    let secondary: Action?
}

private struct ConsoleSessionNoticeBar: View {
    let notice: ConsoleSessionNotice

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: notice.symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(notice.tint)

                VStack(alignment: .leading, spacing: 1) {
                    Text(notice.title)
                        .font(TypeScale.mono(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.current.foreground)

                    if let detail = notice.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.current.foregroundMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 360, alignment: .leading)
                    }
                }
            }

            Rectangle()
                .fill(Theme.current.border.opacity(0.7))
                .frame(width: 1, height: 18)

            HStack(spacing: 8) {
                ConsoleNoticeButton(title: notice.primary.title, prominent: true, action: notice.primary.perform)

                if let secondary = notice.secondary {
                    ConsoleNoticeButton(title: secondary.title, prominent: false, action: secondary.perform)
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(
            Capsule(style: .continuous)
                .fill(Theme.current.surface1)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Theme.current.border.opacity(0.9), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.28), radius: 12, x: 0, y: 6)
    }
}

private struct ConsoleNoticeButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(prominent ? Color.white : Theme.current.foreground)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(prominent
                              ? Theme.current.accent.opacity(isHovered ? 1 : 0.9)
                              : (isHovered ? Theme.current.surfaceHover : Theme.current.surface2))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    prominent ? Color.clear : Theme.current.border.opacity(0.85),
                                    lineWidth: 1
                                )
                        )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Scope starter

/// Hero-style cards (Claude / Pi / Shell / Logs) shown when no tab is open.
/// Each card calls `onLaunch` with the matching template; the parent
/// reopens a closed definition of that family or mints a new one.
private struct ConsoleStarter: View {
    let onLaunch: (TabDefinition) -> Void

    private var presets: [(TabDefinition, String)] {
        // Tuple: (template, blurb). Pulls from TabPresets.templates rather
        // than the registry — the registry no longer pre-seeds these, they
        // live as static templates the picker clones on demand.
        //
        // The pin each card wears is its position in this list, so reordering
        // or adding a preset cannot put the badge out of step with the key
        // that launches it. It used to be a hand-written `CH-0n` per row.
        [
            (TabPresets.claude,       "Persistent Claude Code runtime with shared workspace + tools."),
            (TabPresets.pi,           "Persistent Pi session with mounted workspace and prompt context."),
            (TabPresets.talkieShell,  "Interactive zsh session in this Console workspace."),
            (TabPresets.bridgeLogs,   "Live bridge, Talkie, and TalkieAgent logs in one terminal."),
        ]
    }

    var body: some View {
        VStack(spacing: 22) {
            // Capped, so the picker rides in the upper third of a tall
            // window instead of being marooned in the middle of it —
            // two equal spacers put ~400pt of nothing above the cards
            // at this window height. In a short window the cap never
            // binds and the block centres as before.
            Spacer(minLength: 12)
                .frame(maxHeight: 300)

            VStack(spacing: 4) {
                Eyebrow("New Session", color: Accent.solid)
                Text("Pick a starting point")
                    .font(TypeScale.display(size: 22, weight: .regular))
                    .foregroundStyle(Ink.primary)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 180, maximum: 210), spacing: 14)],
                alignment: .center,
                spacing: 14
            ) {
                ForEach(Array(presets.enumerated()), id: \.element.0.id) { index, preset in
                    let (tab, blurb) = preset
                    StarterCard(
                        tab: tab,
                        blurb: blurb,
                        slot: index + 1,
                        onLaunch: { onLaunch(tab) }
                    )
                }
            }
            .frame(maxWidth: 920)
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 12)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.current.surfaceBase)
    }
}

private struct StarterCard: View {
    let tab: TabDefinition
    let blurb: String
    /// This card's position in the picker, which is also the digit that
    /// launches it. The badge was a decorative `CH-0n` before: it looked like
    /// a reference you could use and was not one. Spending the same corner on
    /// the shortcut costs no room and makes the picker keyboard-reachable
    /// without a legend explaining that it is.
    let slot: Int
    let onLaunch: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ChannelLabel("⌘\(slot)")
                Spacer()
                Image(systemName: tab.symbolName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Accent.solid)
                    .frame(width: 32, height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Accent.wash)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Accent.solid.opacity(0.45), lineWidth: 0.5)
                    )
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(tab.label)
                    .font(TypeScale.display(size: 18, weight: .regular))
                    .foregroundStyle(Ink.primary)
                Text(tab.harness.displayName)
                    .font(TypeScale.chrome)
                    .foregroundStyle(Ink.subtle)
            }

            Text(blurb)
                .font(.system(size: 12))
                .foregroundStyle(Ink.muted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            HStack {
                Spacer()
                Button(action: onLaunch) {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10, weight: .medium))
                        Text("Launch")
                            .font(TypeScale.channel)
                    }
                    .foregroundStyle(DarkPanel.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Accent.solid)
                    )
                    .shadow(color: isHovered ? Accent.glow : .clear, radius: 4)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(slot)")), modifiers: .command)
                .onHover { isHovered = $0 }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // The card is the target, not just the button on it. A picker whose
        // rows look pressable should be pressable; aiming for a 60pt button
        // to choose between four options is work the layout was already
        // offering to do.
        .contentShape(Rectangle())
        .onTapGesture(perform: onLaunch)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Surface.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Stroke.faint, lineWidth: 1)
        )
        .shadow(color: .black.opacity(isHovered ? 0.10 : 0.04), radius: isHovered ? 12 : 6, y: 4)
        .animation(Motion.snap, value: isHovered)
    }
}

// MARK: - Idle tab

/// An open tab with nothing running: restored at app start, or its session
/// was ended. Same vocabulary as the starter cards so idle and new read as
/// one family.
private struct ConsoleTabReadyCard: View {
    let tab: TabDefinition
    let launch: () -> Void
    let openSettings: () -> Void
    @State private var isLaunchHovered = false
    @State private var isDetailsHovered = false

    var body: some View {
        VStack(spacing: 20) {
            TabIconView(tab: tab, size: 22, weight: .medium)
                .foregroundStyle(Accent.solid)
                .frame(width: 52, height: 52)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Accent.wash)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Accent.solid.opacity(0.45), lineWidth: 0.5)
                )

            VStack(spacing: 8) {
                Eyebrow("Idle", color: Ink.faint)

                Text(tab.label)
                    .font(TypeScale.display(size: 22, weight: .regular))
                    .foregroundStyle(Ink.primary)

                Text(detailLine)
                    .font(TypeScale.mono(size: 10, weight: .regular))
                    .foregroundStyle(Ink.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 420)
            }

            HStack(spacing: 10) {
                Button(action: launch) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10, weight: .medium))
                        Text("Launch")
                            .font(TypeScale.channel)
                    }
                    .foregroundStyle(DarkPanel.ink)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Accent.solid)
                    )
                    .shadow(color: isLaunchHovered ? Accent.glow : .clear, radius: 4)
                }
                .buttonStyle(.plain)
                .onHover { isLaunchHovered = $0 }

                Button(action: openSettings) {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10, weight: .medium))
                        Text("Details")
                            .font(TypeScale.channel)
                    }
                    .foregroundStyle(Ink.muted)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(isDetailsHovered ? Surface.paneHover : Surface.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(Stroke.faint, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .onHover { isDetailsHovered = $0 }
            }
        }
        .frame(maxWidth: 480)
        .animation(Motion.snap, value: isLaunchHovered)
    }

    private var detailLine: String {
        var parts = [tab.harness.displayName]
        if let model = tab.model, !model.isEmpty {
            parts.append(model)
        }
        if !tab.cwd.isEmpty {
            parts.append(tab.cwd)
        }
        return parts.joined(separator: "  ·  ")
    }
}

// MARK: - Tab-aware failure view

private struct ConsoleTabLaunchFailureView: View {
    let tab: TabDefinition
    let message: String
    let openSettings: () -> Void
    let retry: () -> Void

    private var isPiNotInstalled: Bool {
        tab.harness == .pi && message.contains("pi is not installed")
    }

    var body: some View {
        if isPiNotInstalled {
            PiInstallGuide(tab: tab, retry: retry, openSettings: openSettings)
        } else {
            GenericLaunchFailureView(tab: tab, message: message, openSettings: openSettings, retry: retry)
        }
    }
}

private struct GenericLaunchFailureView: View {
    let tab: TabDefinition
    let message: String
    let openSettings: () -> Void
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 20) {
                ZStack {
                    TabIconView(tab: tab, size: 32, weight: .light)
                        .foregroundStyle(.orange.opacity(0.5))

                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.orange)
                        .offset(x: 14, y: 14)
                }

                VStack(spacing: 6) {
                    Text("\(tab.label) Failed to Launch")
                        .font(.geist(size: 20, weight: .medium))
                        .foregroundStyle(Theme.current.foreground)

                    Text(tab.harness.displayName)
                        .font(.geistMono(size: 12, weight: .regular))
                        .foregroundStyle(Theme.current.foregroundSecondary)
                }

                Text(message)
                    .font(.geistMono(size: 11, weight: .regular))
                    .foregroundStyle(Theme.current.foreground.opacity(0.85))
                    .textSelection(.enabled)
                    .frame(maxWidth: 480, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                            .fill(Theme.current.surface1)
                            .overlay(
                                RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                                    .strokeBorder(.orange.opacity(0.2), lineWidth: 0.5)
                            )
                    )

                HStack(spacing: 12) {
                    Button(action: retry) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                            Text("Retry")
                                .font(.geist(size: 13, weight: .medium))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Theme.current.accent.opacity(0.85))
                        )
                    }
                    .buttonStyle(.plain)

                    Button(action: openSettings) {
                        HStack(spacing: 6) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 11, weight: .medium))
                            Text("Settings")
                                .font(.geist(size: 13, weight: .medium))
                        }
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Theme.current.surface1)
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(Theme.current.border, lineWidth: 0.5)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 520)

            Spacer()
        }
        .stageCentered()
        .background(Theme.current.surfaceBase)
    }
}

// MARK: - Toolchain probe

private struct ToolchainProbe {
    let hasNpm: Bool
    let hasBrew: Bool

    static func detect() -> ToolchainProbe {
        return ToolchainProbe(
            hasNpm: ExecutableResolver.resolve("npm") != nil,
            hasBrew: ExecutableResolver.resolve("brew") != nil
        )
    }
}

// MARK: - Pi install guide

private let piNpmCommand = "npm install -g @mariozechner/pi-coding-agent"
private let piBrewCommand = "brew install pi"
private let piLookupHints = [
    "Your login shell PATH",
    "~/.local/bin/pi",
    "~/.bun/bin/pi",
    "~/.local/state/fnm_multishells/*/bin/pi",
    "~/.nvm/versions/node/*/bin/pi",
    "/opt/homebrew/bin/pi",
    "/usr/local/bin/pi",
]

private struct PiInstallGuide: View {
    let tab: TabDefinition
    let retry: () -> Void
    let openSettings: () -> Void

    @State private var toolchain: ToolchainProbe = ToolchainProbe(hasNpm: false, hasBrew: false)
    @State private var inlineShell = PiInstallShellRunner()
    @State private var npmCopied = false
    @State private var brewCopied = false
    @State private var isChecking = false
    @State private var piFound = false
    @State private var checkHovered = false

    private static let amber = Color(red: 1.0, green: 0.72, blue: 0.1)

    private var shellRunner: PiInstallShellRunner {
        _inlineShell.wrappedValue
    }

    var body: some View {
        VStack(spacing: 0) {
            warningBanner
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 32)
                    VStack(spacing: 24) {
                        installSection
                        if shellRunner.isVisible {
                            shellSection
                        }
                        pathsSection
                        actionSection
                    }
                    .frame(maxWidth: 520)
                    Spacer(minLength: 32)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
            }
        }
        .background(Theme.current.surfaceBase)
        .task {
            let detected = await Task.detached(priority: .userInitiated) {
                ToolchainProbe.detect()
            }.value
            toolchain = detected
        }
        .onDisappear {
            shellRunner.terminate()
        }
    }

    private var warningBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Self.amber)

            Text("Pi wasn't found on this Mac — install it once and this tab will launch automatically.")
                .font(.geist(size: 13, weight: .regular))
                .foregroundStyle(Self.amber.opacity(0.9))

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Self.amber.opacity(0.08))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Self.amber.opacity(0.18))
                .frame(height: 1)
        }
    }

    private var installSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Install")
                .font(.geistMono(size: 10, weight: .regular))
                .foregroundStyle(Theme.current.foregroundSecondary)

            VStack(spacing: 8) {
                npmMethod
                if toolchain.hasBrew {
                    brewMethod
                }
            }
        }
    }

    private var npmMethod: some View {
        installMethodCard(
            isHighlighted: true,
            badgeText: "Preferred",
            prereqNote: toolchain.hasNpm ? nil : "Requires Node.js — install from nodejs.org first",
            icon: "terminal",
            title: "npm",
            subtitle: "Preferred install method from the Pi project",
            command: piNpmCommand,
            copied: npmCopied,
            runningInShell: shellRunner.isRunning && shellRunner.command == piNpmCommand,
            canRunInShell: true
        ) {
            launchInstallInlineShell(piNpmCommand)
        } onCopy: {
            copyToClipboard(piNpmCommand, flag: $npmCopied)
        }
    }

    private var brewMethod: some View {
        installMethodCard(
            isHighlighted: false,
            badgeText: "Fallback",
            prereqNote: nil,
            icon: "shippingbox",
            title: "Homebrew",
            subtitle: "Fallback option via Homebrew package manager",
            command: piBrewCommand,
            copied: brewCopied,
            runningInShell: shellRunner.isRunning && shellRunner.command == piBrewCommand,
            canRunInShell: true
        ) {
            launchInstallInlineShell(piBrewCommand)
        } onCopy: {
            copyToClipboard(piBrewCommand, flag: $brewCopied)
        }
    }

    private func installMethodCard(
        isHighlighted: Bool,
        badgeText: String?,
        prereqNote: String?,
        icon: String,
        title: String,
        subtitle: String,
        command: String,
        copied: Bool,
        runningInShell: Bool,
        canRunInShell: Bool,
        onRunInShell: @escaping () -> Void,
        onCopy: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .frame(width: 18)

                Text(title)
                    .font(.geist(size: 13, weight: .medium))
                    .foregroundStyle(Theme.current.foreground)

                if let badgeText {
                    Text(badgeText)
                        .font(.geistMono(size: 9, weight: .regular))
                        .foregroundStyle(Self.amber)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .strokeBorder(Self.amber.opacity(0.4), lineWidth: 1)
                        )
                }

                Spacer(minLength: 0)
            }

            Text(subtitle)
                .font(.geist(size: 12, weight: .regular))
                .foregroundStyle(Theme.current.foregroundMuted)

            if let note = prereqNote {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10, weight: .medium))
                    Text(note)
                        .font(.geist(size: 11, weight: .regular))
                }
                .foregroundStyle(Theme.current.foregroundMuted)
            }

            HStack(spacing: 0) {
                Text(command)
                    .font(.geistMono(size: 11, weight: .regular))
                    .foregroundStyle(Theme.current.foreground.opacity(0.9))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Divider().frame(height: 32)

                Button(action: onRunInShell) {
                    HStack(spacing: 5) {
                        Image(systemName: runningInShell ? "ellipsis.circle" : "play.circle")
                            .font(.system(size: 11, weight: .medium))
                        Text(runningInShell ? "Running" : "Run in Shell")
                            .font(.geistMono(size: 11, weight: .regular))
                    }
                    .foregroundStyle(
                        canRunInShell
                        ? (runningInShell ? Self.amber : Theme.current.accent)
                        : Theme.current.foregroundMuted
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
                .buttonStyle(.plain)
                .disabled(!canRunInShell)

                Divider().frame(height: 32)

                Button(action: onCopy) {
                    HStack(spacing: 5) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                        Text(copied ? "Copied" : "Copy")
                            .font(.geistMono(size: 11, weight: .regular))
                    }
                    .foregroundStyle(copied ? Self.amber : Theme.current.foregroundSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
                .buttonStyle(.plain)
            }
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                    .fill(Theme.current.surface1)
                    .overlay(
                        RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                            .strokeBorder(Theme.current.border.opacity(0.7), lineWidth: 0.5)
                    )
            )
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)
                .fill(Theme.current.surface1)
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)
                        .strokeBorder(
                            isHighlighted ? Self.amber.opacity(0.25) : Theme.current.border.opacity(0.6),
                            lineWidth: isHighlighted ? 1 : 0.5
                        )
                )
        )
    }

    private var shellSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Inline shell")
                    .font(.geistMono(size: 10, weight: .regular))
                    .foregroundStyle(Theme.current.foregroundSecondary)

                Spacer(minLength: 0)

                Text(shellRunner.statusLabel)
                    .font(.geistMono(size: 9, weight: .regular))
                    .foregroundStyle(shellRunner.statusColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .strokeBorder(shellRunner.statusColor.opacity(0.35), lineWidth: 1)
                    )

                if shellRunner.isRunning {
                    Button("Stop") {
                        shellRunner.terminate()
                    }
                    .buttonStyle(.plain)
                    .font(.geistMono(size: 10, weight: .regular))
                    .foregroundStyle(Self.amber)
                } else {
                    Button("Hide") {
                        shellRunner.hide()
                    }
                    .buttonStyle(.plain)
                    .font(.geistMono(size: 10, weight: .regular))
                    .foregroundStyle(Theme.current.foregroundSecondary)
                }
            }

            Text(shellRunner.command)
                .font(.geistMono(size: 11, weight: .regular))
                .foregroundStyle(Theme.current.foreground.opacity(0.9))
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                        .fill(Theme.current.surface1)
                        .overlay(
                            RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                                .strokeBorder(Theme.current.border.opacity(0.6), lineWidth: 0.5)
                        )
                )

            Text("cwd: \(shellRunner.workingDirectory)")
                .font(.geistMono(size: 10, weight: .regular))
                .foregroundStyle(Theme.current.foregroundMuted)
                .textSelection(.enabled)

            ScrollView {
                Text(shellRunner.output.isEmpty ? "Waiting for shell output…" : shellRunner.output)
                    .font(.geistMono(size: 11, weight: .regular))
                    .foregroundStyle(Theme.current.foreground.opacity(0.88))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(minHeight: 120, maxHeight: 220)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)
                    .fill(Theme.current.surface1)
                    .overlay(
                        RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)
                            .strokeBorder(Theme.current.border.opacity(0.7), lineWidth: 0.5)
                    )
            )
        }
    }

    private var pathsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Talkie now checks")
                .font(.geistMono(size: 10, weight: .regular))
                .foregroundStyle(Theme.current.foregroundSecondary)

            Text("Your login shell comes first, then a few common install locations.")
                .font(.geist(size: 12, weight: .regular))
                .foregroundStyle(Theme.current.foregroundMuted)

            VStack(spacing: 0) {
                ForEach(Array(piLookupHints.enumerated()), id: \.offset) { idx, path in
                    HStack(spacing: 10) {
                        Image(systemName: idx == 0 ? "terminal" : "folder")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.current.foregroundMuted)
                            .frame(width: 14)

                        Text(path)
                            .font(.geistMono(size: 11, weight: .regular))
                            .foregroundStyle(Theme.current.foreground.opacity(0.8))
                            .textSelection(.enabled)

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                    if idx < piLookupHints.count - 1 {
                        Divider().padding(.leading, 36)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                    .fill(Theme.current.surface1)
                    .overlay(
                        RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                            .strokeBorder(Theme.current.border.opacity(0.6), lineWidth: 0.5)
                    )
            )
        }
    }

    private var actionSection: some View {
        HStack(spacing: 10) {
            Button(action: checkAndRetry) {
                HStack(spacing: 7) {
                    if isChecking {
                        ProgressView().scaleEffect(0.65).frame(width: 14, height: 14)
                    } else if piFound {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text(piFound ? "Pi found — launching…" : (isChecking ? "Checking…" : "I've installed Pi"))
                        .font(.geist(size: 13, weight: .medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(
                    Capsule(style: .continuous)
                        .fill(piFound ? Color.green.opacity(0.85) : Theme.current.accent.opacity(checkHovered ? 0.95 : 0.85))
                )
            }
            .buttonStyle(.plain)
            .onHover { checkHovered = $0 }
            .disabled(isChecking || piFound)

            Button(action: openSettings) {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .medium))
                    Text("Settings")
                        .font(.geist(size: 13, weight: .medium))
                }
                .foregroundStyle(Theme.current.foregroundSecondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    Capsule(style: .continuous)
                        .fill(Theme.current.surface1)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Theme.current.border, lineWidth: 0.5)
                        )
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func checkAndRetry() {
        isChecking = true
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                ExecutableResolver.resolve("pi") != nil
            }.value

            isChecking = false
            if found {
                piFound = true
                try? await Task.sleep(for: .milliseconds(600))
                retry()
            }
        }
    }

    private func launchInstallInlineShell(_ command: String) {
        piFound = false
        shellRunner.run(command: command, cwd: tab.resolvedCwd) { exitCode in
            guard exitCode == 0 else { return }

            Task { @MainActor in
                let found = await Task.detached(priority: .userInitiated) {
                    ExecutableResolver.resolve("pi") != nil
                }.value

                guard found else { return }
                piFound = true
                try? await Task.sleep(for: .milliseconds(500))
                shellRunner.hide()
                retry()
            }
        }
    }

    private func copyToClipboard(_ text: String, flag: Binding<Bool>) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)

        flag.wrappedValue = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            flag.wrappedValue = false
        }
    }
}

@MainActor
@Observable
private final class PiInstallShellRunner {
    enum Phase: Equatable {
        case idle
        case running
        case finished(Int32)
    }

    var command: String = ""
    var workingDirectory: String = ""
    var output: String = ""
    var isVisible = false
    var phase: Phase = .idle

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stdoutPipe: Pipe?
    @ObservationIgnored private var stderrPipe: Pipe?

    var isRunning: Bool {
        if case .running = phase {
            true
        } else {
            false
        }
    }

    var statusLabel: String {
        switch phase {
        case .idle:
            "Idle"
        case .running:
            "Running"
        case .finished(let code):
            code == 0 ? "Done" : "Exit \(code)"
        }
    }

    var statusColor: Color {
        switch phase {
        case .idle:
            Theme.current.foregroundSecondary
        case .running:
            Color.orange
        case .finished(let code):
            code == 0 ? .green : .orange
        }
    }

    func run(
        command: String,
        cwd: URL,
        onExit: (@MainActor (Int32) -> Void)? = nil
    ) {
        terminate()

        self.command = command
        self.workingDirectory = cwd.path
        self.output = ""
        self.isVisible = true
        self.phase = .running

        guard let shellPath = ExecutableResolver.preferredShellPath() ?? Optional("/bin/zsh") else {
            output = "[Talkie] No shell was available to run this command.\n"
            phase = .finished(127)
            return
        }

        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        var environment = ExecutableResolver.enrichedEnvironment()
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Talkie"

        process.executableURL = URL(fileURLWithPath: shellPath)
        process.arguments = ["-ilc", command]
        process.currentDirectoryURL = cwd
        process.environment = environment
        process.standardOutput = stdout
        process.standardError = stderr

        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let chunk = String(decoding: data, as: UTF8.self)
            Task { @MainActor [weak self] in
                self?.append(chunk)
            }
        }

        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let chunk = String(decoding: data, as: UTF8.self)
            Task { @MainActor [weak self] in
                self?.append(chunk)
            }
        }

        process.terminationHandler = { [weak self] process in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.stdoutPipe?.fileHandleForReading.readabilityHandler = nil
                self.stderrPipe?.fileHandleForReading.readabilityHandler = nil
                self.phase = .finished(process.terminationStatus)
                self.process = nil
                self.stdoutPipe = nil
                self.stderrPipe = nil
                onExit?(process.terminationStatus)
            }
        }

        self.process = process
        self.stdoutPipe = stdout
        self.stderrPipe = stderr
        append("[Talkie] Launching \(command)\n\n")

        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            append("[Talkie] Failed to start shell command: \(error.localizedDescription)\n")
            self.process = nil
            self.stdoutPipe = nil
            self.stderrPipe = nil
            self.phase = .finished(127)
        }
    }

    func hide() {
        guard !isRunning else { return }
        isVisible = false
    }

    func terminate() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil

        if let process, process.isRunning {
            process.terminate()
        }

        process = nil
        stdoutPipe = nil
        stderrPipe = nil

        if case .running = phase {
            phase = .finished(SIGTERM)
        }
    }

    private func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        output += chunk

        let maxLength = 32_000
        if output.count > maxLength {
            output.removeFirst(output.count - maxLength)
        }
    }
}

// MARK: - Tab settings sheet (env, cwd, command — full launch transparency)

private struct ConsoleTabSettingsSheet: View {
    let tab: TabDefinition
    let hasRunningSession: Bool
    let hasSession: Bool
    let relaunch: () -> Void
    let quitSession: () -> Void
    let onEdit: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var commandLine: String {
        switch tab.harness {
        case .claudeCode:
            var parts = ["claude"]
            parts.append(contentsOf: tab.launchArgs)
            return parts.joined(separator: " ")
        case .pi:
            var parts = ["pi"]
            parts.append(contentsOf: tab.launchArgs)
            return parts.joined(separator: " ")
        case .shell:
            let program = tab.shell?.program ?? "/bin/zsh"
            if let initScript = tab.shell?.initScript {
                return "\(program) -lc \"source '\(initScript)'\""
            }
            return "\(program) -i"
        case .opencode:
            var parts = ["opencode"]
            if let model = tab.model, !model.isEmpty {
                parts.append(contentsOf: ["-m", model])
            }
            parts.append(contentsOf: tab.launchArgs)
            return parts.joined(separator: " ")
        }
    }

    private var envLines: String {
        guard !tab.env.isEmpty else { return "None" }
        return tab.env
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: Spacing.md) {
                HStack(spacing: 8) {
                    Image(systemName: tab.symbolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.current.accent)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(tab.label)
                            .font(.geist(size: 15, weight: .medium))
                            .foregroundStyle(Theme.current.foreground)

                        Text(tab.harness.displayName)
                            .font(.geistMono(size: 11, weight: .regular))
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }
                }

                Spacer(minLength: 0)

                Button("Done") { dismiss() }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)
            .background(Theme.current.surface1)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Theme.current.border.opacity(0.6))
                    .frame(height: 1)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.lg) {
                    terminalAppearanceSection

                    settingsRow(label: "Command", value: commandLine, mono: true)

                    settingsRow(label: "Working directory", value: tab.cwd, mono: true)

                    if let model = tab.model, !model.isEmpty {
                        settingsRow(label: "Model", value: model, mono: true)
                    }

                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Environment")
                            .font(.geistMono(size: 10, weight: .regular))
                            .foregroundStyle(Theme.current.foregroundSecondary)

                        Text(envLines)
                            .font(.geistMono(size: 12, weight: .regular))
                            .foregroundStyle(Theme.current.foreground.opacity(0.9))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                                    .fill(Theme.current.surface1)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                                            .strokeBorder(Theme.current.border.opacity(0.6), lineWidth: 0.5)
                                    )
                            )
                    }

                    if let initScript = tab.shell?.initScript, !initScript.isEmpty {
                        settingsRow(label: "Init script", value: initScript, mono: true)
                    }

                    if tab.useTmux {
                        let sessionName = TabLaunchSpec.tmuxSessionName(for: tab)
                        settingsRow(
                            label: "tmux session",
                            value: AgentHarnessProfile.consoleTmuxAvailable
                                ? sessionName
                                : "\(sessionName) (tmux not found)",
                            mono: true
                        )
                    }
                }
                .padding(Spacing.lg)
            }
            .background(Theme.current.surfaceBase)

            HStack(alignment: .center, spacing: Spacing.sm) {
                Button("Relaunch", systemImage: "arrow.clockwise") {
                    relaunch()
                }
                .buttonStyle(.borderedProminent)

                if hasSession {
                    Button("Quit Session", systemImage: hasRunningSession ? "stop.fill" : "xmark.circle.fill") {
                        quitSession()
                    }
                    .buttonStyle(.bordered)
                }

                Spacer(minLength: 0)

                Button("Edit Tab", systemImage: "pencil") {
                    onEdit()
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)
            .background(Theme.current.surface1)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Theme.current.border.opacity(0.6))
                    .frame(height: 1)
            }
        }
        .background(Theme.current.surfaceBase)
    }

    private var terminalAppearanceSection: some View {
        ConsoleTerminalAppearanceControls(
            title: "Terminal appearance",
            subtitle: "Applies to all Talkie console tabs and updates the live surface immediately."
        )
    }

    private func settingsRow(label: String, value: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(label)
                .font(.geistMono(size: 10, weight: .regular))
                .foregroundStyle(Theme.current.foregroundSecondary)

            Text(value)
                .font(mono ? .geistMono(size: 12, weight: .regular) : .geist(size: 13, weight: .regular))
                .foregroundStyle(Theme.current.foreground.opacity(0.9))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                        .fill(Theme.current.surface1)
                        .overlay(
                            RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                                .strokeBorder(Theme.current.border.opacity(0.6), lineWidth: 0.5)
                        )
                )
        }
    }

}

struct ConsoleTerminalAppearanceControls: View {
    let title: String
    let subtitle: String
    /// Leading inset for the control rows so they land on the host page's
    /// label gutter. The eyebrow and subtitle stay flush at the card inset.
    var controlInset: CGFloat = 0
    @Environment(SettingsManager.self) private var settingsManager

    private var displayedFont: ConsoleTerminalFontOption {
        settingsManager.effectiveConsoleTerminalFont
    }

    private var fontAvailabilityNote: String? {
        guard settingsManager.consoleTerminalFont != displayedFont else { return nil }
        return "\(settingsManager.consoleTerminalFont.displayName) isn't installed on this Mac. Using \(displayedFont.displayName) instead."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(title)
                    .font(TypeScale.mono(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.current.foreground)

                Text(subtitle)
                    .font(.system(size: 11, weight: .light))
                    .foregroundStyle(Theme.current.foregroundMuted)
            }

            HStack(spacing: Spacing.sm) {
                ForEach(ConsoleTerminalThemeOption.allCases, id: \.rawValue) { theme in
                    themeCard(theme)
                }
            }
            .padding(.leading, controlInset)

            HStack(alignment: .center, spacing: Spacing.md) {
                HStack(spacing: 1) {
                    ForEach(ConsoleTerminalModeOption.allCases, id: \.rawValue) { mode in
                        Button {
                            settingsManager.consoleTerminalMode = mode
                        } label: {
                            Text(mode.displayName)
                                .font(.system(size: 10, weight: .light))
                                .foregroundStyle(
                                    settingsManager.consoleTerminalMode == mode
                                        ? Color.white
                                        : Theme.current.foregroundSecondary
                                )
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(
                                    settingsManager.consoleTerminalMode == mode
                                        ? settingsManager.resolvedAccentColor
                                        : Color.clear
                                )
                        }
                        .buttonStyle(.plain)
                        .help(mode.description)
                    }
                }
                .background(Theme.current.backgroundTertiary)
                .clipShape(RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous))

                Menu {
                    ForEach(ConsoleTerminalFontOption.availableOptions, id: \.rawValue) { font in
                        Button {
                            settingsManager.consoleTerminalFont = font
                        } label: {
                            Text(font.displayName)
                            if displayedFont == font {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(displayedFont.displayName)
                            .font(.custom(displayedFont.ghosttyFontFamilyName, size: 11))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .medium))
                            .foregroundStyle(Theme.current.foregroundMuted)
                    }
                    .foregroundStyle(Theme.current.foreground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous)
                            .fill(Theme.current.surface1)
                            .overlay(
                                RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous)
                                    .strokeBorder(Theme.current.border.opacity(0.6), lineWidth: 0.5)
                            )
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(displayedFont.description)

                HStack(spacing: 1) {
                    ForEach(ConsoleTerminalFontSizeOption.allCases, id: \.rawValue) { size in
                        Button {
                            settingsManager.consoleTerminalFontSize = size
                        } label: {
                            Text("\(Int(size.pointSize))")
                                .font(TypeScale.mono(size: 10, weight: .regular))
                                .foregroundStyle(
                                    settingsManager.consoleTerminalFontSize == size
                                        ? Color.white
                                        : Theme.current.foregroundSecondary
                                )
                                .frame(width: 28, height: 22)
                                .background(
                                    settingsManager.consoleTerminalFontSize == size
                                        ? settingsManager.resolvedAccentColor
                                        : Color.clear
                                )
                        }
                        .buttonStyle(.plain)
                        .help("\(size.displayName) · \(size.description)")
                    }
                }
                .background(Theme.current.backgroundTertiary)
                .clipShape(RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous))

                Spacer(minLength: 0)
            }
            .padding(.leading, controlInset)

            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Auto follows the app — your theme in dark, Solarized Light in light.")
                    .font(.system(size: 11, weight: .light))
                    .foregroundStyle(Theme.current.foregroundMuted)

                if let fontAvailabilityNote {
                    Text(fontAvailabilityNote)
                        .font(.system(size: 11, weight: .light))
                        .foregroundStyle(Theme.current.foregroundMuted)
                }
            }
            .padding(.leading, controlInset)
        }
    }

    private func themeCard(_ theme: ConsoleTerminalThemeOption) -> some View {
        let isSelected = settingsManager.consoleTerminalTheme == theme
        let preview = theme.previewColors

        return Button {
            settingsManager.consoleTerminalTheme = theme
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(theme.displayName)
                    .font(TypeScale.mono(size: 10, weight: .regular))
                    .foregroundStyle(preview.fg)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Text("❯")
                        .foregroundStyle(preview.accent)
                    Text("talkie")
                        .foregroundStyle(preview.fg.opacity(0.72))
                }
                .font(TypeScale.mono(size: 9, weight: .regular))
                .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(preview.bg)
            .clipShape(RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? settingsManager.resolvedAccentColor.opacity(0.85)
                            : preview.fg.opacity(0.12),
                        lineWidth: isSelected ? 1 : 0.5
                    )
            )
        }
        .buttonStyle(.plain)
        .help(theme.description)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private extension View {
    /// ⌘1–⌘9 select open tabs by strip position; ⌘⇧[ / ⌘⇧] cycle. Absent
    /// while no tab is open so the starter cards keep ⌘1–⌘4 to themselves.
    func consoleTabShortcuts(
        tabCount: Int,
        selectIndex: @escaping (Int) -> Void,
        cycle: @escaping (Int) -> Void
    ) -> some View {
        background {
            if tabCount > 0 {
                Group {
                    ForEach(1...9, id: \.self) { slot in
                        Button("") { selectIndex(slot - 1) }
                            .keyboardShortcut(KeyEquivalent(Character("\(slot)")), modifiers: .command)
                    }

                    Button("") { cycle(-1) }
                        .keyboardShortcut("[", modifiers: [.command, .shift])

                    Button("") { cycle(1) }
                        .keyboardShortcut("]", modifiers: [.command, .shift])
                }
                .opacity(0)
                .frame(width: 0, height: 0)
            }
        }
    }
}

private struct ConsoleTerminalSurface: View {
    let session: ManagedAgentConsoleSession
    let phase: ConsoleTabPhase
    let isStale: Bool
    let isPoppedOut: Bool
    let restart: () -> Void
    let close: () -> Void
    let focusPopout: () -> Void
    @Environment(SettingsManager.self) private var settingsManager
    @Environment(\.colorScheme) private var colorScheme
    @State private var terminalReady = false
    @State private var captureController = ConsoleTerminalCaptureController()

    private var resolvedTerminalTheme: ConsoleTerminalThemeOption {
        settingsManager.resolvedConsoleTerminalTheme(isDark: colorScheme == .dark)
    }

    var body: some View {
        if isPoppedOut {
            ConsolePopoutPlaceholder(profile: session.profile, focusWindow: focusPopout)
        } else {
            ZStack(alignment: .topTrailing) {
                ManagedAgentTerminalView(
                    session: session,
                    isReady: $terminalReady,
                    appearance: settingsManager.consoleTerminalAppearance(isDark: colorScheme == .dark),
                    backgroundColor: resolvedTerminalTheme.backgroundColor,
                    foregroundColor: resolvedTerminalTheme.foregroundColor
                )
                .id(session.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Capture and dictation feed the PTY; once it is gone they
                // have nothing to talk to.
                if phase.isLive {
                    ConsoleTerminalCaptureControls(
                        controller: captureController,
                        session: session
                    )
                    .padding(.top, 10)
                    .padding(.trailing, 10)

                    ConsoleTerminalDictationDock(
                        controller: captureController,
                        session: session
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 16)
                }

                if let notice {
                    ConsoleSessionNoticeBar(notice: notice)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: phase.isLive ? .top : .bottom)
                        .padding(.top, phase.isLive ? 12 : 0)
                        .padding(.bottom, phase.isLive ? 0 : 16)
                }
            }
        }
    }

    /// Ended sessions keep their transcript on screen and get Restart /
    /// Close Tab; a live session whose definition changed gets Restart.
    private var notice: ConsoleSessionNotice? {
        switch phase {
        case .exited(let code):
            return ConsoleSessionNotice(
                symbol: "stop.circle",
                title: code == 0 ? "Session ended" : "Session exited",
                detail: code == 0 ? nil : "Exit status \(code)",
                tint: phase.tint,
                primary: .init(title: "Restart", perform: restart),
                secondary: .init(title: "Close Tab", perform: close)
            )
        case .failed(let message):
            return ConsoleSessionNotice(
                symbol: "exclamationmark.triangle.fill",
                title: "Session failed",
                detail: message,
                tint: phase.tint,
                primary: .init(title: "Retry", perform: restart),
                secondary: .init(title: "Close Tab", perform: close)
            )
        case .launching, .running:
            guard isStale else { return nil }
            return ConsoleSessionNotice(
                symbol: "arrow.clockwise",
                title: "Tab definition changed",
                detail: "Restart to pick up the new settings",
                tint: Signal.solid,
                primary: .init(title: "Restart", perform: restart),
                secondary: nil
            )
        case .idle:
            return nil
        }
    }
}

private struct ConsolePopoutPlaceholder: View {
    let profile: ManagedAgentConsoleProfile
    let focusWindow: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.up.right.square")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.current.accent)

            Text("\(profile.title) is open in its own window.")
                .font(Theme.current.fontBody)
                .foregroundStyle(Theme.current.foregroundSecondary)

            Button(action: focusWindow) {
                HStack(spacing: 7) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 11, weight: .medium))
                    Text("Focus window")
                        .font(.geist(size: 13, weight: .medium))
                }
                .foregroundStyle(Theme.current.foreground)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    Capsule(style: .continuous)
                        .fill(Theme.current.surfaceHover)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Theme.current.border.opacity(0.85), lineWidth: 1)
                        )
                )
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.current.surfaceBase)
    }
}

// MARK: - Bezel chrome (title bar, tab strip, footer)

private enum ConsoleBezelIcon {
    case symbol(String)
    case tab(TabDefinition)
}

private struct ConsoleBezelChrome {
    let title: String
    let icon: ConsoleBezelIcon

    static func from(tab: TabDefinition) -> ConsoleBezelChrome {
        ConsoleBezelChrome(title: tab.label, icon: .tab(tab))
    }

    /// Chrome for the starter — no tab is open.
    static func newSession() -> ConsoleBezelChrome {
        ConsoleBezelChrome(title: "New Session", icon: .symbol("terminal"))
    }
}

private struct ConsoleBezelFooter {
    var statusLabel: String
    var statusColor: Color
    var primary: String?
    var secondary: String?
    var trailing: String?
}

/// The instrument bay: title bar, tab strip, content, footer. One bezel is
/// mounted for the whole Console and only its content changes, so the strip
/// and title bar survive every tab and session transition.
private struct ConsoleTerminalBezel<Content: View>: View {
    let chrome: ConsoleBezelChrome
    let statusText: String
    let statusColor: Color
    let footer: ConsoleBezelFooter
    var tabStrip: AnyView? = nil
    let openSettings: () -> Void
    var popout: (() -> Void)? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            ConsoleTerminalTitleBar(
                chrome: chrome,
                statusText: statusText,
                statusColor: statusColor,
                openSettings: openSettings,
                popout: popout
            )

            Rectangle()
                .fill(Theme.current.border.opacity(0.65))
                .frame(height: 1)

            if let tabStrip {
                // The strip draws its own bottom hairline so the active tab
                // can run over it.
                tabStrip
            }

            GeometryReader { _ in
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.current.surfaceBase)

            Rectangle()
                .fill(Theme.current.border.opacity(0.65))
                .frame(height: 1)

            ConsoleTerminalFooter(footer: footer)
        }
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.md, style: .continuous)
                .fill(Theme.current.surface1)
        )
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.md, style: .continuous)
                .strokeBorder(Theme.current.border.opacity(0.95), lineWidth: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.md - 1, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.06),
                            Color.white.opacity(0.0),
                            Color.black.opacity(0.18)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
                .padding(1)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.32), radius: 18, x: 0, y: 10)
    }
}

/// `CONSOLE / <active tab>` breadcrumb, status chip, pop-out and settings.
/// Tabs live in the strip below, not here.
private struct ConsoleTerminalTitleBar: View {
    let chrome: ConsoleBezelChrome
    let statusText: String
    let statusColor: Color
    let openSettings: () -> Void
    var popout: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                pathIcon

                Text("Console")
                    .font(.geistMono(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.current.foreground)

                Text("/")
                    .font(.geistMono(size: 11, weight: .regular))
                    .foregroundStyle(Theme.current.foregroundMuted)

                Text(chrome.title)
                    .font(.geistMono(size: 11, weight: .regular))
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                ConsoleStatusChip(
                    label: statusText,
                    tint: statusColor
                )

                if let popout {
                    ConsoleChromeButton(
                        icon: "arrow.up.right.square",
                        label: "Open in new window",
                        iconOnly: true,
                        action: popout
                    )
                }

                ConsoleChromeButton(
                    icon: "gearshape",
                    label: "Settings",
                    iconOnly: true,
                    action: openSettings
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Theme.current.surface1)
    }

    @ViewBuilder
    private var pathIcon: some View {
        switch chrome.icon {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.current.accent)
        case .tab(let tab):
            TabIconView(tab: tab, size: 13, weight: .semibold)
                .foregroundStyle(Theme.current.accent)
        }
    }
}

@MainActor
private struct ConsoleStateStage<Content: View>: View {
    let accent: Color
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            Theme.current.surfaceBase

            Circle()
                .fill(accent.opacity(0.12))
                .frame(width: 320, height: 320)
                .blur(radius: 90)
                .offset(y: -24)
                .allowsHitTesting(false)

            VStack {
                Spacer()
                content
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
private struct ConsoleStatusChip: View {
    let label: String
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)

            Text(label)
                .font(.geistMono(size: 10, weight: .regular))
        }
        .foregroundStyle(Theme.current.foregroundSecondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(Theme.current.surface1)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(tint.opacity(0.25), lineWidth: 1)
                )
        )
    }
}

@MainActor
private struct ConsoleChromeButton: View {
    let icon: String
    let label: String
    var tint: Color? = nil
    var iconOnly: Bool = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            content
                .foregroundStyle(isHovered ? Theme.current.foreground : effectiveTint)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? Theme.current.surfaceHover : Theme.current.surface1)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Theme.current.border.opacity(0.78), lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(label)
    }

    @ViewBuilder
    private var content: some View {
        if iconOnly {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 24, height: 24)
        } else {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))

                Text(label)
                    .font(.geistMono(size: 10, weight: .regular))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
        }
    }

    private var effectiveTint: Color {
        tint ?? Theme.current.foregroundSecondary
    }
}

private struct ConsoleTerminalFooter: View {
    let footer: ConsoleBezelFooter

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            HStack(spacing: 6) {
                Circle()
                    .fill(footer.statusColor)
                    .frame(width: 6, height: 6)

                Text(footer.statusLabel)
                    .font(.geistMono(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.current.foregroundSecondary)
            }

            if let primary = footer.primary, !primary.isEmpty {
                divider
                Text(primary)
                    .font(.geistMono(size: 10, weight: .regular))
                    .foregroundStyle(Theme.current.foregroundMuted.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            if let secondary = footer.secondary, !secondary.isEmpty {
                divider
                Text(secondary)
                    .font(.geistMono(size: 10, weight: .regular))
                    .foregroundStyle(Theme.current.foregroundMuted.opacity(0.85))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if let trailing = footer.trailing, !trailing.isEmpty {
                Text(trailing)
                    .font(.geistMono(size: 10, weight: .regular))
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .lineLimit(1)
            }
        }
        // Match the title bar's horizontal inset (16) so the top and bottom
        // rails align — they were off by 2px (footer was 14).
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.current.surface1)
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.current.border.opacity(0.7))
            .frame(width: 1, height: 10)
    }
}
