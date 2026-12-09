//
//  TerminalDrawer.swift
//  Talkie
//
//  Slide-up terminal for the main window — the HudTerminalDrawer shape
//  (HudsonShell, the drawer linea's macOS plan builds on) rendered in
//  Talkie's Scope instrument vocabulary. Docked by AppNavigation between
//  the content columns and the status bar, so it pushes content up rather
//  than overlaying it. ⌃` toggles (AppDelegate posts .toggleTerminalDrawer).
//
//  Names for the parts:
//    DrawerStrip — 32pt header rail: phosphor dot · TERMINAL · zsh · cwd,
//                  status word + chevron trailing. Clicking it hides the
//                  drawer (the whole strip is the hit target, donor-style).
//    DrawerWell  — the Ghostty surface in the deep-navy panel bay.
//
//  The PTY session lives in ConsoleSessionPool under a chrome-owned tab id
//  (TabPresets.terminalDrawer), so hide/show is purely visual — and the
//  view itself stays mounted: closing collapses it to zero height instead
//  of removing it, so the Ghostty surface is never torn down and rebuilt
//  (surface re-creation + scrollback replay caused visible hitches and a
//  beachball on reopen). `isActive` hands keyboard focus back when hidden.
//

import SwiftUI
import TalkieKit

struct TerminalDrawer: View {
    @Environment(\.navigationState) private var nav
    @Environment(SettingsManager.self) private var settingsManager
    @Environment(\.colorScheme) private var colorScheme

    @State private var terminalReady = false

    /// Drag height, persisted per user. The drawer used to be a fixed 280pt
    /// with the strip chevron as its only control, so the single choice on
    /// offer was "this exact size or gone".
    @AppStorage("terminalDrawer.wellHeight") private var storedWellHeight: Double = 280

    @State private var dragStartHeight: CGFloat?
    @State private var hoveringHandle = false

    private static let stripHeight: CGFloat = 32
    /// A floor that still shows a usable number of shell rows, and a ceiling
    /// taken as a share of the window so the drawer can never push the
    /// content columns out of the layout.
    private static let minWellHeight: CGFloat = 120
    private static let maxWellHeightFraction: CGFloat = 0.75
    private static let fallbackWindowHeight: CGFloat = 900
    /// The grab band on the top edge. Wider than the hairline it straddles,
    /// because a 1pt drag target is not a target.
    private static let handleHeight: CGFloat = 10

    private var maxWellHeight: CGFloat {
        let windowHeight = NSApp.keyWindow?.contentLayoutRect.height ?? Self.fallbackWindowHeight
        return max(Self.minWellHeight, windowHeight * Self.maxWellHeightFraction)
    }

    private var wellHeight: CGFloat {
        min(maxWellHeight, max(Self.minWellHeight, CGFloat(storedWellHeight)))
    }

    /// Strip + well + the two hairlines above them.
    private var totalHeight: CGFloat { Self.stripHeight + wellHeight + 2 }

    /// Shared slide-up motion — every toggle site (⌃` monitor, strip,
    /// status-bar button) must mutate `isTerminalDrawerOpen` inside
    /// `withAnimation(TerminalDrawer.slideSpring)` or the insertion
    /// transition snaps instead of sliding.
    static let slideSpring: Animation = .spring(response: 0.32, dampingFraction: 0.78)

    private var pool: ConsoleSessionPool { ConsoleSessionPool.shared }
    private var tab: TabDefinition { TabPresets.terminalDrawer }
    private var sessionState: ConsoleSessionPool.TabSessionState { pool.state(for: tab.id) }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(hoveringHandle ? Accent.solid : DarkPanel.Edge.strong)
                .frame(height: 1)
            strip
            Rectangle().fill(DarkPanel.Edge.faint).frame(height: 1)
            well
                .frame(maxWidth: .infinity)
                .frame(height: wellHeight)
                .clipped()
        }
        .background(DarkPanel.bg)
        .frame(height: nav.isTerminalDrawerOpen ? totalHeight : 0, alignment: .top)
        .clipped()
        // Laid over the top edge rather than stacked in the VStack: the grab
        // band must not add height of its own, or opening the drawer would
        // move the content above it by the size of an invisible view.
        .overlay(alignment: .top) {
            if nav.isTerminalDrawerOpen { resizeHandle }
        }
        .allowsHitTesting(nav.isTerminalDrawerOpen)
        .onAppear {
            if nav.isTerminalDrawerOpen { ensureSessionSoon() }
        }
        .onChange(of: nav.isTerminalDrawerOpen) { _, open in
            if open { ensureSessionSoon() }
        }
    }

    // MARK: DrawerHandle

    /// Drag the top edge to resize. The drawer grows upward, so dragging up
    /// must make it taller — hence `startY - location.y`, in global space so
    /// the reading does not shift as the view resizes under the cursor.
    private var resizeHandle: some View {
        Color.clear
            .frame(height: Self.handleHeight)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != hoveringHandle else { return }
                hoveringHandle = inside
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        let start: CGFloat
                        if let dragStartHeight {
                            start = dragStartHeight
                        } else {
                            start = wellHeight
                            dragStartHeight = start
                        }
                        let dy = value.startLocation.y - value.location.y
                        let next = (start + dy).rounded()
                        storedWellHeight = Double(min(maxWellHeight, max(Self.minWellHeight, next)))
                    }
                    .onEnded { _ in dragStartHeight = nil }
            )
            .accessibilityLabel("Resize terminal")
            .accessibilityHint("Drag up or down to change the terminal height")
    }

    // MARK: DrawerStrip

    private var strip: some View {
        Button {
            withAnimation(Self.slideSpring) {
                nav.isTerminalDrawerOpen = false
            }
        } label: {
            HStack(spacing: 10) {
                PhosphorDot(color: statusColor, size: 6)

                Text("Terminal")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DarkPanel.ink)

                HStack(spacing: 6) {
                    Text(shellName)
                    Text("·").foregroundStyle(DarkPanel.inkSubtle)
                    Text(tab.cwd)
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(DarkPanel.inkMuted)
                .lineLimit(1)
                .truncationMode(.middle)

                Spacer(minLength: 8)

                Text(statusWord)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(statusColor)

                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DarkPanel.inkMuted)
            }
            .padding(.horizontal, 14)
            .frame(height: Self.stripHeight)
            .frame(maxWidth: .infinity)
            .background(DarkPanel.stripTop)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Hide terminal (⌃`)")
        .accessibilityLabel("Hide terminal")
    }

    // MARK: DrawerWell

    @ViewBuilder
    private var well: some View {
        if let session = sessionState.session {
            ManagedAgentTerminalView(
                session: session,
                isReady: $terminalReady,
                isActive: nav.isTerminalDrawerOpen,
                appearance: settingsManager.consoleTerminalAppearance(isDark: colorScheme == .dark),
                backgroundColor: resolvedTheme.backgroundColor,
                foregroundColor: resolvedTheme.foregroundColor
            )
            .id(session.id)
            .overlay {
                if isSessionOver {
                    relaunchOverlay
                }
            }
        } else {
            VStack(spacing: 10) {
                if let error = sessionState.launchError {
                    Text(error)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(DarkPanel.inkMuted)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                    relaunchButton(label: "retry")
                } else {
                    // The shell auto-launches just after the slide settles.
                    Text("Booting shell")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(DarkPanel.inkSubtle)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 24)
            .background(DarkPanel.bgDeep)
        }
    }

    private var relaunchOverlay: some View {
        VStack(spacing: 10) {
            Text(statusWord)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(DarkPanel.inkMuted)
            relaunchButton(label: "restart")
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(DarkPanel.bgDeep.opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(DarkPanel.Edge.normal, lineWidth: 1)
        )
    }

    private func relaunchButton(label: String) -> some View {
        Button {
            relaunch()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 9, weight: .medium))
                Text(label)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
            }
            .foregroundStyle(DarkPanel.trace)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(DarkPanel.traceFaint))
            .overlay(Capsule().stroke(DarkPanel.Edge.normal, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Session

    private var isSessionOver: Bool {
        switch sessionState.session?.status {
        case .exited, .failed: return true
        default: return false
        }
    }

    private var statusColor: Color {
        switch sessionState.session?.status {
        case .running: return DarkPanel.trace
        case .launching: return Accent.solid
        case .failed: return SemanticColor.error
        case .exited: return DarkPanel.inkSubtle
        case .none: return sessionState.launchError == nil ? Accent.solid : SemanticColor.error
        }
    }

    private var statusWord: String {
        switch sessionState.session?.status {
        case .running: return "LIVE"
        case .launching: return "BOOT"
        case .failed: return "FAILED"
        case .exited: return "EXITED"
        case .none: return sessionState.launchError == nil ? "BOOT" : "FAILED"
        }
    }

    private var resolvedTheme: ConsoleTerminalThemeOption {
        settingsManager.resolvedConsoleTerminalTheme(isDark: colorScheme == .dark)
    }

    private var shellName: String {
        let program = tab.shell?.program ?? "shell"
        return (program as NSString).lastPathComponent
    }

    /// Launch the shell just after the slide settles so the Ghostty surface
    /// doesn't mount — and hitch — mid-animation. Later opens find the
    /// session already live; the surface stays mounted while hidden.
    private func ensureSessionSoon() {
        guard sessionState.session == nil, sessionState.launchError == nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(340))
            guard nav.isTerminalDrawerOpen else { return }
            ensureSession()
        }
    }

    private func ensureSession() {
        guard sessionState.session == nil, sessionState.launchError == nil else { return }
        pool.launch(tab: tab, registry: TabDefinitionRegistry.shared)
    }

    private func relaunch() {
        terminalReady = false
        pool.restart(tab: tab, registry: TabDefinitionRegistry.shared)
    }
}
