//
//  CaptureSettingsSection.swift
//  TalkieAgent
//
//  Capture shortcuts: a configurable hotkey for each individual capture
//  action — the screenshot/recording HUD chords and the direct (no-HUD)
//  capture tools.
//
//  Each row writes its HotkeyConfig to the shared AgentSettingsKey that
//  AppDelegate.registerCaptureHotkeys reads, then HotkeyRecorderButton posts
//  .hotkeyDidChange so the agent re-registers from the value we just wrote.
//

import SwiftUI
import Carbon.HIToolbox
import TalkieKit

// MARK: - Capture action catalog

struct CaptureShortcut: Identifiable {
    /// The shared-settings key AppDelegate loads this hotkey from.
    let id: String
    let title: String
    let subtitle: String
    let defaultConfig: HotkeyConfig

    init(_ action: AgentHotkeyAction) {
        self.id = action.id
        self.title = action.label
        self.subtitle = action.subtitle
        self.defaultConfig = action.defaultConfig
    }
}

/// The capture slice of `AgentHotkeyCatalog` — this page shows the capture
/// hotkeys on their own; the Shortcuts page shows every hotkey in the catalog.
enum CaptureShortcuts {
    /// The Hyper layer (⌃⌥⇧⌘) — the default modifier for every capture action.
    /// Demo builds use a separate capture layer so they can run beside the
    /// main dev Agent without competing for the same global shortcuts.
    static var hyper: UInt32 { TalkieEnvironment.current.captureHotkeyModifiers }

    /// Chords that open the capture HUD on a given tab.
    static var chords: [CaptureShortcut] {
        AgentHotkeyCatalog.actions(in: .captureChords).map(CaptureShortcut.init)
    }

    /// Direct, no-HUD shortcuts that fire a capture tool without opening the HUD.
    static var direct: [CaptureShortcut] {
        AgentHotkeyCatalog.actions(in: .captureDirect).map(CaptureShortcut.init)
    }

    /// Stateful capture destination controls.
    static var targets: [CaptureShortcut] {
        AgentHotkeyCatalog.actions(in: .captureTargets).map(CaptureShortcut.init)
    }

    static var all: [CaptureShortcut] { chords + direct + targets }
}

// MARK: - Model

@MainActor
final class CaptureShortcutsModel: ObservableObject {
    @Published private var configs: [String: HotkeyConfig] = [:]

    init() { reload() }

    func reload() {
        var loaded: [String: HotkeyConfig] = [:]
        for shortcut in CaptureShortcuts.all {
            let rawConfig = Self.load(key: shortcut.id) ?? shortcut.defaultConfig
            let config = Self.sanitized(rawConfig, for: shortcut)
            loaded[shortcut.id] = config
            if config != rawConfig {
                Self.persist(config, key: shortcut.id)
            }
        }
        configs = loaded
    }

    func binding(for shortcut: CaptureShortcut) -> Binding<HotkeyConfig> {
        Binding(
            get: { [weak self] in self?.configs[shortcut.id] ?? shortcut.defaultConfig },
            set: { [weak self] newValue in self?.set(newValue, for: shortcut.id) }
        )
    }

    private func isModified(_ shortcut: CaptureShortcut) -> Bool {
        (configs[shortcut.id] ?? shortcut.defaultConfig) != shortcut.defaultConfig
    }

    var hasModifiedShortcuts: Bool {
        CaptureShortcuts.all.contains { isModified($0) }
    }

    func restoreDefaults() {
        for shortcut in CaptureShortcuts.all {
            configs[shortcut.id] = shortcut.defaultConfig
            Self.persist(shortcut.defaultConfig, key: shortcut.id)
        }
        NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
    }

    /// Writes the new config through to shared settings synchronously. The
    /// HotkeyRecorderButton posts .hotkeyDidChange immediately after this
    /// returns, so AppDelegate re-registers from the freshly-written value.
    private func set(_ config: HotkeyConfig, for key: String) {
        guard let shortcut = CaptureShortcuts.all.first(where: { $0.id == key }) else {
            configs[key] = config
            Self.persist(config, key: key)
            return
        }

        let sanitized = Self.sanitized(config, for: shortcut)
        configs[key] = sanitized
        Self.persist(sanitized, key: key)
    }

    private static func load(key: String) -> HotkeyConfig? {
        guard let data = TalkieSharedSettings.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(HotkeyConfig.self, from: data)
    }

    private static func persist(_ config: HotkeyConfig, key: String) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        TalkieSharedSettings.set(data, forKey: key)
    }

    private static func sanitized(_ config: HotkeyConfig, for shortcut: CaptureShortcut) -> HotkeyConfig {
        guard SystemReservedHotkeys.isAppleScreenshotShortcut(
            keyCode: config.keyCode,
            modifiers: config.modifiers
        ) else {
            return config
        }

        Log(.system).warning(
            "Saved Apple screenshot shortcut for capture; registration may fail if macOS still owns it",
            detail: "key=\(shortcut.id) keyCode=\(config.keyCode) modifiers=\(config.modifiers)"
        )
        return config
    }
}

// MARK: - Section

struct CaptureSettingsSection: View {
    @StateObject private var model = CaptureShortcutsModel()
    @ObservedObject private var settings = LiveSettings.shared
    @State private var recordingKey: String?

    private var captureEnabled: Bool {
        if TalkieEnvironment.current == .production {
            return true
        }
        return TalkieSharedSettings.bool(forKey: AgentSettingsKey.featureCaptureEnabled)
    }

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "viewfinder",
                title: "Capture",
                subtitle: "Choose screen-recording quality, audio, and capture shortcuts."
            )
        } content: {
            if !captureEnabled {
                captureDisabledNotice
            }

            SettingsCard(title: "Screen recording") {
                screenRecordingSettings
            }

            SettingsCard(title: "Capture HUD") {
                shortcutRows(CaptureShortcuts.chords)
            }

            SettingsCard(title: "Direct capture tools") {
                shortcutRows(CaptureShortcuts.direct)
            }

            SettingsCard(title: "Capture target") {
                shortcutRows(CaptureShortcuts.targets)
            }

            Text("Defaults use the Hyper layer (⌃⌥⇧⌘). Direct capture tools skip the HUD; screenshot rows fire immediately. A shortcut that collides with a HUD chord is skipped when hotkeys register.")
                .font(SettingsType.caption)
                .foregroundStyle(OpsInk.muted)
                .fixedSize(horizontal: false, vertical: true)

            if model.hasModifiedShortcuts {
                restoreDefaultsButton
            }
        }
        .onAppear { model.reload() }
    }

    private var screenRecordingSettings: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.rowSpacing) {
            SettingsRow(
                "Quality",
                description: "\(settings.screenRecordingQualityPreset.bitrateSummary) · \(settings.screenRecordingQualityPreset.fpsSummary)"
            ) {
                SettingsSegmentedPicker(
                    title: "Quality",
                    selection: $settings.screenRecordingQualityPreset,
                    options: ScreenRecordingQualityPreset.allCases,
                    label: { $0.label }
                )
                .frame(width: SettingsLayout.choiceWidth)
            }

            SettingsRow("Countdown") {
                SettingsSegmentedPicker(
                    title: "Countdown",
                    selection: $settings.screenRecordingCountdownSeconds,
                    options: Array(Set([0, 1, 3, 5, settings.screenRecordingCountdownSeconds])).sorted(),
                    label: { $0 == 0 ? "Off" : "\($0)s" }
                )
                .frame(width: SettingsLayout.choiceWidth)
            }

            SettingsRow("Duration limit") {
                SettingsSegmentedPicker(
                    title: "Duration limit",
                    selection: $settings.screenRecordingMaxDurationSeconds,
                    options: Array(Set([0, 600, 1_800, 3_600, settings.screenRecordingMaxDurationSeconds])).sorted(),
                    label: durationLabel
                )
                .frame(width: SettingsLayout.choiceWidth)
            }

            Divider()

            SettingsToggleRow(
                "System audio",
                description: "Capture app and system audio in screen clips",
                isOn: $settings.screenRecordingIncludesSystemAudio
            )

            SettingsToggleRow(
                "Microphone",
                description: "Add voiceover from the selected input device",
                isOn: $settings.screenRecordingIncludesMicrophone
            )

            SettingsToggleRow(
                "Camera bubble",
                description: "Show the face camera bubble while screen recording",
                isOn: $settings.screenRecordingShowsCameraBubble
            )
        }
    }

    private func durationLabel(_ seconds: Int) -> String {
        switch seconds {
        case 0: "Off"
        case 600: "10m"
        case 1_800: "30m"
        case 3_600: "1h"
        default: "\(seconds)s"
        }
    }

    @ViewBuilder
    private func shortcutRows(_ shortcuts: [CaptureShortcut]) -> some View {
        VStack(alignment: .leading, spacing: SettingsLayout.rowSpacing) {
            ForEach(Array(shortcuts.enumerated()), id: \.element.id) { index, shortcut in
                if index > 0 {
                    Divider()
                }
                shortcutRow(shortcut)
            }
        }
    }

    private func shortcutRow(_ shortcut: CaptureShortcut) -> some View {
        SettingsRow(shortcut.title, description: shortcut.subtitle) {
            HotkeyRecorderButton(
                hotkey: model.binding(for: shortcut),
                isRecording: recordingBinding(for: shortcut.id),
                showReset: false
            )
        }
    }

    private func recordingBinding(for key: String) -> Binding<Bool> {
        Binding(
            get: { recordingKey == key },
            set: { recordingKey = $0 ? key : nil }
        )
    }

    private var captureDisabledNotice: some View {
        SettingsCard {
            HStack(alignment: .top, spacing: Spacing.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 11))
                Text("Capture is currently disabled by a feature flag. Shortcuts here are saved but won’t fire until capture is enabled.")
                    .font(SettingsType.caption)
                    .foregroundStyle(AgentTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
        }
    }

    private var restoreDefaultsButton: some View {
        HStack {
            Spacer()

            RestoreCaptureDefaultsButton { model.restoreDefaults() }

            Spacer()
        }
        .padding(.top, Spacing.sm)
    }
}

private struct RestoreCaptureDefaultsButton: View {
    let action: () -> Void

    var body: some View {
        Button("Restore default capture shortcuts", systemImage: "arrow.counterclockwise", action: action)
            .settingsRoutineAction()
    }
}
