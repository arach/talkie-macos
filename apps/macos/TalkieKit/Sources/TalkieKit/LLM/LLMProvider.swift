//
//  LLMProvider.swift
//  TalkieKit
//
//  Protocol-based LLM provider architecture supporting multiple backends
//  Shared between Talkie and TalkieAgent for interstitial polish
//

import Foundation

private let logger = Log(.workflow)

// MARK: - Core Protocol

public protocol LLMProvider: Sendable {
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
        options: LLMGenerationOptions
    ) async throws -> String

    /// Generate text with streaming (token by token)
    func streamGenerate(
        prompt: String,
        model: String,
        options: LLMGenerationOptions
    ) async throws -> AsyncThrowingStream<String, Error>
}

// MARK: - Model Definition

public struct LLMModel: Identifiable, Codable, Sendable {
    public let id: String
    public let name: String
    public let displayName: String
    public let size: String
    public let type: LLMModelType
    public let provider: String
    public let downloadURL: URL?
    public let isInstalled: Bool

    public init(
        id: String,
        name: String,
        displayName: String,
        size: String,
        type: LLMModelType,
        provider: String,
        downloadURL: URL? = nil,
        isInstalled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.displayName = displayName
        self.size = size
        self.type = type
        self.provider = provider
        self.downloadURL = downloadURL
        self.isInstalled = isInstalled
    }
}

public enum LLMModelType: String, Codable, Sendable {
    case local
    case cloud
}

// MARK: - Generation Options

public struct LLMGenerationOptions: Sendable {
    public var temperature: Double
    public var topP: Double
    public var maxTokens: Int
    public var stopSequences: [String]
    public var systemPrompt: String?

    public init(
        temperature: Double = 0.7,
        topP: Double = 0.9,
        maxTokens: Int = 512,
        stopSequences: [String] = [],
        systemPrompt: String? = nil
    ) {
        self.temperature = temperature
        self.topP = topP
        self.maxTokens = maxTokens
        self.stopSequences = stopSequences
        self.systemPrompt = systemPrompt
    }

    public static let `default` = LLMGenerationOptions()
}

// MARK: - Errors

public enum LLMError: LocalizedError, Sendable {
    case providerNotAvailable(String)
    case modelNotFound(String)
    case generationFailed(String)
    case configurationError(String)
    case notConfigured

    public var errorDescription: String? {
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

// MARK: - API Key Store

/// Reads API keys from the shared Keychain access group (TLK-039 B9).
///
/// This used to read the plaintext `TalkieSharedSettings` mirror directly. It
/// now goes through `TalkieProviderCredentials`, which is Keychain-first and
/// keeps the mirror only as a transitional fallback (warned, once per provider
/// per process). Both Talkie and TalkieAgent link this type, so the switch
/// covers the Agent's LLM providers as well as the app's.
public final class LLMAPIKeyStore: @unchecked Sendable {
    public static let shared = LLMAPIKeyStore()

    private init() {}

    public func get(_ provider: LLMAPIKeyProvider) -> String? {
        TalkieProviderCredentials.apiKey(providerID: provider.credentialProviderID)
    }
}

public enum LLMAPIKeyProvider: Sendable {
    case openai
    case anthropic
    case gemini
    case groq
    case openrouter

    /// `APIKeyStore` provider id, which is also the shared-Keychain account
    /// stem and the legacy mirror key stem (`<id>_api_key`).
    var credentialProviderID: String {
        switch self {
        case .openai: return "openai"
        case .anthropic: return "anthropic"
        case .gemini: return "gemini"
        case .groq: return "groq"
        case .openrouter: return "openrouter"
        }
    }

    var settingsKey: String {
        switch self {
        case .openai: return AgentSettingsKey.openaiApiKey
        case .anthropic: return AgentSettingsKey.anthropicApiKey
        case .gemini: return AgentSettingsKey.geminiApiKey
        case .groq: return AgentSettingsKey.groqApiKey
        case .openrouter: return AgentSettingsKey.openrouterApiKey
        }
    }
}

// MARK: - Provider Registry

@MainActor
@Observable
public final class LLMProviderRegistry {
    public static let shared = LLMProviderRegistry()

    public private(set) var providers: [any LLMProvider] = []
    public private(set) var allModels: [LLMModel] = []
    public var selectedProviderId: String?
    public var selectedModelId: String?

    /// Curated list of recommended models to show in pickers.
    /// Talkie.app overlays this with talkie.to's catalog when LLMConfig has loaded.
    public static let recommendedModels: Set<String> = [
        "gpt-5.6-sol",
        "gpt-5.6-terra",
        "gpt-5.6-luna",
        "gpt-5.5",
        "gpt-5.4",
        "gpt-5.4-mini",
        "gpt-5.4-nano",
        "claude-fable-5-1",
        "claude-sonnet-5",
        "claude-opus-5",
        "claude-haiku-4-5-20251001",
        "gemini-3.8-flash",
        "gemini-3.8-flash-lite",
        "gemini-3.8-pro",
        "gemini-2.5-flash",
        "gemini-2.5-flash-lite",
        "gemini-2.5-pro-latest",
        "llama-4-70b-versatile",
        "llama-4-8b-instant",
        "llama-3.3-70b-versatile",
        "llama-3.1-8b-instant",
        "deepseek/deepseek-v4",
        "zhipu/glm-5",
        "google/gemini-3.8-flash",
        "meta-llama/llama-4-70b-instruct",
        "x-ai/grok-4",
        "x-ai/grok-4-fast",
    ]

    /// Preferred order for auto-selection. Apple's on-device model is last:
    /// it needs no key, so it answers when no keyed provider resolves.
    private let preferredProviderOrder = ["groq", "openai", "anthropic", "gemini", LLMAppleOnDeviceProvider.providerId]

    private init() {
        registerProvidersSync()

        Task {
            await refreshModels()
        }
    }

    private func registerProvidersSync() {
        providers.append(LLMOpenAIProvider())
        providers.append(LLMAnthropicProvider())
        providers.append(LLMGeminiProvider())
        providers.append(LLMGroqProvider())
        providers.append(LLMOpenRouterProvider())
        providers.append(LLMAppleOnDeviceProvider())
    }

    public func refreshModels() async {
        var models: [LLMModel] = []

        for provider in providers {
            do {
                let providerModels = try await provider.models
                models.append(contentsOf: providerModels)
            } catch {
                logger.debug("Failed to get models from \(provider.name): \(error)")
            }
        }

        allModels = models
    }

    public func provider(for id: String) -> (any LLMProvider)? {
        providers.first { $0.id == id }
    }

    public func model(for id: String) -> LLMModel? {
        allModels.first { $0.id == id }
    }

    public var selectedProvider: (any LLMProvider)? {
        guard let id = selectedProviderId else { return nil }
        return provider(for: id)
    }

    public var selectedModel: LLMModel? {
        guard let id = selectedModelId else { return nil }
        return model(for: id)
    }

    /// Get recommended models for a specific provider
    public func recommendedModels(for providerId: String) -> [LLMModel] {
        allModels
            .filter { $0.provider == providerId }
            .filter { Self.recommendedModels.contains($0.id) }
            .sorted { $0.displayName < $1.displayName }
    }

    /// Get the first available provider with its default model
    public func firstAvailableProvider() async -> (provider: any LLMProvider, modelId: String)? {
        for providerId in preferredProviderOrder {
            if let provider = provider(for: providerId),
               await provider.isAvailable {
                let defaultModel = defaultModelId(for: providerId)
                return (provider, defaultModel)
            }
        }
        return nil
    }

    /// Get the selected provider/model or fall back to first available
    public func resolveProviderAndModel() async -> (provider: any LLMProvider, modelId: String)? {
        if let provider = selectedProvider,
           let model = selectedModel,
           await provider.isAvailable {
            return (provider, model.id)
        }
        return await firstAvailableProvider()
    }

    /// Default model ID for a provider
    public func defaultModelId(for providerId: String) -> String {
        switch providerId {
        case "openai": return "gpt-5.6-sol"
        case "anthropic": return "claude-sonnet-5"
        case "gemini": return "gemini-3.8-flash"
        case "groq": return "llama-4-70b-versatile"
        case "openrouter": return "deepseek/deepseek-v4"
        case LLMAppleOnDeviceProvider.providerId: return LLMAppleOnDeviceProvider.modelId
        default: return ""
        }
    }
}
