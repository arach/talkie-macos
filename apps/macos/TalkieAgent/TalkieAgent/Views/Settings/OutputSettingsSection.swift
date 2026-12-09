//
//  OutputSettingsSection.swift
//  TalkieAgent
//
//  Output settings: routing mode and paste options
//

import SwiftUI
import TalkieKit

// MARK: - Output Settings Section

struct OutputSettingsSection: View {
    @ObservedObject private var settings = LiveSettings.shared

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "arrow.right.doc.on.clipboard",
                title: "Auto-paste",
                subtitle: "Configure how transcribed text is delivered."
            )
        } content: {
            SettingsCard(title: "Text delivery") {
                Picker("Text delivery", selection: $settings.routingMode) {
                    ForEach(RoutingMode.allCases, id: \.rawValue) { mode in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mode.displayName).font(SettingsType.rowTitle)
                            Text(mode.description)
                                .font(SettingsType.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                        .tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                .tint(.primary)

                if settings.routingMode == .paste {
                    Divider()

                    SettingsToggleRow(
                        "Press Enter after paste",
                        description: "Send Return after pasting, for chat apps and terminals.",
                        isOn: $settings.pressEnterAfterPaste
                    )
                }
            }

            SettingsCard(title: "Selection") {
                VStack(alignment: .leading, spacing: OpsSpacing.lg) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Selected text is replaced in place")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(OpsInk.ink)

                        Text("Highlight text, start dictation, and Talkie will overwrite the current selection when it pastes.")
                            .font(SettingsType.caption)
                            .foregroundStyle(OpsInk.muted)
                    }

                    HStack(spacing: OpsSpacing.xs) {
                        Image(systemName: "square.and.pencil")
                            .font(SettingsType.caption)
                            .foregroundStyle(OpsInk.dim)
                        Text("Hold Shift while recording if you want to open Scratchpad instead.")
                            .font(SettingsType.caption)
                            .foregroundStyle(OpsInk.dim)
                    }
                }
            }

        }
    }
}
