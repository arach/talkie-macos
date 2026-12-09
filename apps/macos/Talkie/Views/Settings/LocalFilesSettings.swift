//
//  LocalFilesSettings.swift
//  Talkie macOS
//
//  Extracted from SettingsView.swift
//

import SwiftUI
import TalkieKit

private let logger = Log(.ui)

// MARK: - Local Files Settings View

struct LocalFilesSettingsView: View {
    @Environment(SettingsManager.self) private var settingsManager: SettingsManager
    @State private var showingTranscriptsFolderPicker = false
    @State private var showingAudioFolderPicker = false
    @State private var statusMessage: String?
    @State private var stats: (transcripts: Int, audioFiles: Int, totalSize: Int64) = (0, 0, 0)

    var body: some View {
        @Bindable var settings = settingsManager

        SettingsPageContainer {
            SettingsPageHeader(
                icon: "folder.badge.person.crop",
                title: "Local files",
                subtitle: "Store your transcripts and audio files locally on your Mac."
            )
        } content: {
            // MARK: - Value Proposition
            HStack(spacing: Spacing.sm) {
                Image(systemName: "lock.shield.fill")
                    .font(Theme.current.typeSectionTitle)
                    .foregroundStyle(Theme.current.foreground)

                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text("Your data, your files")
                        .font(Theme.current.typeSectionTitle)
                        .foregroundStyle(Theme.current.foreground)

                    Text("Local files are stored as plain text (Markdown) and standard audio formats. You can open, edit, backup, or move them freely. No lock-in, full portability.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                }
            }
            .padding(Spacing.md)
            .background(Theme.current.surface1)
            .cornerRadius(CornerRadius.sm)
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.sm)
                    .stroke(Theme.current.borderSubtle, lineWidth: 1)
            )

            // MARK: - Transcripts Section
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Transcripts")

                    Spacer()

                    HStack(spacing: Spacing.xxs) {
                        Circle()
                            .fill(settingsManager.saveTranscriptsLocally ? SemanticColor.positive : Color.secondary)
                            .frame(width: 6, height: 6)
                        Text(settingsManager.saveTranscriptsLocally ? "Enabled" : "Disabled")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(settingsManager.saveTranscriptsLocally ? SemanticColor.positive : Theme.current.foregroundSecondary)
                    }
                }

                HStack(spacing: Spacing.sm) {
                    Image(systemName: "doc.text.fill")
                        .font(Theme.current.typeSectionTitle)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text("Save Transcripts Locally")
                            .font(Theme.current.typeRowTitle)

                        HStack(spacing: Spacing.xxs) {
                            Text("Save as Markdown with YAML frontmatter.")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary)
                            Link("File format", destination: URL(string: "https://talkie.jdi.do/docs/file-format")!)
                                .font(Theme.current.typeCaption)
                        }
                    }

                    Spacer()

                    Toggle("", isOn: $settings.saveTranscriptsLocally)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .onChange(of: settingsManager.saveTranscriptsLocally) { _, enabled in
                            if enabled {
                                TranscriptFileManager.shared.ensureFoldersExist()
                                syncNow()
                            }
                        }
                }
                .padding(Spacing.sm)
                .background(Theme.current.surface1)
                .cornerRadius(CornerRadius.sm)

                if settingsManager.saveTranscriptsLocally {
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        Text("Folder path")
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundStyle(Theme.current.foregroundSecondary)

                        HStack(spacing: Spacing.sm) {
                            TextField(SettingsManager.defaultTranscriptsFolderPath, text: $settings.transcriptsFolderPath)
                                .textFieldStyle(.roundedBorder)
                                .font(Theme.current.typeCaption)

                            Button(action: { showingTranscriptsFolderPicker = true }) {
                                Image(systemName: "folder")
                                    .font(Theme.current.typeCaption)
                            }
                            .buttonStyle(.bordered)
                            .help("Browse for folder")

                            Button(action: { TranscriptFileManager.shared.openTranscriptsFolderInFinder() }) {
                                Image(systemName: "arrow.up.forward.square")
                                    .font(Theme.current.typeCaption)
                            }
                            .buttonStyle(.bordered)
                            .help("Open in Finder")
                        }
                    }
                    .padding(Spacing.sm)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Audio Section
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Audio files")

                    Spacer()

                    HStack(spacing: Spacing.xxs) {
                        Circle()
                            .fill(settingsManager.saveAudioLocally ? SemanticColor.positive : Color.secondary)
                            .frame(width: 6, height: 6)
                        Text(settingsManager.saveAudioLocally ? "Enabled" : "Disabled")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(settingsManager.saveAudioLocally ? SemanticColor.positive : Theme.current.foregroundSecondary)
                    }
                }

                HStack(spacing: Spacing.sm) {
                    Image(systemName: "waveform")
                        .font(Theme.current.typeSectionTitle)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text("Save Audio Files Locally")
                            .font(Theme.current.typeRowTitle)
                        Text("Copy M4A audio recordings to your local folder.")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }

                    Spacer()

                    Toggle("", isOn: $settings.saveAudioLocally)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .onChange(of: settingsManager.saveAudioLocally) { _, enabled in
                            if enabled {
                                TranscriptFileManager.shared.ensureFoldersExist()
                                syncNow()
                            }
                        }
                }
                .padding(Spacing.sm)
                .background(Theme.current.surface1)
                .cornerRadius(CornerRadius.sm)

                if settingsManager.saveAudioLocally {
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        Text("Folder path")
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundStyle(Theme.current.foregroundSecondary)

                        HStack(spacing: Spacing.sm) {
                            TextField(SettingsManager.defaultAudioFolderPath, text: $settings.audioFolderPath)
                                .textFieldStyle(.roundedBorder)
                                .font(Theme.current.typeCaption)

                            Button(action: { showingAudioFolderPicker = true }) {
                                Image(systemName: "folder")
                                    .font(Theme.current.typeCaption)
                            }
                            .buttonStyle(.bordered)
                            .help("Browse for folder")

                            Button(action: { TranscriptFileManager.shared.openAudioFolderInFinder() }) {
                                Image(systemName: "arrow.up.forward.square")
                                    .font(Theme.current.typeCaption)
                            }
                            .buttonStyle(.bordered)
                            .help("Open in Finder")
                        }

                        HStack(spacing: Spacing.xs) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(SemanticColor.warning)
                            Text("Audio files can take significant disk space")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(SemanticColor.warning)
                        }
                        .padding(Spacing.sm)
                        .background(SemanticColor.warning.opacity(Opacity.light))
                        .cornerRadius(CornerRadius.xs)
                    }
                    .padding(Spacing.sm)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // Stats and actions (only show if any local files enabled)
            if settingsManager.localFilesEnabled {
                // MARK: - Statistics Section
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    HStack(spacing: Spacing.sm) {

                        SettingsSectionHeading(title: "Statistics")

                        Spacer()

                        Button(action: refreshStats) {
                            HStack(spacing: Spacing.xxs) {
                                Image(systemName: "arrow.clockwise")
                                Text("Refresh")
                            }
                            .font(Theme.current.typeCaption)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                    }

                    HStack(spacing: Spacing.md) {
                        LocalFilesStatCard(
                            value: "\(stats.transcripts)",
                            label: "Transcripts",
                            color: Theme.current.foregroundSecondary,
                            icon: "doc.text"
                        )

                        LocalFilesStatCard(
                            value: "\(stats.audioFiles)",
                            label: "Audio Files",
                            color: Theme.current.foregroundSecondary,
                            icon: "waveform"
                        )

                        LocalFilesStatCard(
                            value: ByteCountFormatter.string(fromByteCount: stats.totalSize, countStyle: .file),
                            label: "Total Size",
                            color: Theme.current.foregroundSecondary,
                            icon: "externaldrive"
                        )
                    }
                }
                .settingsSectionCard(padding: Spacing.md)

                // MARK: - Quick Actions
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    HStack(spacing: Spacing.sm) {

                        SettingsSectionHeading(title: "Quick actions")

                        Spacer()
                    }

                    HStack(spacing: Spacing.sm) {
                        Button(action: syncNow) {
                            HStack(spacing: Spacing.xs) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                Text("Sync Now")
                            }
                            .font(Theme.current.typeCaption)
                            .padding(.horizontal, Spacing.sm)
                            .padding(.vertical, Spacing.sm)
                        }
                        .buttonStyle(.bordered)

                        if let message = statusMessage {
                            HStack(spacing: Spacing.xs) {
                                Image(systemName: message.contains("✓") ? "checkmark.circle.fill" : "info.circle.fill")
                                    .foregroundStyle(message.contains("✓") ? SemanticColor.positive : Theme.current.accent)
                                Text(message)
                                    .font(Theme.current.typeCaption)
                            }
                        }

                        Spacer()
                    }
                    .padding(Spacing.sm)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)
                }
                .settingsSectionCard(padding: Spacing.md)
            }
        }
        .fileImporter(
            isPresented: $showingTranscriptsFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    settingsManager.transcriptsFolderPath = url.path
                    TranscriptFileManager.shared.ensureFoldersExist()
                    refreshStats()
                }
            case .failure(let error):
                statusMessage = "Error: \(error.localizedDescription)"
            }
        }
        .fileImporter(
            isPresented: $showingAudioFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    settingsManager.audioFolderPath = url.path
                    TranscriptFileManager.shared.ensureFoldersExist()
                    refreshStats()
                }
            case .failure(let error):
                statusMessage = "Error: \(error.localizedDescription)"
            }
        }
        .onAppear {
            refreshStats()
        }
    }

    private func syncNow() {
        Task {
            await TranscriptFileManager.shared.syncAllMemos()
            await MainActor.run {
                statusMessage = "✓ Synced local files"
            }
            try? await Task.sleep(for: .seconds(2))
            await MainActor.run {
                refreshStats()
                if statusMessage == "✓ Synced local files" {
                    statusMessage = nil
                }
            }
        }
    }

    private func refreshStats() {
        stats = TranscriptFileManager.shared.getStats()
    }
}

// MARK: - Local Files Stat Card Component
private struct LocalFilesStatCard: View {
    let value: String
    let label: String
    let color: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.xs) {
                Image(systemName: icon)
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(color)
                Text(value)
                    .font(Theme.current.typeSectionTitle)
                    .foregroundStyle(color)
            }
            Text(label)
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
        }
        .padding(Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.current.surface1)
        .cornerRadius(CornerRadius.sm)
    }
}
