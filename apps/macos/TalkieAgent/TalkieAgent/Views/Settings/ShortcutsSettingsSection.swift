//
//  ShortcutsSettingsSection.swift
//  TalkieAgent
//
//  Every global hotkey the agent registers, editable in place.
//
//  Rows are built from `AgentHotkeyCatalog`, which is also what AppDelegate
//  registers from — so anything that shows up here can be rebound here, and the
//  registration dot next to each row is the live state of that same binding.
//

import SwiftUI
import TalkieKit

// MARK: - Shortcuts Settings Section

struct ShortcutsSettingsSection: View {
    @ObservedObject private var settings = LiveSettings.shared
    @StateObject private var hotkeys = AgentHotkeyStore()
    @State private var recordingID: String?
    @State private var query = ""
    @State private var statusTick = 0

    private var captureEnabled: Bool {
        if TalkieEnvironment.current == .production {
            return true
        }
        return TalkieSharedSettings.bool(forKey: AgentSettingsKey.featureCaptureEnabled)
    }

    /// Groups that still have rows after the filter is applied.
    private var visibleGroups: [(group: AgentHotkeyGroup, actions: [AgentHotkeyAction])] {
        AgentHotkeyGroup.allCases.compactMap { group in
            let actions = AgentHotkeyCatalog.actions(in: group).filter(matchesQuery)
            return actions.isEmpty ? nil : (group, actions)
        }
    }

    private func matchesQuery(_ action: AgentHotkeyAction) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return true }
        let haystack = [
            action.label,
            action.subtitle,
            hotkeys.config(for: action).displayString
        ].joined(separator: " ").lowercased()
        return haystack.contains(trimmed.lowercased())
    }

    private var unregistered: [AppDelegate.HotkeyRegistration] {
        _ = statusTick  // re-read registration state after every rebind
        return AppDelegate.hotkeyRegistrations.filter { !$0.isRegistered }
    }

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "command",
                title: "Shortcuts",
                subtitle: "Choose a shortcut to record a new binding."
            )
        } content: {
            filterField

            ForEach(visibleGroups, id: \.group.id) { entry in
                SettingsCard(title: entry.group.title) {
                    if let footnote = entry.group.footnote {
                        Text(footnote)
                            .font(SettingsType.caption)
                            .foregroundStyle(OpsInk.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if entry.group.requiresCaptureFeature && !captureEnabled {
                        captureDisabledNotice
                    }

                    rows(entry.actions)
                }
            }

            if visibleGroups.isEmpty {
                Text("No shortcut matches “\(query)”.")
                    .font(SettingsType.body)
                    .foregroundStyle(OpsInk.dim)
            }

            if !unregistered.isEmpty {
                unregisteredBanner
            }

            if hotkeys.hasModifiedShortcuts {
                restoreDefaultsButton
            }
        }
        .onAppear {
            hotkeys.reload()
            statusTick += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .hotkeyDidChange)) { _ in
            // AppDelegate re-registers on this same notification; give it a beat
            // before re-reading the registration dots.
            hotkeys.reload()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                statusTick += 1
            }
        }
    }

    // MARK: - Filter

    private var filterField: some View {
        HStack(spacing: OpsSpacing.md) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(OpsInk.dim)

            TextField("Filter shortcuts", text: $query)
                .textFieldStyle(.plain)
                .font(SettingsType.body)
                .foregroundStyle(OpsInk.ink)

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(OpsInk.dim)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, OpsSpacing.xl)
        .padding(.vertical, OpsSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: OpsRadius.standard)
                .fill(OpsSurface.inset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: OpsRadius.standard)
                .strokeBorder(OpsInk.border, lineWidth: OpsStroke.standard)
        )
    }

    // MARK: - Rows

    @ViewBuilder
    private func rows(_ actions: [AgentHotkeyAction]) -> some View {
        VStack(alignment: .leading, spacing: SettingsLayout.rowSpacing) {
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                if index > 0 {
                    Divider()
                }
                row(action)
            }
        }
    }

    private func row(_ action: AgentHotkeyAction) -> some View {
        let isPTT = action.id == AgentHotkeyCatalog.pushToTalk.id
        let needsPushToTalk = isPTT || action.id == AgentHotkeyCatalog.pttLatch.id
        let isLive = !needsPushToTalk || settings.pttEnabled
        let conflicts = hotkeys.conflicts(for: action)

        return HStack(alignment: .top, spacing: OpsSpacing.md) {
            statusDot(for: action, isLive: isLive)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 2) {
                Text(action.label)
                    .font(SettingsType.rowTitle)
                    .foregroundStyle(OpsInk.ink)

                Text(action.subtitle)
                    .font(SettingsType.caption)
                    .foregroundStyle(OpsInk.muted)
                    .fixedSize(horizontal: false, vertical: true)

                if recordingID == action.id {
                    note(recordingHint(for: action) + ". Press Escape to cancel.", tint: OpsInk.dim)
                } else if !conflicts.isEmpty {
                    note("Same keys as \(conflicts.joined(separator: ", ")) — only one will register",
                         tint: OpsTint.amber.color)
                } else if action.gesture == .chord && hotkeys.config(for: action).isModifierOnly {
                    note("This row needs a key as well as modifiers — record a combination", tint: OpsTint.amber.color)
                } else if action.gesture == .doubleTap && !hotkeys.config(for: action).isModifierOnly {
                    note("This gesture needs a single modifier key — record one on its own", tint: OpsTint.amber.color)
                } else if let issue = registrationIssue(for: action), isLive {
                    note(issue, tint: OpsTint.red.color)
                } else if isPTT && !settings.pttEnabled {
                    note("Push-to-talk is off — turn it on to register this shortcut", tint: OpsInk.dim)
                } else if action.id == AgentHotkeyCatalog.pttLatch.id && !settings.pttEnabled {
                    note("Push-to-talk is off — the latch has nothing to hold", tint: OpsInk.dim)
                }
            }

            Spacer(minLength: OpsSpacing.md)

            HStack(spacing: OpsSpacing.md) {
                if isPTT {
                    SettingsSwitch("Push-to-talk", isOn: $settings.pttEnabled)
                        .onChange(of: settings.pttEnabled) { _, _ in
                            NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
                        }
                }

                HotkeyRecorderButton(
                    hotkey: hotkeys.binding(for: action),
                    isRecording: Binding(
                        get: { recordingID == action.id },
                        set: { recordingID = $0 ? action.id : nil }
                    ),
                    showReset: false,
                    allowsModifierOnly: action.supportsModifierOnly || action.gesture == .doubleTap
                )

                resetButton(for: action)
            }
        }
    }

    /// Per-row revert. Keeps its footprint when unmodified so the recorder
    /// buttons stay on one vertical line.
    @ViewBuilder
    private func resetButton(for action: AgentHotkeyAction) -> some View {
        if hotkeys.isModified(action) {
            Button("Reset") {
                hotkeys.reset(action)
            }
            .settingsRoutineAction()
            .controlSize(.small)
            .help("Restore \(action.defaultConfig.displayString)")
            .frame(width: 55)
        } else {
            Color.clear.frame(width: 55, height: 24)
        }
    }

    private func recordingHint(for action: AgentHotkeyAction) -> String {
        if action.gesture == .doubleTap {
            return "Press one modifier key on its own — left and right are separate keys"
        }
        if action.supportsModifierOnly {
            return "Press a combination with ⌘, ⌥, ⌃, or ⇧ — or one modifier key on its own to hold"
        }
        return "Press any combination with ⌘, ⌥, ⌃, or ⇧"
    }

    private func note(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(SettingsType.caption)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 1)
    }

    // MARK: - Registration state

    private func registration(for action: AgentHotkeyAction) -> AppDelegate.HotkeyRegistration? {
        _ = statusTick
        return AppDelegate.hotkeyRegistration(for: action)
    }

    private func statusDot(for action: AgentHotkeyAction, isLive: Bool) -> some View {
        let registration = registration(for: action)
        let color: Color
        if !isLive || registration == nil {
            color = OpsInk.dim.opacity(0.5)
        } else {
            color = registration!.isRegistered ? OpsTint.green.color : OpsTint.red.color
        }
        return Circle()
            .fill(color)
            .frame(width: 6, height: 6)
    }

    private func registrationIssue(for action: AgentHotkeyAction) -> String? {
        guard let registration = registration(for: action), !registration.isRegistered else { return nil }

        let config = hotkeys.config(for: action)
        if config.modifierKey == nil,
           SystemReservedHotkeys.isAppleScreenshotShortcut(keyCode: config.keyCode, modifiers: config.modifiers) {
            return "Not registered — macOS may own this shortcut"
        }
        if let status = registration.lastStatus {
            return "Not registered (\(status)) — try restarting Agent"
        }
        if action.gesture == .doubleTap {
            return "Not registered — needs Accessibility access"
        }
        return "Not registered — try restarting Agent"
    }

    // MARK: - Banners

    private var captureDisabledNotice: some View {
        HStack(alignment: .top, spacing: OpsSpacing.md) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(OpsTint.amber.color)
                .font(.system(size: 11))
            Text("Capture is disabled in this environment. Shortcuts are saved here, but Agent will not register them until Capture is enabled.")
                .font(SettingsType.caption)
                .foregroundStyle(OpsInk.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }

    private var unregisteredBanner: some View {
        HStack(spacing: OpsSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(OpsTint.amber.color)
                .font(.system(size: 10))
            Text("\(unregistered.count) hotkey\(unregistered.count == 1 ? "" : "s") not registered: \(unregistered.map(\.label).joined(separator: ", "))")
                .font(SettingsType.caption)
                .foregroundStyle(OpsTint.amber.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }

    private var restoreDefaultsButton: some View {
        HStack {
            Spacer()
            Button("Restore default shortcuts", systemImage: "arrow.counterclockwise") {
                hotkeys.restoreDefaults()
            }
            .settingsRoutineAction()
            Spacer()
        }
        .padding(.top, OpsSpacing.sm)
    }
}
