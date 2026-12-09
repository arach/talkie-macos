//
//  TerminalSettings.swift
//  Talkie
//
//  Base-level settings for Talkie's embedded terminal surfaces — the ⌃`
//  drawer, console tabs, and popouts. Shell + starting directory feed new
//  drawer sessions (applied the next time a session boots); appearance is
//  the shared ConsoleTerminalAppearanceControls every Ghostty surface reads.
//

import SwiftUI
import TalkieKit

struct TerminalSettingsView: View {
    @Environment(SettingsManager.self) private var settingsManager

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "apple.terminal",
                title: "Terminal",
                subtitle: "Shell, starting directory, and appearance for embedded terminals."
            )
        } content: {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                sessionSection
                appearanceSection
            }
        }
    }

    // MARK: Session

    private var sessionSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SettingsSectionHeading(
                title: "Session",
                subtitle: "Applies to new shell sessions. Restart a running session to use these settings."
            )

            HStack(alignment: .top, spacing: Spacing.lg) {
                shellPicker
                directoryField
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsSectionCard()
    }

    private var shellPicker: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("Shell")
                .settingsSearchAnchor("terminal.shell")
                .font(Theme.current.typeTechnicalValue)
                .foregroundStyle(Theme.current.foregroundSecondary)

            HStack(spacing: 2) {
                ForEach(TerminalShellOption.availableOptions, id: \.rawValue) { shell in
                    Button {
                        settingsManager.terminalDefaultShell = shell
                    } label: {
                        VStack(spacing: 2) {
                            Text(shell.displayName)
                                .font(Theme.current.typeBody)
                            Text(shell.description)
                                .font(Theme.current.typeTechnicalValue)
                        }
                        .foregroundStyle(
                            settingsManager.effectiveTerminalShell == shell
                                ? Color.white
                                : Theme.current.foregroundSecondary
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            settingsManager.effectiveTerminalShell == shell
                                ? settingsManager.resolvedAccentColor
                                : Color.clear
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Theme.current.backgroundTertiary)
            .clipShape(RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous))

            Text(settingsManager.effectiveTerminalShell.resolvedPath ?? "")
                .font(Theme.current.typeTechnicalValue)
                .foregroundStyle(Theme.current.foregroundMuted)
        }
    }

    private var directoryField: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("Starting directory")
                .settingsSearchAnchor("terminal.directory")
                .font(Theme.current.typeTechnicalValue)
                .foregroundStyle(Theme.current.foregroundSecondary)

            TextField("~", text: Bindable(settingsManager).terminalStartDirectory)
                .textFieldStyle(.plain)
                .font(Theme.current.typeTechnicalValue)
                .foregroundStyle(Theme.current.foreground)
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .frame(width: 260)
                .background(Theme.current.backgroundTertiary)
                .clipShape(RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous))

            Text("Tilde expands at launch — e.g. ~/dev/talkie.")
                .font(Theme.current.typeBody)
                .foregroundStyle(Theme.current.foregroundMuted)
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        ConsoleTerminalAppearanceControls(
            title: "Appearance",
            subtitle: "Theme, font, and size shared by the terminal drawer, console tabs, and popouts."
        )
        .settingsSectionCard()
    }
}
