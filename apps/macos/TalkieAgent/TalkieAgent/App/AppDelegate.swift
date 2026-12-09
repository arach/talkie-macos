import Cocoa
import AVFoundation
import SwiftUI
import TalkieKit
import Carbon.HIToolbox
import Combine
import ScreenCaptureKit
import UniformTypeIdentifiers
import UserNotifications

private let log = Log(.system)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, NSPopoverDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    private(set) static weak var current: AppDelegate?

    private var statusItem: NSStatusItem!
    private var agentStatusMenu: NSMenu?
    private var agentMenuPopover: NSPopover?
    private var cachedAgentMenuModel: AgentMenuModel?
    private var cachedAgentMenuActions: AgentMenuActions?
    private var agentMenuPrewarmTask: Task<Void, Never>?
    private var agentMenuRefreshTask: Task<Void, Never>?
    private var modelPreloadTask: Task<Void, Never>?
    private var agentController: AgentController!
    private let speechPlaybackController = SelectionSpeechPlaybackController.shared
    private let selectionFeedbackController = SelectionFeedbackOverlayController.shared

    // Hotkey signatures derived from TalkieEnvironment (see TalkieEnvironment.swift for philosophy)
    private static var sig: String { TalkieEnvironment.current.hotkeySignaturePrefix }
    private static let markupEmergencyDismissNotification = Notification.Name("to.talkie.shared.markupEmergencyDismiss")

    private let hotKeyManager = HotKeyManager(signature: "\(sig)IV", hotkeyID: 1)  // Toggle mode
    private let pttHotKeyManager = HotKeyManager(signature: "\(sig)PT", hotkeyID: 3)  // Push-to-talk
    private let queuePickerHotKeyManager = HotKeyManager(signature: "\(sig)QP", hotkeyID: 2)  // Queue picker
    private let composeHotKeyManager = HotKeyManager(signature: "\(sig)CO", hotkeyID: 7)  // Compose with selection
    private let speakSelectionHotKeyManager = HotKeyManager(signature: "\(sig)SP", hotkeyID: 14)  // Speak selected text
    private let screenshotHotKeyManager = HotKeyManager(signature: "\(sig)SS", hotkeyID: 8)  // Screenshot during recording
    private let markupScreenshotHotKeyManager = HotKeyManager(signature: "\(sig)SM", hotkeyID: 21)  // Screenshot with markup destination

    // Direct screenshot shortcuts. Defaults intentionally avoid macOS screenshot shortcuts.
    private let ssFullscreenHotKey = HotKeyManager(signature: "\(sig)S3", hotkeyID: 9)
    private let ssRegionHotKey     = HotKeyManager(signature: "\(sig)S4", hotkeyID: 10)
    private let ssBufferHotKey     = HotKeyManager(signature: "\(sig)S5", hotkeyID: 11)
    private let ssShelfHotKey      = HotKeyManager(signature: "\(sig)ST", hotkeyID: 17)
    private let screenRecordHotKeyManager = HotKeyManager(signature: "\(sig)SR", hotkeyID: 13)  // Screen recording chord
    private let desktopMagnifierHotKey = HotKeyManager(signature: "\(sig)DM", hotkeyID: 20)  // Freeze a region into a desktop magnifier
    private let markupEmergencyHotKey = HotKeyManager(signature: "\(sig)MX", hotkeyID: 22)  // Force-dismiss capture markup
    private let captureTargetLockHotKey = HotKeyManager(signature: "\(sig)TP", hotkeyID: 16)  // Pin current prompt
    private let captureTargetJumpHotKey = HotKeyManager(signature: "\(sig)TJ", hotkeyID: 23)  // Jump to pinned prompt

    private struct AgentMenuInputState {
        var name: String
        var ready: Bool
        var systemDefault: Bool
        var devices: [AgentMenuInputDevice]
    }

    private struct AgentMenuDeferredData: Sendable {
        var failedQueueCount: Int
        var recentItems: [AgentMenuRecentItem]
    }
    private let pasteChordHotKeyManager = HotKeyManager(signature: "\(sig)PV", hotkeyID: 15)  // Quick Paste chord
    private let agentVoiceHotKeyManager = HotKeyManager(signature: "\(sig)WT", hotkeyID: 17)  // Hyper+T agent voice panel (TLK-020)
    private let captureHotPathLoggingEnabled = ProcessInfo.processInfo.environment["CAPTURE_PERF"] == "1"
    /// Bare-modifier bindings (push-to-talk on right ⌥, double-tap gestures).
    /// Carbon cannot register a single modifier key.
    private let modifierGestureMonitor = ModifierGestureMonitor.shared

    #if DEBUG
    private let debugPasteHotKeyManager = HotKeyManager(signature: "\(sig)DP", hotkeyID: 5)  // Debug paste test
    #endif

    /// One registered binding — Carbon hotkey or modifier gesture — with the
    /// state the Shortcuts page and the XPC diagnostics render.
    struct HotkeyRegistration {
        let actionID: String
        let label: String
        let isRegistered: Bool
        let lastStatus: OSStatus?
        let keyCode: UInt32?
        let modifiers: UInt32?
        let signature: String
        let hotkeyID: UInt32

        @MainActor
        init(action: AgentHotkeyAction, manager: HotKeyManager) {
            let config = action.currentConfig
            self.actionID = action.id
            self.label = action.label
            self.isRegistered = manager.isRegistered
            self.lastStatus = manager.lastRegistrationStatus
            self.keyCode = manager.registeredKeyCode ?? config.keyCode
            self.modifiers = manager.registeredModifiers ?? config.modifiers
            self.signature = manager.signature
            self.hotkeyID = manager.hotkeyID
        }

        /// Gesture bindings have no Carbon registration, so they carry the
        /// config's own values and report the monitor's state instead.
        @MainActor
        init(action: AgentHotkeyAction, isRegistered: Bool) {
            let config = action.currentConfig
            self.actionID = action.id
            self.label = action.label
            self.isRegistered = isRegistered
            self.lastStatus = nil
            self.keyCode = config.keyCode
            self.modifiers = config.modifiers
            self.signature = "GEST"
            self.hotkeyID = 0
        }
    }

    /// Every hotkey registration, exposed for the settings dots and XPC diagnostics.
    static var hotkeyRegistrations: [HotkeyRegistration] = []

    private var cancellables = Set<AnyCancellable>()
    private var meetingPowerObservers: [NSObjectProtocol] = []
    private var lastHotkey: HotkeyConfig?
    private var lastPTTHotkey: HotkeyConfig?
    private var lastPTTEnabled: Bool?
    private var lastSelectionQuickHotkey: HotkeyConfig?
    private var lastExternalSelectionSourceApp: NSRunningApplication?
    private var lastAgentMenuSourceApplication: NSRunningApplication?
    private var lockCaptureTargetMenuItem: NSMenuItem?
    private var jumpToCaptureTargetMenuItem: NSMenuItem?
    private var clearCaptureTargetMenuItem: NSMenuItem?
    private var isAgentCaptureChordActive = false
    private var isAgentDirectScreenshotCaptureActive = false
    private var isAgentPasteChordActive = false
    private var agentPasteChordSuppressesShortcutTriggersUntil: Date = .distantPast
    private var fileDragPanel: FileDragPanel?
    private var lastAgentDirectScreenshotMode: String?
    private var lastAgentDirectScreenshotAt: Date = .distantPast

    // Lazy UI controllers - initialized during boot sequence
    private var overlayController: RecordingOverlayController { RecordingOverlayController.shared }
    private var floatingPill: FloatingPillController { FloatingPillController.shared }
    private var notchOverlay: NotchOverlayController { NotchOverlayController.shared }

    // Settings window (consolidated - includes permissions tab)
    private var settingsWindow: NSWindow?

    // Event monitors (stored to allow cleanup if needed)
    private var controlKeyMonitor: Any?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Menu bar app - keep running when windows are closed
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AgentHomeController.shared.show()
        return true
    }

    /// Keep the process that owns the launchd MachService alive.
    ///
    /// Talkie talks to Agent through the launchd-registered MachService. A
    /// LaunchServices-opened Agent can show UI, but it cannot satisfy that
    /// launchd endpoint. When both exist, prefer the launchd process so XPC
    /// calls like ping/transcribe have a live receiver.
    private func claimLaunchOwnership() -> Bool {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let myBundleID = Bundle.main.bundleIdentifier ?? ""
        let expectedLaunchLabel = TalkieHelper.agent.launchdLabel(for: TalkieEnvironment.current)
        let xpcServiceName = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"]
        let isLaunchAgentOwned = xpcServiceName == expectedLaunchLabel
        let standaloneRequested = ProcessInfo.processInfo.environment["TALKIE_AGENT_ALLOW_STANDALONE"] == "1"
        let stableAgentURL: URL
        if TalkieEnvironment.isDemoBundleIdentifier(myBundleID) {
            stableAgentURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/dev/TalkieDemoIsolated/TalkieAgent.app", isDirectory: true)
                .standardizedFileURL
                .resolvingSymlinksInPath()
        } else {
            stableAgentURL = TalkieHelper.agent
                .userInstalledAppURL(for: TalkieEnvironment.current)
                .standardizedFileURL
                .resolvingSymlinksInPath()
        }
        let currentAgentURL = Bundle.main.bundleURL
            .standardizedFileURL
            .resolvingSymlinksInPath()

        // Screen Recording and Accessibility grants follow the executable's
        // code requirement, not the display name shown in System Settings.
        // Never let an ad-hoc DerivedData or temporary copy take over the
        // global hotkey: doing so produces a second TCC identity and makes an
        // already-enabled TalkieAgent appear to need approval again.
        if standaloneRequested && currentAgentURL != stableAgentURL {
            AgentConsole.critical(
                "[TalkieAgent] Refusing standalone Agent outside stable install; current=%@ expected=%@",
                currentAgentURL.path,
                stableAgentURL.path
            )
            NSApplication.shared.terminate(nil)
            return false
        }
        let allowStandalone = standaloneRequested

        let others = NSRunningApplication.runningApplications(withBundleIdentifier: myBundleID)
            .filter { $0.processIdentifier != myPID }
        let terminated = others.filter { $0.isTerminated }
        let alive = others.filter { !$0.isTerminated }

        if isLaunchAgentOwned {
            if !alive.isEmpty {
                terminateDuplicateInstances(alive, reason: "LaunchAgent instance is taking over XPC")
            }

            if !terminated.isEmpty {
                let zombiePIDs = terminated.map { String($0.processIdentifier) }.joined(separator: ", ")
                AgentConsole.critical("[TalkieAgent] Found zombie instances (PID: %@) — taking over as PID %d", zombiePIDs, myPID)
            }

            return true
        }

        if !allowStandalone && launchAgentIsLoaded(label: expectedLaunchLabel, uid: getuid()) {
            AgentConsole.critical(
                "[TalkieAgent] LaunchAgent %@ owns XPC; handing off standalone PID %d",
                expectedLaunchLabel,
                myPID
            )
            _ = kickstartLaunchAgentForHandoff(label: expectedLaunchLabel, uid: getuid())
            NSApplication.shared.terminate(nil)
            return false
        }

        if !alive.isEmpty {
            let alivePIDs = alive.map { String($0.processIdentifier) }.joined(separator: ", ")
            AgentConsole.critical("[TalkieAgent] Another instance already running (PID: %@) — exiting duplicate (PID: %d)", alivePIDs, myPID)
            NSApplication.shared.terminate(nil)
            return false
        }

        if !terminated.isEmpty {
            let zombiePIDs = terminated.map { String($0.processIdentifier) }.joined(separator: ", ")
            AgentConsole.critical("[TalkieAgent] Found zombie instances (PID: %@) — taking over as PID %d", zombiePIDs, myPID)
        }

        return true
    }

    private func terminateDuplicateInstances(_ apps: [NSRunningApplication], reason: String) {
        for app in apps {
            let pid = app.processIdentifier
            AgentConsole.critical("[TalkieAgent] %@ — terminating duplicate PID %d", reason, pid)
            _ = app.terminate()

            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                guard !app.isTerminated else { return }
                AgentConsole.critical("[TalkieAgent] Duplicate PID %d still running — force terminating", pid)
                _ = app.forceTerminate()
            }
        }
    }

    private func kickstartLaunchAgentForHandoff(label: String, uid: uid_t) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "gui/\(uid)/\(label)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            AgentConsole.critical("[TalkieAgent] Failed to hand off to LaunchAgent %@: %@", label, error.localizedDescription)
            return false
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if AgentVoxSpeechVerification.startIfRequested() { return }
        if AgentIntelligenceVerification.startIfRequested() { return }
        #endif
        Self.current = self
        guard claimLaunchOwnership() else { return }

        // Register brand fonts bundled in TalkieKit so JetBrains Mono resolves
        // here (the Agent target doesn't ship fonts of its own).
        TalkieKitFonts.registerBundledFonts()
        // Dock launches get launchd's bare PATH; read the login shell's once.
        ExecutableResolver.warmLoginShellPATH()

        // Configure unified logger first
        TalkieLogger.configure(source: .talkieLive, mirrorToOSLogInDebug: true)

        UNUserNotificationCenter.current().delegate = self
        setupBridgePairingNotificationActions()

        // TLK-039: finalize meeting sessions orphaned by a crash (dead lease).
        if #available(macOS 14.4, *) {
            Task.detached(priority: .background) {
                await MeetingSessionController.shared.recoverOrphanSessions()
            }
            // TLK-039 M4: watch for meetings starting. Publishes candidates on
            // GET /meeting/signals for Talkie to prompt about — it never starts
            // a recording on its own.
            MeetingSignalMonitor.shared.start()
            installMeetingPowerObservers()
        }
        requestNotificationPermissions()

        do {
            try TalkieHelperRuntimeStateStore.writeCurrentProcess(for: .agent)
        } catch {
            log.error("Failed to write helper runtime state: \(error.localizedDescription)")
        }

        // Start XPC listener immediately so Talkie can connect during boot
        TalkieAgentXPCService.shared.startService()

        // Start memory monitoring (logs when crossing thresholds)
        MemoryMonitor.shared.start()

        // Essential sync init (settings needed for appearance)
        BootSequence.shared.initEssentials()
        _ = CloudRecordingManager.shared

        // Start async boot sequence
        Task {
            await BootSequence.shared.execute()
            await self.postBootSetup()
        }

        // Sync setup that can't wait for boot
        setupStatusBar()
        setupMenu()
        scheduleAgentMenuPrewarm()
        configureSelectionFeedback()
        trackSelectionSourceApp()
        // Readout needs to know how recently the clipboard changed, which
        // only works if something was watching before the hotkey fired.
        PasteboardMonitor.shared.start()
    }

    private func setupBridgePairingNotificationActions() {
        UNUserNotificationCenter.current().getNotificationCategories { categories in
            let approve = UNNotificationAction(
                identifier: TalkieAgentServerSupervisor.PairingNotification.approveActionIdentifier,
                title: "Approve",
                options: [.authenticationRequired]
            )
            let reject = UNNotificationAction(
                identifier: TalkieAgentServerSupervisor.PairingNotification.rejectActionIdentifier,
                title: "Reject",
                options: [.authenticationRequired, .destructive]
            )
            let category = UNNotificationCategory(
                identifier: TalkieAgentServerSupervisor.PairingNotification.categoryIdentifier,
                actions: [approve, reject],
                intentIdentifiers: [],
                options: []
            )
            var categories = categories
            categories.update(with: category)
            UNUserNotificationCenter.current().setNotificationCategories(categories)
        }
    }

    private func requestNotificationPermissions() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            Task { @MainActor in
                if let error {
                    log.warning("TalkieAgent notification permission request failed: \(error.localizedDescription)")
                } else if granted {
                    log.info("TalkieAgent notifications authorized")
                } else {
                    log.info("TalkieAgent notifications not authorized")
                }
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        guard content.categoryIdentifier == TalkieAgentServerSupervisor.PairingNotification.categoryIdentifier,
              let deviceID = content.userInfo[TalkieAgentServerSupervisor.PairingNotification.deviceIDUserInfoKey] as? String else {
            completionHandler()
            return
        }

        switch response.actionIdentifier {
        case TalkieAgentServerSupervisor.PairingNotification.approveActionIdentifier:
            Task { @MainActor in
                let approved = await TalkieAgentServerSupervisor.shared.approvePairing(deviceID)
                if approved {
                    center.removeDeliveredNotifications(withIdentifiers: [response.notification.request.identifier])
                } else {
                    AgentHomeController.shared.showBridgeSettings()
                }
                completionHandler()
            }

        case TalkieAgentServerSupervisor.PairingNotification.rejectActionIdentifier:
            Task { @MainActor in
                let rejected = await TalkieAgentServerSupervisor.shared.rejectPairing(deviceID)
                if rejected {
                    center.removeDeliveredNotifications(withIdentifiers: [response.notification.request.identifier])
                } else {
                    AgentHomeController.shared.showBridgeSettings()
                }
                completionHandler()
            }

        case UNNotificationDefaultActionIdentifier:
            AgentHomeController.shared.showBridgeSettings()
            completionHandler()

        default:
            completionHandler()
        }
    }

    /// Setup that runs after boot sequence completes
    private func postBootSetup() async {
        let settings = LiveSettings.shared

        // Pre-flight accessibility check - warm the cache early so we don't pay the cost
        // during recording. This runs once on boot and caches the result.
        let hasAccessibility = PermissionManager.shared.preflightAccessibilityCheck()
        if !hasAccessibility {
            log.warning(
                "Accessibility permission not granted - paste may fail",
                detail: "bundle=\(Bundle.main.bundleIdentifier ?? "unknown"), executable=\(Bundle.main.executableURL?.path ?? "unknown")"
            )
        }

        // Listen for permissions window notification from FloatingPill
        NotificationCenter.default.addObserver(
            forName: .showPermissionsWindow,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.showPermissions()
        }

        // Listen for paste-blocked notification and show toast
        NotificationCenter.default.addObserver(
            forName: .pasteBlockedByPermission,
            object: nil,
            queue: .main
        ) { _ in
            ToastOverlayController.shared.showPermissionBlocked()
        }

        NotificationCenter.default.addObserver(
            forName: .captureTargetJumpRequested,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.jumpToCaptureTarget()
            }
        }

        // Create the pipeline without opening an idle audio graph.
        let audio = AudioCaptureService()
        _ = await audio.warmUp()

        let transcription = EngineTranscriptionService { LiveSettings.shared.selectedModelId }
        let router = TranscriptRouter(mode: settings.routingMode)

        agentController = AgentController(
            audio: audio,
            transcription: transcription,
            router: router
        )

        // Set controller reference in XPC service for remote toggle
        TalkieAgentXPCService.shared.agentController = agentController

        // Setup UI wiring
        setupStateObservation()
        setupHotkeys()
        setupFloatingPill()

        // Bridge messages now routed through Talkie (TalkieServer → XPC)

        // Show floating pill on launch
        floatingPill.show()

        refreshAgentMenuCacheAndPopover(reason: "post-boot")

        log.info("Boot complete — hotkey change observers active")

        // Pre-load the embedded engine after hotkeys/UI are responsive. Model
        // loading can take a while on a clean launch, but shortcuts should not
        // be gated on warmup.
        modelPreloadTask?.cancel()
        modelPreloadTask = Task { @MainActor [weak self] in
            await self?.preloadModel()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        forceDismissCaptureSurfaces(reason: "application termination")
        TalkieEditorSupervisor.shared.stopSync()
        TalkieAgentServerSupervisor.shared.stopSync()
        TalkieHelperRuntimeStateStore.clear(for: .agent)
        TalkieAgentXPCService.shared.stopService()

        // Clean up event monitors
        if let monitor = controlKeyMonitor {
            NSEvent.removeMonitor(monitor)
            controlKeyMonitor = nil
        }
        agentMenuPrewarmTask?.cancel()
        agentMenuRefreshTask?.cancel()
        modelPreloadTask?.cancel()
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        for observer in meetingPowerObservers {
            workspaceNotifications.removeObserver(observer)
        }
        meetingPowerObservers.removeAll()
        AgentCameraBubbleController.shared.teardown()
        ScreenRecordingService.shared.teardown()
    }

    /// The detached recorder owns meeting audio, so power handling is scoped
    /// to that session only. Dictation, ordinary memos, and footage capture
    /// keep their independent lifecycle and are never globally gated here.
    private func installMeetingPowerObservers() {
        guard meetingPowerObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter

        meetingPowerObservers.append(center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { _ in
            if #available(macOS 14.4, *) {
                MeetingSessionController.shared.prepareForPowerTransition(.systemSleep)
            }
        })

        meetingPowerObservers.append(center.addObserver(
            forName: NSWorkspace.willPowerOffNotification,
            object: nil,
            queue: .main
        ) { _ in
            if #available(macOS 14.4, *) {
                MeetingSessionController.shared.prepareForPowerTransition(.powerOff)
            }
        })

        meetingPowerObservers.append(center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            if #available(macOS 14.4, *) {
                let interruptedSessionID = MeetingSessionController.shared.systemDidWake()
                Task.detached(priority: .userInitiated) {
                    await MeetingSessionController.shared.recoverAfterSystemWake(
                        expectedSessionID: interruptedSessionID)
                }
            }
        })
    }

    // MARK: - URL Handling

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            handleURL(url)
        }
    }

    private func handleURL(_ url: URL) {
        // Handle talkieagent:// URLs
        guard url.scheme?.hasPrefix("talkieagent") == true else { return }

        AgentConsole.critical("[TalkieAgent] Received URL: \(url.absoluteString)")

        switch url.host {
        case "home", "agent":
            AgentHomeController.shared.show()
        case "settings":
            AgentHomeController.shared.showSettings()
        case "performance":
            showSettings(tab: .performance)
        case "request-screen-recording":
            AgentHomeController.shared.showSettings()
            Task { @MainActor in
                let granted = await ScreenshotService.shared.requestPermission()
                AgentConsole.critical("[TalkieAgent] Screen Recording URL request result: \(granted)")
                if !granted {
                    AccessibilityInstallAssistant.shared.present(permission: .screenRecording)
                }
            }
        case "toggle":
            toggleListening(interstitial: false)
        case "mic":
            // talkieagent://mic?device=<name|uid>  or  talkieagent://mic?default=1
            // Same path as the bridge route, so Shortcuts "Open URL" can set the mic.
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let device = items.first(where: { $0.name == "device" })?.value
            let useDefault = items.first(where: { $0.name == "default" }).map { item in
                ["1", "true", "yes", ""].contains((item.value ?? "").lowercased())
            } ?? false
            Task { @MainActor in
                do {
                    let payload = try MicSelectionCommand.apply(device: device, useDefault: useDefault)
                    let name = (payload["resolved"] as? [String: Any])?["name"] as? String ?? "unknown"
                    AgentConsole.info("🎤 Mic set via URL: \(name)")
                } catch {
                    AgentConsole.critical("[TalkieAgent] mic URL failed: \(error.localizedDescription)")
                }
            }
        default:
            // Unknown command - show Agent Home settings as fallback.
            AgentHomeController.shared.showSettings()
        }
    }

    // MARK: - Status Bar

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            // Start with Talkie's menu bar glyph.
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            updateMenuBarIcon(isRecording: false)
            updateStatusBarTooltip()
            if #available(macOS 14.4, *) {
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(meetingHUDAppearanceDidChange(_:)),
                    name: .meetingHUDAppearanceDidChange,
                    object: nil
                )
            }

            // Monitor Control key to show environment badge
            controlKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
                self?.updateStatusBarBadge(controlPressed: event.modifierFlags.contains(.control))
                return event
            }
        }
    }

    /// Update menu bar icon based on recording state and mic permission.
    private func updateMenuBarIcon(isRecording: Bool) {
        guard let button = statusItem.button else { return }

        if #available(macOS 14.4, *), MeetingHUDController.shared.isDiscreet {
            applyMeetingDiscreetStatusItem(
                elapsed: MeetingHUDModel.formatElapsed(MeetingHUDController.shared.model.elapsed),
                paused: MeetingHUDController.shared.model.phase == .paused
            )
            return
        }

        let hasMicPermission = PermissionManager.shared.microphoneStatus == .granted
        let image = createMenuBarIcon(isRecording: isRecording, hasMicPermission: hasMicPermission)
        statusItem.length = image.size.width + 6
        button.imagePosition = .imageOnly
        button.title = ""
        button.imageScaling = .scaleNone
        button.image = image

        // Reset any tint - color is handled in the drawing
        button.contentTintColor = nil
    }

    /// Version tag shown in dev-build surfaces (menu header, popover, tooltip)
    /// so co-installed dev and release agents can be told apart: "2.5.41" or
    /// "2.5.41·dev".
    private static var statusItemVersionLabel: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        guard TalkieEnvironment.current == .dev else { return version }
        let suffix = Bundle.main.bundleIdentifier?.split(separator: ".").last.map(String.init) ?? "dev"
        return "\(version)·\(suffix)"
    }

    /// Version + build for the menu header: "2.5.41·dev (1234)".
    private static var statusItemVersionDetail: String {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(statusItemVersionLabel) (\(build))"
    }

    @objc private func meetingHUDAppearanceDidChange(_ notification: Notification) {
        let discreet = notification.userInfo?["discreet"] as? Bool ?? false
        if discreet {
            let elapsed = notification.userInfo?["elapsed"] as? String ?? ""
            let paused = notification.userInfo?["paused"] as? Bool ?? false
            applyMeetingDiscreetStatusItem(elapsed: elapsed, paused: paused)
        } else {
            let isRecording = agentController?.state == .listening
            updateMenuBarIcon(isRecording: isRecording)
        }
    }

    /// Discreet meeting mode: Talkie tile + elapsed. Click restores the HUD.
    private func applyMeetingDiscreetStatusItem(elapsed: String, paused: Bool) {
        guard let button = statusItem.button else { return }
        let image = createMenuBarIcon(isRecording: !paused, hasMicPermission: true)
        button.image = image
        button.imagePosition = .imageLeading
        button.title = elapsed
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        button.contentTintColor = paused
            ? NSColor(srgbRed: 120 / 255, green: 166 / 255, blue: 255 / 255, alpha: 1)
            : NSColor(srgbRed: 255 / 255, green: 59 / 255, blue: 48 / 255, alpha: 1)
        statusItem.length = NSStatusItem.variableLength
    }

    /// Create the status item icon.
    /// - Recording: high-contrast red active capsule.
    /// - Idle, mic denied: high-contrast orange warning capsule.
    /// - Idle, mic granted: Talkie glyph as a native template symbol.
    private func createMenuBarIcon(isRecording: Bool, hasMicPermission: Bool) -> NSImage {
        if isRecording {
            return Self.createActiveTalkieMenuBarIcon(style: .recording)
        }

        if hasMicPermission {
            return Self.createTalkieMenuBarIcon()
        }

        return Self.createActiveTalkieMenuBarIcon(style: .microphoneWarning)
    }

    private enum TalkieMenuBarIconStyle {
        case recording
        case microphoneWarning
    }

    /// Status dot drawn on the menu-bar tile.
    private enum TalkieMenuBarDot {
        case none
        case recording
        case microphoneWarning

        var color: NSColor? {
            switch self {
            case .none: return nil
            case .recording: return NSColor(calibratedRed: 0.93, green: 0.21, blue: 0.16, alpha: 1.0)
            case .microphoneWarning: return NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.16, alpha: 1.0)
            }
        }
    }

    // The menu-bar mark is a fixed white tile with a black "T". State is shown by
    // a small corner dot (red = recording, amber = mic blocked) rather than by
    // recoloring the whole mark, so the icon never jumps shape or width.
    private static let talkieMenuBarTileSize = NSSize(width: 21, height: 18)

    private static func createTalkieMenuBarIcon() -> NSImage {
        makeTalkieTileIcon(dot: .none)
    }

    private static func createActiveTalkieMenuBarIcon(style: TalkieMenuBarIconStyle) -> NSImage {
        switch style {
        case .recording: return makeTalkieTileIcon(dot: .recording)
        case .microphoneWarning: return makeTalkieTileIcon(dot: .microphoneWarning)
        }
    }

    private static func makeTalkieTileIcon(dot: TalkieMenuBarDot) -> NSImage {
        let image = NSImage(size: Self.talkieMenuBarTileSize, flipped: false) { rect in
            // White rounded tile.
            let tile = NSRect(x: rect.minX + 1.0, y: rect.minY + 1.5, width: 17, height: 15)
            let tilePath = NSBezierPath(roundedRect: tile, xRadius: 4.5, yRadius: 4.5)
            NSColor.white.withAlphaComponent(0.97).setFill()
            tilePath.fill()
            NSColor.black.withAlphaComponent(0.14).setStroke()
            tilePath.lineWidth = 0.75
            tilePath.stroke()

            // Black "T" centered in the tile.
            Self.drawTalkieT(in: tile.insetBy(dx: 4.6, dy: 3.0), color: .black)

            // Corner status dot, ringed so it reads against tile and menu bar alike.
            if let dotColor = dot.color {
                let d: CGFloat = 5.5
                let dotRect = NSRect(x: tile.maxX - d + 1.0, y: tile.maxY - d + 1.0, width: d, height: d)
                NSColor.white.withAlphaComponent(0.95).setStroke()
                let halo = NSBezierPath(ovalIn: dotRect.insetBy(dx: -0.5, dy: -0.5))
                halo.lineWidth = 1.0
                halo.stroke()
                dotColor.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func drawTalkieT(in rect: NSRect, color: NSColor) {
        let sourceBounds = NSRect(x: 313, y: 224, width: 381, height: 591)
        let scale = min(rect.width / sourceBounds.width, rect.height / sourceBounds.height)
        let drawSize = NSSize(width: sourceBounds.width * scale, height: sourceBounds.height * scale)
        let origin = NSPoint(x: rect.midX - drawSize.width / 2, y: rect.midY - drawSize.height / 2)

        func mappedX(_ value: CGFloat) -> CGFloat {
            origin.x + (value - sourceBounds.minX) * scale
        }

        func mappedY(_ value: CGFloat) -> CGFloat {
            origin.y + (sourceBounds.maxY - value) * scale
        }

        color.setFill()

        let stem = NSBezierPath()
        stem.move(to: NSPoint(x: mappedX(436), y: mappedY(224)))
        stem.line(to: NSPoint(x: mappedX(520), y: mappedY(224)))
        stem.line(to: NSPoint(x: mappedX(520), y: mappedY(681)))
        stem.curve(
            to: NSPoint(x: mappedX(579), y: mappedY(737)),
            controlPoint1: NSPoint(x: mappedX(520), y: mappedY(716)),
            controlPoint2: NSPoint(x: mappedX(542), y: mappedY(737))
        )
        stem.line(to: NSPoint(x: mappedX(694), y: mappedY(737)))
        stem.line(to: NSPoint(x: mappedX(694), y: mappedY(815)))
        stem.line(to: NSPoint(x: mappedX(559), y: mappedY(815)))
        stem.curve(
            to: NSPoint(x: mappedX(436), y: mappedY(696)),
            controlPoint1: NSPoint(x: mappedX(483), y: mappedY(815)),
            controlPoint2: NSPoint(x: mappedX(436), y: mappedY(767))
        )
        stem.close()
        stem.fill()

        let crossbar = NSRect(
            x: mappedX(313),
            y: mappedY(452),
            width: 381 * scale,
            height: 76 * scale
        )
        NSBezierPath(
            roundedRect: crossbar,
            xRadius: 8 * scale,
            yRadius: 8 * scale
        ).fill()
    }

    private func updateStatusBarBadge(controlPressed: Bool) {
        guard let button = statusItem.button,
              let bundleID = Bundle.main.bundleIdentifier else { return }

        // Only show badge for dev builds when Control is held
        if controlPressed && bundleID.hasSuffix(".dev") {
            statusItem.length = 38
            button.imagePosition = .noImage
            button.title = "DEV"
            button.image = nil
            button.contentTintColor = nil
        } else {
            // Restore icon based on current state
            button.title = ""
            let isRecording = agentController?.state == .listening
            updateMenuBarIcon(isRecording: isRecording)
        }
    }

    // MARK: - Menu Setup

    private func setupMenu() {
        let menu = NSMenu()
        menu.delegate = self

        if TalkieEnvironment.current == .dev {
            let versionItem = NSMenuItem()
            versionItem.attributedTitle = NSAttributedString(
                string: "Talkie Agent \(Self.statusItemVersionDetail)",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]
            )
            versionItem.isEnabled = false
            menu.addItem(versionItem)
            menu.addItem(NSMenuItem.separator())
        }

        let homeItem = NSMenuItem(title: "Open Agent Home", action: #selector(showAgentHome), keyEquivalent: "0")
        homeItem.keyEquivalentModifierMask = [.option, .command]
        homeItem.target = self
        menu.addItem(homeItem)

        let talkieItem = NSMenuItem(title: "Open Talkie", action: #selector(openTalkie), keyEquivalent: "")
        talkieItem.target = self
        menu.addItem(talkieItem)

        menu.addItem(NSMenuItem.separator())

        let recordItem = NSMenuItem(title: "Start Recording", action: #selector(toggleListeningFromMenu), keyEquivalent: "")
        recordItem.target = self
        menu.addItem(recordItem)

        menu.addItem(NSMenuItem.separator())

        let screenshotItem = NSMenuItem(title: "Screenshot...", action: #selector(captureScreenshotFromMenu), keyEquivalent: "")
        screenshotItem.target = self
        screenshotItem.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Screenshot")
        menu.addItem(screenshotItem)

        let cycleIndicatorItem = NSMenuItem(
            title: "Cycle Capture Indicator: \(CursorMicrophoneIndicator.shared.captureTreatmentName)",
            action: #selector(cycleCaptureIndicator(_:)), keyEquivalent: "")
        cycleIndicatorItem.target = self
        menu.addItem(cycleIndicatorItem)


        let screenRecordingItem = NSMenuItem(title: "Screen Recording...", action: #selector(captureScreenRecordingFromMenu), keyEquivalent: "")
        screenRecordingItem.target = self
        screenRecordingItem.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Screen Recording")
        menu.addItem(screenRecordingItem)

        // TLK-039 M4: the Meetings section owns its own items and appends them
        // here, so start/stop stays reachable from the menu bar even when Focus
        // mode swallows the detection banner.
        if #available(macOS 14.4, *) {
            MeetingMenuController.shared.install(in: menu)
        }

        menu.addItem(NSMenuItem.separator())

        let lockTargetItem = NSMenuItem(title: "Pin Capture Target", action: #selector(lockCaptureTargetFromMenu), keyEquivalent: "")
        lockTargetItem.target = self
        lockTargetItem.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pin Capture Target")
        menu.addItem(lockTargetItem)
        lockCaptureTargetMenuItem = lockTargetItem

        let jumpTargetItem = NSMenuItem(title: "Jump to Capture Target", action: #selector(jumpToCaptureTargetFromMenu), keyEquivalent: "")
        jumpTargetItem.target = self
        jumpTargetItem.image = NSImage(systemSymbolName: "arrow.turn.down.right", accessibilityDescription: "Jump to Capture Target")
        menu.addItem(jumpTargetItem)
        jumpToCaptureTargetMenuItem = jumpTargetItem

        let clearTargetItem = NSMenuItem(title: "Clear Capture Target", action: #selector(clearCaptureTargetFromMenu), keyEquivalent: "")
        clearTargetItem.target = self
        clearTargetItem.image = NSImage(systemSymbolName: "pin.slash", accessibilityDescription: "Clear Capture Target")
        menu.addItem(clearTargetItem)
        clearCaptureTargetMenuItem = clearTargetItem

        menu.addItem(NSMenuItem.separator())
        let historyItem = NSMenuItem(title: "Show History", action: #selector(showHistory), keyEquivalent: "h")
        historyItem.keyEquivalentModifierMask = [.option, .command]
        historyItem.target = self
        menu.addItem(historyItem)

        // Recent dictations submenu
        let recentItem = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
        let recentSubmenu = NSMenu()
        recentItem.submenu = recentSubmenu
        menu.addItem(recentItem)

        menu.addItem(NSMenuItem.separator())

        let settingsItem = NSMenuItem(title: "Open Agent Home Settings...", action: #selector(showSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let permissionsItem = NSMenuItem(title: "Permissions...", action: #selector(showPermissions), keyEquivalent: "")
        permissionsItem.target = self
        // Add warning indicator if permissions are missing
        if !PermissionManager.shared.allRequiredGranted {
            permissionsItem.title = "⚠️ Permissions..."
        }
        menu.addItem(permissionsItem)

        menu.addItem(NSMenuItem.separator())

        let restartItem = NSMenuItem(title: "Restart Talkie Agent", action: #selector(restartAgent), keyEquivalent: "")
        restartItem.target = self
        menu.addItem(restartItem)

        let quitItem = NSMenuItem(title: "Quit Talkie Agent", action: #selector(confirmQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        agentStatusMenu = menu

        // Set initial key equivalents from settings
        updateMenuKeyEquivalent()
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        guard let button = statusItem.button else {
            log.warning("Agent menu status item click ignored because the button was unavailable")
            return
        }

        rememberAgentMenuSourceApplication()

        let event = NSApp.currentEvent
        if event == nil {
            log.warning("Agent menu status item click had no current event; treating it as a left click")
        }

        let isNativeMenuRequest = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if isNativeMenuRequest {
            log.info("Agent menu native menu requested", detail: Self.statusClickEventDescription(event))
            showNativeStatusMenu(from: button)
            return
        }

        if #available(macOS 14.4, *), MeetingHUDController.shared.isDiscreet {
            MeetingHUDController.shared.reveal()
            return
        }

        if let popover = agentMenuPopover, popover.isShown {
            log.info("Agent menu popover close requested from status item", detail: Self.statusClickEventDescription(event))
            popover.performClose(sender)
            return
        }

        log.info("Agent menu popover open requested from status item", detail: Self.statusClickEventDescription(event))
        showAgentMenuPopover(from: button)
    }

    private static func statusClickEventDescription(_ event: NSEvent?) -> String {
        guard let event else { return "event=nil" }
        return "event=\(event.type) modifiers=\(event.modifierFlags.rawValue)"
    }

    private func showNativeStatusMenu(from button: NSStatusBarButton) {
        agentMenuPopover?.performClose(nil)
        updateStatusMenuItems()
        agentStatusMenu?.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    private func showAgentMenuPopover(from button: NSStatusBarButton) {
        let openStart = CFAbsoluteTimeGetCurrent()
        let wasPrewarmed = agentMenuPopover != nil
        let popover: NSPopover
        let modelMs: Int
        let prepareMs: Int
        if let preparedPopover = agentMenuPopover {
            // The prepared host is kept current as data changes. Reuse it
            // directly so a status-item click never rebuilds SwiftUI or reads
            // live services while the app is busy booting/transcribing.
            popover = preparedPopover
            modelMs = 0
            prepareMs = 0
        } else {
            let modelStart = CFAbsoluteTimeGetCurrent()
            let initialModel = cachedAgentMenuModel
                ?? makeAgentMenuModel(refreshPermissions: false, loadSlowData: false)
            modelMs = Int((CFAbsoluteTimeGetCurrent() - modelStart) * 1000)

            let prepareStart = CFAbsoluteTimeGetCurrent()
            popover = prepareAgentMenuPopover(with: initialModel)
            prepareMs = Int((CFAbsoluteTimeGetCurrent() - prepareStart) * 1000)
        }

        agentMenuPopover = popover
        let showStart = CFAbsoluteTimeGetCurrent()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        let showMs = Int((CFAbsoluteTimeGetCurrent() - showStart) * 1000)

        let windowStart = CFAbsoluteTimeGetCurrent()
        popover.contentViewController?.view.window?.sharingType = .readOnly
        popover.contentViewController?.view.window?.makeKey()
        let windowMs = Int((CFAbsoluteTimeGetCurrent() - windowStart) * 1000)

        let firstPaintMs = Int((CFAbsoluteTimeGetCurrent() - openStart) * 1000)
        log.info(
            "Agent menu popover shown",
            detail: """
            firstPaintMs=\(firstPaintMs) modelMs=\(modelMs) prepareMs=\(prepareMs) \
            showMs=\(showMs) windowMs=\(windowMs) prewarmed=\(wasPrewarmed) \
            cached=\(cachedAgentMenuModel != nil)
            """
        )

        refreshAgentMenuPopoverAsync(reason: "open", openedAt: openStart)
    }

    private func scheduleAgentMenuPrewarm() {
        agentMenuPrewarmTask?.cancel()
        agentMenuPrewarmTask = Task { @MainActor [weak self] in
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(80))
            guard let self, !Task.isCancelled else { return }
            self.prewarmAgentMenuPopover()
        }
    }

    private func prewarmAgentMenuPopover() {
        guard agentMenuPopover == nil else { return }

        let start = CFAbsoluteTimeGetCurrent()
        let initialModel = makeAgentMenuModel(refreshPermissions: false, loadSlowData: false)
        _ = prepareAgentMenuPopover(with: initialModel)
        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        log.info("Agent menu popover prewarmed", detail: "elapsedMs=\(elapsedMs)")
    }

    private func prepareAgentMenuPopover(with model: AgentMenuModel) -> NSPopover {
        let prepareStart = CFAbsoluteTimeGetCurrent()
        let reusedPopover = agentMenuPopover != nil
        let popover = agentMenuPopover ?? NSPopover()
        popover.delegate = self
        popover.behavior = .transient
        let shellMs = Int((CFAbsoluteTimeGetCurrent() - prepareStart) * 1000)

        let actionsStart = CFAbsoluteTimeGetCurrent()
        let actions = makeAgentMenuActions()
        let actionsMs = Int((CFAbsoluteTimeGetCurrent() - actionsStart) * 1000)

        let hostStart = CFAbsoluteTimeGetCurrent()
        let reusedHost = updateAgentMenuHost(in: popover, model: model, actions: actions)
        let hostMs = Int((CFAbsoluteTimeGetCurrent() - hostStart) * 1000)

        // NSHostingController can defer its first SwiftUI layout until the
        // popover is shown. Materialize it here so that cost stays off the
        // status-item click path as well.
        let layoutStart = CFAbsoluteTimeGetCurrent()
        materializeAgentMenuPopover(popover)
        let layoutMs = Int((CFAbsoluteTimeGetCurrent() - layoutStart) * 1000)

        agentMenuPopover = popover
        let totalMs = Int((CFAbsoluteTimeGetCurrent() - prepareStart) * 1000)
        log.info(
            "Agent menu popover prepared",
            detail: "totalMs=\(totalMs) shellMs=\(shellMs) actionsMs=\(actionsMs) hostMs=\(hostMs) layoutMs=\(layoutMs) reusedPopover=\(reusedPopover) reusedHost=\(reusedHost)"
        )
        return popover
    }

    private func materializeAgentMenuPopover(_ popover: NSPopover) {
        // Once visible, NSPopover owns the hosting view's geometry so its
        // content stays aligned with the status-item anchor during updates.
        guard !popover.isShown else { return }
        guard let contentView = popover.contentViewController?.view else { return }
        contentView.frame = NSRect(origin: .zero, size: popover.contentSize)
        contentView.layoutSubtreeIfNeeded()
    }

    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === agentMenuPopover else { return }
        log.info("Agent menu popover closed")
    }

    private func makeAgentMenuModel(
        refreshPermissions: Bool,
        loadSlowData: Bool,
        deferredData: AgentMenuDeferredData? = nil,
        inputState providedInputState: AgentMenuInputState? = nil
    ) -> AgentMenuModel {
        let cachedModel = cachedAgentMenuModel

        if refreshPermissions {
            PermissionManager.shared.refreshAll()
        }

        let settings = LiveSettings.shared
        let state = agentController?.state
        let isRecording = state == .listening
        let isReady = agentController != nil
        let permissionsGranted = PermissionManager.shared.allRequiredGranted
        let isLoadingData = !loadSlowData && cachedModel == nil
        let resolvedDeferredData = deferredData ?? (loadSlowData ? Self.loadAgentMenuDeferredData() : nil)
        let failedQueueCount = resolvedDeferredData?.failedQueueCount ?? cachedModel?.failedQueueCount ?? 0
        let captureTarget = CaptureTargetController.shared
        let targetCandidate = captureTargetCandidateApplication
        let captureTargetLockShortcut = Self.loadHotkeyConfig(
            key: AgentSettingsKey.captureTargetLockHotkey,
            fallbackKeyCode: 35,
            fallbackModifiers: Self.hyperModifiers
        )
        let captureTargetJumpShortcut = Self.loadHotkeyConfig(
            key: AgentSettingsKey.captureTargetJumpHotkey,
            fallbackKeyCode: 38,
            fallbackModifiers: Self.hyperModifiers
        )

        let stateTitle: String
        let stateDetail: String
        switch state {
        case .some(.listening):
            stateTitle = "Recording"
            stateDetail = "Listening for dictation"
        case .some(.transcribing):
            stateTitle = "Transcribing"
            stateDetail = "Processing the last capture"
        case .some(.routing):
            stateTitle = "Routing"
            stateDetail = "Delivering the result"
        case .some(.refining):
            stateTitle = "Refining"
            stateDetail = "Polishing the transcript"
        case .some(.idle):
            stateTitle = permissionsGranted ? "Ready" : "Needs Permissions"
            stateDetail = "Ready for \(settings.hotkey.displayString)"
        case nil:
            stateTitle = "Starting"
            stateDetail = "Audio engine starting"
        }

        let meeting = makeAgentMenuMeetingState()
        let recentItems = resolvedDeferredData?.recentItems ?? cachedModel?.recentItems ?? []
        let inputState = providedInputState ?? (
            loadSlowData
                ? makeAgentMenuInputState()
                : AgentMenuInputState(
                    name: cachedModel?.inputDeviceName ?? "Loading inputs",
                    ready: cachedModel?.inputDevicesReady ?? false,
                    systemDefault: cachedModel?.isSystemDefaultInput ?? true,
                    devices: cachedModel?.inputDevices ?? []
                )
        )

        return AgentMenuModel(
            stateTitle: stateTitle,
            stateDetail: stateDetail,
            isReady: isReady,
            isRecording: isRecording,
            permissionsGranted: permissionsGranted,
            recordingShortcut: settings.hotkey.displayString,
            inputDeviceName: inputState.name,
            inputDevicesReady: inputState.ready,
            isSystemDefaultInput: inputState.systemDefault,
            inputDevices: inputState.devices,
            captureTargetName: captureTarget.appName,
            captureTargetDetail: captureTarget.windowTitle ?? captureTarget.inputRole,
            captureTargetCount: captureTarget.captureCount,
            captureTargetCandidateName: targetCandidate?.localizedName,
            captureTargetLockShortcut: HotkeyConfig(
                keyCode: captureTargetLockShortcut.keyCode,
                modifiers: captureTargetLockShortcut.modifiers
            ).displayString,
            captureTargetJumpShortcut: HotkeyConfig(
                keyCode: captureTargetJumpShortcut.keyCode,
                modifiers: captureTargetJumpShortcut.modifiers
            ).displayString,
            failedQueueCount: failedQueueCount,
            recentItems: recentItems,
            isLoadingData: isLoadingData,
            isMeetingRecording: meeting.isRecording,
            meetingTitle: meeting.title,
            meetingDetail: meeting.detail
        )
    }

    private func makeAgentMenuMeetingState() -> (isRecording: Bool, title: String, detail: String) {
        guard #available(macOS 14.4, *) else {
            return (false, "Start meeting", "Requires macOS 14.4")
        }
        let status = MeetingSessionController.shared.status()
        if status.state == "recording" {
            let elapsed = MeetingMenuController.formatElapsed(status.durationSeconds ?? 0)
            let title = status.paused ? "Meeting paused" : "Stop meeting"
            return (true, title, elapsed)
        }
        let candidate = MeetingSignalMonitor.shared.report().candidate
        if let candidate {
            return (false, "Record \(candidate.displayName)", "Mic + \(candidate.displayName)'s audio")
        }
        return (false, "Start meeting", "Mic + meeting-app audio")
    }

    private func refreshAgentMenuPopoverAsync(reason: String, openedAt: CFAbsoluteTime) {
        agentMenuRefreshTask?.cancel()
        agentMenuRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }

            let refreshStart = CFAbsoluteTimeGetCurrent()
            let deferredData = await Task.detached(priority: .utility) {
                Self.loadAgentMenuDeferredData()
            }.value
            guard !Task.isCancelled else { return }

            PermissionManager.shared.refreshAll()
            let inputState = self.makeAgentMenuInputState()
            let model = self.makeAgentMenuModel(
                refreshPermissions: false,
                loadSlowData: true,
                deferredData: deferredData,
                inputState: inputState
            )
            self.cachedAgentMenuModel = model
            self.updateAgentMenuPopoverContent(with: model)

            let refreshMs = Int((CFAbsoluteTimeGetCurrent() - refreshStart) * 1000)
            let totalMs = Int((CFAbsoluteTimeGetCurrent() - openedAt) * 1000)
            log.info(
                "Agent menu model refreshed",
                detail: "reason=\(reason) refreshMs=\(refreshMs) totalSinceOpenMs=\(totalMs)"
            )
        }
    }

    @discardableResult
    private func refreshAgentMenuCacheAndPopover(reason: String) -> AgentMenuModel {
        let model = makeAgentMenuModel(refreshPermissions: true, loadSlowData: true)
        cachedAgentMenuModel = model
        updateAgentMenuPopoverContent(with: model)
        log.info("Agent menu cache refreshed", detail: "reason=\(reason)")
        return model
    }

    private func updateAgentMenuPopoverContent(with model: AgentMenuModel) {
        // Keep the hidden prewarmed host current. The status-item click path
        // can then present it immediately without rebuilding the SwiftUI tree.
        guard let popover = agentMenuPopover else { return }

        updateAgentMenuHost(in: popover, model: model, actions: makeAgentMenuActions())
        materializeAgentMenuPopover(popover)
    }

    @discardableResult
    private func updateAgentMenuHost(in popover: NSPopover, model: AgentMenuModel, actions: AgentMenuActions) -> Bool {
        let menu = AgentMenuPopoverView(model: model, actions: actions)
        if let host = popover.contentViewController as? NSHostingController<AgentMenuPopoverView> {
            host.rootView = menu
            return true
        }
        let host = NSHostingController(rootView: menu)
        host.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
        popover.contentViewController = host
        return false
    }

    private nonisolated static func loadAgentMenuDeferredData() -> AgentMenuDeferredData {
        let failedQueueCount = UnifiedDatabase.countQueued()
        let recentItems = UnifiedDatabase.recentDictations(limit: 5).map { recording in
            let text = recording.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = Self.truncatedMenuText(text, limit: 58)
            return AgentMenuRecentItem(
                id: recording.id,
                preview: preview.isEmpty ? "Empty dictation" : preview,
                timestamp: recording.createdAt.timeAgoShort,
                createdAt: recording.createdAt,
                text: recording.text
            )
        }

        return AgentMenuDeferredData(
            failedQueueCount: failedQueueCount,
            recentItems: recentItems
        )
    }

    private func makeAgentMenuInputState() -> AgentMenuInputState {
        let audioDevices = AudioDeviceManager.shared
        let settings = LiveSettings.shared
        let devices = audioDevices.inputDevices.map { device in
            AgentMenuInputDevice(
                id: device.id,
                uid: device.uid,
                name: device.name,
                isDefault: device.isDefault
            )
        }

        let isSystemDefault = settings.selectedMicrophoneMode == .systemDefault
        let selectedName: String
        if isSystemDefault {
            if let defaultDevice = audioDevices.inputDevices.first(where: { $0.isDefault }) {
                selectedName = "System Default (\(defaultDevice.name))"
            } else {
                selectedName = "System Default"
            }
        } else if let selectedUID = settings.selectedMicrophoneUID,
                  let selectedDevice = audioDevices.inputDevices.first(where: { $0.uid == selectedUID }) {
            selectedName = selectedDevice.name
        } else if let savedName = settings.selectedMicrophoneName {
            selectedName = "\(savedName) unavailable"
        } else {
            selectedName = "System Default"
        }

        return AgentMenuInputState(
            name: selectedName,
            ready: !devices.isEmpty,
            systemDefault: isSystemDefault,
            devices: devices
        )
    }

    private func makeAgentMenuActions() -> AgentMenuActions {
        if let cachedAgentMenuActions {
            return cachedAgentMenuActions
        }

        let actions = AgentMenuActions(
            toggleRecording: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    self.toggleListeningFromMenu()
                }
            },
            captureScreenshot: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    await self.handleAgentCaptureChord(initialMode: .screenshot)
                }
            },
            captureScreenRecording: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    await self.handleAgentCaptureChord(initialMode: .video)
                }
            },
            lockCaptureTarget: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.lockCaptureTarget(app: self.captureTargetCandidateApplication)
                }
            },
            jumpToCaptureTarget: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    await self.jumpToCaptureTarget()
                }
            },
            clearCaptureTarget: { [weak self] in
                Task { @MainActor in
                    self?.clearCaptureTarget()
                }
            },
            openHome: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    self.showAgentHome()
                }
            },
            talkToAgents: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    AgentVoiceController.shared.startLatchedTransmission()
                }
            },
            openTalkie: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    self.openTalkie()
                }
            },
            openSettings: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    AgentHomeController.shared.showSettings()
                }
            },
            openHistory: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    AgentHomeController.shared.show(section: .history)
                }
            },
            openAllGrabs: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    AgentHomeController.shared.show(section: .libraryCaptures)
                }
            },
            openGrab: { [weak self] item in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    self.openAgentMenuGrab(item)
                }
            },
            openAudioSettings: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    self.showSettings(tab: .audio)
                }
            },
            openLogs: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    AgentHomeController.shared.show(section: .logs)
                }
            },
            openPermissions: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    self.showPermissions()
                }
            },
            refreshAudioDevices: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    AudioDeviceManager.shared.refreshDevices()
                    self.refreshAgentMenuCacheAndPopover(reason: "audio-devices-refresh")
                }
            },
            selectSystemDefaultInput: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    AudioDeviceManager.shared.selectSystemDefault()
                    self.refreshAgentMenuCacheAndPopover(reason: "audio-input-system-default")
                }
            },
            selectInputDevice: { [weak self] device in
                Task { @MainActor in
                    guard let self else { return }
                    guard let inputDevice = AudioDeviceManager.shared.inputDevices.first(where: { $0.uid == device.uid }) else {
                        AudioDeviceManager.shared.refreshDevices()
                        self.refreshAgentMenuCacheAndPopover(reason: "audio-input-missing")
                        return
                    }
                    AudioDeviceManager.shared.selectDevice(inputDevice)
                    self.refreshAgentMenuCacheAndPopover(reason: "audio-input-selected")
                }
            },
            rebootAudio: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    self.rebootAudioSystem()
                }
            },
            copyRecent: { [weak self] text in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    self.copyRecentDictationText(text)
                }
            },
            restart: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    self.restartAgent()
                }
            },
            quit: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    self.confirmQuit()
                }
            },
            startOrStopMeeting: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.dismissAgentMenuPopover()
                    guard #available(macOS 14.4, *) else { return }
                    if MeetingSessionController.shared.status().state == "recording" {
                        MeetingMenuController.shared.stopRecordingFromUI()
                    } else {
                        MeetingMenuController.shared.startRecordingFromUI()
                    }
                }
            }
        )
        cachedAgentMenuActions = actions
        return actions
    }

    private func openAgentMenuGrab(_ item: AgentLiveTrayItem) {
        if item.isClip {
            AgentCaptureClipPreviewController.shared.open(item: item)
        } else if item.isScreenshot {
            AgentCaptureMarkupController.shared.open(item: item)
        } else {
            NSWorkspace.shared.open(item.fileURL)
        }
    }

    private func dismissAgentMenuPopover() {
        agentMenuPopover?.performClose(nil)
    }

    private var captureTargetCandidateApplication: NSRunningApplication? {
        let candidate = lastAgentMenuSourceApplication ?? NSWorkspace.shared.frontmostApplication
        guard let candidate,
              !candidate.isTerminated,
              candidate.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return nil
        }
        return candidate
    }

    private func rememberAgentMenuSourceApplication() {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              !frontmost.isTerminated,
              frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return
        }
        lastAgentMenuSourceApplication = frontmost
    }

    private func lockCaptureTarget(app: NSRunningApplication?) {
        let controller = CaptureTargetController.shared
        if controller.lock(on: app) {
            SoundManager.shared.playCaptureLocked()
            CaptureTargetLockOverlayController.shared.showLocked(
                appName: controller.appName ?? "Capture Target",
                windowTitle: controller.windowTitle,
                appIcon: controller.appIcon,
                inputFrame: controller.inputFrame
            )
            refreshAgentMenuCacheAndPopover(reason: "capture-target-locked")
            updateCaptureTargetMenuItems()
            return
        }

        showToast(
            emoji: "⚠️",
            message: controller.lastFailure ?? "Could not lock capture target",
            color: .systemOrange
        )
    }

    private func jumpToCaptureTarget() async {
        let controller = CaptureTargetController.shared
        if await controller.jump() {
            let delivered = await deliverPendingCaptures(
                controller.pendingCaptures,
                to: controller.targetApplication
            )
            SoundManager.shared.playCaptureSwitched()
            refreshAgentMenuCacheAndPopover(reason: "capture-target-jumped")
            updateCaptureTargetMenuItems()
            if !delivered {
                showToast(
                    emoji: "⚠️",
                    message: "Some screenshots are still queued",
                    color: .systemOrange
                )
            }
            return
        }
        showToast(
            emoji: "⚠️",
            message: controller.lastFailure ?? "Capture target unavailable",
            color: .systemOrange
        )
        refreshAgentMenuCacheAndPopover(reason: "capture-target-jump-failed")
        updateCaptureTargetMenuItems()
    }

    private func clearCaptureTarget() {
        CaptureTargetLockOverlayController.shared.dismiss()
        CaptureTargetController.shared.clear()
        refreshAgentMenuCacheAndPopover(reason: "capture-target-cleared")
        updateCaptureTargetMenuItems()
    }

    @objc private func lockCaptureTargetFromMenu() {
        lockCaptureTarget(app: captureTargetCandidateApplication)
    }

    @objc private func jumpToCaptureTargetFromMenu() {
        Task { @MainActor [weak self] in
            await self?.jumpToCaptureTarget()
        }
    }

    @objc private func clearCaptureTargetFromMenu() {
        clearCaptureTarget()
    }

    private func updateCaptureTargetMenuItems() {
        let controller = CaptureTargetController.shared
        let candidateName = captureTargetCandidateApplication?.localizedName
        lockCaptureTargetMenuItem?.title = candidateName.map { "Pin \($0) as Capture Target" } ?? "Pin Capture Target"
        lockCaptureTargetMenuItem?.isEnabled = candidateName != nil

        let targetName = controller.appName ?? "Capture Target"
        jumpToCaptureTargetMenuItem?.title = "Jump to \(targetName)"
        jumpToCaptureTargetMenuItem?.isEnabled = controller.isLocked
        clearCaptureTargetMenuItem?.title = "Clear \(targetName)"
        clearCaptureTargetMenuItem?.isEnabled = controller.isLocked
    }

    private func updateStatusMenuItems() {
        updateRecordingMenuItem(isRecording: agentController?.state == .listening)
        updateRecentMenu()
        updatePermissionsMenuItem()
        updateCaptureTargetMenuItems()
        if #available(macOS 14.4, *) {
            MeetingMenuController.shared.refresh()
        }
    }

    private nonisolated static func truncatedMenuText(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return "\(String(text.prefix(limit)))..."
    }

    // MARK: - State Observation

    private func setupStateObservation() {
        // Agent-owned capture island: surfaces a draggable preview at top-center
        // when a screenshot/clip lands in the live tray. Works on any display.
        CaptureIslandController.shared.initialize()

        let hasNotch = NotchInfo.detect().hasNotch
        let notchEnabled = LiveSettings.shared.notchOverlayEnabled

        // TLK-027: Agent owns live notch/island rendering. Talkie remains the
        // durable media view/edit/save surface and should no longer suppress
        // Agent's live overlay when it connects.
        if hasNotch && notchEnabled {
            notchOverlay.initialize()
        }

        // Observe state changes to update the icon, overlay, and floating pill
        agentController.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.updateIcon(for: state)

                // Pill stays visible always — it doesn't compete for notch/top-bar real estate
                self?.floatingPill.updateState(state)
                let notchActive = hasNotch && LiveSettings.shared.notchOverlayEnabled
                if notchActive {
                    // Notch overlay replaces the top bar recording overlay
                    self?.notchOverlay.updateState(state)
                    self?.overlayController.hide()
                } else {
                    self?.overlayController.updateState(state)
                }

                SidecarOverlayController.shared.updateState(state)
            }
            .store(in: &cancellables)

        // Keep Agent-owned live overlays stable across Talkie connects/disconnects.
        TalkieAgentXPCService.shared.$isTalkieConnected
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let currentState = self.agentController.state
                if hasNotch && LiveSettings.shared.notchOverlayEnabled {
                    self.notchOverlay.initialize()
                    self.notchOverlay.updateState(currentState)
                    self.overlayController.hide()
                } else {
                    self.notchOverlay.hide()
                    self.overlayController.updateState(currentState)
                }
            }
            .store(in: &cancellables)

        // Wire up overlay controls
        overlayController.onStop = { [weak self] in
            self?.agentController.stopListening()
        }
        overlayController.onCancel = { [weak self] in
            self?.agentController.cancelListening()
        }
        overlayController.agentController = agentController  // For mid-recording intent updates

        // Wire up notch overlay controls
        notchOverlay.onStop = { [weak self] in
            guard let self else { return }
            if self.agentController.state == .idle {
                Task { @MainActor in
                    await self.agentController.toggleListening()
                }
            } else {
                self.agentController.stopListening()
            }
        }
        notchOverlay.onCancel = { [weak self] in
            self?.agentController.cancelListening()
        }
        notchOverlay.onStopScreenRecording = {
            Task { @MainActor in
                await ScreenRecordingController.shared.stopRecording()
            }
        }

        // React to notch overlay setting changes at runtime
        if hasNotch {
            LiveSettings.shared.$notchOverlayEnabled
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] enabled in
                    guard let self else { return }
                    if enabled {
                        self.notchOverlay.initialize()
                        let currentState = self.agentController.state
                        self.notchOverlay.updateState(currentState)
                        self.overlayController.hide()
                    } else {
                        self.notchOverlay.hide()
                        let currentState = self.agentController.state
                        self.overlayController.updateState(currentState)
                    }
                }
                .store(in: &cancellables)
        }

        // Reactively update the menubar icon when mic permission changes.
        PermissionManager.shared.$microphoneStatus
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let isRecording = self.agentController?.state == .listening
                self.updateMenuBarIcon(isRecording: isRecording)
            }
            .store(in: &cancellables)

        // Re-check mic permission when the user returns from another app (e.g. System Settings).
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard self != nil else { return }
            Task { @MainActor in
                PermissionManager.shared.checkMicrophone()
            }
        }

        // Wire up Sidecar overlay controls (for iPad displays)
        let sidecarController = SidecarOverlayController.shared
        sidecarController.onStart = { [weak self] in
            Task {
                await self?.agentController.toggleListening()
            }
        }
        sidecarController.onStop = { [weak self] in
            self?.agentController.stopListening()
        }
        sidecarController.onCancel = { [weak self] in
            self?.agentController.cancelListening()
        }
        sidecarController.onScratchpad = { [weak self] in
            self?.agentController.setInterstitialIntent()
        }
        sidecarController.agentController = agentController
    }

    // MARK: - Floating Pill

    private func setupFloatingPill() {
        // Wire up floating pill - handle taps based on current state
        floatingPill.onTap = { [weak self] state, modifiers in
            log.debug("onTap received: state=\(state.rawValue), modifiers=\(modifiers.rawValue)")

            guard let self = self else {
                log.warning("self is nil in onTap")
                return
            }

            let shiftHeld = modifiers.contains(.shift)
            let commandHeld = modifiers.contains(.command)
            let optionHeld = modifiers.contains(.option)

            switch state {
            case .idle:
                // Option+tap: Show failed queue picker if there are queued items
                if optionHeld {
                    let queuedCount = UnifiedDatabase.countQueued()
                    log.debug("Option+tap: queuedCount=\(queuedCount)")

                    if queuedCount > 0 {
                        log.debug("Showing failed queue picker")
                        FailedQueueController.shared.show()
                    } else {
                        log.debug("No queued items to show")
                        NSSound.beep()
                    }
                } else {
                    // Normal tap: start recording (with optional interstitial mode)
                    // No hotkey timestamp for click-triggered recordings
                    log.debug("Starting recording (interstitial=\(shiftHeld))")
                    self.toggleListening(interstitial: shiftHeld, hotkeyTimestamp: nil)
                }

            case .listening:
                // Listening state: stop recording (with optional interstitial mode)
                self.toggleListening(interstitial: shiftHeld, hotkeyTimestamp: nil)

            case .transcribing, .routing, .refining:
                // Processing states: offer escape options
                if commandHeld {
                    // ⌘+tap: Force reset (emergency exit - abandons everything)
                    self.agentController.forceReset()
                } else {
                    // Regular tap: Push to queue (graceful save for later retry)
                    self.agentController.pushToQueue()
                }
            }
        }

        // Set agentController reference for Shift toggle on hover
        floatingPill.agentController = agentController
    }

    // MARK: - Hotkeys

    /// Load a HotkeyConfig from shared settings, falling back to hardcoded defaults.
    private static func loadHotkeyConfig(
        key: String,
        fallbackKeyCode: UInt32,
        fallbackModifiers: UInt32,
        warnsAboutAppleScreenshotShortcuts: Bool = false
    ) -> (keyCode: UInt32, modifiers: UInt32) {
        if let data = TalkieSharedSettings.data(forKey: key) {
            if let config = try? JSONDecoder().decode(HotkeyConfigDTO.self, from: data) {
                if warnsAboutAppleScreenshotShortcuts,
                   SystemReservedHotkeys.isAppleScreenshotShortcut(keyCode: config.keyCode, modifiers: config.modifiers) {
                    log.warning(
                        "Using Apple screenshot shortcut for capture hotkey; registration may fail if macOS still owns it",
                        detail: "key=\(key) keyCode=\(config.keyCode) modifiers=\(config.modifiers)"
                    )
                }
                return (config.keyCode, config.modifiers)
            }
        }
        return (fallbackKeyCode, fallbackModifiers)
    }

    private struct HotkeyConfigDTO: Codable, Equatable {
        var keyCode: UInt32
        var modifiers: UInt32
    }

    /// Pull a binding the other app just wrote into our in-memory copy.
    /// Only assigns on a real change — every write re-saves the settings.
    private static func reloadSharedHotkey(
        _ key: String,
        current: HotkeyConfig,
        assign: (HotkeyConfig) -> Void
    ) {
        guard let data = TalkieSharedSettings.data(forKey: key),
              let config = try? JSONDecoder().decode(HotkeyConfig.self, from: data),
              config != current else {
            return
        }
        assign(config)
    }

    /// Resolve a catalog entry's binding — the settings UI edits the same entry,
    /// so whatever the user recorded is what we register here.
    private static func hotkeyConfig(
        for action: AgentHotkeyAction,
        warnsAboutAppleScreenshotShortcuts: Bool = false
    ) -> (keyCode: UInt32, modifiers: UInt32) {
        let config = action.currentConfig
        if warnsAboutAppleScreenshotShortcuts,
           SystemReservedHotkeys.isAppleScreenshotShortcut(keyCode: config.keyCode, modifiers: config.modifiers) {
            log.warning(
                "Using Apple screenshot shortcut for capture hotkey; registration may fail if macOS still owns it",
                detail: "key=\(action.id) keyCode=\(config.keyCode) modifiers=\(config.modifiers)"
            )
        }
        return (config.keyCode, config.modifiers)
    }

    private static var hyperModifiers: UInt32 {
        TalkieEnvironment.current.captureHotkeyModifiers
    }

    private static var captureFeatureEnabled: Bool {
        if TalkieEnvironment.current == .production {
            return true
        }
        return TalkieSharedSettings.bool(forKey: AgentSettingsKey.featureCaptureEnabled)
    }

    private static func syncProductionCaptureDefaultIfNeeded() {
        guard TalkieEnvironment.current == .production else { return }
        TalkieSharedSettings.set(true, forKey: AgentSettingsKey.featureCaptureEnabled)
    }

    private static func migrateReservedCaptureDefaultsIfNeeded() {
        let legacyMigrationKey = "hotkeyCapture.safeDefaultsMigration.v1"
        let previousMigrationKey = "hotkeyCapture.safeDefaultsMigration.v2"
        let migrationKey = "hotkeyCapture.safeDefaultsMigration.v3"
        guard !TalkieSharedSettings.bool(forKey: migrationKey) else { return }

        let oldCmdShift = UInt32(cmdKey | shiftKey)
        let migrations: [(key: String, old: HotkeyConfigDTO, new: HotkeyConfigDTO)] = [
            ("hotkeyCapture.fullscreen", .init(keyCode: 20, modifiers: oldCmdShift), .init(keyCode: 20, modifiers: hyperModifiers)),
            ("hotkeyCapture.region", .init(keyCode: 21, modifiers: oldCmdShift), .init(keyCode: 21, modifiers: hyperModifiers)),
            ("hotkeyCapture.desktopMagnifier", .init(keyCode: 46, modifiers: hyperModifiers), .init(keyCode: 6, modifiers: hyperModifiers)),
        ]

        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var migrated: [String] = []

        for migration in migrations {
            guard let data = TalkieSharedSettings.data(forKey: migration.key),
                  let current = try? decoder.decode(HotkeyConfigDTO.self, from: data),
                  current == migration.old,
                  let newData = try? encoder.encode(migration.new) else {
                continue
            }

            TalkieSharedSettings.set(newData, forKey: migration.key)
            migrated.append(migration.key)
        }

        TalkieSharedSettings.set(true, forKey: legacyMigrationKey)
        TalkieSharedSettings.set(true, forKey: previousMigrationKey)
        TalkieSharedSettings.set(true, forKey: migrationKey)

        if !migrated.isEmpty {
            log.info("Migrated reserved screenshot hotkeys", detail: "keys=\(migrated.joined(separator: ","))")
        }
    }

    private func setupHotkeys() {
        Self.migrateReservedCaptureDefaultsIfNeeded()
        Self.syncProductionCaptureDefaultIfNeeded()

        let settings = LiveSettings.shared

        // Register all hotkeys once at the end of boot
        registerHotkeys()
        registerActionHotkeys()
        registerCaptureHotkeys()
        registerMarkupSafetyHotkey()
        registerSelectionQuickHotkey()
        registerGestureHotkeys()

        // Snapshot current config so change observers can diff against it
        lastHotkey = settings.hotkey
        lastPTTHotkey = settings.pttHotkey
        lastPTTEnabled = settings.pttEnabled
        lastSelectionQuickHotkey = settings.selectionQuickHotkey

        refreshHotkeyManagerDiagnostics(pttEnabled: settings.pttEnabled)

        // Listen for hotkey config changes (from settings UI in this process)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hotkeyDidChange),
            name: .hotkeyDidChange,
            object: nil
        )

        // Listen for UserDefaults changes (from Talkie main app updating settings)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(userDefaultsDidChange),
            name: UserDefaults.didChangeNotification,
            object: nil
        )

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(sharedHotkeysDidChange(_:)),
            name: NSNotification.Name("to.talkie.agentHotkeysDidChange"),
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(hotkeyRecordingDidChange(_:)),
            name: NSNotification.Name("to.talkie.hotkeyRecordingDidChange"),
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(markupEmergencyDismissReceived(_:)),
            name: Self.markupEmergencyDismissNotification,
            object: nil
        )

        // Listen for toggle recording from status bar button
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(toggleListeningFromMenu),
            name: .toggleRecording,
            object: nil
        )

        // Listen for showSettings from XPC (Talkie → Live)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(showSettingsAction),
            name: .showSettingsFromXPC,
            object: nil
        )
    }

    private func registerCaptureHotkeys() {
        guard !VoxOperatorTestProfile.isEnabled else { return }
        unregisterCaptureHotkeys()

        guard Self.captureFeatureEnabled else {
            log.info("Capture hotkeys skipped — feature disabled in shared settings")
            return
        }

        let captureChord = Self.hotkeyConfig(
            for: AgentHotkeyCatalog.screenshotChord,
            warnsAboutAppleScreenshotShortcuts: true
        )
        let screenRecordChord = Self.hotkeyConfig(
            for: AgentHotkeyCatalog.screenRecordChord,
            warnsAboutAppleScreenshotShortcuts: true
        )

        screenshotHotKeyManager.registerHotKey(
            modifiers: captureChord.modifiers,
            keyCode: captureChord.keyCode
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleAgentCaptureChord(initialMode: .screenshot)
            }
        }
        log.info("Screenshot hotkey registered: keyCode=\(captureChord.keyCode) modifiers=\(captureChord.modifiers)")

        let markupCaptureChord = Self.hotkeyConfig(
            for: AgentHotkeyCatalog.markupScreenshotChord,
            warnsAboutAppleScreenshotShortcuts: true
        )
        markupScreenshotHotKeyManager.registerHotKey(
            modifiers: markupCaptureChord.modifiers,
            keyCode: markupCaptureChord.keyCode
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleAgentCaptureChord(initialMode: .screenshot, startsMarkupEnabled: true)
            }
        }
        log.info("Markup screenshot hotkey registered: keyCode=\(markupCaptureChord.keyCode) modifiers=\(markupCaptureChord.modifiers)")

        screenRecordHotKeyManager.registerHotKey(
            modifiers: screenRecordChord.modifiers,
            keyCode: screenRecordChord.keyCode
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleAgentCaptureChord(initialMode: .video)
            }
        }
        log.info("Screen recording hotkey registered: keyCode=\(screenRecordChord.keyCode) modifiers=\(screenRecordChord.modifiers)")

        let magnifier = Self.hotkeyConfig(
            for: AgentHotkeyCatalog.desktopMagnifier,   // Hyper+Z — freeze a source region into a movable magnifier
            warnsAboutAppleScreenshotShortcuts: true
        )
        if magnifier.keyCode == markupCaptureChord.keyCode,
           magnifier.modifiers == markupCaptureChord.modifiers {
            log.warning("Desktop magnifier hotkey skipped because it conflicts with Markup capture")
        } else {
            desktopMagnifierHotKey.registerHotKey(modifiers: magnifier.modifiers, keyCode: magnifier.keyCode) { [weak self] _ in
                Task { @MainActor in self?.startDesktopMagnifier() }
            }
            log.info("Desktop magnifier hotkey registered: keyCode=\(magnifier.keyCode) modifiers=\(magnifier.modifiers)")
        }

        let pasteChord = Self.hotkeyConfig(
            for: AgentHotkeyCatalog.quickPaste,
            warnsAboutAppleScreenshotShortcuts: true
        )
        pasteChordHotKeyManager.registerHotKey(
            modifiers: pasteChord.modifiers,
            keyCode: pasteChord.keyCode
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleAgentPasteChord()
            }
        }
        log.info("Paste chord hotkey registered: keyCode=\(pasteChord.keyCode) modifiers=\(pasteChord.modifiers)")

        let targetLock = Self.hotkeyConfig(for: AgentHotkeyCatalog.captureTargetLock)
        captureTargetLockHotKey.registerHotKey(
            modifiers: targetLock.modifiers,
            keyCode: targetLock.keyCode
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let frontmost = NSWorkspace.shared.frontmostApplication
                self.lastAgentMenuSourceApplication = frontmost
                self.lockCaptureTarget(app: frontmost)
            }
        }

        let targetJump = Self.hotkeyConfig(for: AgentHotkeyCatalog.captureTargetJump)
        captureTargetJumpHotKey.registerHotKey(
            modifiers: targetJump.modifiers,
            keyCode: targetJump.keyCode
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.jumpToCaptureTarget()
            }
        }
        log.info(
            "Capture target hotkeys registered",
            detail: "lock=\(targetLock.keyCode) jump=\(targetJump.keyCode)"
        )

        let agentVoiceChord = Self.hotkeyConfig(for: AgentHotkeyCatalog.talkToAgents)
        let directShortcuts: [(HotKeyManager, AgentHotkeyAction, String)] = [
            (ssFullscreenHotKey, AgentHotkeyCatalog.fullscreenCapture, "fullscreen"),
            (ssRegionHotKey,     AgentHotkeyCatalog.regionCapture,     "region"),
        ]

        for (manager, action, mode) in directShortcuts {
            let settingsKey = action.id
            let config = Self.hotkeyConfig(for: action, warnsAboutAppleScreenshotShortcuts: true)
            if config.keyCode == captureChord.keyCode && config.modifiers == captureChord.modifiers {
                log.info("Direct screenshot hotkey skipped because it matches the capture chord: \(settingsKey)")
                continue
            }
            if config.keyCode == screenRecordChord.keyCode && config.modifiers == screenRecordChord.modifiers {
                log.info("Direct screenshot hotkey skipped because it matches the screen record chord: \(settingsKey)")
                continue
            }
            if config.keyCode == agentVoiceChord.keyCode && config.modifiers == agentVoiceChord.modifiers {
                log.info("Direct screenshot hotkey skipped because it matches the talk-to-agents chord: \(settingsKey)")
                continue
            }
            manager.registerHotKey(modifiers: config.modifiers, keyCode: config.keyCode) { _ in
                Task { @MainActor [weak self] in
                    await self?.handleAgentDirectScreenshot(mode: mode)
                }
            }
        }

        log.info("Direct screenshot hotkeys registered from shared settings (defaults: Hyper+3/4)")
    }

    private func registerMarkupSafetyHotkey() {
        guard !VoxOperatorTestProfile.isEnabled else { return }
        markupEmergencyHotKey.unregisterAll()
        let safety = Self.hotkeyConfig(for: AgentHotkeyCatalog.markupSafety)
        let shortcut = AgentHotkeyCatalog.markupSafety.currentConfig.displayString
        markupEmergencyHotKey.registerHotKey(
            modifiers: safety.modifiers,
            keyCode: safety.keyCode
        ) { [weak self] _ in
            Task { @MainActor in
                self?.forceDismissCaptureSurfaces(reason: shortcut)
                self?.broadcastMarkupEmergencyDismiss(reason: shortcut)
            }
        }
        log.info("Capture markup emergency hotkey registered", detail: "shortcut=\(shortcut)")
    }

    @MainActor
    private func forceDismissCaptureSurfaces(reason: String) {
        log.warning("Force dismissing capture surfaces", detail: reason)
        ScreenRecordingController.shared.dismissMarkupOverlaysForSafety(reason: reason)
        AgentCaptureMarkupController.shared.dismiss()
        DesktopMagnifierController.shared.dismissForSafety()
        CaptureIslandController.shared.dismiss(animated: false)
        CaptureFreezeStore.shared.clear()
    }

    @objc private func markupEmergencyDismissReceived(_ notification: Notification) {
        let reason = notification.object as? String ?? "shared emergency dismiss"
        forceDismissCaptureSurfaces(reason: reason)
    }

    private func broadcastMarkupEmergencyDismiss(reason: String) {
        DistributedNotificationCenter.default().postNotificationName(
            Self.markupEmergencyDismissNotification,
            object: reason,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    @MainActor
    private func startDesktopMagnifier() {
        DesktopMagnifierController.shared.startSelection()
    }

    private func handleAgentCaptureChord(
        initialMode: CaptureBarMode,
        startsMarkupEnabled: Bool = false
    ) async {
        if initialMode == .video {
            if await ScreenRecordingController.shared.stopIfRecording() {
                return
            }
        }

        guard !isAgentCaptureChordActive else { return }
        isAgentCaptureChordActive = true
        defer { isAgentCaptureChordActive = false }

        if startsMarkupEnabled {
            TalkieSharedSettings.set(true, forKey: CaptureDestinationSettings.markupEnabled)
            log.info("Markup capture destination enabled from hotkey")
        }

        let previousApp = NSWorkspace.shared.frontmostApplication
        if let previousApp, previousApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp.activate()
        }

        var hudInitialMode = initialMode
        if initialMode == .video {
            switch await ScreenRecordingController.shared.startReusableRecordingWithCountdown() {
            case .started, .cancelled:
                return
            case .needsSelection:
                break
            case .needsSelectionInMode(let mode):
                hudInitialMode = mode
            }
        }

        let chord: any CaptureChordController = CaptureHUDController()
        guard let result = await chord.beginChord(initialMode: hudInitialMode, options: .captureWithPeripherals) else {
            return
        }

        switch result {
        case .screenshot(let mode):
            _ = await executeAgentScreenshotCapture(mode: mode)
        case .screenshotMarkup(let mode):
            _ = await executeAgentScreenshotCapture(mode: mode, opensMarkup: true)
        case .screenshotRegion(let selection):
            _ = await executeAgentScreenshotCapture(
                mode: .region,
                preselectedRegion: selection.rect,
                regionBehavior: selection.behavior
            )
        case .screenshotMarkupRegion(let selection):
            _ = await executeAgentScreenshotCapture(
                mode: .region,
                preselectedRegion: selection.rect,
                regionBehavior: selection.behavior,
                opensMarkup: true
            )
        case .screenshotStagedWindow:
            _ = await executeAgentScreenshotCapture(mode: .window, windowBehavior: .cleanStage)
        case .screenshotMarkupStagedWindow:
            _ = await executeAgentScreenshotCapture(mode: .window, windowBehavior: .cleanStage, opensMarkup: true)
        case .screenRecord(let mode):
            await ScreenRecordingController.shared.startRecording(mode: mode)
        case .toggleCamera:
            AgentCameraBubbleController.shared.toggle()
        case .saveSelection:
            log.info("Selection note action ignored in Agent screenshot HUD")
        case .viewTray:
            log.info("Tray action ignored; tray is retired")
        case .pasteLastTray:
            log.info("Paste-last action ignored; tray is retired")
        }

        if result.isBackground,
           let previousApp,
           previousApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp.activate()
        }
    }

    func handleCompanionScreenshotShortcut() async {
        await handleAgentCaptureChord(initialMode: .screenshot)
    }

    func handleCompanionScreenRecordingShortcut() async {
        await handleAgentCaptureChord(initialMode: .video)
    }

    func handleCompanionRegionCaptureShortcut() async {
        await handleAgentDirectScreenshot(
            mode: "region",
            selectionOverlayVisibleInScreenCapture: true,
            confirmationVisibleInScreenCapture: true
        )
    }

    private func handleAgentDirectScreenshot(
        mode: String,
        selectionOverlayVisibleInScreenCapture: Bool? = nil,
        confirmationVisibleInScreenCapture: Bool? = nil
    ) async {
        guard !isAgentPasteChordSuppressingShortcutTriggers else {
            log.debug("Ignoring direct screenshot shortcut while Quick Paste HUD is active")
            return
        }

        let now = Date()
        if lastAgentDirectScreenshotMode == mode,
           now.timeIntervalSince(lastAgentDirectScreenshotAt) < 0.20 {
            return
        }
        lastAgentDirectScreenshotMode = mode
        lastAgentDirectScreenshotAt = now

        guard !isAgentDirectScreenshotCaptureActive else { return }
        isAgentDirectScreenshotCaptureActive = true
        defer { isAgentDirectScreenshotCaptureActive = false }

        switch mode {
        case "fullscreen":
            _ = await executeAgentScreenshotCapture(
                mode: .fullscreen,
                selectionOverlayVisibleInScreenCapture: selectionOverlayVisibleInScreenCapture,
                confirmationVisibleInScreenCapture: confirmationVisibleInScreenCapture
            )
        case "region":
            _ = await executeAgentScreenshotCapture(
                mode: .region,
                selectionOverlayVisibleInScreenCapture: selectionOverlayVisibleInScreenCapture,
                confirmationVisibleInScreenCapture: confirmationVisibleInScreenCapture
            )
        case "window":
            _ = await executeAgentScreenshotCapture(
                mode: .window,
                selectionOverlayVisibleInScreenCapture: selectionOverlayVisibleInScreenCapture,
                confirmationVisibleInScreenCapture: confirmationVisibleInScreenCapture
            )
        default:
            log.warning("Unknown Agent screenshot shortcut mode", detail: mode)
        }
    }

    @discardableResult
    private func executeAgentScreenshotCapture(
        mode: CaptureMode,
        preselectedRegion: CGRect? = nil,
        regionBehavior: RegionCaptureBehavior = .visibleContent,
        windowBehavior: WindowCaptureBehavior = .windowOnly,
        opensMarkup: Bool = false,
        selectionOverlayVisibleInScreenCapture: Bool? = nil,
        confirmationVisibleInScreenCapture: Bool? = nil
    ) async -> Bool {
        guard let result = await ScreenshotCaptureService.shared.captureStandalone(
            mode: mode,
            preselectedRegion: preselectedRegion,
            preselectedRegionBehavior: regionBehavior,
            windowBehavior: windowBehavior,
            // Visible by default, not only while Talkie itself is recording.
            // The selection overlay is the most legible part of a capture, and
            // hiding it from other recorders makes Talkie look like it did
            // nothing. Talkie's own recordings still exclude it via
            // `talkieScreenCaptureOverlayDidBecomeVisible`.
            selectionOverlayVisibleInScreenCapture: selectionOverlayVisibleInScreenCapture ?? true
        ) else {
            return false
        }

        let recordedLive = agentController?.recordLiveScreenshot(
            imageData: result.data,
            capturedAt: result.capturedAt,
            captureMode: result.captureMode,
            width: result.width,
            height: result.height,
            windowTitle: result.windowTitle,
            appName: result.appName,
            displayName: result.displayName
        ) ?? false

        let captureID = UUID()
        guard let persisted = AgentCaptureLibraryWriter.persistScreenshot(
            data: result.data,
            id: captureID,
            capturedAt: result.capturedAt,
            captureMode: result.captureMode,
            width: result.width,
            height: result.height,
            windowTitle: result.windowTitle,
            appName: result.appName,
            appBundleID: result.appBundleID,
            displayName: result.displayName
        ) else {
            log.error("Agent screenshot Library write failed")
            return recordedLive
        }

        ScreenRecordingController.shared.recordScreenshotHighlight(
            capturedAt: result.capturedAt,
            filename: persisted.filename,
            captureMode: result.captureMode,
            width: result.width,
            height: result.height,
            windowTitle: result.windowTitle,
            appName: result.appName,
            appBundleID: result.appBundleID,
            displayName: result.displayName
        )
        log.info(
            "Agent screenshot captured",
            detail: "mode=\(result.captureMode) file=\(persisted.filename) live=\(recordedLive)"
        )
        let item = AgentLiveTrayItem(
            id: captureID,
            kind: .screenshot,
            capturedAt: result.capturedAt,
            filename: persisted.filename,
            width: result.width,
            height: result.height,
            captureMode: result.captureMode,
            windowTitle: result.windowTitle,
            appName: result.appName,
            appBundleID: result.appBundleID,
            displayName: result.displayName,
            fileURL: persisted.fileURL
        )

        if !opensMarkup,
           routeScreenshotToCaptureTarget(
               item,
               near: screenshotPreviewAnchor(for: result)
           ) {
            return true
        }

        if opensMarkup {
            openMarkupForAgentCapture(item, captureRect: result.captureRect)
        } else {
            CaptureIslandController.shared.presentImmediate(
                item,
                near: screenshotPreviewAnchor(for: result),
                visibleInScreenCapture: confirmationVisibleInScreenCapture
            )
        }
        return true
    }

    private func routeScreenshotToCaptureTarget(
        _ item: AgentLiveTrayItem,
        near previewAnchor: NSPoint?
    ) -> Bool {
        let controller = CaptureTargetController.shared
        guard controller.isLocked else { return false }

        guard controller.stage(item) else {
            showToast(
                emoji: "⚠️",
                message: controller.lastFailure ?? "Could not queue screenshot",
                color: .systemOrange
            )
            refreshAgentMenuCacheAndPopover(reason: "capture-target-queue-failed")
            updateCaptureTargetMenuItems()
            return false
        }

        let dockPoint = CaptureTargetLockOverlayController.shared.dockingPoint(
            near: previewAnchor
        )
        CaptureIslandController.shared.presentCaught(
            item,
            near: previewAnchor,
            dockTo: dockPoint
        )
        SoundManager.shared.playCaptureCaught()
        log.info(
            "Screenshot staged without target activation",
            detail: "target=\(controller.appName ?? "unknown") queued=\(controller.captureCount)"
        )
        refreshAgentMenuCacheAndPopover(reason: "capture-target-queued")
        updateCaptureTargetMenuItems()
        return true
    }

    private func deliverPendingCaptures(
        _ captures: [AgentLiveTrayItem],
        to targetApp: NSRunningApplication?
    ) async -> Bool {
        guard !captures.isEmpty else { return true }
        guard let targetApp, !targetApp.isTerminated else { return false }

        log.info(
            "Delivering queued screenshots",
            detail: "target=\(targetApp.localizedName ?? "unknown") count=\(captures.count)"
        )

        for item in captures {
            guard let data = try? Data(contentsOf: item.fileURL) else {
                log.error("Queued screenshot is no longer readable", detail: item.fileURL.lastPathComponent)
                return false
            }

            writeScreenshotPasteboard(
                data: data,
                fileURL: item.fileURL,
                targetApp: targetApp
            )
            try? await Task.sleep(for: .milliseconds(80))

            guard simulateCmdV() else {
                log.error("Could not paste queued screenshot", detail: item.fileURL.lastPathComponent)
                return false
            }

            await CaptureTargetController.shared.recordSuccessfulPaste(itemID: item.id)
        }

        log.info("Queued screenshots delivered", detail: "count=\(captures.count) remaining=0")
        return true
    }

    private func openMarkupForAgentCapture(_ item: AgentLiveTrayItem, captureRect: CGRect?) {
        log.info("Opening agent screenshot in quick markup", detail: item.fileURL.lastPathComponent)
        AgentCaptureMarkupController.shared.open(item: item, captureRect: captureRect)
    }

    private func screenshotPreviewAnchor(for result: TalkieKit.CaptureResult) -> NSPoint {
        guard let rect = result.captureRect,
              rect.width > 1,
              rect.height > 1 else {
            return NSEvent.mouseLocation
        }
        return NSPoint(x: rect.maxX, y: rect.maxY)
    }

    private func handleAgentPasteChord() async {
        guard !isAgentPasteChordSuppressingShortcutTriggers else {
            log.debug("Ignoring Quick Paste chord while a previous Quick Paste trigger is settling")
            return
        }
        isAgentPasteChordActive = true
        pasteChordHotKeyManager.clearPressedState()
        defer {
            pasteChordHotKeyManager.clearPressedState()
            agentPasteChordSuppressesShortcutTriggersUntil = Date().addingTimeInterval(0.35)
            isAgentPasteChordActive = false
        }

        log.info("Quick Paste chord opened")

        let previousApp = NSWorkspace.shared.frontmostApplication
        if let previousApp, previousApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp.activate()
        }

        let controller = PasteChordController()
        guard let result = await controller.beginChord() else {
            log.info("Quick Paste chord cancelled")
            return
        }

        if result.format == .dragFile {
            beginFileDrag(item: result.item)
            return
        }

        if let previousApp, previousApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp.activate()
        }

        let shouldPaste = await executeAgentPaste(
            item: result.item,
            format: result.format,
            targetApp: previousApp
        )
        guard shouldPaste else { return }

        try? await Task.sleep(for: .milliseconds(80))
        _ = simulateCmdV()
    }

    @MainActor
    private func pasteLatestAgentScreenshot(previousApp: NSRunningApplication? = nil) async {
        log.info("Paste latest screenshot ignored; tray-based latest capture is retired")
    }

    private var isAgentPasteChordSuppressingShortcutTriggers: Bool {
        isAgentPasteChordActive || Date() < agentPasteChordSuppressesShortcutTriggersUntil
    }

    @MainActor
    private func executeAgentPaste(
        item: AgentLiveTrayItem,
        format: PasteFormat,
        targetApp: NSRunningApplication?
    ) async -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        switch format {
        case .image:
            guard item.isScreenshot,
                  let data = try? Data(contentsOf: item.fileURL),
                  let durableURL = durablePasteURL(for: item, data: data) else {
                return false
            }
            writeScreenshotPasteboard(data: data, fileURL: durableURL, targetApp: targetApp)
            log.info("Quick Paste: Agent screenshot image + markdown → clipboard")
            return true

        case .filePath:
            pasteboard.setString(item.fileURL.path, forType: .string)
            log.info("Quick Paste: Agent tray file path → clipboard")
            return true

        case .url:
            let urlString = "http://localhost:\(TalkieNetworkPorts.appHTTP)/tray/\(item.id.uuidString).png"
            pasteboard.setString(urlString, forType: .string)
            log.info("Quick Paste: Agent tray URL → clipboard")
            return true

        case .base64:
            guard item.isScreenshot,
                  let data = try? Data(contentsOf: item.fileURL) else {
                return false
            }
            pasteboard.setString("data:image/png;base64," + data.base64EncodedString(), forType: .string)
            log.info("Quick Paste: Agent screenshot base64 → clipboard")
            return true

        case .visionDescription:
            let fallback = agentPasteDescription(for: item, targetApp: targetApp)
            pasteboard.setString(fallback, forType: .string)
            log.info("Quick Paste: Agent tray fallback description → clipboard")
            return true

        case .dragFile:
            return false
        }
    }

    private func agentPasteDescription(
        for item: AgentLiveTrayItem,
        targetApp: NSRunningApplication?
    ) -> String {
        let mediaKind = item.isClip ? "screen recording" : "screenshot"
        let dimensions = "\(item.width)×\(item.height)"
        let source = [item.appName, item.windowTitle, item.displayName]
            .compactMap { value in
                let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed?.isEmpty == false ? trimmed : nil
            }
            .joined(separator: " · ")
        let target: String?
        if let trimmed = targetApp?.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty {
            target = trimmed
        } else {
            target = nil
        }
        return [
            "Talkie \(mediaKind)",
            source.isEmpty ? nil : source,
            dimensions,
            target.map { "target: \($0)" },
            item.fileURL.path
        ]
            .compactMap { $0 }
            .joined(separator: "\n")
    }

    private func durablePasteURL(for item: AgentLiveTrayItem, data: Data) -> URL? {
        ScreenshotStorage.saveStandalone(
            data,
            capturedAt: item.capturedAt,
            captureMode: item.captureMode,
            width: item.width,
            height: item.height,
            windowTitle: item.windowTitle,
            appName: item.appName,
            displayName: item.displayName
        )
    }

    private func writeScreenshotPasteboard(
        data: Data,
        fileURL: URL,
        targetApp: NSRunningApplication?
    ) {
        let markdown = screenshotMarkdown(for: fileURL, targetApp: targetApp)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(markdown, forType: .string)
        pasteboard.setData(data, forType: .png)
    }

    private func screenshotMarkdown(for fileURL: URL, targetApp: NSRunningApplication?) -> String {
        let path = fileURL.path
        if prefersInlineImageMarkdown(targetApp: targetApp) {
            return "![Talkie Capture](<\(path)>)"
        }
        return "[Talkie Capture](<\(path)>)"
    }

    private func prefersInlineImageMarkdown(targetApp: NSRunningApplication?) -> Bool {
        let haystack = [
            targetApp?.localizedName,
            targetApp?.bundleIdentifier
        ]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")

        return haystack.contains("codex")
    }

    @discardableResult
    private func simulateCmdV() -> Bool {
        guard PermissionManager.shared.hasAccessibilityPermission else {
            PermissionManager.shared.reportAccessibilityFailure()
            SoundManager.shared.playPasteBlocked()
            return false
        }

        let source = CGEventSource(stateID: .hidSystemState)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    @MainActor
    private func beginFileDrag(item: AgentLiveTrayItem) {
        let panel = FileDragPanel()
        panel.show(item: item)
        fileDragPanel = panel
    }

    private func forwardScreenshotDirectAction(mode: String) {
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("to.talkie.app.screenshotDirect"),
            object: mode,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func unregisterCaptureHotkeys() {
        screenshotHotKeyManager.unregisterAll()
        markupScreenshotHotKeyManager.unregisterAll()
        screenRecordHotKeyManager.unregisterAll()
        pasteChordHotKeyManager.unregisterAll()
        ssFullscreenHotKey.unregisterAll()
        ssRegionHotKey.unregisterAll()
        ssBufferHotKey.unregisterAll()
        ssShelfHotKey.unregisterAll()
        desktopMagnifierHotKey.unregisterAll()
        captureTargetLockHotKey.unregisterAll()
        captureTargetJumpHotKey.unregisterAll()
        markupEmergencyHotKey.unregisterAll()
    }

    /// Queue picker, Compose, and the DEBUG paste test — every binding comes
    /// from `AgentHotkeyCatalog`, so the Shortcuts settings page can rebind them.
    private func registerActionHotkeys() {
        guard !VoxOperatorTestProfile.isEnabled else { return }
        queuePickerHotKeyManager.unregisterAll()
        composeHotKeyManager.unregisterAll()

        let queuePicker = Self.hotkeyConfig(for: AgentHotkeyCatalog.queuePicker)
        queuePickerHotKeyManager.registerHotKey(
            modifiers: queuePicker.modifiers,
            keyCode: queuePicker.keyCode
        ) { [weak self] _ in  // Ignore timestamp for non-recording hotkeys
            self?.showQueuePicker()
        }
        log.info("Queue picker hotkey registered", detail: "shortcut=\(AgentHotkeyCatalog.queuePicker.currentConfig.displayString)")

        let compose = Self.hotkeyConfig(for: AgentHotkeyCatalog.compose)
        composeHotKeyManager.registerHotKey(
            modifiers: compose.modifiers,
            keyCode: compose.keyCode
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.sendSelectedTextToCompose()
            }
        }
        log.info("Compose hotkey registered", detail: "shortcut=\(AgentHotkeyCatalog.compose.currentConfig.displayString)")

        #if DEBUG
        debugPasteHotKeyManager.unregisterAll()
        let debugPaste = Self.hotkeyConfig(for: AgentHotkeyCatalog.debugPaste)
        debugPasteHotKeyManager.registerHotKey(
            modifiers: debugPaste.modifiers,
            keyCode: debugPaste.keyCode
        ) { [weak self] _ in  // Ignore timestamp for non-recording hotkeys
            Task { @MainActor in
                self?.testTextInserterPaste()
            }
        }
        log.debug("Debug paste hotkey registered", detail: "shortcut=\(AgentHotkeyCatalog.debugPaste.currentConfig.displayString)")
        #endif
    }

    private func registerSelectionQuickHotkey() {
        guard !VoxOperatorTestProfile.isEnabled else { return }
        let selectionQuickHotkey = LiveSettings.shared.selectionQuickHotkey
        speakSelectionHotKeyManager.registerHotKey(
            modifiers: selectionQuickHotkey.modifiers,
            keyCode: selectionQuickHotkey.keyCode
        ) { [weak self] _ in
            Task { @MainActor in
                log.info(
                    "Quick selection hotkey pressed",
                    detail: "shortcut=\(selectionQuickHotkey.displayString) enabled=\(Self.isSelectionQuickEnabled())"
                )
                await self?.speakSelectedText()
            }
        }

        let registrationDetail = [
            "shortcut=\(selectionQuickHotkey.displayString)",
            "keyCode=\(selectionQuickHotkey.keyCode)",
            "modifiers=\(selectionQuickHotkey.modifiers)"
        ].joined(separator: " ")
        if speakSelectionHotKeyManager.isRegistered {
            log.info("Quick selection hotkey registered", detail: registrationDetail)
        } else {
            log.error("Quick selection hotkey registration failed", detail: registrationDetail)
        }
    }

    /// Labels come from `AgentHotkeyCatalog` so the settings rows and the
    /// registration status line up on the same names.
    private func refreshHotkeyManagerDiagnostics(pttEnabled: Bool) {
        let catalog = AgentHotkeyCatalog.self
        var registrations: [HotkeyRegistration] = [
            HotkeyRegistration(action: catalog.toggleRecording, manager: hotKeyManager),
            HotkeyRegistration(action: catalog.queuePicker, manager: queuePickerHotKeyManager),
            HotkeyRegistration(action: catalog.compose, manager: composeHotKeyManager),
            HotkeyRegistration(action: catalog.speakSelection, manager: speakSelectionHotKeyManager),
            HotkeyRegistration(action: catalog.talkToAgents, manager: agentVoiceHotKeyManager),
        ]

        if Self.captureFeatureEnabled {
            registrations.append(HotkeyRegistration(action: catalog.screenshotChord, manager: screenshotHotKeyManager))
            registrations.append(HotkeyRegistration(action: catalog.markupScreenshotChord, manager: markupScreenshotHotKeyManager))
            registrations.append(HotkeyRegistration(action: catalog.screenRecordChord, manager: screenRecordHotKeyManager))
            registrations.append(HotkeyRegistration(action: catalog.quickPaste, manager: pasteChordHotKeyManager))
            registrations.append(HotkeyRegistration(action: catalog.fullscreenCapture, manager: ssFullscreenHotKey))
            registrations.append(HotkeyRegistration(action: catalog.regionCapture, manager: ssRegionHotKey))
            registrations.append(HotkeyRegistration(action: catalog.desktopMagnifier, manager: desktopMagnifierHotKey))
            registrations.append(HotkeyRegistration(action: catalog.captureTargetLock, manager: captureTargetLockHotKey))
            registrations.append(HotkeyRegistration(action: catalog.captureTargetJump, manager: captureTargetJumpHotKey))
        }
        registrations.append(HotkeyRegistration(action: catalog.markupSafety, manager: markupEmergencyHotKey))

        // Push-to-talk is live only when it is switched on, and it reports
        // through the gesture monitor when it is bound to a bare modifier.
        if pttEnabled {
            if catalog.pushToTalk.currentConfig.isModifierOnly {
                registrations.append(HotkeyRegistration(
                    action: catalog.pushToTalk,
                    isRegistered: modifierGestureMonitor.isRegistered(id: catalog.pushToTalk.id)
                ))
            } else {
                registrations.append(HotkeyRegistration(action: catalog.pushToTalk, manager: pttHotKeyManager))
            }
        }

        for action in AgentHotkeyCatalog.available where action.gesture == .doubleTap {
            registrations.append(HotkeyRegistration(
                action: action,
                isRegistered: modifierGestureMonitor.isRegistered(id: action.id)
            ))
        }

        #if DEBUG
        registrations.append(HotkeyRegistration(action: catalog.debugPaste, manager: debugPasteHotKeyManager))
        #endif
        Self.hotkeyRegistrations = registrations
    }

    /// Registration state for a catalog entry, for the settings rows.
    static func hotkeyRegistration(for action: AgentHotkeyAction) -> HotkeyRegistration? {
        hotkeyRegistrations.first { $0.actionID == action.id }
    }

    private func registerHotkeys() {
        let settings = LiveSettings.shared

        // Register toggle hotkey (press to start, press to stop)
        // The callback receives a precise timestamp from the Carbon callback for performance measurement
        hotKeyManager.registerHotKey(
            modifiers: settings.hotkey.modifiers,
            keyCode: settings.hotkey.keyCode
        ) { [weak self] timestamp in
            AgentConsole.critical("[HotKey] Toggle hotkey callback fired (dispatch: %dms)", timestamp.elapsedMs())
            guard let self else {
                AgentConsole.critical("[HotKey] ⚠️ self is nil in hotkey callback!")
                return
            }

            // Check for Cmd modifier as an EXTRA key beyond the configured hotkey.
            // Only trigger compose if Cmd is NOT already part of the hotkey modifiers.
            let commandHeld = NSEvent.modifierFlags.contains(.command)
            let hotkeyIncludesCmd = settings.hotkey.modifiers & UInt32(cmdKey) != 0
            if commandHeld && !hotkeyIncludesCmd && self.agentController.state == .idle {
                Task { @MainActor in
                    await self.sendSelectedTextToCompose()
                }
                return
            }

            self.toggleListening(interstitial: false, hotkeyTimestamp: timestamp)
        }

        // This profile runs beside the installed Agent: only its distinct
        // dictation chord is registered. Bare modifiers and unrelated default
        // chords could otherwise trigger both apps after Accessibility is granted.
        if VoxOperatorTestProfile.isEnabled {
            lastHotkey = settings.hotkey
            return
        }
        registerPushToTalk()

        // Register agent voice hotkey — default Hyper+T (⇧⌃⌥⌘T), rebindable from
        // the Shortcuts settings page. Press-and-hold semantics: press blooms the
        // floating instrument, release dismisses.
        // Unit 1 (TLK-020): mechanic only — no audio, no LLM yet.
        let agentVoice = Self.hotkeyConfig(for: AgentHotkeyCatalog.talkToAgents)
        agentVoiceHotKeyManager.registerHotKey(
            modifiers: agentVoice.modifiers,
            keyCode: agentVoice.keyCode,
            onPress: { _ in
                Task { @MainActor in
                    AgentVoiceController.shared.press()
                }
            },
            onRelease: {
                Task { @MainActor in
                    AgentVoiceController.shared.release()
                }
            }
        )
        log.info("Talk-to-agents hotkey registered", detail: "shortcut=\(AgentHotkeyCatalog.talkToAgents.currentConfig.displayString)")

        // Track what we registered to avoid needless re-registration
        lastHotkey = settings.hotkey
        lastPTTHotkey = settings.pttHotkey
        lastPTTEnabled = settings.pttEnabled
    }

    // MARK: - Push-to-talk

    /// Push-to-talk, in whichever form the binding takes: a bare modifier
    /// ("hold right ⌥") is read by the gesture monitor, a chord stays on Carbon.
    private func registerPushToTalk() {
        let settings = LiveSettings.shared
        pttHotKeyManager.unregisterAll()
        modifierGestureMonitor.unregister(id: AgentHotkeyCatalog.pushToTalk.id)

        guard settings.pttEnabled else { return }

        let config = settings.pttHotkey
        guard let modifier = config.modifierKey else {
            pttHotKeyManager.registerHotKey(
                modifiers: config.modifiers,
                keyCode: config.keyCode,
                onPress: { [weak self] timestamp in
                    guard let self else { return }
                    Task { @MainActor in
                        await self.pttHoldBegan(hotkeyTimestamp: timestamp)
                    }
                },
                onRelease: { [weak self] in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        self.pttHoldEnded()
                    }
                }
            )
            return
        }

        modifierGestureMonitor.register(
            id: AgentHotkeyCatalog.pushToTalk.id,
            modifier: modifier,
            onHoldBegan: { [weak self] timestamp in
                guard let self else { return }
                Task { @MainActor in
                    await self.pttHoldBegan(hotkeyTimestamp: timestamp)
                }
            },
            onHoldEnded: { [weak self] in
                Task { @MainActor in self?.pttHoldEnded() }
            },
            onAborted: { [weak self] in
                Task { @MainActor in self?.pttAborted() }
            }
        )
        log.info("Push-to-talk registered on a bare modifier", detail: "key=\(modifier.displayString)")
    }

    /// Double-tap gestures from the catalog. Each is a bare modifier, so the
    /// monitor owns them; the action is chosen by catalog id.
    private func registerGestureHotkeys() {
        guard !VoxOperatorTestProfile.isEnabled else { return }
        for action in AgentHotkeyCatalog.available where action.gesture == .doubleTap {
            modifierGestureMonitor.unregister(id: action.id)

            let config = action.currentConfig
            guard let modifier = config.modifierKey else {
                log.warning(
                    "Gesture binding is not a single modifier key — skipping",
                    detail: "id=\(action.id) keys=\(config.displayString)"
                )
                continue
            }

            modifierGestureMonitor.register(id: action.id, modifier: modifier, onDoubleTap: { [weak self] in
                Task { @MainActor in
                    self?.handleDoubleTapGesture(action.id)
                }
            })
        }
    }

    private func handleDoubleTapGesture(_ id: String) {
        switch id {
        case AgentHotkeyCatalog.pttLatch.id:
            pttLatchDoubleTapped()
        case AgentHotkeyCatalog.screenshotDoubleTap.id:
            guard Self.captureFeatureEnabled else {
                log.info("Screenshot double-tap ignored — capture is disabled")
                return
            }
            Task { @MainActor in
                await self.handleAgentCaptureChord(initialMode: .screenshot)
            }
        case AgentHotkeyCatalog.talkToAgentsDoubleTap.id:
            AgentVoiceController.shared.startLatchedTransmission()
        default:
            log.warning("Unhandled double-tap gesture", detail: "id=\(id)")
        }
    }

    /// Hands-free latch: double-tap the push-to-talk key to keep recording
    /// without holding it, tap the key again to stop and transcribe.
    private var pttLatched = false

    private func pttHoldBegan(hotkeyTimestamp: HotKeyTimestamp) async {
        guard !pttLatched else { return }
        await agentController.pttStart(hotkeyTimestamp: hotkeyTimestamp)
    }

    private func pttHoldEnded() {
        pttLatched = false
        agentController.pttStop()
    }

    /// A tap, or a hold cut short by another key. While latched, a tap means
    /// "stop and transcribe"; otherwise there was no speech worth keeping.
    private func pttAborted() {
        if pttLatched {
            pttLatched = false
            agentController.pttStop()
        } else {
            agentController.cancelListening()
        }
    }

    private func pttLatchDoubleTapped() {
        guard LiveSettings.shared.pttEnabled else { return }

        switch agentController.state {
        case .idle:
            pttLatched = true
            log.info("Hands-free dictation latched")
            Task { @MainActor in
                await agentController.pttStart()
            }
        case .listening:
            pttLatched = false
            log.info("Hands-free dictation released")
            agentController.pttStop()
        case .transcribing, .routing, .refining:
            break  // Processing: leave the pipeline alone
        }
    }

    @objc private func hotkeyDidChange() {
        guard BootSequence.shared.isComplete else { return }

        let settings = LiveSettings.shared
        AgentConsole.critical("[HotKey] hotkeyDidChange: re-registering (keyCode=%d, modifiers=%d)", settings.hotkey.keyCode, settings.hotkey.modifiers)
        log.info("Received .hotkeyDidChange notification")
        log.debug("Current hotkey: \(settings.hotkey.displayString) (keyCode=\(settings.hotkey.keyCode), modifiers=\(settings.hotkey.modifiers))")

        // Unregister old hotkeys and register new ones
        hotKeyManager.unregisterAll()
        pttHotKeyManager.unregisterAll()
        speakSelectionHotKeyManager.unregisterAll()
        agentVoiceHotKeyManager.unregisterAll()
        unregisterCaptureHotkeys()
        registerHotkeys()
        registerActionHotkeys()
        registerSelectionQuickHotkey()
        registerCaptureHotkeys()
        registerMarkupSafetyHotkey()
        registerGestureHotkeys()

        // Track current config for debounce comparison
        lastHotkey = settings.hotkey
        lastPTTHotkey = settings.pttHotkey
        lastPTTEnabled = settings.pttEnabled
        lastSelectionQuickHotkey = settings.selectionQuickHotkey

        refreshHotkeyManagerDiagnostics(pttEnabled: settings.pttEnabled)

        // Update menu item key equivalent
        updateMenuKeyEquivalent()
    }

    @objc private func userDefaultsDidChange() {
        guard BootSequence.shared.isComplete else { return }

        // UserDefaults.didChangeNotification fires on every write, not just hotkey settings.
        // Only re-register if the hotkey config actually changed.
        let settings = LiveSettings.shared
        guard settings.hotkey != lastHotkey ||
              settings.pttHotkey != lastPTTHotkey ||
              settings.pttEnabled != lastPTTEnabled ||
              settings.selectionQuickHotkey != lastSelectionQuickHotkey else {
            return  // No change
        }

        log.info("Hotkey config changed via UserDefaults — re-registering")
        hotkeyDidChange()
    }

    /// The main app is recording a new binding, so its keystrokes must not
    /// reach the gesture monitor: pressing right ⌥ to record it would also
    /// start a dictation.
    @objc private func hotkeyRecordingDidChange(_ notification: Notification) {
        let isRecording = (notification.object as? String) == "1"
        modifierGestureMonitor.setSuspended(isRecording)
    }

    @objc private func sharedHotkeysDidChange(_ notification: Notification) {
        // The write came from the other app, so our in-memory copy of every
        // binding is stale. Re-read the ones LiveSettings caches; the gesture
        // bindings are read straight from the shared suite at registration.
        let settings = LiveSettings.shared
        Self.reloadSharedHotkey(AgentSettingsKey.selectionQuickHotkey, current: settings.selectionQuickHotkey) {
            settings.selectionQuickHotkey = $0
        }
        Self.reloadSharedHotkey(AgentSettingsKey.pttHotkey, current: settings.pttHotkey) {
            settings.pttHotkey = $0
        }
        Self.reloadSharedHotkey(AgentSettingsKey.hotkey, current: settings.hotkey) {
            settings.hotkey = $0
        }

        let pttEnabled = TalkieSharedSettings.bool(forKey: AgentSettingsKey.pttEnabled)
        if settings.pttEnabled != pttEnabled {
            settings.pttEnabled = pttEnabled
        }

        if let action = notification.object as? String {
            log.info("Shared hotkey change received for \(action) — refreshing registrations")
        } else {
            log.info("Shared hotkey change received — refreshing registrations")
        }

        hotkeyDidChange()
    }

    private func updateMenuKeyEquivalent() {
        guard let menu = agentStatusMenu else {
            return
        }

        guard let recordItem = menu.items.first(where: { $0.action == #selector(toggleListeningFromMenu) }) else {
            return
        }

        let settings = LiveSettings.shared
        let config = settings.hotkey

        // Update modifiers
        var modifiers: NSEvent.ModifierFlags = []
        if config.modifiers & UInt32(cmdKey) != 0 { modifiers.insert(.command) }
        if config.modifiers & UInt32(optionKey) != 0 { modifiers.insert(.option) }
        if config.modifiers & UInt32(controlKey) != 0 { modifiers.insert(.control) }
        if config.modifiers & UInt32(shiftKey) != 0 { modifiers.insert(.shift) }

        recordItem.keyEquivalentModifierMask = modifiers

        // Update key equivalent (simplified - just common keys)
        let keyMap: [UInt32: String] = [
            0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x",
            8: "c", 9: "v", 11: "b", 12: "q", 13: "w", 14: "e", 15: "r",
            16: "y", 17: "t", 31: "o", 32: "u", 34: "i", 35: "p", 37: "l",
            38: "j", 40: "k", 45: "n", 46: "m"
        ]
        recordItem.keyEquivalent = keyMap[config.keyCode] ?? ""

        // Update tooltip too
        updateStatusBarTooltip()
    }

    private func updateStatusBarTooltip() {
        guard let button = statusItem.button else { return }
        let shortcut = LiveSettings.shared.hotkey.displayString
        button.toolTip = "Talkie Agent \(Self.statusItemVersionLabel) (\(shortcut) to record)"
    }

    @objc private func toggleListeningFromMenu() {
        toggleListening(interstitial: false, hotkeyTimestamp: nil)
    }

    @objc private func cycleCaptureIndicator(_ sender: NSMenuItem) {
        CursorMicrophoneIndicator.shared.cycleCaptureTreatment()
        sender.title = "Cycle Capture Indicator: \(CursorMicrophoneIndicator.shared.captureTreatmentName)"
    }

    @objc private func captureScreenshotFromMenu() {
        Task { @MainActor [weak self] in
            await self?.handleAgentCaptureChord(initialMode: .screenshot)
        }
    }

    @objc private func captureScreenRecordingFromMenu() {
        Task { @MainActor [weak self] in
            await self?.handleAgentCaptureChord(initialMode: .video)
        }
    }

    private func toggleListening(interstitial: Bool, hotkeyTimestamp: HotKeyTimestamp? = nil) {
        guard let agentController else {
            log.warning("Recording toggle requested before audio engine was ready")
            return
        }

        log.debug("toggleListening called: interstitial=\(interstitial)")
        Task {
            log.debug("Calling agentController.toggleListening...")
            await agentController.toggleListening(interstitial: interstitial, hotkeyTimestamp: hotkeyTimestamp)
            log.debug("agentController.toggleListening completed")
        }
    }

    private func trackSelectionSourceApp() {
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalSelectionSourceApp = frontApp
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else {
                return
            }

            self.lastExternalSelectionSourceApp = app
        }
    }

    private func selectionSourceApp() -> NSRunningApplication? {
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            return frontApp
        }

        return lastExternalSelectionSourceApp
    }

    /// Capture selected text from the frontmost app and open Talkie Compose with it.
    /// Selected text is a nice-to-have — Compose always opens, with or without text.
    private func sendSelectedTextToCompose() async {
        log.info("Attempting to capture selected text for Compose")

        let sourceApp = selectionSourceApp()

        // Try to get selected text — AX first, then clipboard fallback for terminals
        let selectedText: String?
        if let text = ContextCaptureService.shared.getSelectedText(in: sourceApp) {
            selectedText = text
        } else {
            selectedText = await ContextCaptureService.shared.getSelectedTextViaClipboard(in: sourceApp)
        }

        if let text = selectedText, !text.isEmpty {
            log.info("Captured \(text.count) chars - opening Talkie Compose")

            if let encodedText = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let url = URL(string: "\(TalkieEnvironment.current.talkieURLScheme)://compose?text=\(encodedText)") {
                TalkieAppOpener.open(url)
                return
            }
        }

        // No text or encoding failed — still open Compose
        log.debug("No selected text found - opening Compose without text")
        if let url = URL(string: "\(TalkieEnvironment.current.talkieURLScheme)://compose") {
            TalkieAppOpener.open(url)
        }
    }

    /// Capture selected text from the frontmost app and ask Talkie to speak it.
    /// True while the readout source picker owns the screen. See `speakSelectedText`.
    private var isReadoutPickerActive = false

    private func speakSelectedText() async {
        guard Self.isSelectionQuickEnabled() else {
            log.info("Quick selection ignored: feature disabled")
            selectionFeedbackController.show(
                SelectionFeedbackMessage(
                    title: "Quick Selection is off",
                    detail: "Turn it on in Talkie Settings > Selection.",
                    tone: .warning,
                    actionTitle: nil,
                    action: nil
                ),
                duration: 1.8
            )
            return
        }

        // One picker at a time. Every press builds a fresh `ReadoutHUDPicker`
        // with its own panel and its own CGEvent tap, and two taps both
        // swallowing keyDown means neither HUD answers the keyboard.
        guard !isReadoutPickerActive else {
            log.info("Quick selection ignored: readout picker already open")
            return
        }

        // End the previous readout before a new picker or preparation claims
        // the shared HUD. Finishing playback callbacks run synchronously.
        ReadoutHUD.shared.dismiss()
        speechPlaybackController.stop()

        log.info("Attempting to capture selected text for speech")

        let sourceApp = selectionSourceApp()
        let context = ReadoutContext(
            sourceApp: sourceApp,
            sourceWindowTitle: nil,
            mouseLocation: NSEvent.mouseLocation,
            triggeredAt: Date()
        )

        // The HUD is the explanation now — it names the source and the reason
        // in place, so the old "couldn't grab selected text" toast that used
        // to precede a surprise region picker is gone.
        let router = ReadoutRouter.standard(picker: ReadoutHUDPicker())

        // Stage 1 runs inline on this task: deferring the Accessibility read
        // further would sample the selection long after the hotkey, which is
        // long enough for a click to collapse it.
        if let resolved = await router.resolveHighlighted(in: context) {
            runSpeakSelectionPipeline(text: resolved.text, sourceApp: sourceApp, source: resolved.kind)
            return
        }

        // No highlight. Offer whatever sources are available. The router
        // returns nil either because nothing was on offer or because the user
        // dismissed the picker; only the former deserves a toast.
        isReadoutPickerActive = true
        Task { @MainActor in
            defer { self.isReadoutPickerActive = false }
            guard router.hasFallbackCandidates(in: context) else {
                log.info("Quick selection aborted: no selection and no fallback sources")
                selectionFeedbackController.show(
                    SelectionFeedbackMessage(
                        title: "Nothing to read",
                        detail: "Highlight some text, or copy it first.",
                        tone: .warning,
                        actionTitle: nil,
                        action: nil
                    ),
                    duration: 1.8
                )
                return
            }

            guard let selection = await router.resolveFallback(in: context) else { return }
            runSpeakSelectionPipeline(
                text: selection.resolved.text,
                sourceApp: sourceApp,
                source: selection.resolved.kind,
                forcedMode: selection.forcedMode,
                forcedVoiceId: selection.forcedVoiceId
            )
        }
    }

    private static func isSelectionQuickEnabled() -> Bool {
        TalkieSharedSettings.object(forKey: AgentSettingsKey.selectionEnabled) as? Bool ?? true
    }

    /// Shared downstream pipeline: LLM prep → TTS → persistence.
    /// Callers are responsible for having produced a non-empty trimmed `text`.
    /// `forcedMode` / `forcedVoiceId` are the readout HUD's confirm-step overrides.
    /// Both nil on the fast path, where nothing was asked and the defaults stand.
    private func runSpeakSelectionPipeline(
        text: String,
        sourceApp: NSRunningApplication?,
        source: ReadoutSourceKind,
        forcedMode: SelectionQuickResult.Mode? = nil,
        forcedVoiceId: String? = nil
    ) {
        let sourceLabel = sourceApp?.localizedName ?? "Current App"
        log.info(
            "Quick selection started",
            detail: "app=\(sourceLabel) chars=\(text.count) source=\(source.logLabel)"
        )

        ReadoutSession.shared.prepare { [self] in
            let startTime = CFAbsoluteTimeGetCurrent()
            let recordingId = UUID()

            // One surface for the whole readout. On the fallback path the panel
            // is already up from the source picker and just steps forward; on the
            // fast path this is where it appears.
            ReadoutHUD.shared.presentIfNeeded(at: NSEvent.mouseLocation)
            ReadoutHUD.shared.setPreparing("Working", sourceLabel: source.hudSourceLabel)

            // Kick off screenshot capture in parallel (async, just the source window)
            let screenshotTask: Task<RecordingScreenshot?, Never>?
            if let app = sourceApp,
               TalkieSharedSettings.object(forKey: AgentSettingsKey.selectionCaptureScreenshot) as? Bool ?? false {
                screenshotTask = Task.detached {
                    await Self.captureWindowScreenshotAsync(for: app, recordingId: recordingId)
                }
            } else {
                screenshotTask = nil
            }
            defer { screenshotTask?.cancel() }

            do {
                // LLM processing
                let result = try await SelectionQuickProcessor.shared.process(
                    text: text,
                    sourceApp: sourceApp,
                    forcedMode: forcedMode
                )
                try Task.checkCancellation()
                let statusTitle: String
                switch result.mode {
                case .verbatim:
                    statusTitle = "Reading"
                case .summary:
                    statusTitle = "Summarizing"
                case .explanation:
                    statusTitle = "Explaining"
                }
                let processingMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
                log.info(
                    "Quick selection prepared",
                    detail: "mode=\(String(describing: result.mode)) inputChars=\(text.count) outputChars=\(result.text.count) ms=\(processingMs)"
                )

                ReadoutHUD.shared.setPreparing(statusTitle)

                // TTS readback (measure precisely). Persistence should not depend
                // on audio playback: if TTS fails, this is still a valid capture.
                let ttsStart = CFAbsoluteTimeGetCurrent()
                let playbackResult: SelectionSpeechPlaybackResult?
                let ttsError: String?
                do {
                    let completedPlayback = try await speechPlaybackController.speakSelection(
                        result.text,
                        forcedVoiceId: forcedVoiceId
                    )
                    try Task.checkCancellation()
                    playbackResult = completedPlayback
                    ttsError = nil
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    playbackResult = nil
                    ttsError = error.localizedDescription
                    log.error("Quick selection TTS failed", detail: error.localizedDescription, error: error)
                    ReadoutHUD.shared.showFailure("Couldn't speak that. Saved to captures.")
                }
                let ttsMs = Int((CFAbsoluteTimeGetCurrent() - ttsStart) * 1000)

                // Hand the readout to the session so the HUD can vary it — a
                // different mode, a different voice — without a second hotkey.
                ReadoutSession.shared.begin(
                    sourceText: text,
                    sourceApp: sourceApp,
                    spokenText: result.text,
                    mode: result.mode,
                    voiceId: playbackResult?.voiceId
                )
                if playbackResult != nil {
                    ReadoutHUD.shared.enterSpeaking(sourceText: text)
                    ReadoutHUD.shared.updateReadout(
                        mode: result.mode,
                        voiceId: playbackResult?.voiceId
                    )
                }

                // Collect screenshot (should be done by now — it runs in parallel)
                let screenshot = await screenshotTask?.value

                // Store as a Selection TalkieObject
                let endToEndMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
                let storedVoiceId = TalkieSharedSettings.string(forKey: AgentSettingsKey.selectionTTSVoiceId)
                    ?? TalkieSharedSettings.string(forKey: AgentSettingsKey.selectedTTSVoiceId)
                    ?? "system"
                let voiceId = playbackResult?.voiceId ?? (storedVoiceId.hasPrefix("kokoro:") ? "system" : storedVoiceId)
                storeSelectionObject(
                    recordingId: recordingId,
                    inputText: text,
                    outputText: result.text,
                    result: result,
                    sourceApp: sourceApp,
                    voiceId: voiceId,
                    processingMs: processingMs,
                    ttsMs: ttsMs,
                    endToEndMs: endToEndMs,
                    screenshot: screenshot,
                    ttsError: ttsError
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                log.error("Speak selection failed", detail: error.localizedDescription, error: error)
                ReadoutHUD.shared.showFailure(error.localizedDescription)
            }
        }
    }

    @objc private func speakSelectionFromMenu() {
        Task { @MainActor in
            await speakSelectedText()
        }
    }

    private func storeSelectionObject(
        recordingId: UUID,
        inputText: String,
        outputText: String,
        result: SelectionQuickResult,
        sourceApp: NSRunningApplication?,
        voiceId: String,
        processingMs: Int,
        ttsMs: Int,
        endToEndMs: Int,
        screenshot: RecordingScreenshot?,
        ttsError: String? = nil
    ) {
        let keepHistoryEnabled = TalkieSharedSettings.object(forKey: AgentSettingsKey.selectionKeepHistory) as? Bool ?? true
        guard keepHistoryEnabled || result.shouldPersist else {
            return
        }

        // Build service call records
        var calls: [ServiceCallRecord] = []

        // LLM call (if not verbatim)
        if let prompt = result.systemPrompt, result.mode != .verbatim {
            var messages: [ServiceCallMessage] = []
            messages.append(ServiceCallMessage(role: "system", content: prompt))
            messages.append(ServiceCallMessage(role: "user", content: inputText))

            calls.append(ServiceCallRecord(
                kind: "llm",
                provider: result.llmProvider ?? "unknown",
                model: result.llmModel,
                endpoint: "chat/completions",
                messages: messages,
                response: outputText,
                latencyMs: result.llmLatencyMs,
                status: "success"
            ))
        }

        // TTS call
        let ttsProvider: String
        let ttsModel: String?
        if voiceId.hasPrefix("openai:") {
            ttsProvider = "openai"
            ttsModel = OpenAISpeechService.model
        } else if voiceId.hasPrefix("elevenlabs:") {
            ttsProvider = "elevenlabs"
            ttsModel = ElevenLabsSpeechService.model
        } else {
            ttsProvider = "apple"
            ttsModel = nil
        }

        calls.append(ServiceCallRecord(
            kind: "tts",
            provider: ttsProvider,
            model: ttsModel,
            endpoint: "audio/speech",
            inputText: String(outputText.prefix(500)),
            latencyMs: ttsMs,
            status: ttsError == nil ? "success" : "failed",
            error: ttsError
        ))

        let metadata = RecordingMetadata(
            app: AppContext(
                bundleId: sourceApp?.bundleIdentifier,
                name: sourceApp?.localizedName,
                windowTitle: nil
            ),
            performance: PerformanceMetrics(
                engineMs: processingMs,
                endToEndMs: endToEndMs
            ),
            selection: SelectionInfo(
                inputText: inputText,
                mode: result.mode.rawValue,
                voiceId: voiceId,
                delivery: ttsError == nil ? "speak" : "capture",
                llmPrompt: result.prompt,
                llmResponse: result.mode != .verbatim ? outputText : nil,
                llmModel: result.llmModel,
                llmProvider: result.llmProvider,
                processingMs: processingMs,
                endToEndMs: endToEndMs,
                contextRuleName: result.contextRuleName
            ),
            serviceCalls: calls
        )

        var recording = LiveRecording(
            id: recordingId,
            text: outputText,
            duration: 0,
            transcriptionStatus: "success"
        )
        recording.type = "selection"
        recording.source = "live"
        recording.sourceDeviceId = nil
        recording.metadataJSON = metadata.toJSON()

        if let screenshot {
            let assets = TalkieObjectAssets(screenshots: [screenshot])
            recording.assetsJSON = assets.toJSON()
        }

        if let id = UnifiedDatabase.store(recording) {
            log.info("Selection stored", detail: "id=\(id.uuidString.prefix(8)) mode=\(result.mode.rawValue) chars=\(outputText.count) screenshot=\(screenshot != nil)")
            TalkieAgentXPCService.shared.notifyDictationAdded()
        } else {
            log.warning("Failed to store selection object")
        }
    }

    /// Async window screenshot capture — runs on a detached task, captures just the source app window
    private static func captureWindowScreenshotAsync(for app: NSRunningApplication, recordingId: UUID) async -> RecordingScreenshot? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            // Find the frontmost (topmost in window order) window for this app
            // SCShareableContent returns windows in front-to-back order
            guard let window = content.windows
                .filter({
                    $0.owningApplication?.processID == app.processIdentifier
                    && $0.isOnScreen
                    && $0.frame.width > 100
                    && $0.frame.height > 100
                })
                .first  // First match = frontmost window
            else {
                return nil
            }

            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.captureResolution = .best
            config.scalesToFit = false
            // Let ScreenCaptureKit auto-size to the window at native resolution
            // Don't set explicit width/height — that can cause full-display capture

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

            // Encode directly from CGImage; NSBitmapImageRep can lose orientation context in the round-trip.
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, cgImage, nil)
            guard CGImageDestinationFinalize(dest) else { return nil }
            guard let savedURL = ScreenshotStorage.save(
                data as Data,
                recordingId: recordingId,
                timestampMs: 0,
                capturedAt: Date(),
                captureMode: "window",
                width: cgImage.width,
                height: cgImage.height,
                windowTitle: window.title,
                appName: app.localizedName
            ) else { return nil }

            return RecordingScreenshot(
                filename: savedURL.lastPathComponent,
                timestampMs: 0,
                captureMode: "window",
                width: cgImage.width,
                height: cgImage.height,
                windowTitle: window.title,
                appName: app.localizedName
            )
        } catch {
            Log(.system).warning("Selection screenshot failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func selectionCaptureUserInfo() async -> [AnyHashable: Any]? {
        let sourceApp = selectionSourceApp()
        let selectedText: String?
        if let text = ContextCaptureService.shared.getSelectedText(in: sourceApp) {
            selectedText = text
        } else {
            selectedText = await ContextCaptureService.shared.getSelectedTextViaClipboard(in: sourceApp)
        }

        guard let text = selectedText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }

        return [
            "selectionText": text,
            "selectionAppName": sourceApp?.localizedName ?? "",
            "selectionBundleID": sourceApp?.bundleIdentifier ?? "",
            "selectionWindowTitle": sourceApp?.localizedName ?? ""
        ]
    }

    @objc private func rebootAudioSystem() {
        log.info("════════════════════════════════════════════════════════════")
        log.info("🔄 MANUAL AUDIO REBOOT requested from menu")
        log.info("════════════════════════════════════════════════════════════")
        Task { @MainActor in
            // Show "rebooting" toast
            showToast(emoji: "🔄", message: "Rebooting audio...", color: .systemBlue)

            // Perform reboot and get result
            let result = await agentController.rebootAudio()

            // Show result toast after a brief delay so user sees the transition
            try? await Task.sleep(for: .milliseconds(300))

            switch result {
            case .success:
                showToast(emoji: "✅", message: "Audio ready", color: .systemGreen)
            case .successDegraded:
                showToast(emoji: "⚠️", message: "Audio ready (HAL slow)", color: .systemOrange)
            case .failed:
                showToast(emoji: "❌", message: "Audio reboot failed", color: .systemRed)
            }
        }
    }

    @objc private func showHistory() {
        // Show lightweight history panel within TalkieAgent
        HistoryPanelController.shared.show()
    }

    @objc private func showAgentHome() {
        AgentHomeController.shared.show()
    }

    @objc private func openTalkie() {
        guard TalkieAppOpener.openApp() else {
            log.warning(
                "Could not open Talkie",
                detail: "bundleId=\(TalkieEnvironment.current.talkieBundleId)"
            )
            return
        }

        log.info(
            "Opening Talkie",
            detail: "environment=\(TalkieEnvironment.current.rawValue)"
        )
    }

    // MARK: - Recent Dictations

    @objc private func copyRecentDictation(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        copyRecentDictationText(text)
    }

    private func copyRecentDictationText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        log.info("Copied dictation to clipboard: \(text.prefix(30))...")
    }

    // MARK: - NSMenuDelegate

    nonisolated func menuWillOpen(_ menu: NSMenu) {
        Task { @MainActor in
            self.updateRecordingMenuItem(isRecording: self.agentController?.state == .listening)
            self.updateRecentMenu()
            self.updatePermissionsMenuItem()
            if #available(macOS 14.4, *) {
                MeetingMenuController.shared.refresh()
            }
        }
    }

    private func updatePermissionsMenuItem() {
        guard let menu = agentStatusMenu,
              let permissionsItem = menu.items.first(where: { $0.action == #selector(showPermissions) }) else {
            return
        }

        // Refresh permission state and update menu item
        PermissionManager.shared.refreshAll()
        if PermissionManager.shared.allRequiredGranted {
            permissionsItem.title = "Permissions..."
        } else {
            permissionsItem.title = "⚠️ Permissions..."
        }
    }

    private func updateRecentMenu() {
        guard let menu = agentStatusMenu,
              let recentItem = menu.items.first(where: { $0.title == "Recent" }),
              let submenu = recentItem.submenu else { return }

        submenu.removeAllItems()

        let store = DictationStore.shared
        let recent = Array(store.utterances.prefix(5))

        if recent.isEmpty {
            let emptyItem = NSMenuItem(title: "No recent dictations", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            submenu.addItem(emptyItem)
        } else {
            for (index, utterance) in recent.enumerated() {
                let displayText = Self.truncatedMenuText(utterance.text, limit: 40)
                let timeAgo = utterance.timestamp.timeAgoShort

                let item = NSMenuItem(
                    title: displayText,
                    action: #selector(copyRecentDictation(_:)),
                    keyEquivalent: index < 3 ? "\(index + 1)" : ""
                )
                if index < 3 {
                    item.keyEquivalentModifierMask = [.control, .option]
                }
                item.target = self
                item.representedObject = utterance.text
                item.toolTip = "\(timeAgo) • Click to copy"
                submenu.addItem(item)
            }

            submenu.addItem(NSMenuItem.separator())
            let showAllItem = NSMenuItem(title: "Show All History...", action: #selector(showHistory), keyEquivalent: "")
            showAllItem.target = self
            submenu.addItem(showAllItem)
        }
    }

    @objc private func toggleFloatingPill(_ sender: NSMenuItem) {
        floatingPill.toggle()
        sender.state = floatingPill.isVisible ? .on : .off
    }

    private func configureSelectionFeedback() {
        // These callbacks are shared with agent-reply speech, which has no HUD of
        // its own — hence the `isActive` check rather than routing everything to
        // the readout panel.
        speechPlaybackController.onPlaybackStarted = { [weak self] in
            if ReadoutHUD.shared.isActive {
                // Only a rework lands here with a live session — the first
                // take is driven by the pipeline, which knows the source text
                // a beat later and would otherwise size the panel twice.
                if let sourceText = ReadoutSession.shared.sourceTextForDisplay {
                    ReadoutHUD.shared.enterSpeaking(sourceText: sourceText)
                }
                return
            }
            self?.showSelectionFeedback(
                title: "Speaking",
                detail: nil,
                tone: .active,
                actionTitle: nil,
                action: nil
            )
        }

        speechPlaybackController.onPlaybackFinished = { [weak self] in
            // A rework stops the player on its way to starting the next take;
            // that is not the readout ending, so leave the HUD up.
            guard !ReadoutSession.shared.isReworking else { return }
            log.info("Quick selection playback finished")
            ReadoutSession.shared.end()
            ReadoutHUD.shared.dismiss()
            self?.selectionFeedbackController.dismiss()
        }

        ReadoutSession.shared.onStatus = { [weak self] title, tone in
            guard !ReadoutHUD.shared.isActive else {
                ReadoutHUD.shared.setPreparing(title)
                return
            }
            self?.showSelectionFeedback(
                title: title,
                detail: nil,
                tone: tone,
                actionTitle: nil,
                action: nil
            )
        }
    }

    private func showSelectionFeedback(
        title: String,
        detail: String?,
        tone: SelectionFeedbackMessage.Tone,
        actionTitle: String?,
        action: (() -> Void)?
    ) {
        selectionFeedbackController.show(
            SelectionFeedbackMessage(
                title: title,
                detail: detail,
                tone: tone,
                actionTitle: actionTitle,
                action: action
            )
        )
    }

    // MARK: - Toast Notifications

    /// Show a brief toast notification to the user
    /// - Parameters:
    ///   - emoji: Emoji to display
    ///   - message: Message text
    ///   - color: Background color
    ///   - duration: How long to show (default 2s)
    private func showToast(emoji: String, message: String, color: NSColor, duration: TimeInterval = 2.0) {
        let text = "\(emoji) \(message)"

        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.sizeToFit()

        let padding: CGFloat = 16
        let width = label.frame.width + padding * 2
        let height: CGFloat = 36

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.wantsLayer = true
        container.layer?.cornerRadius = 10
        container.layer?.backgroundColor = color.withAlphaComponent(0.9).cgColor

        label.frame = NSRect(x: padding, y: (height - label.frame.height) / 2, width: label.frame.width, height: label.frame.height)
        container.addSubview(label)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .floating
        window.contentView = container
        window.hasShadow = true

        if let screen = NSScreen.main {
            let screenFrame = screen.visibleFrame
            let x = screenFrame.midX - width / 2
            let y = screenFrame.midY + 100
            window.setFrameOrigin(NSPoint(x: x, y: y))
        }

        window.orderFront(nil)

        // Auto dismiss
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                window.animator().alphaValue = 0
            } completionHandler: {
                window.orderOut(nil)
            }
        }
    }

    #if DEBUG
    // MARK: - TextInserter Debug Test

    /// Debug function to test TextInserter paste in isolation (Command+Shift+P)
    private func testTextInserterPaste() {
        let testText = "[TextInserter test: \(Date().formatted(date: .omitted, time: .standard))]"
        log.info("🧪 Testing TextInserter with: \(testText)")

        Task { @MainActor in
            let success = await TextInserter.shared.insert(testText, intoAppWithBundleID: nil, replaceSelection: false)

            if success {
                log.info("✅ TextInserter test PASSED - text should be inserted")
                showTextInserterToast(success: true, message: "Insert succeeded")
            } else {
                log.error("❌ TextInserter test FAILED - check if target has focus")
                showTextInserterToast(success: false, message: "Insert failed")
            }
        }
    }

    private func showTextInserterToast(success: Bool, message: String) {
        showToast(
            emoji: success ? "✅" : "❌",
            message: message,
            color: success ? .systemGreen : .systemRed
        )
    }
    #endif

    // MARK: - Restart / Quit

    @objc private func restartAgent() {
        log.info("User requested Talkie Agent restart")

        let env = TalkieEnvironment.current
        let uid = getuid()
        let labels = [
            TalkieHelper.agent.launchdLabel(for: env),
            TalkieHelper.agent.xpcServiceName(for: env)
        ]

        for label in labels where launchAgentIsLoaded(label: label, uid: uid) {
            if kickstartLaunchAgent(label: label, uid: uid) {
                return
            }
        }

        relaunchCurrentBundle()
    }

    private func launchAgentIsLoaded(label: String, uid: uid_t) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["print", "gui/\(uid)/\(label)"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            log.warning("Could not inspect launch agent \(label): \(error.localizedDescription)")
            return false
        }
    }

    private func kickstartLaunchAgent(label: String, uid: uid_t) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "-k", "gui/\(uid)/\(label)"]

        do {
            try process.run()
            log.info("Restarting Talkie Agent via launchctl", detail: label)
            return true
        } catch {
            log.error("Failed to restart launch agent \(label): \(error.localizedDescription)")
            return false
        }
    }

    private func relaunchCurrentBundle() {
        let appURL = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false

        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { [weak self] _, error in
            Task { @MainActor in
                if let error {
                    log.error("Failed to relaunch Talkie Agent: \(error.localizedDescription)")
                    self?.showToast(emoji: "⚠️", message: "Restart failed", color: .systemOrange)
                    return
                }

                log.info("Relaunched Talkie Agent from bundle", detail: appURL.path)
                NSApp.terminate(nil)
            }
        }
    }

    @objc private func confirmQuit() {
        let alert = NSAlert()
        alert.messageText = "Quit Talkie Agent?"
        alert.informativeText = "The agent will stay off until you restart your Mac or relaunch from the Talkie app."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .informational

        NSApp.activate(ignoringOtherApps: true)

        if alert.runModal() == .alertFirstButtonReturn {
            log.info("User confirmed quit - booting out launch agent")
            let env = TalkieEnvironment.current
            let uid = getuid()
            for label in [
                TalkieHelper.agent.xpcServiceName(for: env),
                TalkieHelper.agent.launchdLabel(for: env),
            ] {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                process.arguments = ["bootout", "gui/\(uid)/\(label)"]
                try? process.run()
                process.waitUntilExit()
            }
            NSApp.terminate(nil)
        }
    }

    @objc private func showOnboarding() {
        OnboardingManager.shared.resetOnboarding()
        OnboardingManager.shared.shouldShowOnboarding = true
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showSettingsAction() {
        AgentHomeController.shared.showSettings()
    }

    private func openLogsDirectory() {
        let logsDirectory = TalkieEnvironment.current.logsDirectory

        do {
            try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(logsDirectory)
            log.info("Opened Talkie logs directory", detail: logsDirectory.path)
        } catch {
            log.error("Failed to open Talkie logs directory: \(error.localizedDescription)")
            showToast(emoji: "⚠️", message: "Could not open logs", color: .systemOrange)
        }
    }

    private func showSettings(tab: QuickSettingsTab) {
        log.debug("showSettings(tab: \(tab.title)) called")

        // If window already exists and is visible, bring it to front
        if let window = settingsWindow, window.isVisible {
            log.debug("Reusing existing settings window")
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // Close old window if it exists but isn't visible
        settingsWindow?.close()
        settingsWindow = nil

        log.debug("Creating new settings window")

        // Create focused settings window (Capture + Output + Permissions)
        let contentView = QuickSettingsView(initialTab: tab)
            .frame(minWidth: 650, minHeight: 550)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.title = "Settings"
        window.contentView = NSHostingView(rootView: contentView)
        window.center()
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.delegate = self

        // Store reference
        settingsWindow = window

        AgentAppPresentationController.shared.retainRegularPresentation(for: "settings")

        // Show window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showPermissions() {
        // Deep-link into Agent Home's Permissions tab (the new app surface)
        // instead of spawning the legacy standalone QuickSettings window.
        AgentHomeController.shared.show(section: .permissions)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === settingsWindow else { return }

        settingsWindow = nil
        AgentAppPresentationController.shared.releaseRegularPresentation(for: "settings")
    }

    private func updateIcon(for state: LiveState) {
        guard let button = statusItem.button else { return }

        // Update icon based on state:
        // - Idle/processing: Talkie glyph
        // - Listening: Talkie glyph plus bottom-left Hot Mic dot
        let isRecording = state == .listening

        updateMenuBarIcon(isRecording: isRecording)

        // Clear any text suffix (no more big dot)
        button.title = ""

        // Update menu item text
        updateRecordingMenuItem(isRecording: isRecording)
    }

    /// Update the "Start Recording" / "Stop Recording" menu item
    private func updateRecordingMenuItem(isRecording: Bool) {
        guard let menu = agentStatusMenu,
              let recordItem = menu.items.first(where: { $0.action == #selector(toggleListeningFromMenu) }) else {
            return
        }
        recordItem.title = isRecording ? "Stop Recording" : "Start Recording"
    }

    private func showQueuePicker() {
        // Only show if there are queued items
        let queuedCount = UnifiedDatabase.countQueued()
        guard queuedCount > 0 else {
            // Could play a "nothing queued" sound here
            return
        }

        QueuePickerController.shared.show()
    }

    // MARK: - Model Preloading

    /// Preload model via the embedded engine hosted inside TalkieAgent.
    private func preloadModel() async {
        // Agent dictation submits a file after capture; warm the batch model.
        // The live preview runs on Apple's SpeechAnalyzer and needs no warmup.
        let modelId = VoxSpeechModelPolicy.resolveBatch(LiveSettings.shared.selectedModelId)
        let clock = ContinuousClock()
        let began = clock.now
        let client = EngineClient.shared
        guard await client.ensureConnected() else {
            log.error("Vox engine is unavailable")
            return
        }
        do {
            try await client.preloadModel(modelId)
            log.info("Vox batch model ready", detail: "model=\(modelId) elapsed=\(began.duration(to: clock.now))")
        } catch {
            log.error("Vox batch preload failed", detail: error.localizedDescription)
        }
    }

}

@MainActor
struct SelectionSpeechPlaybackResult {
    let voiceId: String
    let provider: String
    let model: String?
}

struct SelectionSpeechAudio {
    let data: Data
    let format: String
    let mimeType: String
    let voiceId: String
    let provider: String
    let model: String?
}

@MainActor
final class SelectionSpeechPlaybackController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = SelectionSpeechPlaybackController()

    @Published private(set) var isPlaying = false
    @Published private(set) var isPaused = false
    @Published private(set) var audioLevel: Float = 0
    /// Playback speed. Persisted across readouts on purpose: someone who reads at
    /// 1.5x wants the next selection at 1.5x too.
    @Published private(set) var rate: Float = 1.0

    var hasPlaybackSession: Bool {
        audioPlayer != nil || isPaused || isPlaying
    }

    private var audioPlayer: AVAudioPlayer?
    private var meterTimer: Timer?
    private var playbackGeneration = UUID()
    var onPlaybackStarted: (() -> Void)?
    var onPlaybackFinished: (() -> Void)?

    private override init() { super.init() }

    enum SpeechPurpose {
        case selection
        case agentReply
    }

    func speakSelection(
        _ text: String,
        purpose: SpeechPurpose = .selection,
        forcedVoiceId: String? = nil
    ) async throws -> SelectionSpeechPlaybackResult {
        try Task.checkCancellation()
        stopPlayback(notify: false)
        let generation = playbackGeneration

        let synthesis = try await synthesizeSelectionAudio(text, purpose: purpose, forcedVoiceId: forcedVoiceId)
        try Task.checkCancellation()
        guard generation == playbackGeneration else { throw CancellationError() }
        try playSynthesizedAudio(synthesis)
        return SelectionSpeechPlaybackResult(
            voiceId: synthesis.voiceId,
            provider: synthesis.provider,
            model: synthesis.model
        )
    }

    func synthesizeSelectionAudio(
        _ text: String,
        purpose: SpeechPurpose = .selection,
        forcedVoiceId: String? = nil
    ) async throws -> SelectionSpeechAudio {
        var lastError: Error?
        for voiceId in candidateVoiceIDs(for: purpose, forcedVoiceId: forcedVoiceId) {
            try Task.checkCancellation()
            do {
                let synthesis = try await synthesizeSelection(text: text, selectedVoiceId: voiceId)
                try Task.checkCancellation()
                if synthesis.voiceId != voiceId {
                    log.info("Quick selection TTS used normalized voice", detail: "requested=\(voiceId) used=\(synthesis.voiceId)")
                }
                let audioData = try Data(contentsOf: synthesis.audioURL)
                let descriptor = speechAudioDescriptor(for: synthesis.audioURL)
                return SelectionSpeechAudio(
                    data: audioData,
                    format: descriptor.format,
                    mimeType: descriptor.mimeType,
                    voiceId: synthesis.voiceId,
                    provider: synthesis.provider,
                    model: synthesis.model
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                lastError = error
                log.warning("Quick selection TTS candidate failed", detail: "voice=\(voiceId) error=\(error.localizedDescription)")
            }
        }

        throw lastError ?? SelectionSpeechError.audioPlaybackUnavailable
    }

    func playSynthesizedAudio(_ audio: SelectionSpeechAudio) throws {
        try Task.checkCancellation()
        stopPlayback(notify: false)
        try playAudioData(audio.data)
    }

    private func playAudioData(_ data: Data) throws {
        let player = try AVAudioPlayer(data: data)
        player.delegate = self
        player.enableRate = true
        player.isMeteringEnabled = true
        player.prepareToPlay()
        player.rate = rate

        guard player.play() else {
            throw SelectionSpeechError.audioPlaybackUnavailable
        }

        audioPlayer = player
        isPlaying = true
        isPaused = false
        startMetering()
        notifyPlaybackStarted()
    }

    private func speechAudioDescriptor(for url: URL) -> (format: String, mimeType: String) {
        switch url.pathExtension.lowercased() {
        case "mp3":
            return ("mp3", "audio/mpeg")
        case "wav":
            return ("wav", "audio/wav")
        case "caf":
            return ("caf", "audio/x-caf")
        case "m4a":
            return ("m4a", "audio/mp4")
        case "aac":
            return ("aac", "audio/aac")
        default:
            return ("unknown", "application/octet-stream")
        }
    }

    private func normalizeSelectionVoiceId(_ voiceId: String) -> String {
        voiceId.hasPrefix("kokoro:") ? "system" : voiceId
    }

    private struct SpeechSynthesisResult {
        let audioURL: URL
        let voiceId: String
        let provider: String
        let model: String?
    }

    /// The voice fallback chain, in order. Also the ladder the readout HUD's voice
    /// control steps through — it is already the "good defaults" list, so the control
    /// offers what the pipeline would have chosen anyway rather than 180 system voices.
    func voiceLadder(for purpose: SpeechPurpose = .selection) -> [String] {
        candidateVoiceIDs(for: purpose)
    }

    /// A forced voice goes to the front rather than replacing the chain, so a voice
    /// the user picks by hand still falls back instead of failing silently.
    private func candidateVoiceIDs(for purpose: SpeechPurpose, forcedVoiceId: String?) -> [String] {
        let chain = candidateVoiceIDs(for: purpose)
        guard let forcedVoiceId else { return chain }
        let normalized = normalizeSelectionVoiceId(forcedVoiceId)
        return [normalized] + chain.filter { $0 != normalized }
    }

    private func candidateVoiceIDs(for purpose: SpeechPurpose) -> [String] {
        let agentVoiceId = TalkieSharedSettings.string(forKey: AgentSettingsKey.agentVoiceTTSVoiceId)
        let selectionVoiceId = TalkieSharedSettings.string(forKey: AgentSettingsKey.selectionTTSVoiceId)
        let globalVoiceId = TalkieSharedSettings.string(forKey: AgentSettingsKey.selectedTTSVoiceId)
        // TLK-039 B9: provider credentials come from the shared Keychain, not
        // the plaintext TalkieSharedSettings mirror. The mirror stays only as a
        // transitional fallback inside TalkieProviderCredentials, which warns
        // when it is what produced the key.
        let hasOpenAIKey = TalkieProviderCredentials.hasAPIKey(providerID: "openai")
        let hasElevenLabsKey = TalkieProviderCredentials.hasAPIKey(providerID: "elevenlabs")

        var candidates: [String] = []

        func append(_ voiceId: String?) {
            guard let voiceId else { return }
            let normalized = normalizeSelectionVoiceId(voiceId)
            guard !normalized.isEmpty, !candidates.contains(normalized) else { return }
            candidates.append(normalized)
        }

        if purpose == .agentReply {
            append(agentVoiceId)
        }
        append(selectionVoiceId)
        append(globalVoiceId)

        if hasOpenAIKey {
            append("openai:alloy")
        }
        if hasElevenLabsKey {
            append("elevenlabs:21m00Tcm4TlvDq8ikWAM")
        }
        append("system")

        return candidates
    }

    private func synthesizeSelection(text: String, selectedVoiceId: String) async throws -> SpeechSynthesisResult {
        if selectedVoiceId.hasPrefix("openai:") {
            let voiceId = String(selectedVoiceId.dropFirst("openai:".count))
            // TLK-039 B9: shared Keychain first, plaintext mirror as fallback.
            let apiKey = TalkieProviderCredentials.apiKey(providerID: "openai")
            let audioURL = try await OpenAISpeechService.synthesize(text: text, voice: voiceId, apiKey: apiKey)
            return SpeechSynthesisResult(
                audioURL: audioURL,
                voiceId: selectedVoiceId,
                provider: "openai",
                model: OpenAISpeechService.model
            )
        }

        if selectedVoiceId.hasPrefix("elevenlabs:") {
            let voiceId = String(selectedVoiceId.dropFirst("elevenlabs:".count))
            // TLK-039 B9: shared Keychain first, plaintext mirror as fallback.
            let apiKey = TalkieProviderCredentials.apiKey(providerID: "elevenlabs")
            let audioURL = try await ElevenLabsSpeechService.synthesize(text: text, voiceId: voiceId, apiKey: apiKey)
            return SpeechSynthesisResult(
                audioURL: audioURL,
                voiceId: selectedVoiceId,
                provider: "elevenlabs",
                model: ElevenLabsSpeechService.model
            )
        }

        let audioURL = try await synthesizeAppleSpeechToFile(text: text, selectedVoiceId: selectedVoiceId)
        return SpeechSynthesisResult(
            audioURL: audioURL,
            voiceId: "system",
            provider: "apple",
            model: nil
        )
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else if isPaused {
            resume()
        }
    }

    static let rateLadder: [Float] = [1.0, 1.25, 1.5, 2.0]

    /// Step to the next speed. Applied live — AVAudioPlayer has `enableRate` set at
    /// creation, so this does not re-synthesize.
    func cycleRate() {
        let ladder = Self.rateLadder
        let next = ladder.firstIndex(of: rate).map { ladder[($0 + 1) % ladder.count] } ?? ladder[0]
        setRate(next)
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        audioPlayer?.rate = newRate
    }

    /// Seek by `seconds`, clamped to the clip. Paused stays paused: scrubbing is not
    /// a play command.
    func skip(by seconds: TimeInterval) {
        guard let audioPlayer else { return }
        let target = audioPlayer.currentTime + seconds
        audioPlayer.currentTime = min(max(target, 0), audioPlayer.duration)
    }

    var canSeek: Bool { audioPlayer != nil }

    private func pause() {
        guard let audioPlayer, audioPlayer.isPlaying else { return }
        audioPlayer.pause()
        stopMetering()
        audioLevel = 0
        isPlaying = false
        isPaused = true
    }

    private func resume() {
        guard let audioPlayer, isPaused else { return }
        guard audioPlayer.play() else { return }
        audioPlayer.rate = rate
        isPlaying = true
        isPaused = false
        startMetering()
    }

    func stop() {
        stopPlayback()
    }

    private func stopPlayback(notify: Bool = true) {
        playbackGeneration = UUID()
        let hadSession = hasPlaybackSession
        audioPlayer?.stop()
        audioPlayer = nil
        stopMetering()
        audioLevel = 0
        isPlaying = false
        isPaused = false

        if notify && hadSession {
            notifyPlaybackFinished()
        }
    }

    private func startMetering() {
        stopMetering()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateMeters()
            }
        }
    }

    private func stopMetering() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    private func updateMeters() {
        guard let audioPlayer else {
            audioLevel = 0
            return
        }
        audioPlayer.updateMeters()
        let averagePower = audioPlayer.averagePower(forChannel: 0)
        let linearLevel = pow(10, averagePower / 20)
        audioLevel = Float(min(max(linearLevel, 0), 1))
    }

    private func synthesizeAppleSpeechToFile(text: String, selectedVoiceId: String) async throws -> URL {
        let data = try await VoxSpeechClient(clientId: "talkie-agent-readout").synthesize(
            text: text, modelId: "avspeech:system",
            voiceId: selectedVoiceId.hasPrefix("com.apple.voice") ? selectedVoiceId : nil
        )
        try Task.checkCancellation()
        let outputURL = URL.temporaryDirectory.appending(path: "talkie-selection-\(UUID().uuidString).wav")
        try data.write(to: outputURL, options: .atomic)
        return outputURL
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard audioPlayer === player else { return }
        stopMetering()
        audioPlayer = nil
        audioLevel = 0
        isPlaying = false
        isPaused = false
        notifyPlaybackFinished()
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        guard audioPlayer === player else { return }
        log.error("Selection playback decode error", detail: error?.localizedDescription ?? "unknown", error: error)
        stopPlayback()
    }

    private func notifyPlaybackStarted() {
        onPlaybackStarted?()
    }

    private func notifyPlaybackFinished() {
        onPlaybackFinished?()
    }
}

private enum SelectionSpeechError: LocalizedError {
    case missingElevenLabsKey
    case missingOpenAIKey
    case audioPlaybackUnavailable
    case elevenLabsRejected(String)
    case openAIRejected(String)

    var errorDescription: String? {
        switch self {
        case .missingElevenLabsKey:
            return "Add an ElevenLabs API key in Settings to use that voice."
        case .missingOpenAIKey:
            return "Add an OpenAI API key in Settings to use that voice."
        case .audioPlaybackUnavailable:
            return "The generated audio could not be played."
        case .elevenLabsRejected(let message):
            return message
        case .openAIRejected(let message):
            return message
        }
    }
}

struct SelectionQuickResult {
    enum Mode: String {
        case verbatim
        case summary
        case explanation
    }

    let text: String
    let mode: Mode
    let prompt: String?              // Full LLM prompt (system + user combined, nil if verbatim)
    let systemPrompt: String?        // System message sent to LLM
    let userPrompt: String?          // User message sent to LLM (the selected text embedded in prompt)
    let llmModel: String?            // Model used for processing
    let llmProvider: String?         // Provider used
    let llmLatencyMs: Int?           // LLM call latency
    let contextRuleName: String?     // File-based rule or context rule name
    let shouldPersist: Bool          // Store even when global history is off
}

@MainActor
final class SelectionQuickProcessor {
    static let shared = SelectionQuickProcessor()

    private let browserBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.apple.Safari",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.brave.Browser",
        "company.thebrowser.Browser",
        "com.openai.chat"
    ]

    private let terminalBundleIDs: Set<String> = [
        "com.googlecode.iterm2",
        "com.apple.Terminal",
        "dev.warp.Warp-Stable",
        "co.zeit.hyper",
        "com.github.wez.wezterm"
    ]

    private let codeAppBundleIDs: Set<String> = [
        "com.todesktop.230313mzl4w4u92",
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.apple.dt.Xcode"
    ]

    private let documentBundleIDs: Set<String> = [
        "com.apple.Preview",
        "com.adobe.Reader"
    ]

    private let fileBasedResolver = TalkieSelectionRuleResolver()

    private init() {}

    func process(
        text: String,
        sourceApp: NSRunningApplication?,
        forcedMode: SelectionQuickResult.Mode? = nil
    ) async throws -> SelectionQuickResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let verbatim = {
            SelectionQuickResult(
                text: trimmed,
                mode: .verbatim,
                prompt: nil,
                systemPrompt: nil,
                userPrompt: nil,
                llmModel: nil,
                llmProvider: nil,
                llmLatencyMs: nil,
                contextRuleName: nil,
                shouldPersist: false
            )
        }
        guard !trimmed.isEmpty else { return verbatim() }

        let plan = plan(for: trimmed, sourceApp: sourceApp, forcedMode: forcedMode)
        guard let prompt = plan.prompt else { return verbatim() }

        let registry = LLMProviderRegistry.shared
        let resolved = await registry.resolveProviderAndModel()
        let providerId = resolved?.provider.id
        let modelId = resolved?.modelId

        // The prompt contains a system instruction + the selected text appended
        // Split for structured recording
        let systemPrompt = prompt.components(separatedBy: "\n\nSelected text:").first?.trimmingCharacters(in: .whitespacesAndNewlines)
        let userPrompt = trimmed

        let llmStart = CFAbsoluteTimeGetCurrent()
        do {
            let processed = try await generate(prompt: prompt, timeout: plan.timeout)
            let llmMs = Int((CFAbsoluteTimeGetCurrent() - llmStart) * 1000)
            let cleaned = processed.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty {
                return SelectionQuickResult(
                    text: trimmed,
                    mode: .verbatim,
                    prompt: prompt,
                    systemPrompt: systemPrompt,
                    userPrompt: userPrompt,
                    llmModel: modelId,
                    llmProvider: providerId,
                    llmLatencyMs: llmMs,
                    contextRuleName: plan.contextRuleName,
                    shouldPersist: plan.shouldPersist
                )
            }
            return SelectionQuickResult(
                text: cleaned,
                mode: plan.mode,
                prompt: prompt,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                llmModel: modelId,
                llmProvider: providerId,
                llmLatencyMs: llmMs,
                contextRuleName: plan.contextRuleName,
                shouldPersist: plan.shouldPersist
            )
        } catch {
            let llmMs = Int((CFAbsoluteTimeGetCurrent() - llmStart) * 1000)
            log.warning("Selection quick processing fell back to verbatim", detail: error.localizedDescription)
            return SelectionQuickResult(
                text: trimmed,
                mode: .verbatim,
                prompt: prompt,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                llmModel: modelId,
                llmProvider: providerId,
                llmLatencyMs: llmMs,
                contextRuleName: plan.contextRuleName,
                shouldPersist: plan.shouldPersist
            )
        }
    }

    /// `forcedMode` is the readout HUD overriding this one readout. It is applied
    /// after the rules have run, so it overrides the choice without discarding the
    /// rule's prompt, timeout, or persistence decision — the defaults still do the
    /// work, the user is only changing the verb.
    private func plan(
        for text: String,
        sourceApp: NSRunningApplication?,
        forcedMode: SelectionQuickResult.Mode? = nil
    ) -> SelectionPlan {
        if let fileBasedPlan = planFromFileRules(for: text, sourceApp: sourceApp) {
            guard let forcedMode, forcedMode != fileBasedPlan.mode else { return fileBasedPlan }
            // The rule's prompt belongs to the mode the rule chose, so a forced mode
            // takes the standard prompt for the new verb while keeping everything
            // else the rule decided.
            return SelectionPlan(
                mode: forcedMode,
                prompt: standardPrompt(for: forcedMode, text: text, category: appCategory(for: sourceApp)),
                timeout: fileBasedPlan.timeout,
                contextRuleName: fileBasedPlan.contextRuleName,
                shouldPersist: fileBasedPlan.shouldPersist
            )
        }

        // Read shared preferences for each selection: Talkie owns these settings,
        // while LiveSettings only loads its selection values at agent startup.
        let settings = TalkieSharedSettings
        let defaultMode = settings.string(forKey: AgentSettingsKey.selectionDefaultMode)
            .flatMap(SelectionMode.init) ?? .auto
        let storedThreshold = settings.integer(forKey: AgentSettingsKey.selectionShortTextThreshold)
        let shortTextThreshold = storedThreshold > 0 ? storedThreshold : 45
        let appOverrides = settings.data(forKey: AgentSettingsKey.selectionAppOverrides)
            .flatMap { try? JSONDecoder().decode([SelectionAppCategoryOverride].self, from: $0) }
            ?? SelectionAppCategoryOverride.defaults
        let category = appCategory(for: sourceApp)
        let selectedMode: SelectionMode
        if defaultMode != .auto {
            selectedMode = defaultMode
        } else if text.split(whereSeparator: \.isWhitespace).count <= shortTextThreshold {
            selectedMode = .verbatim
        } else {
            selectedMode = appOverrides.first {
                $0.enabled && $0.id == category
            }?.mode ?? .summary
        }

        let resolvedMode = forcedMode ?? mode(for: selectedMode)
        guard resolvedMode != .verbatim else {
            return SelectionPlan(mode: .verbatim, prompt: nil, timeout: .seconds(0), contextRuleName: nil, shouldPersist: false)
        }

        let prompt = standardPrompt(for: resolvedMode, text: text, category: category)

        let configuredTimeout = settings.double(forKey: AgentSettingsKey.selectionLLMTimeout)
        let timeout = configuredTimeout.isFinite && configuredTimeout > 0 ? configuredTimeout : 6
        return SelectionPlan(
            mode: resolvedMode,
            prompt: prompt,
            timeout: .seconds(timeout),
            contextRuleName: nil,
            shouldPersist: false
        )
    }

    /// The built-in prompt for a mode. Extracted so a mode forced from the readout
    /// HUD gets the same prompt the rules would have produced for that mode.
    private func standardPrompt(
        for mode: SelectionQuickResult.Mode,
        text: String,
        category: String?
    ) -> String? {
        switch mode {
        case .verbatim:
            return nil
        case .explanation:
            let context = category == "terminals"
                ? "You are helping someone understand a terminal selection quickly."
                : "You are helping someone understand selected text quickly."
            return """
            \(context)

            Explain the selected text in a concise spoken-friendly way.

            Guidelines:
            - Explain what the text means and why it matters
            - Focus on what happened and any obvious next step when relevant
            - Keep names, commands, errors, paths, and numbers accurate
            - Use plain language instead of reading every symbol literally
            - Limit to 3 short sentences

            Selected text:
            \(text)
            """
        case .summary:
            return """
            Create a concise spoken summary of this selected text.

            Guidelines:
            - Keep the most important idea first
            - Preserve important names, dates, numbers, and decisions
            - Prioritize risks, constraints, and next actions when relevant
            - Make it easy to listen to
            - Keep it to 3 short sentences maximum
            - Return only the summary

            Selected text:
            \(text)
            """
        }
    }

    private func appCategory(for sourceApp: NSRunningApplication?) -> String? {
        let bundleID = sourceApp?.bundleIdentifier ?? ""
        if terminalBundleIDs.contains(bundleID) { return "terminals" }
        if codeAppBundleIDs.contains(bundleID)
            || sourceApp?.localizedName?.localizedStandardContains("cursor") == true {
            return "code"
        }
        if browserBundleIDs.contains(bundleID) { return "browsers" }
        if documentBundleIDs.contains(bundleID) { return "documents" }
        return nil
    }

    private func planFromFileRules(for text: String, sourceApp: NSRunningApplication?) -> SelectionPlan? {
        let context = TalkieSelectionRuleResolver.Context(
            text: text,
            appName: sourceApp?.localizedName,
            bundleID: sourceApp?.bundleIdentifier
        )

        do {
            guard let plan = try fileBasedResolver.resolve(context: context) else {
                return nil
            }

            return SelectionPlan(
                mode: mode(for: plan.mode),
                prompt: plan.prompt,
                timeout: plan.timeout,
                contextRuleName: plan.ruleName ?? plan.ruleID,
                shouldPersist: plan.shouldPersist
            )
        } catch {
            log.warning("Selection file rule resolution failed", detail: error.localizedDescription)
            return nil
        }
    }

    private func mode(for mode: SelectionMode) -> SelectionQuickResult.Mode {
        switch mode {
        case .verbatim:
            return .verbatim
        case .summary:
            return .summary
        case .explanation:
            return .explanation
        case .auto:
            return .summary
        }
    }

    private func generate(prompt: String, timeout: Duration) async throws -> String {
        let registry = LLMProviderRegistry.shared
        guard let resolved = await registry.resolveProviderAndModel() else {
            throw SelectionSpeechError.elevenLabsRejected("No LLM provider configured for quick selection processing.")
        }

        let options = LLMGenerationOptions(
            temperature: 0.3,
            maxTokens: 512
        )

        let answer = try await withThrowingTaskGroup(of: LLMOnDeviceFallback.Result.self) { group in
            group.addTask {
                try await LLMOnDeviceFallback.generate(
                    provider: resolved.provider,
                    model: resolved.modelId,
                    prompt: prompt,
                    options: options
                )
            }

            group.addTask {
                try await Task.sleep(for: timeout)
                throw CancellationError()
            }

            guard let result = try await group.next() else {
                throw CancellationError()
            }
            group.cancelAll()
            return result
        }
        if let note = answer.note {
            await MainActor.run {
                ToastOverlayController.shared.show(
                    ToastMessage(mark: .symbol("cpu"), code: "ON-DEVICE", text: note)
                )
            }
        }
        return answer.text
    }

    private struct SelectionPlan {
        let mode: SelectionQuickResult.Mode
        let prompt: String?
        let timeout: Duration
        let contextRuleName: String?
        let shouldPersist: Bool
    }
}

private enum ElevenLabsSpeechService {
    static let model = "eleven_flash_v2_5"
    static func synthesize(text: String, voiceId: String, apiKey: String?) async throws -> URL {
        guard let apiKey, !apiKey.isEmpty else { throw SelectionSpeechError.missingElevenLabsKey }
        return try await AgentVoxSpeechFile.generate(text: text, modelId: model, voiceId: voiceId, credentials: ["ELEVENLABS_API_KEY": apiKey])
    }
}

private enum OpenAISpeechService {
    static let model = "gpt-4o-mini-tts"
    static func synthesize(text: String, voice: String, apiKey: String?) async throws -> URL {
        guard let apiKey, !apiKey.isEmpty else { throw SelectionSpeechError.missingOpenAIKey }
        return try await AgentVoxSpeechFile.generate(text: text, modelId: model, voiceId: voice, credentials: ["OPENAI_API_KEY": apiKey])
    }
}

private enum AgentVoxSpeechFile {
    static func generate(text: String, modelId: String, voiceId: String, credentials: [String: String]) async throws -> URL {
        let data = try await VoxSpeechClient(clientId: "talkie-agent-readout").synthesize(text: text, modelId: modelId, voiceId: voiceId, credentials: credentials)
        try Task.checkCancellation()
        let outputURL = URL.temporaryDirectory.appending(path: "talkie-readout-\(UUID().uuidString).wav")
        try data.write(to: outputURL, options: .atomic)
        return outputURL
    }
}

// MARK: - Date Extension

extension Date {
    var timeAgoShort: String {
        let interval = -self.timeIntervalSinceNow

        if interval < 60 {
            return "now"
        } else if interval < 3600 {
            let minutes = Int(interval / 60)
            return "\(minutes)m"
        } else if interval < 86400 {
            let hours = Int(interval / 3600)
            return "\(hours)h"
        } else if interval < 604800 {
            let days = Int(interval / 86400)
            return "\(days)d"
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "MMM d"
            return formatter.string(from: self)
        }
    }
}
