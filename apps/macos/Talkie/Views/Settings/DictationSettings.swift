//
//  DictationSettings.swift
//  Talkie
//
//  Dictation settings - Recording and Delivery configuration
//

import SwiftUI
import TalkieKit

private let log = Log(.ui)

// MARK: - Recording Settings Content

/// Recording controls use flat sections; bindings remain owned by AgentSettings.
struct DictationRecordingSettingsContent: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings
    @State private var isRecordingToggle = false
    @State private var isRecordingPTT = false

    var body: some View {
        @Bindable var live = liveSettings

        VStack(alignment: .leading, spacing: Spacing.lg) {
            VStack(alignment: .leading, spacing: 0) {
                SettingsSectionHeading(title: "Triggers", subtitle: "Keys that start and stop dictation.")
                    .settingsSearchAnchor("dictation.shortcut")
                    .padding(.bottom, Spacing.sm)
                SettingsRow(title: "Toggle recording", caption: "Press once to start, press again to stop.") {
                    HotkeyRecorderButton(hotkey: $live.hotkey, isRecording: $isRecordingToggle, usesSettingsStyle: true)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Toggle recording shortcut")
                }
                Divider()
                SettingsRow(title: "Push-to-talk", caption: "Hold to record, release to stop. A single modifier key — right ⌥ — works here.") {
                    HStack(spacing: Spacing.md) {
                        HotkeyRecorderButton(hotkey: $live.pttHotkey, isRecording: $isRecordingPTT, resetValue: .defaultPTT, usesSettingsStyle: true, allowsModifierOnly: true)
                            .opacity(live.pttEnabled ? 1 : 0.5)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("Push-to-talk shortcut")
                        Toggle("Enable push-to-talk", isOn: $live.pttEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: Spacing.sm) {
                SettingsSectionHeading(title: "Microphone", subtitle: "Input device and live level.")
                    .settingsSearchAnchor("dictation.microphone")
                AudioDeviceSelector()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            EnginePickerSection()
                .settingsSearchAnchor("dictation.model")
            Divider()
            DictationSoundsSection()
            Divider()
            DictationIndicatorsSection()
        }
    }
}

private struct DictationSoundsSection: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings

    var body: some View {
        @Bindable var live = liveSettings
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: Spacing.md) {
                SettingsSectionHeading(title: "Sounds", subtitle: "Audio cues for each stage of a dictation.")
                    .settingsSearchAnchor("dictation.sounds")
                Spacer(minLength: Spacing.sm)
                PlaySequenceButton(sounds: [live.startSound, live.finishSound, live.pastedSound])
            }
            Text([live.startSound, live.finishSound, live.pastedSound].map(\.displayName).joined(separator: " → "))
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
                .padding(.vertical, Spacing.xs)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Spacing.xl) {
                    DictationSoundAssignments().frame(width: 300)
                    DictationSoundBoard().frame(minWidth: 300)
                }
                VStack(alignment: .leading, spacing: Spacing.lg) {
                    DictationSoundAssignments()
                    DictationSoundBoard()
                }
            }
            .padding(.top, Spacing.sm)
        }
    }
}

private struct DictationSoundAssignments: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings

    var body: some View {
        @Bindable var live = liveSettings
        VStack(alignment: .leading, spacing: 0) {
            Text("Assigned sounds")
                .font(Theme.current.typeRowTitle)
                .padding(.bottom, Spacing.xs)
            DictationSoundRow(event: .start, sound: $live.startSound)
            Divider()
            DictationSoundRow(event: .finish, sound: $live.finishSound)
            Divider()
            DictationSoundRow(event: .paste, sound: $live.pastedSound)
        }
    }
}

private struct DictationSoundBoard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text("Sound board").font(Theme.current.typeRowTitle)
                Text("Preview only")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: Spacing.xs)], spacing: Spacing.xs) {
                // "None" has nothing to preview; it stays a choice in the
                // Assigned sounds menus.
                ForEach(TalkieSound.allCases.filter { $0 != .none }, id: \.self) { sound in
                    DictationSoundPad(sound: sound)
                }
            }
        }
    }
}

private struct DictationSoundPad: View {
    let sound: TalkieSound
    @State private var auditionID = 0
    @State private var isPlaying = false

    var body: some View {
        Button {
            isPlaying = true
            auditionID += 1
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isPlaying ? "speaker.wave.2" : "play")
                    .font(.system(size: 9, weight: .regular))
                    .foregroundStyle(isPlaying ? Theme.current.accent : Theme.current.foregroundSecondary)
                    .frame(width: 12)
                Text(sound.displayName)
                    .font(Theme.current.typeBody)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(DictationSoundPadStyle(isPlaying: isPlaying))
        .accessibilityLabel("Audition \(sound.displayName)")
        .accessibilityValue(isPlaying ? "Playing" : "Ready")
        .help("Preview \(sound.displayName) without changing assignments")
        .task(id: auditionID) {
            guard auditionID > 0, isPlaying else { return }
            await SoundManager.shared.audition(sound)
            guard !Task.isCancelled else { return }
            isPlaying = false
        }
        .onDisappear { isPlaying = false }
    }
}

private struct DictationSoundPadStyle: ButtonStyle {
    let isPlaying: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.current.foreground)
            .background(configuration.isPressed || isPlaying ? Theme.current.surface2 : Color.clear,
                        in: .rect(cornerRadius: CornerRadius.xs))
            .overlay {
                RoundedRectangle(cornerRadius: CornerRadius.xs)
                    .strokeBorder(Theme.current.borderSubtle, lineWidth: BorderWidth.thin)
            }
            .opacity(isEnabled ? 1 : 0.4)
    }
}

private struct DictationSoundRow: View {
    let event: SoundEvent
    @Binding var sound: TalkieSound

    var body: some View {
        SettingsRow(title: event.rawValue) {
            HStack(spacing: Spacing.sm) {
                Menu {
                    ForEach(TalkieSound.allCases, id: \.self) { option in
                        Button {
                            sound = option
                            SoundManager.shared.preview(option)
                        } label: {
                            if sound == option {
                                Label(option.displayName, systemImage: "checkmark")
                            } else {
                                Text(option.displayName)
                            }
                        }
                    }
                } label: {
                    Text(sound.displayName)
                        .frame(minWidth: 80, alignment: .leading)
                }
                .controlSize(.small)
                // A chosen value, not a call to act: neutral, not accent.
                .tint(Theme.current.foreground)
                .accessibilityLabel("\(event.rawValue) sound")
                .accessibilityValue(sound.displayName)
                .accessibilityHint(event.description)
                Button("Preview \(event.rawValue.lowercased()) sound", systemImage: "play.fill") {
                    SoundManager.shared.preview(sound)
                }
                .labelStyle(.iconOnly)
                .settingsRoutineAction()
                .disabled(sound == .none)
                .help("Preview \(sound.displayName)")
            }
        }
    }
}

private struct DictationIndicatorsSection: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(alignment: .top, spacing: Spacing.md) {
                SettingsSectionHeading(title: "Indicators", subtitle: "On-screen feedback while recording. The Talkie surface takes priority over the top bar.")
                    .settingsSearchAnchor("dictation.display")
                Spacer(minLength: Spacing.sm)
                Button("Open agent settings") { ServiceManager.shared.live.showSettings() }
                    .settingsRoutineAction()
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Spacing.lg) {
                    DictationIndicatorPreview(width: 380)
                    DictationIndicatorControls().frame(minWidth: 260)
                }
                VStack(alignment: .leading, spacing: Spacing.md) {
                    DictationIndicatorPreview(width: 300)
                    DictationIndicatorControls()
                }
            }
        }
        .onAppear {
            if liveSettings.overlayStyle.showsTopOverlay, liveSettings.overlayStyle != .particles {
                liveSettings.overlayStyle = .particles
            }
            if liveSettings.pillPosition == .topCenter {
                liveSettings.pillPosition = .bottomCenter
            }
        }
    }
}

private struct DictationIndicatorPreview: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings
    let width: CGFloat

    var body: some View {
        @Bindable var live = liveSettings
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("Top bar above; recording pill below.")
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
            TalkieKit.LivePreviewScreen(
                overlayStyle: $live.overlayStyle,
                hudPlacement: $live.overlayPlacement,
                pillEnabled: $live.pillEnabled,
                pillPlacement: $live.pillPlacement,
                accentTint: Theme.current.foregroundSecondary,
                width: width
            )
            .accessibilityLabel("Recording indicator preview")
        }
    }
}

private struct DictationIndicatorControls: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings

    var body: some View {
        @Bindable var live = liveSettings
        VStack(alignment: .leading, spacing: Spacing.md) {
            Toggle("Show top bar", isOn: Binding(
                get: { live.overlayStyle.showsTopOverlay },
                set: { live.overlayStyle = $0 ? .particles : .pillOnly }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("Recording feedback at the top edge")
            OverlayQuickPositionRow(placement: $live.overlayPlacement)
                .opacity(live.overlayStyle.showsTopOverlay ? 1 : 0.45)
            Divider()
            Toggle("Show recording pill", isOn: $live.pillEnabled)
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("Small indicator that stays visible while recording")
            PillQuickPositionRow(placement: $live.pillPlacement)
                .opacity(live.pillEnabled ? 1 : 0.45)
                .disabled(!live.pillEnabled)
        }
        .font(Theme.current.typeRowTitle)
        .tint(Theme.current.foregroundSecondary)
    }
}

// MARK: - Delivery Settings Content

/// Delivery tab: Paste action, behavior, drafts, context
/// Everything about "what happens to the text after recording"
struct DictationDeliverySettingsContent: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings

    var body: some View {
        @Bindable var live = liveSettings

        VStack(alignment: .leading, spacing: Spacing.lg) {
            // MARK: - Paste Action Section
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Paste action")
                        .settingsSearchAnchor("dictation.delivery")

                    Spacer()

                    Text(live.routingMode.displayName)
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundStyle(Theme.current.accent.opacity(Opacity.prominent))
                }

                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Text("Where transcribed text is sent after recording completes.")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundSecondary.opacity(Opacity.prominent))

                    RadioButtonRow(
                        title: RoutingMode.paste.displayName,
                        description: RoutingMode.paste.description,
                        value: RoutingMode.paste,
                        selectedValue: live.routingMode
                    ) {
                        live.routingMode = .paste
                    }

                    RadioButtonRow(
                        title: RoutingMode.clipboardOnly.displayName,
                        description: RoutingMode.clipboardOnly.description,
                        value: RoutingMode.clipboardOnly,
                        selectedValue: live.routingMode
                    ) {
                        live.routingMode = .clipboardOnly
                    }
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Behavior Section
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Behavior")

                    Spacer()
                }

                StyledToggle(
                    label: "Paste back into the origin input",
                    isOn: $live.returnToOriginAfterPaste,
                    help: "When you move away during dictation, switch back to the original app/input before inserting text"
                )
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Selection Section
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Selection")

                    Spacer()
                }

                VStack(alignment: .leading, spacing: Spacing.sm) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Selected text is replaced in place")
                            .font(Theme.current.typeRowTitle)
                            .foregroundColor(Theme.current.foreground)

                        Text("Highlight text, start dictation, and Talkie will overwrite the current selection when it pastes.")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundMuted)
                    }

                    HStack(spacing: Spacing.xs) {
                        Image(systemName: "square.and.pencil")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundMuted)
                        Text("Hold Shift while recording if you want to route the result to Drafts instead.")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundMuted)
                    }
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Context Preference Section
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Context preference")

                    Spacer()
                }

                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Text("Which app context should be considered primary for recordings.")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundSecondary.opacity(Opacity.prominent))

                    RadioButtonRow(
                        title: PrimaryContextSource.startApp.displayName,
                        description: PrimaryContextSource.startApp.description,
                        value: .startApp,
                        selectedValue: live.primaryContextSource
                    ) {
                        live.primaryContextSource = .startApp
                    }

                    RadioButtonRow(
                        title: PrimaryContextSource.endApp.displayName,
                        description: PrimaryContextSource.endApp.description,
                        value: .endApp,
                        selectedValue: live.primaryContextSource
                    ) {
                        live.primaryContextSource = .endApp
                    }
                }
            }
            .settingsSectionCard(padding: Spacing.md)
        }
    }
}

private struct OverlayQuickPositionRow: View {
    @Binding var placement: NormalizedPlacement

    var body: some View {
        Picker("Top bar position", selection: Binding(
            get: { placement.nearestIndicatorPosition },
            set: { placement = .init(indicatorPosition: $0) }
        )) {
            Text("Left").tag(IndicatorPosition.topLeft)
            Text("Center").tag(IndicatorPosition.topCenter)
            Text("Right").tag(IndicatorPosition.topRight)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
    }
}

private struct PillQuickPositionRow: View {
    @Binding var placement: NormalizedPlacement

    var body: some View {
        Picker("Recording pill position", selection: Binding(
            get: { placement.nearestPillPosition == .topCenter ? PillPosition.bottomCenter : placement.nearestPillPosition },
            set: { placement = .init(pillPosition: $0) }
        )) {
            Text("Left").tag(PillPosition.bottomLeft)
            Text("Center").tag(PillPosition.bottomCenter)
            Text("Right").tag(PillPosition.bottomRight)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
    }
}

// MARK: - Capture Settings Recap (JSON)

/// Compact JSON representation of capture settings
struct CaptureSettingsRecap: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings

    private var jsonString: String {
        let settings: [String: Any] = [
            "hotkey": liveSettings.hotkey.displayString,
            "ptt": [
                "enabled": liveSettings.pttEnabled,
                "hotkey": liveSettings.pttHotkey.displayString
            ],
            "overlay": [
                "style": liveSettings.overlayStyle.rawValue,
                "position": liveSettings.overlayPosition.rawValue
            ],
            "floatingPill": [
                "position": liveSettings.pillPosition.rawValue,
                "expands": liveSettings.pillExpandsDuringRecording,
                "allScreens": liveSettings.pillShowOnAllScreens
            ],
            "sounds": [
                "start": liveSettings.startSound.rawValue,
                "finish": liveSettings.finishSound.rawValue,
                "paste": liveSettings.pastedSound.rawValue
            ]
        ]

        // Format as compact JSON
        if let data = try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]),
           let string = String(data: data, encoding: .utf8) {
            return string
        }
        return "{}"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack {
                Image(systemName: "curlybraces")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundMuted)

                Text("Settings")
                    .font(Theme.current.typeTechnicalLabel)
                    .foregroundColor(Theme.current.foregroundMuted)

                Spacer()

                Button(action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(jsonString, forType: .string)
                }) {
                    Image(systemName: "doc.on.doc")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundMuted)
                }
                .buttonStyle(.plain)
                .help("Copy to clipboard")
            }

            Text(jsonString)
                .font(Theme.current.typeTechnicalValue)
                .foregroundColor(Theme.current.foregroundSecondary)
                .textSelection(.enabled)
                .lineLimit(2)
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.xs)
                .fill(Theme.current.surface1.opacity(Opacity.half))
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.xs)
                        .stroke(Theme.current.divider.opacity(Opacity.half), lineWidth: 0.5)
                )
        )
    }
}

// MARK: - Previews

#Preview("Recording") {
    DictationRecordingSettingsContent()
        .environment(AgentSettings.shared)
        .environment(SettingsManager.shared)
        .environment(EngineClient.shared)
        .frame(width: 600, height: 800)
}

#Preview("Delivery") {
    DictationDeliverySettingsContent()
        .environment(AgentSettings.shared)
        .frame(width: 600, height: 500)
}
