//
//  ModelsSettings.swift
//  Talkie macOS
//
//  Consolidated AI Models settings: STT + TTS + LLM
//

import SwiftUI
import TalkieKit

private let log = Log(.ui)

// MARK: - Models Settings (Consolidated)

/// Combined settings for all AI models: Speech-to-Text, Text-to-Speech, and LLM
/// Replaces separate Transcription, Voices, and LLM pages
struct ModelsSettingsView: View {
    @State private var selectedCategory = ModelCategory(rawValue: SettingsSearchNavigation.shared.tab(for: .models)) ?? .speechToText

    enum ModelCategory: String, CaseIterable {
        case speechToText = "STT"
        case textToSpeech = "TTS"
        case llm = "LLM"

        var title: String {
            switch self {
            case .speechToText: return "Transcription"
            case .textToSpeech: return "Voices"
            case .llm: return "Language"
            }
        }

        var icon: String {
            switch self {
            case .speechToText: return "waveform"
            case .textToSpeech: return "speaker.wave.2"
            case .llm: return "brain"
            }
        }

        var description: String {
            switch self {
            case .speechToText: return "Transcription models"
            case .textToSpeech: return "Voice synthesis"
            case .llm: return "AI assistants"
            }
        }
    }

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "cpu",
                title: "Models",
                subtitle: "Choose how Talkie transcribes, speaks, and processes text."
            )
        } content: {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                SettingsCategoryPicker(
                    label: "Model category",
                    selection: $selectedCategory,
                    options: ModelCategory.allCases
                ) { category in
                    category.title
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                switch selectedCategory {
                case .speechToText:
                    TranscriptionModelsContent()
                case .textToSpeech:
                    TTSVoicesContent()
                case .llm:
                    LLMModelsContent()
                }
            }
        }
        .onAppear {
            log.debug("ModelsSettingsView appeared")
        }
        .onChange(of: SettingsSearchNavigation.shared.revision) {
            if let category = ModelCategory(rawValue: SettingsSearchNavigation.shared.tab(for: .models)) {
                selectedCategory = category
            }
        }
    }
}

// MARK: - Transcription Models Content

/// Content for STT models tab
struct TranscriptionModelsContent: View {
    @Environment(SettingsManager.self) private var settingsManager
    @Environment(EngineClient.self) private var engineClient
    @State private var speechError: String?

    private var selectableModels: [ModelInfo] {
        engineClient.availableModels.filter {
            VoxSpeechModelPolicy.isSelectable(modelId: $0.id, backend: $0.description)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SettingsSectionHeading(title: "On-device speech", subtitle: "Choose the final transcript model. Speech runs locally in Talkie.")
            if selectableModels.isEmpty {
                Text("Start Talkie Agent, then refresh the model list.")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                Button("Refresh models", systemImage: "arrow.clockwise") {
                    Task {
                        _ = await engineClient.ensureConnected()
                        await engineClient.fetchAvailableModels()
                    }
                }
            }
            ForEach(selectableModels) { model in
                LocalSpeechModelRow(
                    title: VoxSpeechModelPolicy.selectionName(model.id, fallback: model.displayName),
                    subtitle: VoxSpeechModelPolicy.selectionDetail(model.id),
                    modelId: model.id, badge: "On device",
                    isRecommended: model.id == VoxSpeechModelPolicy.batchModelId,
                    isSelected: VoxSpeechModelPolicy.selectionModelId(settingsManager.liveTranscriptionModelId) == model.id,
                    status: engineClient.modelStatus(for: model.id),
                    onSelect: { selectModel(model.id) }, onDownload: { downloadModel(model.id) },
                    onCancel: { Task { await engineClient.cancelDownload() } }
                )
            }
        }
        .settingsSectionCard(padding: Spacing.md)
        .alert("Speech model unavailable", isPresented: Binding(get: { speechError != nil }, set: { if !$0 { speechError = nil } })) {
            Button("OK", role: .cancel) { speechError = nil }
        } message: { Text(speechError ?? "Start Talkie Agent and try again.") }
        .task {
            _ = await engineClient.ensureConnected()
            await engineClient.fetchAvailableModels()
            engineClient.refreshStatus()
        }
    }

    private func selectModel(_ modelId: String) {
        Task {
            do {
                try await engineClient.preloadModel(modelId)
                settingsManager.liveTranscriptionModelId = modelId
                engineClient.refreshStatus()
            } catch { speechError = error.localizedDescription }
        }
    }

    private func downloadModel(_ modelId: String) {
        log.info("Downloading model: \(modelId)")
        Task {
            do {
                try await engineClient.downloadModel(modelId)
                if settingsManager.liveTranscriptionModelId.isEmpty {
                    settingsManager.liveTranscriptionModelId = modelId
                }
                log.info("Successfully downloaded model: \(modelId)")
                engineClient.refreshStatus()
            } catch {
                speechError = error.localizedDescription
                log.error("Failed to download model \(modelId): \(error.localizedDescription)")
            }
        }
    }
}

private struct LocalSpeechModelRow: View {
    let title: String
    let subtitle: String
    let modelId: String
    let badge: String
    let isRecommended: Bool
    let isSelected: Bool
    let status: ModelStatusInfo
    let onSelect: () -> Void
    let onDownload: () -> Void
    let onCancel: () -> Void

    private var requiresLocalImport: Bool {
        modelId == VoxSpeechModelPolicy.graniteModelId && !status.isDownloaded && !status.isLoaded
    }

    var body: some View {
        Button(action: {
            if status.isDownloaded {
                onSelect()
            } else if !status.isDownloading {
                onDownload()
            }
        }) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                        Text(title)
                            .font(Theme.current.typeRowTitle)
                            .foregroundStyle(Theme.current.foreground)
                        Text(isRecommended ? "\(badge) · default" : badge)
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundStyle(Theme.current.foregroundMuted)
                    }
                    Text(subtitle)
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .help(modelId)
                }

                Spacer()

                statusBadge
                trailingAction
            }
            .padding(.vertical, Spacing.sm)
            .padding(.leading, Spacing.sm)
            .contentShape(.rect)
            .overlay(alignment: .leading) {
                // Selection is a 2 pt bar on the row edge, not a box.
                Rectangle()
                    .fill(isSelected ? Theme.current.foreground : Color.clear)
                    .frame(width: 2)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.current.divider).frame(height: 0.5)
            }
        }
        .buttonStyle(.plain)
        .disabled(status.isDownloading || requiresLocalImport)
    }

    /// Five states, one color each — see `docs/design/settings-color-guide.md`.
    ///
    /// This used to collapse loaded/selected/ready into a single `isActive`
    /// flag and paint all three the accent, which left the word as the only
    /// thing telling them apart. Downloading is the one moment the system is
    /// actually acting, so it keeps the accent; a resident model is a healthy
    /// state, not a live one; and the two settled states below it are neutral
    /// weight, distinguished by a filled versus hollow dot.
    private var statusBadge: some View {
        let style: (label: String, color: Color, filled: Bool) = {
            if requiresLocalImport { return ("Local model import required", Theme.current.foregroundMuted, false) }
            if status.isDownloading { return ("Downloading", Theme.current.accent, true) }
            if status.isLoaded { return ("Loaded", SemanticColor.positive, true) }
            if isSelected { return ("Selected", Theme.current.foreground, true) }
            if status.isDownloaded { return ("Ready", Theme.current.foregroundSecondary, true) }
            return ("Not installed", Theme.current.foregroundMuted, false)
        }()

        return HStack(spacing: 5) {
            Circle()
                .strokeBorder(style.color, lineWidth: 1)
                .background(Circle().fill(style.filled ? style.color : Color.clear))
                .frame(width: 6, height: 6)
            Text(style.label)
                .font(Theme.current.typeTechnicalLabel)
                .foregroundStyle(style.color)
        }
    }

    @ViewBuilder
    private var trailingAction: some View {
        if status.isDownloading {
            HStack(spacing: Spacing.sm) {
                ProgressView(value: status.downloadProgress)
                    .frame(width: 72)
                Button("Cancel", action: onCancel)
                    .buttonStyle(.borderless)
            }
        } else if !status.isDownloaded && !requiresLocalImport {
            Image(systemName: "arrow.down")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(Theme.current.foregroundSecondary)
        }
    }
}

// MARK: - TTS Voices Content

/// Voice content shares the Models page's scrolling and margins.
struct TTSVoicesContent: View {
    var body: some View {
        TTSVoicesSettingsView()
    }
}

// MARK: - LLM Models Content

/// Content for LLM models tab - placeholder that links to the full LLM view
struct LLMModelsContent: View {
    var body: some View {
        ModelLibraryView()
    }
}

// MARK: - Previews

#Preview("Models") {
    ModelsSettingsView()
        .environment(SettingsManager.shared)
        .environment(EngineClient.shared)
        .frame(width: 600, height: 600)
}
