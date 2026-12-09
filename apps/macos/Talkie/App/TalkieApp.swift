//
//  TalkieApp.swift
//  Talkie macOS
//
//  Created by Claude Code on 2025-11-23.
//

import SwiftUI
import AppKit
import CoreData
import OSLog
import TalkieKit

private let startupLogger = Log(.system)
private let startupSignposter = OSSignposter(subsystem: "to.talkie.app.performance", category: "Startup")

// NOTE: Interstitial launch detection moved to main.swift
// Full mode (this file) only runs when NOT launched via interstitial URL
// Lite mode (InterstitialOnlyApp.swift) handles interstitial launches

// Track app startup time with signposts for Instruments
@MainActor
private enum StartupTimer {
    static let appStart = CFAbsoluteTimeGetCurrent()
    static var bodyAccessed = false
    static var persistenceState: OSSignpostIntervalState?

    static func logMilestone(_ name: String) {
        let elapsed = (CFAbsoluteTimeGetCurrent() - appStart) * 1000
        startupLogger.info("⏱️ \(name): \(String(format: "%.0f", elapsed))ms")
    }
}

// Force profiler to initialize early (captures process start time)
private let _profilerInit: Void = { _ = StartupProfiler.shared }()

// NOTE: @main removed - entry point is now main.swift
// This allows routing to InterstitialOnlyApp for fast interstitial launches
struct TalkieApp: App {
    // Ensure early theme init runs before anything else

    // Wire up AppDelegate for push notification handling
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    // CoreData is now a sync-layer-only concern - initialized in background by StartupCoordinator

    init() {
        StartupProfiler.shared.markEarly("app.init.start")
        _ = SettingsManager.shared
        _ = ContextRuleStore.shared
        // Kick off DB init immediately - don't wait for view to appear
        Task {
            StartupProfiler.shared.mark("db.grdb.start")
            _ = await StartupCoordinator.shared.initializeDatabase()
            StartupProfiler.shared.mark("db.grdb.ready")
        }

        StartupProfiler.shared.markEarly("app.init.end")
    }

    var body: some Scene {
        // Log time to first body access (once)
        if !StartupTimer.bodyAccessed {
            StartupTimer.bodyAccessed = true
            StartupProfiler.shared.markEarly("app.body.firstAccess")
        }

        return WindowGroup(id: "main") {
            TalkieRootWindow()
        }
        .handlesExternalEvents(matching: [])  // IMPORTANT: Empty set = never create new window for URLs
        .windowStyle(.hiddenTitleBar)
        .commands {
            TalkieCommands()
        }
    }

}

private struct TalkieRootWindow: View {
    @State private var navigationState = NavigationState()
    @State private var trafficLightTrailingEdge = Spacing.xxl * 2
    @State private var settings = SettingsManager.shared
    @State private var bridgeManager = BridgeManager.shared

    var body: some View {
        @Bindable var presentation = navigationState.presentation

        return rootContent
            // NOTE: URL handling is done via Apple Events in AppDelegate.handleGetURLEvent
            // Do NOT add .onOpenURL here - it causes SwiftUI to spawn new windows
            // DB init now starts in TalkieApp.init() for faster startup
            .sheet(isPresented: Binding(
                get: { OnboardingManager.shared.shouldShowOnboarding },
                set: { OnboardingManager.shared.shouldShowOnboarding = $0 }
            )) {
                Group {
                    if UserDefaults.standard.bool(forKey: "useScopeOnboarding") {
                        OnboardingFlowView(onFinish: {
                            OnboardingManager.shared.hasCompletedOnboarding = true
                        })
                        .frame(minWidth: 880, minHeight: 600)
                    } else {
                        OnboardingView()
                    }
                }
                .environment(SettingsManager.shared)
                .environment(AgentSettings.shared)
            }
            // Keyboard shortcuts help
            .sheet(isPresented: $presentation.isKeyboardHelpPresented) {
                KeyboardShortcutsHelpView()
            }
            // Command palette overlay
            .overlay {
                CommandPaletteOverlay(isPresented: $presentation.isCommandPalettePresented)
            }
            // App-wide image lightbox (.expandable adopters)
            .overlay { LightboxHost() }
            // App-wide user-action snackbar (delete+undo, save errors).
            // Distinct from ExtensionToastOverlay which is for milestones.
            .overlay(alignment: .bottomLeading) { ToastHost() }
            // Report sheet overlay
            .overlay {
                ReportSheetOverlay(isPresented: $presentation.isReportSheetPresented)
            }
            // Extension toasts (milestones, celebrations)
            .overlay {
                if settings.extensionsFrameworkEnabled {
                    ExtensionToastOverlay()
                }
            }
            // Voice command overlay
            .overlay {
                if presentation.isVoiceCommandPresented {
                    VoiceCommandOverlay()
                }
            }
            // Remote client pairing approval
            .overlay(alignment: .top) {
                BridgePairingApprovalPrompt(bridgeManager: bridgeManager)
            }
            // Non-modal shortcut hints (⌘⇧? / ⌃⇧?)
            .overlay(alignment: .topTrailing) {
                if presentation.areInlineKeyboardHintsPresented {
                    KeyboardHintOverlay {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                            presentation.areInlineKeyboardHintsPresented = false
                        }
                    }
                    .padding(Spacing.lg)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.82), value: presentation.areInlineKeyboardHintsPresented)
            // Listen for command palette trigger from anywhere
            .onReceive(NotificationCenter.default.publisher(for: .showCommandPalette)) { _ in
                guard NavigationState.active === navigationState else { return }
                presentation.isCommandPalettePresented = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleCommandPalette)) { _ in
                guard NavigationState.active === navigationState else { return }
                presentation.isCommandPalettePresented.toggle()
            }
            .onReceive(NotificationCenter.default.publisher(for: .showKeyboardHelp)) { _ in
                guard NavigationState.active === navigationState else { return }
                presentation.isKeyboardHelpPresented = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .showVoiceCommand)) { _ in
                guard NavigationState.active === navigationState else { return }
                presentation.isVoiceCommandPresented = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleKeyboardHintOverlay)) { _ in
                guard NavigationState.active === navigationState else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                    presentation.areInlineKeyboardHintsPresented.toggle()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .showReportSheet)) { _ in
                guard NavigationState.active === navigationState else { return }
                presentation.isReportSheetPresented = true
            }
            .withNavigationState(navigationState)
            // NOTE: Interstitial cold launch handling moved to main.swift
            // In full mode (this file), we always show the main window normally
    }

    /// Read in body so Observation re-evaluates when the overlay changes.
    private var windowIsTransparent: Bool {
        ThemeOverlay.effectiveWindowOpacity(ThemeOverlayStore.shared.overlay) < 1
    }

    private var rootContent: some View {
        // Show UI immediately - GRDB is source of truth
        ExternalThemeReloadHost {
            rootNavigation
        }
    }

    private var rootNavigation: some View {
        AppNavigation()
            .environment(\.talkieTrafficLightTrailingEdge, trafficLightTrailingEdge)
            .environment(SettingsManager.shared)
            .environment(EngineClient.shared)
            .environment(AgentSettings.shared)
            .environment(SystemEventManager.shared)
            .environment(RelativeTimeTicker.shared)
            .frame(minWidth: 900, minHeight: 600)
            .tint(SettingsManager.shared.accentColor.color)
            .refreshThemeOnAppearanceChange()
            // Sits under every page plane. Only paints when the window is
            // see-through; a solid window never pays for the material.
            .background { WindowSurfaceBackdrop() }
            .background {
                NavigationWindowActivationView(
                    navigationState: navigationState,
                    trafficLightTrailingEdge: $trafficLightTrailingEdge,
                    isTransparent: windowIsTransparent
                )
                    .frame(width: 0, height: 0)
            }
            .onAppear {
                Task { @MainActor in
                    NavigationState.activate(navigationState, reason: "root-appear")
                }
            }
    }
}

private struct TalkieCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // Replace the default New file group with a single "New Window"
        // item. SwiftUI's WindowGroup already lets us spawn additional
        // instances. Windows share app data/services, but each root window
        // owns its own NavigationState so sidebar routing and back stacks do
        // not mirror each other.
        CommandGroup(replacing: .newItem) {
            Button("New Window") {
                openWindow(id: "main")
            }
            .keyboardShortcut("n", modifiers: .command)
        }

        // Add sidebar toggle to View menu
        CommandGroup(after: .sidebar) {
            Button("Toggle Sidebar") {
                NotificationCenter.default.post(name: .toggleAppSidebar, object: nil)
            }
            .keyboardShortcut("s", modifiers: [.command, .control])

            Button("Focus Mode") {
                NotificationCenter.default.post(name: .toggleComposeFocusMode, object: nil)
            }
            .keyboardShortcut("f", modifiers: [.command, .option])

            Button("Dictate") {
                NotificationCenter.default.post(name: .composeDictate, object: nil)
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])

            // The dictation shortcut plus Option: always an edit, to the
            // selection or else the whole document.
            Button("Quick Edit") {
                NotificationCenter.default.post(name: .composeSpeakEdit, object: nil)
            }
            .keyboardShortcut("d", modifiers: [.command, .shift, .option])

            Divider()

            Button("Command Palette") {
                NotificationCenter.default.post(name: .toggleCommandPalette, object: nil)
            }
            .keyboardShortcut("k", modifiers: .command)  // Cmd+K (standard)

            Button("Voice Command") {
                NotificationCenter.default.post(name: .showVoiceCommand, object: nil)
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])  // Cmd+Shift+V
        }

        // App menu, under About: names the pending update when the feed has
        // one, otherwise checks on demand and shows the result in About.
        CommandGroup(after: .appInfo) {
            if let update = UpdateChecker.shared.availableUpdate {
                Button("Update to Talkie \(update.version)…") {
                    NavigationState.shared.navigateToSettings(.about)
                    UpdateChecker.shared.downloadUpdate()
                }
            } else {
                Button("Check for Updates…") {
                    NavigationState.shared.navigateToSettings(.about)
                    Task { await UpdateChecker.shared.check() }
                }
                .disabled(UpdateChecker.shared.isChecking)
            }
        }

        // Replace default Settings menu item with inline navigation
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                NavigationState.shared.navigate(to: .settings)
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        // Find — routes to the library search field. ⌘F was advertised
        // in onboarding ("Use ⌘F to search across all your transcriptions")
        // but never bound; this is the binding catching up to the promise.
        // Added after `.pasteboard` so cut/copy/paste stay untouched.
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find…") {
                NavigationState.shared.navigate(to: .recordings)
                NotificationCenter.default.post(name: .focusLibrarySearch, object: nil)
            }
            .keyboardShortcut("f", modifiers: .command)
        }

        // Help menu additions
        CommandGroup(after: .help) {
            Button("Send Feedback…") {
                NotificationCenter.default.post(name: .showReportSheet, object: nil)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])  // Cmd+Shift+F

            Button("Keyboard Shortcuts") {
                NotificationCenter.default.post(name: .showKeyboardHelp, object: nil)
            }
            .keyboardShortcut("/", modifiers: .shift)  // ? key

            Button("Shortcut Hints") {
                NotificationCenter.default.post(name: .toggleKeyboardHintOverlay, object: nil)
            }
            .keyboardShortcut("/", modifiers: [.command, .shift])

            Button("Recently Deleted") {
                NavigationState.shared.navigate(to: .recentlyDeleted)
            }
            .keyboardShortcut(.delete, modifiers: [.command, .shift])

            #if DEBUG
            Divider()

            Button("Settings Inspector…") {
                showSettingsInspector()
            }
            .keyboardShortcut("l", modifiers: [.command, .option])
            #endif
        }
    }
}

@MainActor
private struct TalkieTrafficLightTrailingEdgeKey: EnvironmentKey {
    // Initial layout only; the hosting window replaces this with native bounds.
    static let defaultValue: CGFloat = Spacing.xxl * 2
}

extension EnvironmentValues {
    var talkieTrafficLightTrailingEdge: CGFloat {
        get { self[TalkieTrafficLightTrailingEdgeKey.self] }
        set { self[TalkieTrafficLightTrailingEdgeKey.self] = newValue }
    }
}

/// The blurred/tinted desktop behind a see-through window. Blur, material,
/// and tint come straight from the overlay store; the theme's page planes
/// above it carry the window opacity.
private struct WindowSurfaceBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let overlay = ThemeOverlayStore.shared.overlay
        let window = overlay?.window
        ZStack {
            if !reduceTransparency, let window, ThemeOverlay.effectiveWindowOpacity(overlay) < 1 {
                if window.resolvedBlur > 0 {
                    BehindWindowMaterial(material: window.resolvedMaterial)
                        .opacity(window.resolvedBlur)
                }
                if let tint = window.resolvedTint, window.resolvedTintOpacity > 0 {
                    tint.opacity(window.resolvedTintOpacity)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

private struct NavigationWindowActivationView: NSViewRepresentable {
    let navigationState: NavigationState
    @Binding var trafficLightTrailingEdge: CGFloat
    /// Clears the NSWindow's own background so page planes below 100% show the desktop.
    var isTransparent: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.isTransparent = isTransparent
        context.coordinator.attachWhenReady(from: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.navigationState = navigationState
        context.coordinator.trafficLightTrailingEdge = $trafficLightTrailingEdge
        context.coordinator.isTransparent = isTransparent
        context.coordinator.attachWhenReady(from: nsView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(navigationState: navigationState, trafficLightTrailingEdge: $trafficLightTrailingEdge)
    }

    @MainActor
    final class Coordinator {
        var navigationState: NavigationState
        var trafficLightTrailingEdge: Binding<CGFloat>
        var isTransparent = false {
            didSet { if isTransparent != oldValue { applyTransparency() } }
        }
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(navigationState: NavigationState, trafficLightTrailingEdge: Binding<CGFloat>) {
            self.navigationState = navigationState
            self.trafficLightTrailingEdge = trafficLightTrailingEdge
        }

        deinit {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func attachWhenReady(from view: NSView) {
            guard let window = view.window else {
                Task { @MainActor [weak self, weak view] in
                    guard let self, let view else { return }
                    self.attachWhenReady(from: view)
                }
                return
            }

            guard self.window !== window else {
                updateTrafficLightClearance()
                if window.isKeyWindow || window.isMainWindow {
                    activate(reason: "window-update")
                }
                return
            }

            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
            self.window = window

            // Main-window chrome is a SwiftUI overlay. Native traffic lights,
            // window movement and sheet toolbars retain their AppKit ownership.
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            // Only the chrome's explicit WindowDragGesture may move the
            // window. Background dragging also claims clear resize handles,
            // moving their global coordinate space during an active resize.
            window.isMovableByWindowBackground = false
            // An empty unified toolbar only sizes the titlebar: it centres
            // the traffic lights on the row the page header occupies, so the
            // header shares the titlebar instead of sitting below it.
            if window.toolbar == nil {
                let toolbar = NSToolbar(identifier: "TalkieMainTitlebar")
                toolbar.showsBaselineSeparator = false
                window.toolbar = toolbar
            }
            window.toolbarStyle = .unified
            window.titleVisibility = .hidden
            applyTransparency()
            updateTrafficLightClearance()

            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                // Commands can follow makeKeyAndOrderFront immediately.
                // Update the route before returning from this main-queue notification.
                MainActor.assumeIsolated {
                    self?.activate(reason: "window-key")
                }
            })

            observers.append(center.addObserver(
                forName: NSWindow.didBecomeMainNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.activate(reason: "window-main")
                }
            })

            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.updateTrafficLightClearance() }
                })
            }

            if window.isKeyWindow || window.isMainWindow {
                activate(reason: "window-attached")
            }
        }

        /// A see-through window is non-opaque with a clear AppKit background;
        /// SwiftUI's page planes then decide what shows through. Solid
        /// windows get the stock background back so nothing bleeds.
        private func applyTransparency() {
            guard let window else { return }
            let wantsOpaque = !isTransparent
            guard window.isOpaque != wantsOpaque || (isTransparent && window.backgroundColor != .clear) else { return }
            window.isOpaque = wantsOpaque
            window.backgroundColor = isTransparent ? .clear : .windowBackgroundColor
            window.invalidateShadow()
        }

        private func updateTrafficLightClearance() {
            guard let window, let contentView = window.contentView else { return }
            let trailingEdge: CGFloat
            if window.styleMask.contains(.fullScreen) {
                trailingEdge = 0
            } else {
                trailingEdge = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                    .compactMap { window.standardWindowButton($0) }
                    .map { $0.convert($0.bounds, to: contentView).maxX }
                    .max() ?? 0
            }
            guard trafficLightTrailingEdge.wrappedValue != trailingEdge else { return }
            Task { @MainActor [weak self] in
                self?.trafficLightTrailingEdge.wrappedValue = trailingEdge
            }
        }

        private func activate(reason: String) {
            NavigationState.activate(navigationState, reason: reason)
        }
    }
}

private struct BridgePairingApprovalPrompt: View {
    let bridgeManager: BridgeManager

    var body: some View {
        Group {
            if !bridgeManager.pendingPairings.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(bridgeManager.pendingPairings.prefix(2))) { pairing in
                        pairingCard(pairing)
                    }

                    if bridgeManager.pendingPairings.count > 2 {
                        Button {
                            NavigationState.shared.navigateToSettings(.helpers)
                        } label: {
                            Text("+\(bridgeManager.pendingPairings.count - 2) more in Connections")
                                .font(Theme.current.fontXSMedium)
                                .foregroundStyle(Theme.current.foregroundSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 640)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, 18)
        .padding(.horizontal, 18)
        .animation(
            .spring(response: 0.35, dampingFraction: 0.82),
            value: bridgeManager.pendingPairings.map(\.deviceId)
        )
    }

    private func pairingCard(_ pairing: BridgeManager.PendingPairing) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.current.accent)
                .frame(width: 40, height: 40)
                .background(Theme.current.accent.opacity(0.1))
                .clipShape(.rect(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 3) {
                Text("Pair \(pairing.name)?")
                    .font(Theme.current.fontSMMedium)
                    .foregroundStyle(Theme.current.foreground)

                Text(detailLine(for: pairing))
                    .font(Theme.current.fontXS)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 16)

            Button("Decline", role: .cancel) {
                Task { await bridgeManager.rejectPairing(pairing.deviceId) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Approve") {
                Task { await bridgeManager.approvePairing(pairing.deviceId) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(Theme.current.accent)

            Button {
                NavigationState.shared.navigateToSettings(.helpers)
            } label: {
                Image(systemName: "arrow.right")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Open Connections")
        }
        .padding(14)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Theme.current.border, lineWidth: 1)
        }
        .shadow(color: Theme.current.background.opacity(0.32), radius: 20, y: 10)
    }

    private func detailLine(for pairing: BridgeManager.PendingPairing) -> String {
        var parts: [String] = []
        if bridgeManager.pairedDevices.contains(where: { $0.id == pairing.deviceId }) {
            parts.append("Already paired. This request refreshes Mac Bridge access.")
        } else {
            parts.append("New device asking for Mac Bridge on this Mac.")
        }
        if let date = TalkieDate.fromISO8601(pairing.requestedAt) {
            parts.append("Requested \(TalkieDate.relativeCompact(date)).")
        }
        return parts.joined(separator: " ")
    }
}
