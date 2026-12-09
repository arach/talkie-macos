//
//  StorageSettingsSection.swift
//  TalkieAgent
//
//  Storage settings: data management, retention, statistics
//

import SwiftUI
import AppKit
import TalkieKit

// MARK: - Storage Settings Section

struct StorageSettingsSection: View {
    @ObservedObject private var settings = LiveSettings.shared
    @State private var cloudRecording = CloudRecordingManager.shared
    @State private var storageStats = StorageStats()
    @State private var isRefreshing = false
    @State private var showDeleteConfirmation = false

    // hours: 0 = forever, 168 = 1 week, 720 = 1 month, 2160 = 3 months, 8760 = 1 year
    private let ttlOptions = [0, 24, 48, 168, 720, 2160, 8760]

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "folder",
                title: "Storage",
                subtitle: "Manage transcription history and storage."
            )
        } content: {
            SettingsCard(title: "Cloud recording") {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "icloud.and.arrow.up")
                            .font(.system(size: 14))
                            .foregroundStyle(AgentTheme.textSecondary)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("Cloud Recording")
                                .font(SettingsType.rowTitle)
                                .foregroundStyle(AgentTheme.textPrimary)
                            Text(cloudRecordingAvailabilityDetail)
                                .font(SettingsType.caption)
                                .foregroundStyle(AgentTheme.textSecondary)
                        }

                        Spacer()

                        if cloudRecording.isRefreshing || cloudRecording.isUpdating {
                            BrailleSpinner(speed: 0.08)
                                .font(SettingsType.caption)
                        }

                        Toggle("", isOn: Binding(
                            get: { cloudRecording.isEnabled },
                            set: { enabled in
                                Task { await cloudRecording.setEnabled(enabled) }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityLabel("Cloud recording")
                        .disabled(!cloudRecording.canChangeEnabledState)
                    }

                    Text("Completed screen and camera segments upload through your Talkie account. No storage-provider account or key is required on this Mac.")
                        .font(SettingsType.caption)
                        .foregroundStyle(AgentTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let status = cloudRecording.status {
                        Divider()
                            .background(AgentTheme.surfaceElevated)

                        HStack(spacing: Spacing.lg) {
                            CloudRecordingStat(
                                label: "Remote",
                                value: "\(formatBytes(status.verifiedUsageBytes)) / \(formatBytes(status.capBytes))"
                            )
                            CloudRecordingStat(
                                label: "Pending",
                                value: "\(cloudRecording.pendingSegmentCount) segment\(cloudRecording.pendingSegmentCount == 1 ? "" : "s")"
                            )
                            CloudRecordingStat(
                                label: "Last upload",
                                value: status.lastSuccessfulUpload.map(relativeDate) ?? "Never"
                            )
                            Spacer()
                        }

                        ProgressView(
                            value: Double(status.verifiedUsageBytes),
                            total: Double(max(status.capBytes, 1))
                        )
                        .tint(AgentTheme.textSecondary)
                        .controlSize(.small)

                        HStack {
                            if let error = cloudRecording.errorMessage, !error.isEmpty {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .font(SettingsType.caption)
                                    .foregroundStyle(SemanticColor.warning)
                                    .lineLimit(2)
                            } else {
                                Text("Oldest complete uploads are removed automatically at the remote cap.")
                                    .font(SettingsType.caption)
                                    .foregroundStyle(AgentTheme.textSecondary)
                            }

                            Spacer()

                            Button("Refresh") {
                                Task { await cloudRecording.refresh() }
                            }
                            .settingsRoutineAction()

                            Text("Checked \(relativeDate(status.refreshedAt))")
                                .font(SettingsType.caption)
                                .foregroundStyle(AgentTheme.textSecondary)
                        }
                    }
                }
            }

            // Retention
            SettingsCard(title: "Retention") {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    HStack {
                        Text("Keep dictations for")
                            .font(SettingsType.body)
                            .foregroundStyle(AgentTheme.textPrimary)

                        Spacer()

                        Picker("", selection: $settings.dictationTTLHours) {
                            ForEach(ttlOptions, id: \.self) { hours in
                                Text(formatTTL(hours)).tag(hours)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityLabel("Keep dictations for")
                        .frame(width: 120)
                    }

                    Text(settings.dictationTTLHours <= 0
                         ? "Dictations will be kept indefinitely."
                         : "Older dictations will be automatically deleted.")
                        .font(SettingsType.body)
                        .foregroundStyle(AgentTheme.textSecondary)
                }
            }

            // Live Stats Overview
            SettingsCard(title: "Live storage") {
                VStack(spacing: Spacing.md) {
                    // Main stats row
                    HStack(spacing: Spacing.lg) {
                        StorageStatBox(value: "\(storageStats.totalUtterances)", label: "Transcriptions")
                        Divider().frame(height: 36)
                        StorageStatBox(value: storageStats.audioStorageFormatted, label: "Audio files")
                        Divider().frame(height: 36)
                        StorageStatBox(value: storageStats.databaseSizeFormatted, label: "Database")
                        Divider().frame(height: 36)
                        StorageStatBox(value: storageStats.totalStorageFormatted, label: "Total")
                    }

                    Divider()
                        .background(AgentTheme.surfaceElevated)

                    // Secondary stats
                    HStack(spacing: Spacing.lg) {
                        // Time range
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Time range")
                                .font(SettingsType.caption)
                                .foregroundStyle(AgentTheme.textSecondary)

                            if let oldest = storageStats.oldestDate, let newest = storageStats.newestDate {
                                Text("\(formatDate(oldest)) → \(formatDate(newest))")
                                    .font(SettingsType.technical)
                                    .foregroundStyle(AgentTheme.textSecondary)
                            } else {
                                Text("No data")
                                    .font(SettingsType.body)
                                    .foregroundStyle(AgentTheme.textSecondary)
                            }
                        }

                        Spacer()

                        // Total words
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("Total words")
                                .font(SettingsType.caption)
                                .foregroundStyle(AgentTheme.textSecondary)

                            Text(formatNumber(storageStats.totalWords))
                                .font(SettingsType.technical)
                                .foregroundStyle(AgentTheme.textSecondary)
                        }

                        // Total duration
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("Total duration")
                                .font(SettingsType.caption)
                                .foregroundStyle(AgentTheme.textSecondary)

                            Text(formatDuration(storageStats.totalDurationSeconds))
                                .font(SettingsType.technical)
                                .foregroundStyle(AgentTheme.textSecondary)
                        }
                    }

                    // Refresh button
                    HStack {
                        Button(action: refreshStats) {
                            HStack(spacing: 4) {
                                if isRefreshing {
                                    BrailleSpinner(speed: 0.08)
                                        .font(SettingsType.caption)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(SettingsType.caption)
                                }
                                Text("Refresh")
                                    .font(SettingsType.caption)
                            }
                            .foregroundStyle(AgentTheme.textSecondary)
                        }
                        .settingsRoutineAction()

                        Spacer()

                        Text("Last updated: \(formatTime(storageStats.lastUpdated))")
                            .font(SettingsType.caption)
                            .foregroundStyle(AgentTheme.textSecondary)
                    }
                }
            }

            // Top Apps
            if !storageStats.topApps.isEmpty {
                SettingsCard(title: "Top apps") {
                    VStack(spacing: Spacing.xs) {
                        ForEach(storageStats.topApps.prefix(5), id: \.bundleID) { app in
                            HStack {
                                Text(app.name)
                                    .font(SettingsType.body)
                                    .foregroundStyle(AgentTheme.textSecondary)
                                    .lineLimit(1)

                                Spacer()

                                Text("\(app.count)")
                                    .font(SettingsType.technical)
                                    .foregroundStyle(AgentTheme.textSecondary)

                                // Progress bar
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(AgentTheme.textSecondary.opacity(0.3))
                                        .frame(width: geo.size.width * CGFloat(app.count) / CGFloat(max(storageStats.topApps.first?.count ?? 1, 1)))
                                }
                                .frame(width: 60, height: 4)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }

            // Storage Location & Actions
            SettingsCard(title: "Data management") {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    // Location row
                    HStack {
                        Image(systemName: "folder.fill")
                            .font(SettingsType.body)
                            .foregroundStyle(AgentTheme.textSecondary)

                        Text(
                            TalkieEnvironment.current
                                .componentAppSupportDirectory(named: "TalkieAgent")
                                .path
                        )
                            .font(SettingsType.technical)
                            .foregroundStyle(AgentTheme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer()

                        Button("Open") {
                            NSWorkspace.shared.open(
                                TalkieEnvironment.current
                                    .componentAppSupportDirectory(named: "TalkieAgent")
                            )
                        }
                        .settingsRoutineAction()
                    }

                    Divider()
                        .background(AgentTheme.surfaceElevated)

                    // Action buttons
                    HStack(spacing: Spacing.sm) {
                        StorageActionButton(
                            icon: "trash",
                            label: "Prune old"
                        ) {
                            UnifiedDatabase.pruneDictations(olderThanHours: settings.dictationTTLHours)
                            refreshStats()
                        }

                        StorageActionButton(
                            icon: "doc.badge.gearshape",
                            label: "Clean orphans"
                        ) {
                            cleanOrphanedAudio()
                            refreshStats()
                        }

                        Spacer()

                        StorageActionButton(
                            icon: "trash.fill",
                            label: "Delete all",
                            role: .destructive
                        ) {
                            showDeleteConfirmation = true
                        }
                    }
                }
            }
        }
        .onAppear {
            refreshStats()
            Task { await cloudRecording.refresh() }
        }
        .alert("Delete All Data?", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete All", role: .destructive) {
                UnifiedDatabase.deleteAllDictations()
                refreshStats()
            }
        } message: {
            Text("This will permanently delete all \(storageStats.totalUtterances) transcriptions and \(storageStats.audioStorageFormatted) of audio files. This cannot be undone.")
        }
    }

    private var cloudRecordingAvailabilityDetail: String {
        guard let status = cloudRecording.status else {
            return "Checking your Talkie account…"
        }
        switch status.availability {
        case .available:
            return status.enabled ? "Uploading completed 15-minute segments" : "Available for this Talkie account"
        case .notEntitled:
            return "Not enabled for this Talkie account"
        case .serviceUnavailable:
            return "Talkie Cloud Recording is temporarily unavailable"
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    private func relativeDate(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }

    private func refreshStats() {
        isRefreshing = true
        Task {
            let stats = await StorageStats.calculate()
            await MainActor.run {
                storageStats = stats
                isRefreshing = false
            }
        }
    }

    private func cleanOrphanedAudio() {
        let recordings = UnifiedDatabase.all()
        let referencedFilenames = Set(recordings.compactMap { $0.audioFilename })
        AudioStorage.pruneOrphanedFiles(referencedFilenames: referencedFilenames)
    }

    private func formatTTL(_ hours: Int) -> String {
        if hours <= 0 {
            return "Forever"
        } else if hours < 24 {
            return "\(hours) hour\(hours == 1 ? "" : "s")"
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
            return "\(days) day\(days == 1 ? "" : "s")"
        }
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter.string(from: date)
    }

    private func formatTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    private func formatDuration(_ seconds: Double) -> String {
        let hours = Int(seconds) / 3600
        let minutes = (Int(seconds) % 3600) / 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else {
            return "\(minutes)m"
        }
    }

    private func formatNumber(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: number)) ?? "\(number)"
    }
}

private struct CloudRecordingStat: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(SettingsType.caption)
                .foregroundStyle(AgentTheme.textSecondary)
            Text(value)
                .font(SettingsType.technical)
                .foregroundStyle(AgentTheme.textSecondary)
        }
    }
}

// MARK: - Storage Stats

struct StorageStats {
    var totalUtterances: Int = 0
    var totalWords: Int = 0
    var totalDurationSeconds: Double = 0
    var audioStorageBytes: Int64 = 0
    var databaseSizeBytes: Int64 = 0
    var oldestDate: Date?
    var newestDate: Date?
    var topApps: [AppUsage] = []
    var lastUpdated: Date = Date()

    var audioStorageFormatted: String {
        ByteCountFormatter.string(fromByteCount: audioStorageBytes, countStyle: .file)
    }

    var databaseSizeFormatted: String {
        ByteCountFormatter.string(fromByteCount: databaseSizeBytes, countStyle: .file)
    }

    var totalStorageFormatted: String {
        ByteCountFormatter.string(fromByteCount: audioStorageBytes + databaseSizeBytes, countStyle: .file)
    }

    struct AppUsage: Identifiable {
        let bundleID: String
        let name: String
        let count: Int
        var id: String { bundleID }
    }

    static func calculate() async -> StorageStats {
        let recordings = UnifiedDatabase.all()
        var stats = StorageStats()

        stats.totalUtterances = recordings.count
        // Compute word count from text
        stats.totalWords = recordings.reduce(0) { total, recording in
            total + recording.text.split(separator: " ").count
        }
        stats.totalDurationSeconds = recordings.map { $0.duration }.reduce(0, +)
        stats.audioStorageBytes = await AudioStorage.totalStorageBytesAsync()

        // Database size - now using unified database path
        let dbPath = TalkieDatabase.legacyDatabaseURL.path
        if let attrs = try? FileManager.default.attributesOfItem(atPath: dbPath),
           let size = attrs[.size] as? Int64 {
            stats.databaseSizeBytes = size
        }

        // Date range
        if let oldest = recordings.last {
            stats.oldestDate = oldest.createdAt
        }
        if let newest = recordings.first {
            stats.newestDate = newest.createdAt
        }

        // Top apps - extract from parsedMetadata
        var appCounts: [String: (name: String, count: Int)] = [:]
        for recording in recordings {
            let metadata = recording.parsedMetadata
            if let bundleID = metadata.app?.bundleId {
                let name = metadata.app?.name ?? bundleID
                let existing = appCounts[bundleID]
                appCounts[bundleID] = (name: name, count: (existing?.count ?? 0) + 1)
            }
        }
        stats.topApps = appCounts.map { AppUsage(bundleID: $0.key, name: $0.value.name, count: $0.value.count) }
            .sorted { $0.count > $1.count }

        stats.lastUpdated = Date()
        return stats
    }
}

// MARK: - Storage Stat Box

private struct StorageStatBox: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(value)
                .font(SettingsType.sectionTitle)
                .foregroundStyle(AgentTheme.textPrimary)
                .monospacedDigit()
            Text(label)
                .font(SettingsType.caption)
                .foregroundStyle(AgentTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Spacing.sm)
    }
}

// MARK: - Storage Action Button

private struct StorageActionButton: View {
    let icon: String
    let label: String
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Label(label, systemImage: icon)
        }
        .settingsRoutineAction()
    }
}
