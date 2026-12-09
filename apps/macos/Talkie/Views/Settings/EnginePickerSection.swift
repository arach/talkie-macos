import SwiftUI
import TalkieKit

/// Selects the engine for completed dictations in both Dictation and Context settings.
struct EnginePickerSection: View {
    @Environment(SettingsManager.self) private var settings
    @Environment(EngineClient.self) private var engine
    @State private var preparing: EngineModelInfo?
    @State private var failure: String?

    private var choices: [EngineModelInfo] {
        engine.availableModels.filter { model in
            model.isDownloaded || (!engine.isRemoteMode &&
                (model.id == VoxSpeechModelPolicy.batchModelId || model.id == VoxSpeechModelPolicy.cohereNanoModelId))
        }
    }

    private var selectedID: String {
        VoxSpeechModelPolicy.selectionModelId(settings.liveTranscriptionModelId)
    }

    private var selectedModel: EngineModelInfo? {
        engine.availableModels.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SettingsSectionHeading(title: "Transcription")
            SettingsRow(title: String(localized: "Dictation model")) {
                Menu {
                    ForEach(choices) { model in
                        let name = VoxSpeechModelPolicy.selectionName(model.id, fallback: model.displayName)
                        Button {
                            select(model)
                        } label: {
                            if !model.isDownloaded {
                                Label("Download and use \(name)", systemImage: "arrow.down.circle")
                            } else if model.id == selectedID {
                                Label(name, systemImage: "checkmark")
                            } else {
                                Text(name)
                            }
                        }
                    }
                    Divider()
                    Button("Manage models…") { NavigationState.shared.navigateToSettings(.models) }
                } label: {
                    Text(VoxSpeechModelPolicy.selectionName(selectedID, fallback: selectedModel?.displayName ?? EngineModelInfo.formatModelName(selectedID)))
                }
                .disabled(preparing != nil || engine.isDownloading)
                .accessibilityLabel("Dictation model")
            }
            if let preparing {
                if let progress = engine.downloadProgress, progress.modelId == preparing.id {
                    ProgressView(value: progress.progress) { Text("Downloading \(preparing.displayName)") }
                } else {
                    Text("Preparing \(preparing.displayName)…")
                }
            } else if let failure {
                Text(failure).foregroundStyle(SemanticColor.warning)
            } else if engine.availableModels.isEmpty {
                Text("Connect to the transcription engine to see available models.")
            } else if engine.status?.loadedModelId == selectedID {
                Text("Loaded and ready")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            if await engine.ensureConnected() {
                await engine.fetchAvailableModels()
            }
        }
    }

    private func select(_ model: EngineModelInfo) {
        let previous = settings.liveTranscriptionModelId
        preparing = model
        failure = nil
        Task {
            defer { preparing = nil }
            do {
                if !model.isDownloaded {
                    try await engine.downloadModel(model.id)
                }
                try await engine.preloadModel(model.id)
                if settings.liveTranscriptionModelId == previous {
                    settings.liveTranscriptionModelId = model.id
                }
                engine.refreshStatus()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
