//
//  AgentHotkeyCatalog.swift
//  TalkieAgent
//
//  One catalog for every global hotkey the agent registers.
//
//  Each entry pairs the settings key AppDelegate loads the binding from with
//  the label, copy, and default the Shortcuts settings page renders. Adding an
//  entry here is what makes a hotkey editable: the settings page builds its
//  rows from `AgentHotkeyCatalog.all`, AppDelegate registers from the same
//  entries, and the registration diagnostics reuse the same labels — so the
//  editable list and the status list can't drift apart.
//
//  Storage is either LiveSettings (for the bindings that other parts of the app
//  already observe) or the shared settings suite directly. Writers post
//  .hotkeyDidChange, which AppDelegate handles by re-registering everything
//  from the freshly written values.
//

import SwiftUI
import Carbon.HIToolbox
import TalkieKit

// MARK: - Groups

enum AgentHotkeyGroup: String, CaseIterable, Identifiable {
    case recording
    case gestures
    case dictation
    case captureChords
    case captureDirect
    case captureTargets
    case system
    case debug

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recording: return "Recording"
        case .gestures: return "Double-tap"
        case .dictation: return "Dictation and text"
        case .captureChords: return "Capture HUD"
        case .captureDirect: return "Direct capture"
        case .captureTargets: return "Capture target"
        case .system: return "Safety"
        case .debug: return "Debug"
        }
    }

    var footnote: String? {
        switch self {
        case .gestures:
            return "Tap a modifier key twice on its own. Left and right are separate keys — record the one you use."
        case .captureChords: return "Chords that open the capture HUD on a given tab."
        case .captureDirect: return "Fire a capture tool immediately, without the HUD."
        case .captureTargets: return "Pin a destination, then deliver captures back to it."
        case .system: return "Force-dismiss every capture surface if one gets stuck."
        default: return nil
        }
    }

    /// Capture groups are only registered when the capture feature is on.
    var requiresCaptureFeature: Bool {
        self == .captureChords || self == .captureDirect || self == .captureTargets || self == .system
    }
}

// MARK: - Gesture

/// How a binding is recognized.
enum AgentHotkeyGesture {
    /// Modifiers plus a non-modifier key, registered with Carbon.
    case chord
    /// Hold-to-talk. A modifier-only config is recognized by the modifier
    /// gesture monitor; a chord config falls back to Carbon press/release.
    case hold
    /// A modifier key tapped twice on its own. Modifier-only by definition.
    case doubleTap
}

// MARK: - Action

struct AgentHotkeyAction: Identifiable {
    enum Storage {
        /// Persisted through LiveSettings, which other parts of the app observe.
        case liveSettings(ReferenceWritableKeyPath<LiveSettings, HotkeyConfig>)
        /// Persisted straight into the shared settings suite under `id`.
        case shared
    }

    /// The settings key AppDelegate loads this hotkey from.
    let id: String
    /// Canonical name — used by the settings row and the registration diagnostics.
    let label: String
    let subtitle: String
    let defaultConfig: HotkeyConfig
    let group: AgentHotkeyGroup
    var storage: Storage = .shared
    var gesture: AgentHotkeyGesture = .chord
    /// True when the registration path understands a bare modifier binding.
    /// Only push-to-talk does today, so the recorder refuses one everywhere
    /// else instead of saving a binding that can never register.
    var supportsModifierOnly: Bool = false
    /// Only registered in DEBUG builds.
    var isDebugOnly: Bool = false

    @MainActor
    var currentConfig: HotkeyConfig {
        switch storage {
        case .liveSettings(let keyPath):
            return LiveSettings.shared[keyPath: keyPath]
        case .shared:
            guard let data = TalkieSharedSettings.data(forKey: id),
                  let config = try? JSONDecoder().decode(HotkeyConfig.self, from: data) else {
                return defaultConfig
            }
            return config
        }
    }

    @MainActor
    var isModified: Bool { currentConfig != defaultConfig }

    /// Writes the binding through synchronously so the .hotkeyDidChange that
    /// follows re-registers from the value we just stored.
    @MainActor
    func write(_ config: HotkeyConfig) {
        switch storage {
        case .liveSettings(let keyPath):
            LiveSettings.shared[keyPath: keyPath] = config
        case .shared:
            guard let data = try? JSONEncoder().encode(config) else { return }
            TalkieSharedSettings.set(data, forKey: id)
        }

        if SystemReservedHotkeys.isAppleScreenshotShortcut(keyCode: config.keyCode, modifiers: config.modifiers) {
            Log(.system).warning(
                "Saved an Apple screenshot shortcut; registration may fail if macOS still owns it",
                detail: "key=\(id) keyCode=\(config.keyCode) modifiers=\(config.modifiers)"
            )
        }
    }
}

// MARK: - Catalog

enum AgentHotkeyCatalog {
    /// The Hyper layer (⌃⌥⇧⌘) — the default modifier for capture actions.
    /// Demo builds drop Command so they can run beside the dev Agent without
    /// competing for the same global shortcuts.
    static var hyper: UInt32 { TalkieEnvironment.current.captureHotkeyModifiers }
    static let cmdOption = UInt32(cmdKey | optionKey)

    // MARK: Recording

    static let toggleRecording = AgentHotkeyAction(
        id: AgentSettingsKey.hotkey,
        label: "Toggle Recording",
        subtitle: "Press to start, press again to stop and transcribe",
        defaultConfig: .default,
        group: .recording,
        storage: .liveSettings(\.hotkey)
    )

    static let pushToTalk = AgentHotkeyAction(
        id: AgentSettingsKey.pttHotkey,
        label: "Push-to-Talk",
        subtitle: "Hold to record, release to stop and transcribe. A single modifier key works here — hold right ⌥",
        defaultConfig: .defaultPTT,
        group: .recording,
        storage: .liveSettings(\.pttHotkey),
        gesture: .hold,
        supportsModifierOnly: true
    )

    static let talkToAgents = AgentHotkeyAction(
        id: AgentSettingsKey.agentVoiceHotkey,
        label: "Talk to Agents",
        subtitle: "Hold to bloom the agent voice instrument, release to dismiss",
        defaultConfig: HotkeyConfig(keyCode: 17, modifiers: hyper),   // Hyper+T
        group: .recording,
        gesture: .hold
    )

    // MARK: Double-tap gestures

    static let pttLatch = AgentHotkeyAction(
        id: AgentSettingsKey.pttLatchHotkey,
        label: "Hands-free dictation",
        subtitle: "Double-tap the push-to-talk key to keep recording without holding it; tap the key again to stop",
        defaultConfig: .defaultPTTLatch,
        group: .gestures,
        gesture: .doubleTap
    )

    static let screenshotDoubleTap = AgentHotkeyAction(
        id: AgentSettingsKey.screenshotDoubleTapHotkey,
        label: "Screenshot",
        subtitle: "Double-tap to open the capture HUD on the screenshot tab",
        defaultConfig: .defaultScreenshotDoubleTap,
        group: .gestures,
        gesture: .doubleTap
    )

    static let talkToAgentsDoubleTap = AgentHotkeyAction(
        id: AgentSettingsKey.talkToAgentsDoubleTapHotkey,
        label: "Talk to Agents",
        subtitle: "Double-tap to bloom the agent voice panel without holding a chord",
        defaultConfig: .defaultTalkToAgentsDoubleTap,
        group: .gestures,
        gesture: .doubleTap
    )

    // MARK: Dictation & text

    static let queuePicker = AgentHotkeyAction(
        id: AgentSettingsKey.queuePickerHotkey,
        label: "Queue Picker",
        subtitle: "Show the picker to paste queued transcriptions",
        defaultConfig: HotkeyConfig(keyCode: 9, modifiers: cmdOption),   // ⌥⌘V
        group: .dictation
    )

    static let compose = AgentHotkeyAction(
        id: AgentSettingsKey.composeHotkey,
        label: "Compose",
        subtitle: "Capture the current selection and open Compose",
        defaultConfig: HotkeyConfig(keyCode: 14, modifiers: cmdOption),  // ⌥⌘E
        group: .dictation
    )

    static let speakSelection = AgentHotkeyAction(
        id: AgentSettingsKey.selectionQuickHotkey,
        label: "Speak Selection",
        subtitle: "Read the selected text aloud",
        defaultConfig: .defaultSelectionQuick,                           // ⌥⌘Y
        group: .dictation,
        storage: .liveSettings(\.selectionQuickHotkey)
    )

    // MARK: Capture HUD chords

    static let screenshotChord = AgentHotkeyAction(
        id: AgentSettingsKey.captureChordHotkey,
        label: "Screenshot",
        subtitle: "Open the capture HUD on the screenshot tab",
        defaultConfig: HotkeyConfig(keyCode: 1, modifiers: hyper),        // Hyper+S
        group: .captureChords
    )

    static let markupScreenshotChord = AgentHotkeyAction(
        id: AgentSettingsKey.markupCaptureChordHotkey,
        label: "Screenshot to markup",
        subtitle: "Open the screenshot HUD with Markup already enabled",
        defaultConfig: HotkeyConfig(keyCode: 46, modifiers: hyper),       // Hyper+M
        group: .captureChords
    )

    static let screenRecordChord = AgentHotkeyAction(
        id: AgentSettingsKey.screenRecordChordHotkey,
        label: "Screen recording",
        subtitle: "Open the capture HUD on the recording tab",
        defaultConfig: HotkeyConfig(keyCode: 15, modifiers: hyper),       // Hyper+R
        group: .captureChords
    )

    static let quickPaste = AgentHotkeyAction(
        id: AgentSettingsKey.pasteChordHotkey,
        label: "Quick Paste",
        subtitle: "Deliver queued screenshots and jump back to the pinned input",
        defaultConfig: HotkeyConfig(keyCode: 9, modifiers: hyper),        // Hyper+V
        group: .captureChords
    )

    // MARK: Direct capture

    static let fullscreenCapture = AgentHotkeyAction(
        id: "hotkeyCapture.fullscreen",
        label: "Fullscreen",
        subtitle: "Capture the whole screen immediately",
        defaultConfig: HotkeyConfig(keyCode: 20, modifiers: hyper),       // Hyper+3
        group: .captureDirect
    )

    static let regionCapture = AgentHotkeyAction(
        id: "hotkeyCapture.region",
        label: "Region",
        subtitle: "Drag to capture a selection",
        defaultConfig: HotkeyConfig(keyCode: 21, modifiers: hyper),       // Hyper+4
        group: .captureDirect
    )

    static let desktopMagnifier = AgentHotkeyAction(
        id: "hotkeyCapture.desktopMagnifier",
        label: "Desktop magnifier",
        subtitle: "Freeze a region and place a magnified copy on the desktop",
        defaultConfig: HotkeyConfig(keyCode: 6, modifiers: hyper),        // Hyper+Z
        group: .captureDirect
    )

    // MARK: Capture targets
    // Pin reuses the retired Hyper+P slot that previously pasted the latest
    // tray screenshot.

    static let captureTargetLock = AgentHotkeyAction(
        id: AgentSettingsKey.captureTargetLockHotkey,
        label: "Pin capture target",
        subtitle: "Remember the frontmost app, window, and focused input",
        defaultConfig: HotkeyConfig(keyCode: 35, modifiers: hyper),       // Hyper+P
        group: .captureTargets
    )

    static let captureTargetJump = AgentHotkeyAction(
        id: AgentSettingsKey.captureTargetJumpHotkey,
        label: "Deliver and jump",
        subtitle: "Paste queued screenshots, reset the count, and return to the pinned input",
        defaultConfig: HotkeyConfig(keyCode: 38, modifiers: hyper),       // Hyper+J
        group: .captureTargets
    )

    // MARK: Safety

    static let markupSafety = AgentHotkeyAction(
        id: AgentSettingsKey.markupSafetyHotkey,
        label: "Markup Safety",
        subtitle: "Force-dismiss capture markup and every capture surface",
        defaultConfig: HotkeyConfig(keyCode: 53, modifiers: hyper),       // Hyper+Esc
        group: .system
    )

    // MARK: Debug

    static let debugPaste = AgentHotkeyAction(
        id: AgentSettingsKey.debugPasteHotkey,
        label: "Debug Paste",
        subtitle: "Run the text-inserter paste test",
        defaultConfig: HotkeyConfig(keyCode: 17, modifiers: UInt32(cmdKey | controlKey)),  // ⌃⌘T
        group: .debug,
        isDebugOnly: true
    )

    // MARK: Lookup

    static let all: [AgentHotkeyAction] = [
        toggleRecording,
        pushToTalk,
        talkToAgents,
        pttLatch,
        screenshotDoubleTap,
        talkToAgentsDoubleTap,
        queuePicker,
        compose,
        speakSelection,
        screenshotChord,
        markupScreenshotChord,
        screenRecordChord,
        quickPaste,
        fullscreenCapture,
        regionCapture,
        desktopMagnifier,
        captureTargetLock,
        captureTargetJump,
        markupSafety,
        debugPaste,
    ]

    /// Entries that ship in this build (DEBUG-only hotkeys are filtered out of release).
    static var available: [AgentHotkeyAction] {
        #if DEBUG
        return all
        #else
        return all.filter { !$0.isDebugOnly }
        #endif
    }

    static func actions(in group: AgentHotkeyGroup) -> [AgentHotkeyAction] {
        available.filter { $0.group == group }
    }

    static func action(for id: String) -> AgentHotkeyAction? {
        all.first { $0.id == id }
    }

    /// The binding AppDelegate should register, resolved from storage.
    @MainActor
    static func config(_ action: AgentHotkeyAction) -> HotkeyConfig {
        action.currentConfig
    }
}

// MARK: - Store

/// Observable front end for the catalog: the Shortcuts page edits every hotkey
/// through these bindings, and each write is followed by .hotkeyDidChange so
/// the agent re-registers immediately.
@MainActor
final class AgentHotkeyStore: ObservableObject {
    @Published private(set) var configs: [String: HotkeyConfig] = [:]

    init() { reload() }

    func reload() {
        var loaded: [String: HotkeyConfig] = [:]
        for action in AgentHotkeyCatalog.available {
            loaded[action.id] = action.currentConfig
        }
        configs = loaded
    }

    func config(for action: AgentHotkeyAction) -> HotkeyConfig {
        configs[action.id] ?? action.defaultConfig
    }

    func binding(for action: AgentHotkeyAction) -> Binding<HotkeyConfig> {
        Binding(
            get: { [weak self] in self?.config(for: action) ?? action.defaultConfig },
            set: { [weak self] newValue in self?.set(newValue, for: action) }
        )
    }

    func set(_ config: HotkeyConfig, for action: AgentHotkeyAction) {
        action.write(config)
        configs[action.id] = config
    }

    func isModified(_ action: AgentHotkeyAction) -> Bool {
        config(for: action) != action.defaultConfig
    }

    var hasModifiedShortcuts: Bool {
        AgentHotkeyCatalog.available.contains { isModified($0) }
    }

    func reset(_ action: AgentHotkeyAction) {
        set(action.defaultConfig, for: action)
        NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
    }

    func restoreDefaults() {
        for action in AgentHotkeyCatalog.available {
            set(action.defaultConfig, for: action)
        }
        NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
    }

    /// Labels of other actions bound to the same keys — two hotkeys on one
    /// chord means the second one silently loses its registration.
    ///
    /// A hold and a double-tap sharing one modifier is the intended pair
    /// (hold to talk, double-tap to latch), so that combination is not a clash.
    func conflicts(for action: AgentHotkeyAction) -> [String] {
        let mine = config(for: action)
        return AgentHotkeyCatalog.available
            .filter { other in
                guard other.id != action.id, config(for: other) == mine else { return false }
                let bothGestures = action.gesture != .chord && other.gesture != .chord
                return !(bothGestures && action.gesture != other.gesture)
            }
            .map(\.label)
    }
}
