//
//  ModelsContentView.swift
//  Talkie macOS
//
//  Model selection: what Talkie is using, the full local speech catalog,
//  and provider-grouped language models as visible, spec-bearing rows.
//

import SwiftUI
import TalkieKit

private let modelsLog = Log(.ui)

struct ModelsContentView: View {
    private let registry = LLMProviderRegistry.shared

    @Environment(SettingsManager.self) private var settingsManager
    @Environment(EngineClient.self) private var engineClient

    @State private var expandedProviders: Set<String> = []
    @State private var appleIntelligenceAvailable = false
    @State private var showingAppleSetup = false
    @State private var catalogRevision = 0
    @State private var speechError: String?

    var body: some View {
        TalkiePage("Models", style: .pageOnly) {
            VStack(alignment: .leading, spacing: 18) {
                SettingsPageHeader(
                    icon: "cpu",
                    title: "Models",
                    subtitle: "Speech, language and voice models, local and remote."
                )

                NowUsingSection(
                    speechName: speechModelName,
                    speechDetail: speechStatusLabel,
                    modelName: registry.model(for: .general)?.displayName ?? "None",
                    modelDetail: registry.model(for: .general)
                        .flatMap { registry.provider(for: $0.provider)?.name } ?? "No provider configured",
                    speakingName: speakingVoiceName,
                    speakingDetail: speakingVoiceProvider
                )

                ModelRoleDefaultsSection(registry: registry)

                SpeechModelsSection(
                    groups: speechGroups,
                    selectedId: VoxSpeechModelPolicy.selectionModelId(settingsManager.liveTranscriptionModelId),
                    statusFor: { engineClient.modelStatus(for: $0) },
                    onActivate: activateSpeechModel,
                    onCancelDownload: { Task { await engineClient.cancelDownload() } },
                    onRemove: removeSpeechModel,
                    onRefresh: { Task { _ = await engineClient.ensureConnected(); await engineClient.fetchAvailableModels() } }
                )

                LanguageModelsSection(
                    groups: providerGroups,
                    activeProviderId: activeProviderId,
                    selectedModelId: selectedModelId(for:),
                    expanded: expandedProviders,
                    onToggle: toggleProvider,
                    onQuickPick: quickPick,
                    onSelectModel: selectModel,
                    onConfigure: configureProvider
                )
            }
            .frame(maxWidth: 980, alignment: .leading)
        }
        .task {
            await registry.refreshModels()
            appleIntelligenceAvailable = await registry.provider(for: "apple-local")?.isAvailable ?? false
            _ = await engineClient.ensureConnected()
            await engineClient.fetchAvailableModels()
            engineClient.refreshStatus()
            if let active = activeProviderId {
                expandedProviders.insert(active)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: LLMConfig.didRefreshNotification)) { _ in
            catalogRevision += 1
        }
        .alert("Speech model unavailable", isPresented: Binding(get: { speechError != nil }, set: { if !$0 { speechError = nil } })) {
            Button("OK", role: .cancel) { speechError = nil }
        } message: { Text(speechError ?? "Start Talkie Agent and try again.") }
        .appleIntelligenceSetupSheet(isPresented: $showingAppleSetup)
        .onChange(of: showingAppleSetup) { _, open in
            guard !open else { return }
            Task { appleIntelligenceAvailable = await registry.provider(for: "apple-local")?.isAvailable ?? false }
        }
    }

    // MARK: - Speech catalog

    private var speechGroups: [SpeechGroupState] {
        [SpeechGroupState(id: "vox", title: "On device", subtitle: "Choose the final transcript model. Speech runs locally in Talkie.", models: engineClient.availableModels.filter {
            VoxSpeechModelPolicy.isSelectable(modelId: $0.id, backend: $0.description)
        }.map { model in
            SpeechModelState(id: model.id,
                name: VoxSpeechModelPolicy.selectionName(model.id, fallback: model.displayName),
                detail: VoxSpeechModelPolicy.selectionDetail(model.id),
                languageBadge: "Local", sizeMB: nil, rtf: nil,
                isDefault: model.id == VoxSpeechModelPolicy.batchModelId, removable: false, rawModelId: model.modelId)
        })]
    }

    private var speechModelName: String {
        let id = VoxSpeechModelPolicy.selectionModelId(settingsManager.liveTranscriptionModelId)
        let name = engineClient.availableModels.first(where: { $0.id == id })?.displayName ?? "Local speech"
        return VoxSpeechModelPolicy.selectionName(id, fallback: name)
    }

    private var speechStatusLabel: String {
        let status = engineClient.modelStatus(for: VoxSpeechModelPolicy.selectionModelId(settingsManager.liveTranscriptionModelId))
        if status.isDownloading { return "Downloading" }
        if status.isLoaded { return "Loaded" }
        if status.isDownloaded { return "Ready" }
        return "Not installed"
    }

    private func activateSpeechModel(_ model: SpeechModelState) {
        let status = engineClient.modelStatus(for: model.id)
        if status.isDownloaded || status.isLoaded {
            Task {
                do {
                    try await engineClient.preloadModel(model.id)
                    settingsManager.liveTranscriptionModelId = model.id
                    engineClient.refreshStatus()
                } catch { speechError = error.localizedDescription }
            }
        } else if !status.isDownloading {
            modelsLog.info("Downloading speech model: \(model.id)")
            Task {
                do {
                    try await engineClient.downloadModel(model.id)
                    settingsManager.liveTranscriptionModelId = model.id
                    engineClient.refreshStatus()
                } catch {
                    speechError = error.localizedDescription
                    modelsLog.error("Speech model download failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func removeSpeechModel(_ model: SpeechModelState) {
        guard model.removable, let parakeetModel = ParakeetModel(rawValue: model.rawModelId) else { return }
        do {
            try ParakeetService.shared.deleteModel(parakeetModel)
            if settingsManager.liveTranscriptionModelId == model.id {
                settingsManager.liveTranscriptionModelId = TalkieDefaults.dictationModelId
            }
            engineClient.refreshStatus()
        } catch {
            modelsLog.error("Delete failed for \(model.id): \(error.localizedDescription)")
        }
    }

    // MARK: - Language model catalog

    private var providerGroups: [ProviderGroupState] {
        _ = catalogRevision

        var groups: [ProviderGroupState] = [appleIntelligenceGroup]
        let configs = LLMConfig.shared.providers
        let orderedIds = LLMConfig.shared.preferredProviderOrder + configs.keys.sorted()
        var seen: Set<String> = ["apple-local"]

        for providerId in orderedIds {
            guard seen.insert(providerId).inserted,
                  let config = configs[providerId],
                  registry.provider(for: providerId) != nil
            else { continue }

            let meta = CloudProviderMetadata.info(for: providerId)
            groups.append(
                ProviderGroupState(
                    id: providerId,
                    name: config.name,
                    tagline: meta?.tagline,
                    isLocal: false,
                    isConfigured: settingsManager.hasAPIKey(forProviderId: providerId),
                    isAvailable: true,
                    defaultModelId: config.defaultModel,
                    models: modelOptions(for: config),
                    docsURL: meta?.docsURL,
                    pricingURL: meta?.pricingURL
                )
            )
        }
        return groups
    }

    private var appleIntelligenceGroup: ProviderGroupState {
        ProviderGroupState(
            id: "apple-local",
            name: "Apple Intelligence",
            tagline: appleIntelligenceAvailable
                ? "On-device FoundationModels. Free, private, no key."
                : "Not ready: \(AppleIntelligenceReadiness.current.detail). Set up to use it.",
            isLocal: true,
            isConfigured: appleIntelligenceAvailable,
            isAvailable: appleIntelligenceAvailable,
            defaultModelId: "apple-on-device",
            models: [
                LLMModelOption(
                    id: "apple-on-device",
                    name: "On-device model",
                    detail: "Apple's built-in language model. No key, no cost, no network.",
                    isRecommended: true,
                    isDefault: true,
                    costTierLabel: "Free",
                    contextWindow: nil,
                    inputCostPer1M: nil,
                    outputCostPer1M: nil
                ),
            ],
            docsURL: nil,
            pricingURL: nil
        )
    }

    private func modelOptions(for config: LLMConfig.ProviderConfig) -> [LLMModelOption] {
        let options = config.models.map { model in
            LLMModelOption(
                id: model.id,
                name: model.displayName,
                detail: model.description,
                isRecommended: model.recommended ?? false,
                isDefault: model.id == config.defaultModel,
                costTierLabel: model.workflowCostTier?.rawValue,
                contextWindow: model.contextWindow,
                inputCostPer1M: model.inputCostPer1M,
                outputCostPer1M: model.outputCostPer1M
            )
        }

        if options.isEmpty {
            return [
                LLMModelOption(
                    id: config.defaultModel,
                    name: config.defaultModel,
                    detail: nil,
                    isRecommended: true,
                    isDefault: true,
                    costTierLabel: nil,
                    contextWindow: nil,
                    inputCostPer1M: nil,
                    outputCostPer1M: nil
                ),
            ]
        }
        return options
    }

    private var configuredProviderCount: Int {
        providerGroups.filter(\.isConfigured).count
    }

    private var activeProviderId: String? {
        if let selected = registry.selectedProviderId,
           providerGroups.contains(where: { $0.id == selected }) {
            return selected
        }
        return providerGroups.first(where: \.isConfigured)?.id
    }

    private var speakingVoiceName: String {
        TTSVoiceCatalog.voice(byId: settingsManager.selectedTTSVoiceId)?.displayName ?? "System"
    }

    private var speakingVoiceProvider: String {
        TTSVoiceCatalog.voice(byId: settingsManager.selectedTTSVoiceId)?.provider.displayName ?? "Apple"
    }

    private func selectedModelId(for group: ProviderGroupState) -> String {
        let selected = registry.selectedProviderId == group.id ? registry.selectedModelId : nil
        if let selected, group.models.contains(where: { $0.id == selected }) {
            return selected
        }
        if group.models.contains(where: { $0.id == group.defaultModelId }) {
            return group.defaultModelId
        }
        return group.models.first?.id ?? group.defaultModelId
    }

    private func selectModel(providerId: String, modelId: String) {
        registry.selectedProviderId = providerId
        registry.selectedModelId = modelId
    }

    private func quickPick(_ group: ProviderGroupState) {
        guard group.isConfigured else {
            configureProvider(group.id)
            return
        }
        selectModel(providerId: group.id, modelId: selectedModelId(for: group))
    }

    private func toggleProvider(_ providerId: String) {
        withAnimation(.easeInOut(duration: 0.18)) {
            if expandedProviders.contains(providerId) {
                expandedProviders.remove(providerId)
            } else {
                expandedProviders.insert(providerId)
            }
        }
    }

    private func configureProvider(_ providerId: String) {
        // Apple Intelligence has no key: its "configure" is the setup checklist.
        if providerId == "apple-local" {
            showingAppleSetup = true
            return
        }
        NavigationState.shared.navigateToSettings(.aiProviders)
    }
}

// MARK: - State types

private struct SpeechGroupState: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let models: [SpeechModelState]
}

private struct SpeechModelState: Identifiable {
    let id: String          // "parakeet:v3"
    let name: String        // "Parakeet V3"
    let detail: String
    let languageBadge: String
    let sizeMB: Int?
    let rtf: Double?
    let isDefault: Bool
    let removable: Bool
    let rawModelId: String  // ParakeetModel rawValue for delete
}

private struct LLMModelOption: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String?
    let isRecommended: Bool
    let isDefault: Bool
    let costTierLabel: String?
    let contextWindow: Int?
    let inputCostPer1M: Double?
    let outputCostPer1M: Double?
}

private struct ProviderGroupState: Identifiable {
    let id: String
    let name: String
    let tagline: String?
    let isLocal: Bool
    let isConfigured: Bool
    let isAvailable: Bool
    let defaultModelId: String
    let models: [LLMModelOption]
    let docsURL: URL?
    let pricingURL: URL?
}

// MARK: - Formatting

private func formatContextWindow(_ tokens: Int) -> String {
    if tokens >= 1_000_000 {
        return "\(tokens / 1_000_000)M ctx"
    }
    return "\(tokens / 1_000)K ctx"
}

private func formatCost(_ value: Double) -> String {
    let text = value < 1
        ? value.formatted(.number.precision(.fractionLength(2)))
        : value.formatted(.number.precision(.fractionLength(0...2)))
    return "$\(text)"
}

private func modelSpecLine(_ model: LLMModelOption) -> String {
    var parts: [String] = []
    if let tier = model.costTierLabel { parts.append(tier) }
    if let ctx = model.contextWindow { parts.append(formatContextWindow(ctx)) }
    if let input = model.inputCostPer1M, let output = model.outputCostPer1M {
        parts.append("\(formatCost(input))/\(formatCost(output))")
    }
    return parts.joined(separator: "  ·  ")
}

private func speechSpecLine(_ model: SpeechModelState) -> String {
    var parts = [model.languageBadge]
    if let size = model.sizeMB { parts.append("\(size) MB") }
    if let rtf = model.rtf { parts.append("~\(rtf.formatted(.number.precision(.fractionLength(2))))x RTF") }
    return parts.joined(separator: " · ")
}

// MARK: - Now using

private struct NowUsingSection: View {
    let speechName: String
    let speechDetail: String
    let modelName: String
    let modelDetail: String
    let speakingName: String
    let speakingDetail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ModelsSectionHeader(title: "Now using", trailing: nil)

            HStack(spacing: 12) {
                NowUsingPill(icon: "waveform", title: "Speech", value: speechName, detail: speechDetail)
                NowUsingPill(icon: "cpu", title: "Model", value: modelName, detail: modelDetail)
                NowUsingPill(icon: "speaker.wave.2", title: "Speaking", value: speakingName, detail: speakingDetail)
            }
        }
    }
}

private struct NowUsingPill: View {
    let icon: String
    let title: String
    let value: String
    let detail: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(Theme.current.typeRowTitle)
                .foregroundStyle(Theme.current.foregroundMuted)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.current.typeTechnicalLabel)
                    .foregroundStyle(Theme.current.foregroundMuted)
                Text(value)
                    .font(Theme.current.typeRowTitle)
                    .foregroundStyle(Theme.current.foreground)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(detail)
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.current.surface1)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Theme.current.divider, lineWidth: 1)
        )
        .clipShape(.rect(cornerRadius: 8))
    }
}

// MARK: - Role defaults

/// One row per model role (Regular, Coding): the model it runs on, pinned
/// or automatic. Automatic follows the catalog's tier pick for the role.
private struct ModelRoleDefaultsSection: View {
    let registry: LLMProviderRegistry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ModelsSectionHeader(title: "Defaults", trailing: nil)

            VStack(spacing: 0) {
                ForEach(Array(LLMModelRole.allCases.enumerated()), id: \.element) { index, role in
                    if index > 0 {
                        Divider().overlay(Theme.current.divider)
                    }
                    row(role)
                }
            }
            .background(Theme.current.surface1)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Theme.current.divider, lineWidth: 1)
            )
            .clipShape(.rect(cornerRadius: 8))
        }
    }

    private func row(_ role: LLMModelRole) -> some View {
        let picked = registry.pickedModel(for: role)
        let automatic = registry.defaultModel(for: role)

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(role.displayName)
                    .font(Theme.current.typeRowTitle)
                    .foregroundStyle(Theme.current.foreground)
                Text(role.detail)
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            Menu {
                Button {
                    registry.setModel(nil, for: role)
                } label: {
                    menuLabel("Automatic · \(automatic?.displayName ?? "none")", checked: picked == nil)
                }

                ForEach(providerSections, id: \.id) { section in
                    Section(section.name) {
                        ForEach(section.models) { model in
                            Button {
                                registry.setModel(model, for: role)
                            } label: {
                                menuLabel(model.displayName, checked: picked?.provider == model.provider && picked?.id == model.id)
                            }
                        }
                    }
                }
            } label: {
                // A borderless menu renders only its label's first Text.
                Text("\((picked ?? automatic)?.displayName ?? "No model available") · \(picked == nil ? "Auto" : "Pinned")")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foreground)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func menuLabel(_ title: String, checked: Bool) -> some View {
        if checked {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    /// Models from configured providers only, grouped by provider in the
    /// catalog's preferred order. Catalog providers list their recommended
    /// models (plus the current pick); agent providers list everything.
    private var providerSections: [(id: String, name: String, models: [LLMModel])] {
        let pickedIds = Set(LLMModelRole.allCases.compactMap { registry.pickedModel(for: $0)?.id })
        return registry.providers.compactMap { provider in
            guard registry.configuredProviderIds.contains(provider.id) else { return nil }
            let recommended = LLMConfig.shared.recommendedModelIDs(for: provider.id)
            let models = registry.allModels.filter {
                $0.provider == provider.id
                    && (recommended.isEmpty || recommended.contains($0.id) || pickedIds.contains($0.id))
            }
            return models.isEmpty ? nil : (provider.id, provider.name, models)
        }
        .sorted { lhs, rhs in
            let order = LLMConfig.shared.preferredProviderOrder
            return (order.firstIndex(of: lhs.id) ?? order.count) < (order.firstIndex(of: rhs.id) ?? order.count)
        }
    }
}

// MARK: - Speech models

private struct SpeechModelsSection: View {
    let groups: [SpeechGroupState]
    let selectedId: String
    let statusFor: (String) -> ModelStatusInfo
    let onActivate: (SpeechModelState) -> Void
    let onCancelDownload: () -> Void
    let onRemove: (SpeechModelState) -> Void
    let onRefresh: () -> Void

    private var installedCount: Int {
        groups.reduce(0) { $0 + $1.models.filter { statusFor($0.id).isDownloaded || statusFor($0.id).isLoaded }.count }
    }

    private var totalCount: Int {
        groups.reduce(0) { $0 + $1.models.count }
    }

    var body: some View {
        ModelsSection(
            title: "Speech models",
            trailing: totalCount == 0 ? "On device" : "\(installedCount) of \(totalCount) installed"
        ) {
            if totalCount == 0 {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(SemanticColor.warning)
                    Text("Start Talkie Agent, then refresh the speech model list.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                    Spacer()
                    Button("Refresh models", systemImage: "arrow.clockwise", action: onRefresh)
                }
                .padding(12)
            } else {
                VStack(spacing: 0) {
                    ForEach(groups) { group in
                        HStack(spacing: 8) {
                            Text(group.title)
                                .font(Theme.current.typeTechnicalLabel)
                                .foregroundStyle(Theme.current.foreground)
                            Text(group.subtitle)
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundMuted)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 6)

                        ForEach(group.models) { model in
                            SpeechModelRow(
                                model: model,
                                isSelected: selectedId == model.id,
                                status: statusFor(model.id),
                                onActivate: { onActivate(model) },
                                onCancelDownload: onCancelDownload,
                                onRemove: model.removable ? { onRemove(model) } : nil
                            )
                        }
                    }
                }
                .padding(.bottom, 6)
            }
        }
    }
}

private struct SpeechModelRow: View {
    let model: SpeechModelState
    let isSelected: Bool
    let status: ModelStatusInfo
    let onActivate: () -> Void
    let onCancelDownload: () -> Void
    let onRemove: (() -> Void)?

    @State private var isHovered = false

    private var requiresLocalImport: Bool {
        model.id == VoxSpeechModelPolicy.graniteModelId && !status.isDownloaded && !status.isLoaded
    }

    var body: some View {
        Button(action: onActivate) {
            HStack(spacing: 12) {
                SelectionDot(selected: isSelected, enabled: true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.name)
                            .font(Theme.current.typeRowTitle)
                            .foregroundStyle(Theme.current.foreground)
                        if model.isDefault {
                            MetaPill("Default")
                        }
                    }
                    Text(model.detail)
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 12)

                Text(speechSpecLine(model))
                    .font(Theme.current.typeCaption.monospacedDigit())
                    .foregroundStyle(Theme.current.foregroundMuted)
                    .lineLimit(1)

                trailing
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(rowBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(status.isDownloading || requiresLocalImport)
        .onHover { isHovered = $0 }
        .contextMenu {
            if status.isDownloaded, let onRemove {
                Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
            }
        }
    }

    private var rowBackground: Color {
        if isSelected { return Theme.current.surface2 }
        if isHovered { return Theme.current.surfaceHover }
        return .clear
    }

    /// Same five-state badge system as Settings → Models → STT:
    /// accent only while the system is acting (downloading), green for a
    /// resident model, neutral filled/hollow dots for the settled states.
    @ViewBuilder
    private var trailing: some View {
        if status.isDownloading {
            HStack(spacing: 8) {
                ProgressView(value: status.downloadProgress)
                    .frame(width: 72)
                Button("Cancel", action: onCancelDownload)
                    .buttonStyle(.borderless)
            }
        } else {
            StatusBadge(statusType, statusLabel)
        }
    }

    private var statusLabel: String {
        if requiresLocalImport { return "Local model import required" }
        if status.isLoaded { return "Loaded" }
        if isSelected { return "Selected" }
        if status.isDownloaded { return "Ready" }
        return "Not installed"
    }

    /// Loaded is a settled good state: the neutral success pill. Only an
    /// import the user must run takes the accent.
    private var statusType: StatusBadge.StatusType {
        if requiresLocalImport { return .accent }
        if status.isLoaded { return .success }
        return .neutral
    }
}

// MARK: - Language models

private struct LanguageModelsSection: View {
    let groups: [ProviderGroupState]
    let activeProviderId: String?
    let selectedModelId: (ProviderGroupState) -> String
    let expanded: Set<String>
    let onToggle: (String) -> Void
    let onQuickPick: (ProviderGroupState) -> Void
    let onSelectModel: (String, String) -> Void
    let onConfigure: (String) -> Void

    private var configuredCount: Int {
        groups.filter(\.isConfigured).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ModelsSectionHeader(
                title: "Language models",
                trailing: "\(configuredCount) of \(groups.count) configured"
            )

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10),
                ],
                spacing: 10
            ) {
                ForEach(groups) { group in
                    QuickPickCard(
                        group: group,
                        modelName: pickName(for: group),
                        specLine: pickSpec(for: group),
                        isActive: activeProviderId == group.id,
                        onPick: { onQuickPick(group) }
                    )
                }
            }

            HStack(spacing: 8) {
                Text("All providers")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundMuted)
                Spacer()
            }
            .padding(.top, 10)

            VStack(spacing: 10) {
                ForEach(groups) { group in
                    ProviderGroupCard(
                        group: group,
                        isActive: activeProviderId == group.id,
                        isExpanded: expanded.contains(group.id),
                        selectedModelId: selectedModelId(group),
                        onToggle: { onToggle(group.id) },
                        onSelectModel: { modelId in onSelectModel(group.id, modelId) },
                        onConfigure: { onConfigure(group.id) }
                    )
                }
            }
        }
    }

    private func pickName(for group: ProviderGroupState) -> String {
        let id = selectedModelId(group)
        return group.models.first(where: { $0.id == id })?.name ?? id
    }

    private func pickSpec(for group: ProviderGroupState) -> String {
        if group.isLocal { return "Free  ·  On-device" }
        let id = selectedModelId(group)
        if let model = group.models.first(where: { $0.id == id }) {
            let spec = modelSpecLine(model)
            if !spec.isEmpty { return spec }
        }
        return "\(group.models.count) models"
    }
}

private struct QuickPickCard: View {
    let group: ProviderGroupState
    let modelName: String
    let specLine: String
    let isActive: Bool
    let onPick: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onPick) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(group.name)
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundStyle(Theme.current.foregroundMuted)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    badge
                }

                Text(modelName)
                    .font(Theme.current.typeRowTitle)
                    .foregroundStyle(group.isConfigured ? Theme.current.foreground : Theme.current.foregroundSecondary)
                    .lineLimit(1)

                Text(specLine)
                    .font(Theme.current.typeCaption.monospacedDigit())
                    .foregroundStyle(Theme.current.foregroundMuted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isActive ? Theme.current.foreground.opacity(0.28) : Theme.current.divider,
                            lineWidth: isActive ? 1 : 0.5)
            )
            .clipShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    private var cardBackground: Color {
        if isActive { return Theme.current.surface2 }
        if isHovered { return Theme.current.surfaceHover }
        return Theme.current.surface1
    }

    @ViewBuilder
    private var badge: some View {
        if isActive {
            StatusBadge(.success, "In use")
        } else if group.isLocal {
            StatusBadge(group.isAvailable ? .neutral : .accent, group.isAvailable ? "On-device" : "Set up")
        } else if !group.isConfigured {
            StatusBadge(.accent, "Needs key")
        }
    }
}

private struct ProviderGroupCard: View {
    let group: ProviderGroupState
    let isActive: Bool
    let isExpanded: Bool
    let selectedModelId: String
    let onToggle: () -> Void
    let onSelectModel: (String) -> Void
    let onConfigure: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 12) {
                    ProviderInitial(name: group.name, isActive: isActive)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(group.name)
                                .font(Theme.current.typeRowTitle)
                                .foregroundStyle(Theme.current.foreground)
                            statusPill
                            if group.isLocal {
                                MetaPill("On-device")
                            }
                        }
                        Text(group.tagline ?? "\(group.models.count) models")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 12)

                    Text(selectedModelName)
                        .font(Theme.current.typeCaption.monospacedDigit())
                        .foregroundStyle(Theme.current.foregroundMuted)
                        .lineLimit(1)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.current.foregroundMuted)
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Rectangle()
                    .fill(Theme.current.divider)
                    .frame(height: 1)
                    .padding(.horizontal, 12)

                VStack(spacing: 0) {
                    ForEach(group.models) { model in
                        LLMModelRow(
                            model: model,
                            isSelected: isActive && selectedModelId == model.id,
                            selectable: group.isConfigured,
                            onSelect: { onSelectModel(model.id) }
                        )

                        if model.id != group.models.last?.id {
                            Rectangle()
                                .fill(Theme.current.divider)
                                .frame(height: 0.5)
                                .padding(.horizontal, 12)
                        }
                    }
                }
                .padding(.vertical, 4)

                if !group.isConfigured {
                    unconfiguredFooter
                }
            }
        }
        .background(Theme.current.surface1)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isActive ? Theme.current.foreground.opacity(0.28) : Theme.current.divider,
                        lineWidth: isActive ? 1 : 0.5)
        )
        .clipShape(.rect(cornerRadius: 8))
    }

    private var selectedModelName: String {
        group.models.first(where: { $0.id == selectedModelId })?.name ?? selectedModelId
    }

    @ViewBuilder
    private var statusPill: some View {
        if isActive {
            StatusBadge(.success, "In use")
        } else if group.isLocal {
            StatusBadge(group.isAvailable ? .neutral : .accent, group.isAvailable ? "Ready" : "Set up")
        } else if group.isConfigured {
            StatusBadge(.neutral, "Ready")
        } else {
            StatusBadge(.accent, "Needs key")
        }
    }

    private var unconfiguredFooter: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Theme.current.divider)
                .frame(height: 1)
                .padding(.horizontal, 12)

            HStack(spacing: 8) {
                if group.isLocal {
                    Text("Talkie can check what's missing and walk you through it.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundMuted)
                } else {
                    Image(systemName: "key")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.current.foregroundMuted)
                    Text("Add an API key to use \(group.name) models.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundMuted)
                }

                Spacer()

                if let docsURL = group.docsURL {
                    Link(destination: docsURL) {
                        Text("Docs")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundMuted)
                    }
                    .buttonStyle(.plain)
                }
                if let pricingURL = group.pricingURL {
                    Link(destination: pricingURL) {
                        Text("Pricing")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundMuted)
                    }
                    .buttonStyle(.plain)
                }

                if group.isLocal {
                    Button("Set up", systemImage: "stethoscope", action: onConfigure)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else {
                    Button("Configure", systemImage: "key", action: onConfigure)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
    }
}

private struct LLMModelRow: View {
    let model: LLMModelOption
    let isSelected: Bool
    let selectable: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                SelectionDot(selected: isSelected, enabled: selectable)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(model.name)
                            .font(Theme.current.typeRowTitle)
                            .foregroundStyle(Theme.current.foreground)
                        if model.isDefault {
                            MetaPill("Default")
                        } else if model.isRecommended {
                            MetaPill("Rec")
                        }
                    }
                    if let detail = model.detail {
                        Text(detail)
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 12)

                let spec = modelSpecLine(model)
                if !spec.isEmpty {
                    Text(spec)
                        .font(Theme.current.typeCaption.monospacedDigit())
                        .foregroundStyle(Theme.current.foregroundMuted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(rowBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!selectable)
        .opacity(selectable ? 1 : 0.55)
        .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isSelected { return Theme.current.surface2 }
        if isHovered, selectable { return Theme.current.surfaceHover }
        return .clear
    }
}

// MARK: - Shared bits

private struct SelectionDot: View {
    let selected: Bool
    let enabled: Bool

    var body: some View {
        Circle()
            .strokeBorder(
                selected ? Theme.current.foreground : Theme.current.foregroundMuted.opacity(0.6),
                lineWidth: 1
            )
            .background(Circle().fill(selected ? Theme.current.foreground : Color.clear))
            .frame(width: 10, height: 10)
            .opacity(enabled || selected ? 1 : 0.5)
    }
}

/// One pill style: the shared neutral badge.
private struct MetaPill: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        StatusBadge(.neutral, text)
    }
}

private struct ProviderInitial: View {
    let name: String
    let isActive: Bool

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(Theme.current.typeCode)
            .foregroundStyle(isActive ? Theme.current.background : Theme.current.foregroundSecondary)
            .frame(width: 30, height: 30)
            .background(isActive ? Theme.current.foreground : Theme.current.surface2)
            .clipShape(.rect(cornerRadius: 7))
    }
}

private struct ModelsSectionHeader: View {
    let title: String
    let trailing: String?

    var body: some View {
        SectionHeader(title) {
            if let trailing {
                Text(trailing)
                    .font(Theme.current.typeCaption.monospacedDigit())
                    .foregroundStyle(Theme.current.foregroundMuted)
            }
        }
    }
}

private struct ModelsSection<Content: View>: View {
    let title: String
    let trailing: String
    let content: Content

    init(title: String, trailing: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ModelsSectionHeader(title: title, trailing: trailing)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.current.surface1)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Theme.current.divider, lineWidth: 1)
                )
                .clipShape(.rect(cornerRadius: 8))
        }
    }
}

#Preview {
    ModelsContentView()
        .environment(SettingsManager.shared)
        .environment(EngineClient.shared)
        .frame(width: 980, height: 860)
}
