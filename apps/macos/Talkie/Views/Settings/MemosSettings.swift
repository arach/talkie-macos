//
//  MemosSettings.swift
//  Talkie
//
//  Memos-specific settings
//

import SwiftUI

struct MemosSettingsView: View {
    @Environment(SettingsManager.self) private var settingsManager: SettingsManager

    var body: some View {
        @Bindable var settings = settingsManager

        SettingsPageContainer {
            SettingsPageHeader(
                icon: "doc.text",
                title: "Memos",
                subtitle: "Configure memo display and behavior."
            )
        } content: {
            // MARK: - Display Options
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {

                    Text("Display")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()
                }

                VStack(spacing: 12) {
                    // Default sort order
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.current.accent)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Default Sort Order")
                                .font(Theme.current.typeRowTitle)
                            Text("How memos are sorted by default")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                        }

                        Spacer()

                        Picker("", selection: .constant("newest")) {
                            Text("Newest First").tag("newest")
                            Text("Oldest First").tag("oldest")
                            Text("By Title").tag("title")
                            Text("By Duration").tag("duration")
                        }
                        .pickerStyle(.menu)
                        .frame(width: 130)
                    }
                    .padding(12)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)

                    // Show timestamps
                    HStack(spacing: 12) {
                        Image(systemName: "clock")
                            .font(.system(size: 16))
                            .foregroundStyle(SemanticColor.warning)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Relative Timestamps")
                                .font(Theme.current.typeRowTitle)
                            Text("Show \"2 hours ago\" instead of exact times")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                        }

                        Spacer()

                        Toggle("", isOn: .constant(true))
                            .toggleStyle(.switch)
                    }
                    .padding(12)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)
                }
            }
            .settingsSectionCard(padding: Spacing.lg)

            // MARK: - Transcription Display
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {

                    Text("Transcription")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()
                }

                VStack(spacing: 12) {
                    // Show raw transcript
                    HStack(spacing: 12) {
                        Image(systemName: "text.quote")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.current.foregroundSecondary)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show Raw Transcript")
                                .font(Theme.current.typeRowTitle)
                            Text("Display unprocessed transcript alongside cleaned version")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                        }

                        Spacer()

                        Toggle("", isOn: .constant(false))
                            .toggleStyle(.switch)
                    }
                    .padding(12)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)

                    // Word-level timestamps
                    HStack(spacing: 12) {
                        Image(systemName: "clock.badge.checkmark")
                            .font(.system(size: 16))
                            .foregroundStyle(SemanticColor.positive)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Word-Level Timestamps")
                                .font(Theme.current.typeRowTitle)
                            Text("Show precise timing for each word (when available)")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                        }

                        Spacer()

                        Toggle("", isOn: .constant(false))
                            .toggleStyle(.switch)
                    }
                    .padding(12)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)
                }
            }
            .settingsSectionCard(padding: Spacing.lg)

            // MARK: - List Behavior
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {

                    Text("List behavior")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()
                }

                VStack(spacing: 12) {
                    // Confirm before delete
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 16))
                            .foregroundStyle(SemanticColor.warning)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Confirm Before Delete")
                                .font(Theme.current.typeRowTitle)
                            Text("Ask for confirmation when deleting memos")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                        }

                        Spacer()

                        Toggle("", isOn: .constant(true))
                            .toggleStyle(.switch)
                    }
                    .padding(12)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)

                    // Auto-select newest
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.right.circle")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.current.foregroundSecondary)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Auto-Select Newest")
                                .font(Theme.current.typeRowTitle)
                            Text("Automatically select the newest memo when syncing")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                        }

                        Spacer()

                        Toggle("", isOn: .constant(false))
                            .toggleStyle(.switch)
                    }
                    .padding(12)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)
                }
            }
            .settingsSectionCard(padding: Spacing.lg)
        }
    }
}

#Preview {
    MemosSettingsView()
        .environment(SettingsManager.shared)
        .frame(width: 600, height: 700)
}
