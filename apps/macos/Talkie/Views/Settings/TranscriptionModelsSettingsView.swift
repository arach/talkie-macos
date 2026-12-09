//
//  TranscriptionModelsSettingsView.swift
//  Talkie
//
//  Transcription model settings - uses static catalog with Engine status overlay
//

import SwiftUI
import TalkieKit

private let logger = Log(.ui)

struct TranscriptionModelsSettingsView: View {
    @Environment(SettingsManager.self) private var settingsManager
    @Environment(EngineClient.self) private var engineClient

    @State private var showingDeleteConfirmation: (Bool, String?) = (false, nil)
    @State private var downloadErrorMessage: String?

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "waveform",
                title: "Transcription models",
                subtitle: "Select a model for speech-to-text"
            )
        } content: {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                // Parakeet Models Section (recommended, show first)
                parakeetSection

                // Whisper Models Section
                whisperSection
            }
        }
        .onAppear {
            engineClient.refreshStatus()
        }
        .alert("Delete Model?", isPresented: Binding(
            get: { showingDeleteConfirmation.0 },
            set: { if !$0 { showingDeleteConfirmation = (false, nil) } }
        )) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                if let modelId = showingDeleteConfirmation.1 {
                    deleteModel(modelId)
                }
            }
        } message: {
            Text("This will remove the model from your system. You can download it again later.")
        }
        .alert("Download Failed", isPresented: Binding(
            get: { downloadErrorMessage != nil },
            set: { if !$0 { downloadErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            if let error = downloadErrorMessage {
                Text(error)
            }
        }
    }

    // MARK: - Parakeet Section

    private var parakeetSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            // Section header with links
            sectionHeader(
                title: "Parakeet",
                subtitle: "NVIDIA's real-time streaming ASR",
                color: Theme.current.foregroundSecondary,
                repoURL: ParakeetModelCatalog.repoURL,
                paperURL: ParakeetModelCatalog.paperURL
            )

            // Model cards grid
            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12)
            ], spacing: 12) {
                ForEach(ParakeetModelCatalog.metadata, id: \.model) { meta in
                    parakeetCard(for: meta)
                }
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private func parakeetCard(for meta: ParakeetModelMetadata) -> some View {
        let modelId = "parakeet:\(meta.model.rawValue)"
        let status = engineClient.modelStatus(for: modelId)

        var card = STTModelCard(
            name: "Parakeet \(meta.displayName)",
            family: .parakeet,
            size: formatSize(meta.sizeMB),
            speedTier: .realtime,
            languageInfo: meta.languagesBadge,
            isDownloaded: status.isDownloaded,
            isDownloading: status.isDownloading,
            downloadProgress: status.downloadProgress,
            onDownload: { downloadModel(modelId) },
            onDelete: { showingDeleteConfirmation = (true, modelId) }
        )
        card.isLoaded = status.isLoaded
        card.onCancel = { Task { await engineClient.cancelDownload() } }
        return card
    }

    // MARK: - Whisper Section

    private var whisperSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            // Section header with links
            sectionHeader(
                title: "Whisper",
                subtitle: "OpenAI's multilingual speech recognition",
                color: Theme.current.foregroundSecondary,
                repoURL: WhisperModelCatalog.repoURL,
                paperURL: WhisperModelCatalog.paperURL
            )

            // Model cards grid
            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12)
            ], spacing: 12) {
                ForEach(WhisperModelCatalog.metadata, id: \.model) { meta in
                    whisperCard(for: meta)
                }
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private func whisperCard(for meta: WhisperModelMetadata) -> some View {
        let modelId = "whisper:\(meta.model.rawValue)"
        let status = engineClient.modelStatus(for: modelId)

        let speedTier: STTModelCard.SpeedTier = {
            switch meta.model {
            case .tiny: return .realtime
            case .base: return .fast
            case .small: return .balanced
            case .distilLargeV3: return .accurate
            }
        }()

        var card = STTModelCard(
            name: "Whisper \(meta.displayName)",
            family: .whisper,
            size: formatSize(meta.sizeMB),
            speedTier: speedTier,
            languageInfo: "99+",
            isDownloaded: status.isDownloaded,
            isDownloading: status.isDownloading,
            downloadProgress: status.downloadProgress,
            onDownload: { downloadModel(modelId) },
            onDelete: { showingDeleteConfirmation = (true, modelId) }
        )
        card.isLoaded = status.isLoaded
        card.onCancel = { Task { await engineClient.cancelDownload() } }
        return card
    }

    // MARK: - Section Header

    private func sectionHeader(
        title: String,
        subtitle: String,
        color: Color,
        repoURL: URL?,
        paperURL: URL?
    ) -> some View {
        HStack(spacing: Spacing.sm) {

            Text(title)
                .font(Theme.current.typeTechnicalLabel)
                .foregroundColor(Theme.current.foreground)

            Text("•")
                .foregroundColor(Theme.current.foregroundMuted)

            Text(subtitle)
                .font(Theme.current.typeCaption)
                .foregroundColor(Theme.current.foregroundMuted)

            Spacer()

            // Links
            if let repoURL {
                Link(destination: repoURL) {
                    HStack(spacing: 3) {
                        Image(systemName: "link")
                            .font(.system(size: 9))
                        Text("Repo")
                            .font(Theme.current.typeCaption)
                    }
                    .foregroundColor(Theme.current.foregroundMuted)
                }
                .buttonStyle(.plain)
            }

            if let paperURL {
                Link(destination: paperURL) {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 9))
                        Text("Paper")
                            .font(Theme.current.typeCaption)
                    }
                    .foregroundColor(Theme.current.foregroundMuted)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Helpers

    private func formatSize(_ mb: Int) -> String {
        if mb >= 1000 {
            return String(format: "%.1f GB", Double(mb) / 1000.0)
        }
        return "\(mb) MB"
    }

    // MARK: - Actions

    private func downloadModel(_ modelId: String) {
        logger.info("Downloading model: \(modelId)")
        Task {
            do {
                try await engineClient.downloadModel(modelId)
                logger.info("Successfully downloaded model: \(modelId)")
            } catch {
                logger.error("Failed to download model \(modelId): \(error.localizedDescription)")
                downloadErrorMessage = "Failed to download model: \(error.localizedDescription)"
            }
        }
    }

    private func deleteModel(_ modelId: String) {
        logger.info("Deleting model: \(modelId)")
        let (family, actualModelId) = EngineModelInfo.parseModelId(modelId)
        if family == "parakeet", let model = ParakeetModel(rawValue: actualModelId) {
            do {
                try ParakeetService.shared.deleteModel(model)
                engineClient.refreshStatus()
            } catch {
                logger.error("Failed to delete Parakeet model \(actualModelId): \(error.localizedDescription)")
            }
        }
    }
}

#Preview {
    TranscriptionModelsSettingsView()
        .frame(width: 600, height: 500)
}
