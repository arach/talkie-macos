//
//  LLMProvider.swift
//  Talkie
//
//  Protocol-based LLM provider architecture supporting multiple backends
//

import Foundation
import Observation
import TalkieKit

private let log = Log(.system)

// MARK: - Core Protocol

protocol LLMProvider {
    /// Unique identifier for this provider
    var id: String { get }

    /// Display name
    var name: String { get }

    /// Available models for this provider
    var models: [LLMModel] { get async throws }

    /// Whether this provider is currently available/configured
    var isAvailable: Bool { get async }

    /// Generate text from prompt (non-streaming)
    func generate(
        prompt: String,
        model: String,
        options: GenerationOptions
    ) async throws -> String

    /// Generate text with streaming (token by token)
    func streamGenerate(
        prompt: String,
        model: String,
        options: GenerationOptions
    ) async throws -> AsyncThrowingStream<String, Error>
}

// MARK: - Protocol Extension for Config-Based Defaults

extension LLMProvider {
    /// Provider API key read outside the main-actor settings manager.
    ///
    /// TLK-039 B9: this used to read the plaintext `TalkieSharedSettings`
    /// mirror. It now resolves through `TalkieProviderCredentials`, which reads
    /// the shared Keychain first and keeps the mirror only as a transitional
    /// (warned) fallback. The name is kept so call sites do not churn.
    var sharedAPIKey: String {
        switch id {
        case "openai", "anthropic", "gemini", "groq":
            return TalkieProviderCredentials.apiKey(providerID: id) ?? ""
        default:
            return ""
        }
    }

    /// Default model ID from config file
    var defaultModelId: String {
        if id == "apple-local" {
            return "apple-on-device"
        }
        return LLMConfig.shared.defaultModel(for: id) ?? ""
    }

    /// Provider display name from config (falls back to protocol property)
    var configName: String {
        LLMConfig.shared.config(for: id)?.name ?? name
    }
}

// MARK: - Model Definition

struct LLMModel: Identifiable, Codable {
    let id: String
    let name: String
    let displayName: String
    let size: String // "3B", "7B", "13B"
    let type: ModelType
    let provider: String
    let downloadURL: URL?
    let isInstalled: Bool

    var sizeInGB: Double? {
        guard let numeric = size.dropLast().compactMap({ $0.wholeNumberValue }).first else {
            return nil
        }
        // Rough estimate: 4-bit quantized models are ~0.5GB per billion params
        return Double(numeric) * 0.5
    }
}

@MainActor
enum LLMAgentModelPreferences {
    static let didChangeNotification = Notification.Name("LLMAgentModelPreferences.didChange")

    private static let enabledModelKeysKey = "LLMRegistry.enabledMarkupAgentModelKeys"
    private static let curatableProviderIds = Set(["gemini", "anthropic", "openai", "groq"])

    static func isCuratableProvider(_ providerId: String) -> Bool {
        curatableProviderIds.contains(providerId)
    }

    static func modelKey(for model: LLMModel) -> String {
        "\(model.provider)::\(model.id)"
    }

    static var hasStoredConfiguration: Bool {
        UserDefaults.standard.object(forKey: enabledModelKeysKey) != nil
    }

    static func enabledModelKeys(availableModels: [LLMModel]) -> Set<String> {
        if let stored = storedEnabledModelKeys() {
            return stored
        }
        return defaultEnabledModelKeys(availableModels: availableModels)
    }

    static func isEnabled(_ model: LLMModel, availableModels: [LLMModel]) -> Bool {
        enabledModelKeys(availableModels: availableModels).contains(modelKey(for: model))
    }

    static func setModel(_ model: LLMModel, enabled: Bool, availableModels: [LLMModel]) {
        var keys = enabledModelKeys(availableModels: availableModels)
        let key = modelKey(for: model)
        if enabled {
            keys.insert(key)
        } else {
            keys.remove(key)
        }
        UserDefaults.standard.set(Array(keys).sorted(), forKey: enabledModelKeysKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func resetToRecommended() {
        UserDefaults.standard.removeObject(forKey: enabledModelKeysKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func curatedModels(for providerId: String, from allModels: [LLMModel]) -> [LLMModel] {
        guard isCuratableProvider(providerId) else { return [] }
        let enabled = enabledModelKeys(availableModels: allModels)
        return sorted(
            allModels.filter { $0.provider == providerId && enabled.contains(modelKey(for: $0)) }
        )
    }

    static func curatedModels(from allModels: [LLMModel]) -> [LLMModel] {
        let enabled = enabledModelKeys(availableModels: allModels)
        return sorted(
            allModels.filter { isCuratableProvider($0.provider) && enabled.contains(modelKey(for: $0)) }
        )
    }

    static func sorted(_ models: [LLMModel]) -> [LLMModel] {
        models.sorted {
            if $0.provider != $1.provider {
                let preferred = LLMConfig.shared.preferredProviderOrder
                let lhs = preferred.firstIndex(of: $0.provider) ?? Int.max
                let rhs = preferred.firstIndex(of: $1.provider) ?? Int.max
                if lhs != rhs { return lhs < rhs }
                return $0.provider.localizedStandardCompare($1.provider) == .orderedAscending
            }
            return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }

    private static func storedEnabledModelKeys() -> Set<String>? {
        guard UserDefaults.standard.object(forKey: enabledModelKeysKey) != nil else {
            return nil
        }
        return Set(UserDefaults.standard.stringArray(forKey: enabledModelKeysKey) ?? [])
    }

    private static func defaultEnabledModelKeys(availableModels: [LLMModel]) -> Set<String> {
        var keys = Set<String>()
        for providerId in orderedCuratableProviderIds() {
            let providerModels = availableModels.filter { $0.provider == providerId }
            guard !providerModels.isEmpty else { continue }

            let recommendedIds = LLMConfig.shared.recommendedModelIDs(for: providerId)
            let recommendedModels = providerModels.filter { recommendedIds.contains($0.id) }
            if recommendedModels.isEmpty {
                if let defaultModel = providerModels.first(where: { $0.id == LLMConfig.shared.defaultModel(for: providerId) })
                    ?? providerModels.first {
                    keys.insert(modelKey(for: defaultModel))
                }
            } else {
                keys.formUnion(recommendedModels.map { modelKey(for: $0) })
            }
        }
        return keys
    }

    private static func orderedCuratableProviderIds() -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        for providerId in LLMConfig.shared.preferredProviderOrder + Array(curatableProviderIds).sorted() {
            guard curatableProviderIds.contains(providerId), seen.insert(providerId).inserted else { continue }
            ids.append(providerId)
        }
        return ids
    }
}

enum ModelType: String, Codable {
    case local
    case cloud
}

// MARK: - Generation Options

struct GenerationOptions {
    var temperature: Double = 0.7
    var topP: Double = 0.9
    var maxTokens: Int = 512
    var stopSequences: [String] = []
    var systemPrompt: String?
    var jsonMode: Bool = false

    static let `default` = GenerationOptions()
}

// MARK: - Model Roles

/// What a model is being used for. Each role remembers its own pick; an
/// unpicked role resolves to the catalog's model for the role's cost tier,
/// from the first configured provider in the catalog's preferred order.
enum LLMModelRole: String, CaseIterable, Identifiable {
    /// Everyday text work — Compose, captures, meeting notes, workflow steps.
    case general
    /// Authoring workflows — the Workflows drafting chat and builder agent.
    case coding

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .general: return "Regular"
        case .coding: return "Coding"
        }
    }

    var detail: String {
        switch self {
        case .general: return "Compose, captures, meeting notes, everyday edits"
        case .coding: return "Drafting workflows and the builder agent"
        }
    }

    /// The catalog tier an unpicked role defaults to.
    var defaultTier: LLMCostTier {
        switch self {
        case .general: return .balanced
        case .coding: return .capable
        }
    }
}

// MARK: - Provider Registry

@Observable
@MainActor
class LLMProviderRegistry {
    static let shared = LLMProviderRegistry()

    private(set) var providers: [LLMProvider] = []
    private(set) var allModels: [LLMModel] = []

    // Persisted across launches via UserDefaults so the user's last pick
    // sticks instead of falling back to first-available (Apple Local).
    private static let providerKey = "LLMRegistry.selectedProviderId"
    private static let modelKey = "LLMRegistry.selectedModelId"
    /// Picks for roles other than `.general`, as role → "provider::model".
    /// `.general` keeps the legacy selected provider/model keys above.
    private static let rolePicksKey = "LLMRegistry.rolePicks"

    /// Providers that answered `isAvailable` on the last model refresh.
    private(set) var configuredProviderIds: Set<String> = []

    private var rolePicks: [String: String] {
        didSet { UserDefaults.standard.set(rolePicks, forKey: Self.rolePicksKey) }
    }

    var selectedProviderId: String? {
        didSet { persistSelection() }
    }
    var selectedModelId: String? {
        didSet { persistSelection() }
    }

    private func persistSelection() {
        let defaults = UserDefaults.standard
        if let id = selectedProviderId {
            defaults.set(id, forKey: Self.providerKey)
        } else {
            defaults.removeObject(forKey: Self.providerKey)
        }
        if let id = selectedModelId {
            defaults.set(id, forKey: Self.modelKey)
        } else {
            defaults.removeObject(forKey: Self.modelKey)
        }
    }

    /// Get recommended models for a specific provider
    func recommendedModels(for providerId: String) -> [LLMModel] {
        let providerModels = allModels
            .filter { $0.provider == providerId }
            .sorted { $0.displayName < $1.displayName }

        let recommendedIDs = LLMConfig.shared.recommendedModelIDs(for: providerId)
        guard !recommendedIDs.isEmpty else {
            return providerModels
        }

        let recommendedModels = providerModels.filter { recommendedIDs.contains($0.id) }
        return recommendedModels.isEmpty ? providerModels : recommendedModels
    }

    private init() {
        // Restore the last picked provider/model before any UI binds.
        let defaults = UserDefaults.standard
        selectedProviderId = defaults.string(forKey: Self.providerKey)
        selectedModelId = defaults.string(forKey: Self.modelKey)
        rolePicks = defaults.dictionary(forKey: Self.rolePicksKey) as? [String: String] ?? [:]

        // Register providers synchronously so they're available immediately
        registerProvidersSync()

        Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(named: LLMConfig.didRefreshNotification) {
                guard let self else { return }
                await self.refreshModels()
            }
        }

        // Refresh models asynchronously
        Task {
            await refreshModels()
        }
    }

    private func registerProvidersSync() {
        // On-device (free, private, zero-latency)
        providers.append(AppleLocalProvider())

        // Cloud providers
        providers.append(OpenAIProvider())
        providers.append(AnthropicProvider())
        providers.append(GeminiProvider())
        providers.append(GroqProvider())
        providers.append(OpenRouterProvider())
        providers.append(ServerProvider())
        providers.append(ScoutProvider())
        providers.append(HerdrProvider())

    }

    private func registerProviders() async {
        if providers.isEmpty {
            registerProvidersSync()
        }
        await refreshModels()
    }

    func refreshModels(force: Bool = false) async {
        await LLMConfig.shared.refresh(force: force)

        var models: [LLMModel] = []

        for provider in providers {
            do {
                let providerModels = try await provider.models
                models.append(contentsOf: providerModels)
            } catch {
                log.debug("Failed to get models from \(provider.name): \(error.localizedDescription)")
            }
        }

        allModels = models

        var configured = Set<String>()
        for provider in providers where await provider.isAvailable {
            configured.insert(provider.id)
        }
        configuredProviderIds = configured
    }

    func provider(for id: String) -> LLMProvider? {
        providers.first { $0.id == id }
    }

    func model(for id: String) -> LLMModel? {
        allModels.first { $0.id == id }
    }

    var selectedProvider: LLMProvider? {
        guard let id = selectedProviderId else { return nil }
        return provider(for: id)
    }

    var selectedModel: LLMModel? {
        guard let id = selectedModelId else { return nil }
        return model(for: id)
    }

    // MARK: - Role Resolution

    /// The model a role runs on: the user's pick when it's still usable,
    /// otherwise the role's catalog default.
    func model(for role: LLMModelRole) -> LLMModel? {
        pickedModel(for: role) ?? defaultModel(for: role)
    }

    /// The user's explicit pick for a role, nil when it's on automatic.
    func pickedModel(for role: LLMModelRole) -> LLMModel? {
        let providerId: String?
        let modelId: String?
        switch role {
        case .general:
            providerId = selectedProviderId
            modelId = selectedModelId
        default:
            let parts = rolePicks[role.rawValue]?.components(separatedBy: "::")
            providerId = parts?.first
            modelId = parts?.count == 2 ? parts?.last : nil
        }
        guard let providerId, let modelId, isUsable(providerId) else { return nil }
        return allModels.first { $0.provider == providerId && $0.id == modelId }
    }

    /// Pin a role to a model, or pass nil to return it to automatic.
    func setModel(_ model: LLMModel?, for role: LLMModelRole) {
        switch role {
        case .general:
            selectedProviderId = model?.provider
            selectedModelId = model?.id
        default:
            rolePicks[role.rawValue] = model.map { "\($0.provider)::\($0.id)" }
        }
    }

    /// The catalog's pick for a role: the first configured provider (in
    /// preferred order) with a recommended model in the role's tier —
    /// that provider's default when it's in the tier. Falls back to the
    /// first configured provider's default model.
    func defaultModel(for role: LLMModelRole) -> LLMModel? {
        let candidates = orderedProviderIds().filter(isUsable)
        for providerId in candidates {
            if let model = catalogModel(providerId: providerId, tier: role.defaultTier) {
                return model
            }
        }
        for providerId in candidates {
            let providerModels = allModels.filter { $0.provider == providerId }
            let defaultId = provider(for: providerId)?.defaultModelId
            if let model = providerModels.first(where: { $0.id == defaultId }) ?? providerModels.first {
                return model
            }
        }
        return allModels.first
    }

    /// Before the first refresh nothing is known to be configured, so every
    /// provider counts; resolution re-checks availability before running.
    private func isUsable(_ providerId: String) -> Bool {
        configuredProviderIds.isEmpty || configuredProviderIds.contains(providerId)
    }

    private func catalogModel(providerId: String, tier: LLMCostTier) -> LLMModel? {
        let inTier = LLMConfig.shared.models(for: providerId)
            .filter { $0.workflowCostTier == tier && ($0.recommended ?? false) }
        let defaultId = LLMConfig.shared.defaultModel(for: providerId)
        guard let pick = inTier.first(where: { $0.id == defaultId }) ?? inTier.first else { return nil }
        return allModels.first { $0.provider == providerId && $0.id == pick.id }
    }

    // MARK: - Default Model Resolution

    /// Get the first available provider with its default model
    /// Returns (provider, modelId) tuple or nil if no providers available
    func firstAvailableProvider() async -> (provider: LLMProvider, modelId: String)? {
        let preferredOrder = orderedProviderIds()

        for providerId in preferredOrder {
            if let provider = provider(for: providerId),
               await provider.isAvailable {
                return (provider, provider.defaultModelId)
            }
        }
        return nil
    }

    /// Resolve the provider/model for a role, or fall back to first available
    func resolveProviderAndModel(for role: LLMModelRole = .general) async -> (provider: LLMProvider, modelId: String)? {
        if let model = model(for: role),
           let provider = provider(for: model.provider),
           await provider.isAvailable {
            return (provider, model.id)
        }

        // A picked provider whose model left the catalog keeps its default.
        if role == .general,
           let provider = selectedProvider,
           await provider.isAvailable,
           !provider.defaultModelId.isEmpty {
            return (provider, provider.defaultModelId)
        }

        // Fall back to first available
        return await firstAvailableProvider()
    }

    private func orderedProviderIds() -> [String] {
        var ids: [String] = []
        var seen = Set<String>()

        for providerId in LLMConfig.shared.preferredProviderOrder + providers.map(\.id) {
            guard seen.insert(providerId).inserted else { continue }
            ids.append(providerId)
        }

        return ids
    }
}

// MARK: - Errors

enum LLMError: LocalizedError {
    case providerNotAvailable(String)
    case modelNotFound(String)
    case generationFailed(String)
    case configurationError(String)
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .providerNotAvailable(let name):
            return "Provider '\(name)' is not available"
        case .configurationError(let message):
            return message
        case .modelNotFound(let id):
            return "Model '\(id)' not found"
        case .generationFailed(let message):
            return "Generation failed: \(message)"
        case .notConfigured:
            return "Provider is not configured"
        }
    }
}

// MARK: - Picker choices (one data source for every model picker)

/// One provider's section in a model picker.
struct LLMModelChoiceSection: Identifiable {
    let providerId: String
    let providerName: String
    let models: [LLMModel]
    var id: String { providerId }
}

/// The models a picker should offer. Compose, the workflow composer, and
/// the markup panel all read this so they agree: providers in the user's
/// preferred order, only providers whose credentials actually resolve, and
/// only the models the user enabled in Settings → Models
/// (`LLMAgentModelPreferences`). Providers that aren't curatable (local
/// runtimes, OpenRouter) contribute everything they have installed.
/// `all` carries every model on those same providers for a "show all"
/// escape hatch.
struct LLMModelChoices {
    var curated: [LLMModelChoiceSection] = []
    var all: [LLMModelChoiceSection] = []

    var curatedCount: Int { curated.reduce(0) { $0 + $1.models.count } }
    var allCount: Int { all.reduce(0) { $0 + $1.models.count } }

    @MainActor
    static func load(registry: LLMProviderRegistry = .shared, refresh: Bool = true) async -> LLMModelChoices {
        if refresh { await registry.refreshModels() }

        var providerIds: [String] = []
        var seen = Set<String>()
        for providerId in LLMConfig.shared.preferredProviderOrder + registry.providers.map(\.id) {
            guard seen.insert(providerId).inserted else { continue }
            providerIds.append(providerId)
        }

        var choices = LLMModelChoices()
        for providerId in providerIds {
            guard let provider = registry.provider(for: providerId) else { continue }
            guard await provider.isAvailable else { continue }
            let providerModels = LLMAgentModelPreferences.sorted(
                registry.allModels.filter { $0.provider == providerId }
            )
            guard !providerModels.isEmpty else { continue }
            choices.all.append(.init(providerId: providerId, providerName: provider.name, models: providerModels))

            let curated = LLMAgentModelPreferences.isCuratableProvider(providerId)
                ? LLMAgentModelPreferences.curatedModels(for: providerId, from: registry.allModels)
                : providerModels
            if !curated.isEmpty {
                choices.curated.append(.init(providerId: providerId, providerName: provider.name, models: curated))
            }
        }
        return choices
    }
}
