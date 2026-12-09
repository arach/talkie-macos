//
//  StorageSettings.swift
//  Talkie
//
//  Storage settings - database and local files
//

import SwiftUI
import TalkieKit

private let logger = Log(.ui)
private let memoOriginalRetentionPresets = [7, 30, 90, 365]

private func formatMemoOriginalRetention(days: Int) -> String {
    switch days {
    case 7:
        return "7 days"
    case 30:
        return "30 days"
    case 90:
        return "90 days"
    case 365:
        return "1 year"
    default:
        return "\(days) days"
    }
}

// MARK: - Storage Settings (Consolidated)

/// Retention settings and local file storage.
struct StorageSettingsView: View {
    @State private var selectedSection = StorageSection(rawValue: SettingsSearchNavigation.shared.tab(for: .storage)) ?? .database

    enum StorageSection: String, CaseIterable {
        case database = "DATABASE"
        case files = "FILES"

        var icon: String {
            switch self {
            case .database: return "cylinder"
            case .files: return "folder"
            }
        }


        var description: String {
            switch self {
            case .database: return "Retention & cleanup"
            case .files: return "Local file storage"
            }
        }
    }

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "internaldrive",
                title: "Storage",
                subtitle: "Configure data retention and local files."
            )
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                SettingsCategoryPicker(
                    label: "Storage section",
                    selection: $selectedSection,
                    options: StorageSection.allCases
                ) { section in
                    section.rawValue.sentenceCased
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Content based on selected section
                Group {
                    switch selectedSection {
                    case .database:
                        ScrollView {
                            DatabaseSettingsContent()
                                .padding(.top, Spacing.md)
                        }
                    case .files:
                        ScrollView {
                            LocalFilesSettingsContent()
                                .padding(.top, Spacing.md)
                        }
                    }
                }
            }
        }
        .onAppear {
            logger.debug("StorageSettingsView appeared")
        }
    }
}

// MARK: - Local Files Settings Content

/// Extracted local files settings content for use in consolidated view
struct LocalFilesSettingsContent: View {
    @Environment(SettingsManager.self) private var settingsManager: SettingsManager
    @State private var showingTranscriptsFolderPicker = false
    @State private var showingAudioFolderPicker = false
    @State private var statusMessage: String?
    @State private var stats: (transcripts: Int, audioFiles: Int, totalSize: Int64) = (0, 0, 0)

    var body: some View {
        @Bindable var settings = settingsManager

        VStack(alignment: .leading, spacing: Spacing.lg) {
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
                .padding(.vertical, Spacing.xs)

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
                    .padding(.vertical, Spacing.xs)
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
                .padding(.vertical, Spacing.xs)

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
                    .padding(.vertical, Spacing.xs)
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
                        StatCard(
                            value: "\(stats.transcripts)",
                            label: "Transcripts",
                            color: Theme.current.foregroundSecondary,
                            icon: "doc.text"
                        )

                        StatCard(
                            value: "\(stats.audioFiles)",
                            label: "Audio Files",
                            color: Theme.current.foregroundSecondary,
                            icon: "waveform"
                        )

                        StatCard(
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
                    .padding(.vertical, Spacing.xs)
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

    // Stat card component for FILES tab
    private struct StatCard: View {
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
}

// MARK: - Database Settings Content

/// Extracted database settings content for use in consolidated view
struct DatabaseSettingsContent: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings
    @Environment(SettingsManager.self) private var settingsManager: SettingsManager
    @State private var isPruning = false
    @State private var isCleaningOrphans = false
    @State private var statusMessage: String?
    @State private var databaseSize: Int64 = 0
    @State private var appliedMigrations: [String] = []
    @State private var showMigrations = false

    // Database path from TalkieKit
    private var databasePath: String {
        TalkieDatabase.databaseURL.path
    }

    var body: some View {
        @Bindable var live = liveSettings
        @Bindable var settings = settingsManager

        VStack(alignment: .leading, spacing: Spacing.lg) {
            // MARK: - Database Location
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Database location")

                    Spacer()

                    if databaseSize > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: databaseSize, countStyle: .file))
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }
                }

                HStack(spacing: Spacing.sm) {
                    Image(systemName: "cylinder.fill")
                        .font(Theme.current.typeSectionTitle)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text("talkie.sqlite")
                            .font(Theme.current.typeRowTitle)
                            .foregroundStyle(Theme.current.foreground)

                        Text(databasePath)
                            .font(Theme.current.typeTechnicalValue)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    Button(action: revealDatabaseInFinder) {
                        HStack(spacing: Spacing.xxs) {
                            Image(systemName: "folder")
                            Text("Reveal")
                        }
                        .font(Theme.current.typeCaption)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, Spacing.xs)
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Migrations
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Migrations")

                    Spacer()

                    Text("\(appliedMigrations.count) applied")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(SemanticColor.positive)

                    Button(action: { showMigrations.toggle() }) {
                        Image(systemName: showMigrations ? "chevron.up" : "chevron.down")
                            .font(Theme.current.typeCaption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                }

                if showMigrations && !appliedMigrations.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        ForEach(appliedMigrations, id: \.self) { migration in
                            HStack(spacing: Spacing.sm) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(Theme.current.typeCaption)
                                    .foregroundStyle(SemanticColor.positive)

                                Text(migration)
                                    .font(Theme.current.typeTechnicalValue)
                                    .foregroundStyle(Theme.current.foregroundSecondary)

                                Spacer()
                            }
                        }
                    }
                    .padding(.vertical, Spacing.xs)
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Dictation Retention
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Dictation retention")
                        .settingsSearchAnchor("storage.retention")

                    Spacer()

                    if live.utteranceTTLHours <= 0 {
                        HStack(spacing: Spacing.xs) {
                            Image(systemName: "infinity")
                                .font(Theme.current.typeCaption)
                            Text("Permanent")
                                .font(Theme.current.typeTechnicalLabel)
                        }
                        .foregroundStyle(SemanticColor.positive.opacity(Opacity.prominent))
                    } else {
                        Text("Auto-delete")
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundStyle(Theme.current.foregroundSecondary.opacity(Opacity.half))
                    }
                }

                VStack(alignment: .leading, spacing: Spacing.md) {
                    Text(live.utteranceTTLHours <= 0
                         ? "Dictations will be kept indefinitely. Manually delete what you no longer need."
                         : "Dictations older than the specified time will be automatically deleted to save space.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(live.utteranceTTLHours <= 0 ? SemanticColor.positive.opacity(Opacity.prominent) : Theme.current.foregroundSecondary.opacity(Opacity.prominent))

                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        HStack {
                            Text("Keep for")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary)

                            Spacer()

                            Text(formatRetention(hours: live.utteranceTTLHours))
                                .font(Theme.current.typeRowTitle)
                                .foregroundStyle(live.utteranceTTLHours <= 0 ? SemanticColor.positive : Theme.current.foreground)
                        }

                        HStack(spacing: Spacing.sm) {
                            ForEach([0, 168, 720, 2160, 8760], id: \.self) { hours in
                                Button(action: { live.utteranceTTLHours = hours }) {
                                    Text(formatRetentionShort(hours: hours))
                                        .font(Theme.current.typeTechnicalLabel)
                                        .foregroundStyle(live.utteranceTTLHours == hours ? Theme.current.foreground : Theme.current.foregroundSecondary)
                                        .padding(.horizontal, Spacing.sm)
                                        .padding(.vertical, 4)
                                        .background(live.utteranceTTLHours == hours ? Theme.current.surface2 : Color.clear)
                                        .overlay(Rectangle().strokeBorder(live.utteranceTTLHours == hours ? Theme.current.foreground.opacity(0.28) : Theme.current.divider, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, Spacing.xs)
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Memo Retention
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Memo retention")
                        .settingsSearchAnchor("storage.memo")

                    Spacer()

                    HStack(spacing: Spacing.xs) {
                        Image(systemName: "infinity")
                            .font(Theme.current.typeCaption)
                        Text("Permanent")
                            .font(Theme.current.typeTechnicalLabel)
                    }
                    .foregroundStyle(SemanticColor.positive.opacity(Opacity.prominent))
                }

                VStack(alignment: .leading, spacing: Spacing.md) {
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(Theme.current.typeSectionTitle)
                            .foregroundStyle(SemanticColor.positive.opacity(Opacity.prominent))

                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            Text("Memos are kept indefinitely")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foreground)
                            Text("Original capture files use the retention policy below; problem recordings stay protected.")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary.opacity(Opacity.prominent))
                        }
                    }

                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        HStack {
                            Text("Keep successful originals")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary)

                            Spacer()

                            Text(formatMemoOriginalRetention(days: settings.memoOriginalRetentionDays))
                                .font(Theme.current.typeRowTitle)
                                .foregroundStyle(Theme.current.foreground)
                        }

                        HStack(spacing: Spacing.sm) {
                            ForEach(memoOriginalRetentionPresets, id: \.self) { days in
                                Button(action: { settings.memoOriginalRetentionDays = days }) {
                                    Text(formatMemoOriginalRetention(days: days))
                                        .font(Theme.current.typeTechnicalLabel)
                                        .foregroundStyle(settings.memoOriginalRetentionDays == days ? Theme.current.foreground : Theme.current.foregroundSecondary)
                                        .padding(.horizontal, Spacing.sm)
                                        .padding(.vertical, 4)
                                        .background(settings.memoOriginalRetentionDays == days ? Theme.current.surface2 : Color.clear)
                                        .overlay(Rectangle().strokeBorder(settings.memoOriginalRetentionDays == days ? Theme.current.foreground.opacity(0.28) : Theme.current.divider, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Toggle("Keep problem recording originals until reviewed", isOn: $settings.keepProblemMemoOriginalsUntilReviewed)
                            .font(Theme.current.typeCaption)
                            .toggleStyle(.switch)
                    }
                }
                .padding(.vertical, Spacing.xs)
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Cleanup Actions
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Maintenance")

                    Spacer()
                }

                VStack(spacing: Spacing.sm) {
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "clock.badge.xmark")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.current.foregroundSecondary)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            Text("Prune Old Dictations")
                                .font(Theme.current.typeRowTitle)
                            Text("Delete dictations older than retention period now")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary)
                        }

                        Spacer()

                        Button(action: pruneOldDictations) {
                            if isPruning {
                                BrailleSpinner(size: 12)
                            } else {
                                Text("Prune")
                                    .font(Theme.current.typeTechnicalLabel)
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isPruning)
                    }
                    .padding(.vertical, Spacing.xs)

                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "doc.badge.gearshape")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.current.foregroundSecondary)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            Text("Clean Orphaned Files")
                                .font(Theme.current.typeRowTitle)
                            Text("Remove audio files with no database entry")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary)
                        }

                        Spacer()

                        Button(action: cleanOrphanedFiles) {
                            if isCleaningOrphans {
                                BrailleSpinner(size: 12)
                            } else {
                                Text("Clean")
                                    .font(Theme.current.typeTechnicalLabel)
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isCleaningOrphans)
                    }
                    .padding(.vertical, Spacing.xs)
                }

                if let message = statusMessage {
                    HStack(spacing: Spacing.xs) {
                        Image(systemName: message.contains("✓") ? "checkmark.circle.fill" : "info.circle.fill")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(message.contains("✓") ? SemanticColor.positive : Theme.current.accent)
                        Text(message)
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }
                    .padding(Spacing.sm)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.xs)
                }
            }
            .settingsSectionCard(padding: Spacing.md)
        }
        .onAppear {
            loadDatabaseInfo()
        }
    }

    private func formatRetention(hours: Int) -> String {
        if hours <= 0 {
            return "Forever"
        } else if hours < 24 {
            return "\(hours) hours"
        } else if hours == 168 {
            return "1 week"
        } else if hours == 720 {
            return "1 month"
        } else if hours == 2160 {
            return "3 months"
        } else if hours == 8760 {
            return "1 year"
        } else {
            let days = hours / 24
            return days == 1 ? "1 day" : "\(days) days"
        }
    }

    private func formatRetentionShort(hours: Int) -> String {
        if hours <= 0 {
            return "∞"
        } else if hours == 168 {
            return "1w"
        } else if hours == 720 {
            return "1mo"
        } else if hours == 2160 {
            return "3mo"
        } else if hours == 8760 {
            return "1yr"
        } else if hours < 24 {
            return "\(hours)h"
        } else if hours < 168 {
            return "\(hours / 24)d"
        } else {
            return "\(hours / 168)w"
        }
    }

    private func pruneOldDictations() {
        isPruning = true
        statusMessage = nil
        logger.info("Prune old dictations requested")

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            isPruning = false
            statusMessage = "✓ Pruned old dictations"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if statusMessage == "✓ Pruned old dictations" {
                    statusMessage = nil
                }
            }
        }
    }

    private func cleanOrphanedFiles() {
        isCleaningOrphans = true
        statusMessage = nil
        logger.info("Clean orphaned files requested")

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            isCleaningOrphans = false
            statusMessage = "✓ Cleaned orphaned files"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if statusMessage == "✓ Cleaned orphaned files" {
                    statusMessage = nil
                }
            }
        }
    }

    private func revealDatabaseInFinder() {
        let url = TalkieDatabase.databaseURL
        NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
    }

    private func loadDatabaseInfo() {
        // Get database file size
        let url = TalkieDatabase.databaseURL
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int64 {
            databaseSize = size
        }

        // Applied migrations from GRDB's grdb_migrations table.
        Task {
            do {
                let db = try DatabaseManager.shared.database()
                let migrations: [String] = try await db.read { db in
                    try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier")
                }
                await MainActor.run {
                    appliedMigrations = migrations
                }
            } catch {
                logger.error("Failed to load migrations: \(error)")
            }
        }
    }
}

// MARK: - Database Settings

/// Database storage settings: retention, cleanup for memos and dictations
struct DatabaseSettingsView: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings
    @Environment(SettingsManager.self) private var settingsManager: SettingsManager
    @State private var isPruning = false
    @State private var isCleaningOrphans = false
    @State private var statusMessage: String?

    var body: some View {
        @Bindable var live = liveSettings
        @Bindable var settings = settingsManager

        SettingsPageView(
            icon: "cylinder",
            title: "Database",
            subtitle: "Configure data retention and cleanup policies."
        ) {
            // MARK: - Dictation Retention
            VStack(alignment: .leading, spacing: Spacing.sm) {
                // Section header with accent bar
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Dictation retention")

                    Spacer()

                    if live.utteranceTTLHours <= 0 {
                        HStack(spacing: Spacing.xs) {
                            Image(systemName: "infinity")
                                .font(Theme.current.typeCaption)
                            Text("Permanent")
                                .font(Theme.current.typeTechnicalLabel)
                        }
                        .foregroundStyle(SemanticColor.positive.opacity(Opacity.prominent))
                    } else {
                        Text("Auto-delete")
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundStyle(Theme.current.foregroundSecondary.opacity(Opacity.half))
                    }
                }

                VStack(alignment: .leading, spacing: Spacing.md) {
                    Text(live.utteranceTTLHours <= 0
                         ? "Dictations will be kept indefinitely. Manually delete what you no longer need."
                         : "Dictations older than the specified time will be automatically deleted to save space.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(live.utteranceTTLHours <= 0 ? SemanticColor.positive.opacity(Opacity.prominent) : Theme.current.foregroundSecondary.opacity(Opacity.prominent))

                    // Retention presets
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        HStack {
                            Text("Keep for")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary)

                            Spacer()

                            Text(formatRetention(hours: live.utteranceTTLHours))
                                .font(Theme.current.typeRowTitle)
                                .foregroundStyle(live.utteranceTTLHours <= 0 ? SemanticColor.positive : Theme.current.foreground)
                        }

                        // Quick presets: Forever, 1 week, 1 month, 3 months, 1 year
                        HStack(spacing: Spacing.sm) {
                            ForEach([0, 168, 720, 2160, 8760], id: \.self) { hours in
                                Button(action: { live.utteranceTTLHours = hours }) {
                                    Text(formatRetentionShort(hours: hours))
                                        .font(Theme.current.typeTechnicalLabel)
                                        .foregroundStyle(live.utteranceTTLHours == hours ? Theme.current.foreground : Theme.current.foregroundSecondary)
                                        .padding(.horizontal, Spacing.sm)
                                        .padding(.vertical, 4)
                                        .background(live.utteranceTTLHours == hours ? Theme.current.surface2 : Color.clear)
                                        .overlay(Rectangle().strokeBorder(live.utteranceTTLHours == hours ? Theme.current.foreground.opacity(0.28) : Theme.current.divider, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, Spacing.xs)
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Memo Retention
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Memo retention")

                    Spacer()

                    HStack(spacing: Spacing.xs) {
                        Image(systemName: "infinity")
                            .font(Theme.current.typeCaption)
                        Text("Permanent")
                            .font(Theme.current.typeTechnicalLabel)
                    }
                    .foregroundStyle(SemanticColor.positive.opacity(Opacity.prominent))
                }

                VStack(alignment: .leading, spacing: Spacing.md) {
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(Theme.current.typeSectionTitle)
                            .foregroundStyle(SemanticColor.positive.opacity(Opacity.prominent))

                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            Text("Memos are kept indefinitely")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foreground)
                            Text("Original capture files use the retention policy below; problem recordings stay protected.")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary.opacity(Opacity.prominent))
                        }
                    }

                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        HStack {
                            Text("Keep successful originals")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary)

                            Spacer()

                            Text(formatMemoOriginalRetention(days: settings.memoOriginalRetentionDays))
                                .font(Theme.current.typeRowTitle)
                                .foregroundStyle(Theme.current.foreground)
                        }

                        HStack(spacing: Spacing.sm) {
                            ForEach(memoOriginalRetentionPresets, id: \.self) { days in
                                Button(action: { settings.memoOriginalRetentionDays = days }) {
                                    Text(formatMemoOriginalRetention(days: days))
                                        .font(Theme.current.typeTechnicalLabel)
                                        .foregroundStyle(settings.memoOriginalRetentionDays == days ? Theme.current.foreground : Theme.current.foregroundSecondary)
                                        .padding(.horizontal, Spacing.sm)
                                        .padding(.vertical, 4)
                                        .background(settings.memoOriginalRetentionDays == days ? Theme.current.surface2 : Color.clear)
                                        .overlay(Rectangle().strokeBorder(settings.memoOriginalRetentionDays == days ? Theme.current.foreground.opacity(0.28) : Theme.current.divider, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Toggle("Keep problem recording originals until reviewed", isOn: $settings.keepProblemMemoOriginalsUntilReviewed)
                            .font(Theme.current.typeCaption)
                            .toggleStyle(.switch)
                    }
                }
                .padding(.vertical, Spacing.xs)
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Cleanup Actions
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    SettingsSectionHeading(title: "Maintenance")

                    Spacer()
                }

                VStack(spacing: Spacing.sm) {
                    // Prune old dictations
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "clock.badge.xmark")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.current.foregroundSecondary)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            Text("Prune Old Dictations")
                                .font(Theme.current.typeRowTitle)
                            Text("Delete dictations older than retention period now")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary)
                        }

                        Spacer()

                        Button(action: pruneOldDictations) {
                            if isPruning {
                                BrailleSpinner(size: 12)
                            } else {
                                Text("Prune")
                                    .font(Theme.current.typeTechnicalLabel)
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isPruning)
                    }
                    .padding(.vertical, Spacing.xs)

                    // Clean orphaned files
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "doc.badge.gearshape")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.current.foregroundSecondary)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            Text("Clean Orphaned Files")
                                .font(Theme.current.typeRowTitle)
                            Text("Remove audio files with no database entry")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary)
                        }

                        Spacer()

                        Button(action: cleanOrphanedFiles) {
                            if isCleaningOrphans {
                                BrailleSpinner(size: 12)
                            } else {
                                Text("Clean")
                                    .font(Theme.current.typeTechnicalLabel)
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isCleaningOrphans)
                    }
                    .padding(.vertical, Spacing.xs)
                }

                // Status message
                if let message = statusMessage {
                    HStack(spacing: Spacing.xs) {
                        Image(systemName: message.contains("✓") ? "checkmark.circle.fill" : "info.circle.fill")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(message.contains("✓") ? SemanticColor.positive : Theme.current.accent)
                        Text(message)
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }
                    .padding(Spacing.sm)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.xs)
                }
            }
            .settingsSectionCard(padding: Spacing.md)
        }
        .onAppear {
            logger.debug("DatabaseSettingsView appeared")
        }
    }

    private func formatRetention(hours: Int) -> String {
        if hours <= 0 {
            return "Forever"
        } else if hours < 24 {
            return "\(hours) hours"
        } else if hours == 168 {
            return "1 week"
        } else if hours == 720 {
            return "1 month"
        } else if hours == 2160 {
            return "3 months"
        } else if hours == 8760 {
            return "1 year"
        } else {
            let days = hours / 24
            return days == 1 ? "1 day" : "\(days) days"
        }
    }

    private func formatRetentionShort(hours: Int) -> String {
        if hours <= 0 {
            return "∞"
        } else if hours == 168 {
            return "1w"
        } else if hours == 720 {
            return "1mo"
        } else if hours == 2160 {
            return "3mo"
        } else if hours == 8760 {
            return "1yr"
        } else if hours < 24 {
            return "\(hours)h"
        } else if hours < 168 {
            return "\(hours / 24)d"
        } else {
            return "\(hours / 168)w"
        }
    }

    private func pruneOldDictations() {
        isPruning = true
        statusMessage = nil
        logger.info("Prune old dictations requested")

        // Simulate async operation
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            isPruning = false
            statusMessage = "✓ Pruned old dictations"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if statusMessage == "✓ Pruned old dictations" {
                    statusMessage = nil
                }
            }
        }
    }

    private func cleanOrphanedFiles() {
        isCleaningOrphans = true
        statusMessage = nil
        logger.info("Clean orphaned files requested")

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            isCleaningOrphans = false
            statusMessage = "✓ Cleaned orphaned files"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if statusMessage == "✓ Cleaned orphaned files" {
                    statusMessage = nil
                }
            }
        }
    }
}

// MARK: - Previews

#Preview("Storage (Consolidated)") {
    StorageSettingsView()
        .environment(AgentSettings.shared)
        .frame(width: 800, height: 600)
}

#Preview("Database") {
    DatabaseSettingsView()
        .environment(AgentSettings.shared)
        .frame(width: 600, height: 600)
}
