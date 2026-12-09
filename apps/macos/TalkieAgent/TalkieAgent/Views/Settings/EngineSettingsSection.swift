import SwiftUI
import TalkieKit

struct EngineSettingsSection: View {
    @ObservedObject private var settings = LiveSettings.shared
    @ObservedObject private var engineClient = EngineClient.shared
    @State private var downloadingModelId: String?
    @State private var downloadError: String?

    private var selectableModels: [ModelInfo] {
        engineClient.availableModels.filter {
            VoxSpeechModelPolicy.isSelectable(modelId: $0.id, backend: $0.description)
        }
    }

    private var installedModels: [ModelInfo] {
        selectableModels.filter(\.isDownloaded)
    }

    private var selectedCatalogId: String {
        VoxSpeechModelPolicy.selectionModelId(settings.selectedModelId)
    }

    private var modelSelection: Binding<String> {
        Binding(
            get: { selectedCatalogId },
            set: { settings.selectedModelId = VoxSpeechModelPolicy.resolve($0) }
        )
    }

    private var selectedModel: ModelInfo? {
        selectableModels.first(where: { $0.id == selectedCatalogId })
    }

    private var modelFamilies: [String] {
        let present = Set(selectableModels.map(\.family))
        let known = ModelFamily.allCases.map(\.rawValue)
        return known.filter { present.contains($0) } + present.subtracting(known).sorted()
    }

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "waveform",
                title: "Transcription",
                subtitle: "Choose how Talkie turns your speech into text."
            )
        } content: {
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsRow("Dictation model", description: VoxSpeechModelPolicy.selectionDetail(selectedCatalogId)) {
                        Picker("Dictation model", selection: modelSelection) {
                            if !installedModels.contains(where: { $0.id == selectedCatalogId }) {
                                Text(VoxSpeechModelPolicy.selectionName(selectedCatalogId, fallback: selectedModel?.displayName ?? selectedCatalogId))
                                    .tag(selectedCatalogId)
                            }
                            ForEach(installedModels) { model in
                                Text(VoxSpeechModelPolicy.selectionName(model.id, fallback: model.displayName)).tag(model.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                        .disabled(installedModels.isEmpty)
                    }

                    if let selectedModel, !selectedModel.isDownloaded {
                        Text(selectedModel.id == VoxSpeechModelPolicy.graniteModelId
                             ? "Local model import required before using Granite."
                             : "Download this model below before using it.")
                            .font(SettingsType.caption).foregroundStyle(OpsInk.muted)
                    }

                    Divider()

                    Text("Transcription runs on this Mac. Your choice is shared with Talkie.")
                        .font(SettingsType.caption).foregroundStyle(OpsInk.muted)
                    if !engineClient.isConnected {
                        HStack {
                            Text(engineClient.lastError ?? "Starting transcription…")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Retry") { engineClient.reconnect() }
                                .settingsRoutineAction()
                        }
                    }
                }
            }

            SettingsCard {
                DisclosureGroup("More transcription models") {
                    VStack(alignment: .leading, spacing: 16) {
                        if selectableModels.isEmpty {
                            Text("Models will appear when the transcription service is ready.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(modelFamilies, id: \.self) { family in
                            let models = selectableModels.filter { $0.family == family }
                            if !models.isEmpty {
                                Text(ModelFamily(rawValue: family)?.displayName ?? family.capitalized).font(SettingsType.rowTitle)
                                ForEach(models) { model in
                                    AgentTranscriptionModelRow(
                                        model: model,
                                        isSelected: selectedCatalogId == model.id,
                                        isDownloading: downloadingModelId == model.id,
                                        downloadInProgress: downloadingModelId != nil,
                                        progress: engineClient.downloadProgress?.modelId == model.id
                                            ? engineClient.downloadProgress?.progress : nil,
                                        select: { settings.selectedModelId = VoxSpeechModelPolicy.resolve(model.id) },
                                        download: { downloadModel(model.id) }
                                    )
                                }
                            }
                        }
                        if let downloadError {
                            Text(downloadError).font(SettingsType.caption).foregroundStyle(.red)
                        }
                    }
                    .padding(.top, 12)
                }

                Divider().padding(.vertical, 4)

                DisclosureGroup("Service details") {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Connection", value: engineClient.connectionState.rawValue)
                        if let status = engineClient.status {
                            LabeledContent("Transcriptions", value: status.totalTranscriptions.formatted())
                            LabeledContent("Process", value: String(status.pid))
                        }
                    }
                    .padding(.top, 12)
                    .font(SettingsType.caption)
                }
            }

            AgentFullSettingsLink(detail: "Voices, language models, providers, and custom actions.", section: "models")
        }
        .task {
            if await engineClient.ensureConnected() {
                engineClient.refreshStatus()
                await engineClient.refreshAvailableModels()
            }
        }
    }

    private func downloadModel(_ modelId: String) {
        guard downloadingModelId == nil else { return }
        downloadingModelId = modelId
        downloadError = nil
        Task {
            defer { downloadingModelId = nil }
            do {
                try await engineClient.downloadModel(modelId)
            } catch {
                downloadError = error.localizedDescription
            }
        }
    }
}

private struct AgentTranscriptionModelRow: View {
    let model: ModelInfo
    let isSelected: Bool
    let isDownloading: Bool
    let downloadInProgress: Bool
    let progress: Double?
    let select: () -> Void
    let download: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(VoxSpeechModelPolicy.selectionName(model.id, fallback: model.displayName)).fontWeight(.medium)
                Text(VoxSpeechModelPolicy.selectionDetail(model.id)).font(SettingsType.caption).foregroundStyle(.secondary)
                Text(model.sizeDescription).font(SettingsType.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if isDownloading {
                VStack(spacing: 4) {
                    if let progress {
                        ProgressView(value: progress).frame(width: 90)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text("Downloading…").font(SettingsType.caption).foregroundStyle(.secondary)
                }
            } else if isSelected && model.isDownloaded {
                Label("Selected", systemImage: "checkmark").foregroundStyle(.secondary)
            } else if model.isDownloaded {
                Button("Use model", action: select)
            } else if model.id == VoxSpeechModelPolicy.graniteModelId {
                Text("Local model import required")
                    .font(SettingsType.caption).foregroundStyle(.secondary)
            } else {
                Button("Download", action: download).disabled(downloadInProgress)
            }
        }
        .padding(.vertical, 4)
    }
}
