//
//  LLMOpenRouterProvider.swift
//  TalkieKit
//
//  OpenRouter API provider with dynamic model discovery.
//

import Foundation

public final class LLMOpenRouterProvider: LLMProvider, @unchecked Sendable {
    public let id = "openrouter"
    public let name = "OpenRouter"

    private let baseURL = "https://openrouter.ai/api/v1"
    private let modelsCacheKey = "TalkieKit_OpenRouter_CachedModels"
    private let lastFetchKey = "TalkieKit_OpenRouter_LastFetch"

    public init() {}

    public var models: [LLMModel] {
        get async throws {
            // Check cache first (valid for 24h)
            if let cached = loadCachedModels(),
               let lastFetch = UserDefaults.standard.object(forKey: lastFetchKey) as? Date,
               Date().timeIntervalSince(lastFetch) < 86400 {
                return cached
            }

            // Attempt dynamic fetch from OpenRouter
            do {
                let fetched = try await fetchModels()
                persistModels(fetched)
                return fetched
            } catch {
                if let cached = loadCachedModels() {
                    return cached
                }
                return Self.fallbackModels
            }
        }
    }

    public var isAvailable: Bool {
        get async {
            !(LLMAPIKeyStore.shared.get(.openrouter) ?? "").isEmpty
        }
    }

    // MARK: - Dynamic Fetching

    private struct OpenRouterModelResponse: Decodable {
        let data: [OpenRouterModelItem]
    }

    private struct OpenRouterModelItem: Decodable {
        let id: String
        let name: String?
        let description: String?
        let contextLength: Int?

        enum CodingKeys: String, CodingKey {
            case id
            case name
            case description
            case contextLength = "context_length"
        }
    }

    private func fetchModels() async throws -> [LLMModel] {
        guard let url = URL(string: "\(baseURL)/models") else {
            return Self.fallbackModels
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15

        if let apiKey = LLMAPIKeyStore.shared.get(.openrouter), !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("https://talkie.to", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("Talkie", forHTTPHeaderField: "X-Title")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw LLMError.generationFailed("OpenRouter models request failed with status: \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }

        let decoded = try JSONDecoder().decode(OpenRouterModelResponse.self, from: data)
        var models: [LLMModel] = []

        for item in decoded.data {
            let displayName = item.name ?? item.id
            let size = item.contextLength != nil ? "\(item.contextLength! / 1000)k ctx" : "Cloud"
            models.append(
                LLMModel(
                    id: item.id,
                    name: item.id,
                    displayName: displayName,
                    size: size,
                    type: .cloud,
                    provider: id
                )
            )
        }

        let priorityPrefixes = ["deepseek/deepseek-v4", "google/gemini-3.8", "zhipu/glm", "x-ai/grok", "meta-llama/llama-4", "openai/gpt-5.6", "anthropic/claude-fable", "anthropic/claude-sonnet-5", "google/gemini-2.5-flash", "meta-llama/llama-3.3"]
        models.sort { a, b in
            let aScore = priorityPrefixes.firstIndex(where: { a.id.hasPrefix($0) }) ?? 999
            let bScore = priorityPrefixes.firstIndex(where: { b.id.hasPrefix($0) }) ?? 999
            if aScore != bScore {
                return aScore < bScore
            }
            return a.displayName < b.displayName
        }

        return models
    }

    private func loadCachedModels() -> [LLMModel]? {
        guard let data = UserDefaults.standard.data(forKey: modelsCacheKey),
              let models = try? JSONDecoder().decode([LLMModel].self, from: data) else {
            return nil
        }
        return models
    }

    private func persistModels(_ models: [LLMModel]) {
        if let data = try? JSONEncoder().encode(models) {
            UserDefaults.standard.set(data, forKey: modelsCacheKey)
            UserDefaults.standard.set(Date(), forKey: lastFetchKey)
        }
    }

    public static let fallbackModels: [LLMModel] = [
        LLMModel(id: "deepseek/deepseek-v4", name: "deepseek/deepseek-v4", displayName: "DeepSeek: DeepSeek V4", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "google/gemini-3.8-flash", name: "google/gemini-3.8-flash", displayName: "Google: Gemini 3.8 Flash", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "zhipu/glm-5", name: "zhipu/glm-5", displayName: "Zhipu: GLM-5", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "x-ai/grok-4", name: "x-ai/grok-4", displayName: "xAI: Grok 4", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "x-ai/grok-4-fast", name: "x-ai/grok-4-fast", displayName: "xAI: Grok 4 Fast", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "meta-llama/llama-4-70b-instruct", name: "meta-llama/llama-4-70b-instruct", displayName: "Meta: Llama 4 70B", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "openai/gpt-5.6-sol", name: "openai/gpt-5.6-sol", displayName: "OpenAI: GPT-5.6 Sol", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "openai/gpt-5.6-terra", name: "openai/gpt-5.6-terra", displayName: "OpenAI: GPT-5.6 Terra", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "openai/gpt-5.6-luna", name: "openai/gpt-5.6-luna", displayName: "OpenAI: GPT-5.6 Luna", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "anthropic/claude-fable-5-1", name: "anthropic/claude-fable-5-1", displayName: "Anthropic: Claude Fable 5.1", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "anthropic/claude-sonnet-5", name: "anthropic/claude-sonnet-5", displayName: "Anthropic: Claude Sonnet 5", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "google/gemini-2.5-flash", name: "google/gemini-2.5-flash", displayName: "Google: Gemini 2.5 Flash", size: "Cloud", type: .cloud, provider: "openrouter"),
        LLMModel(id: "meta-llama/llama-3.3-70b-instruct", name: "meta-llama/llama-3.3-70b-instruct", displayName: "Meta: Llama 3.3 70B", size: "Cloud", type: .cloud, provider: "openrouter"),
    ]

    // MARK: - Generation

    public func generate(
        prompt: String,
        model: String,
        options: LLMGenerationOptions = .default
    ) async throws -> String {
        guard let apiKey = LLMAPIKeyStore.shared.get(.openrouter), !apiKey.isEmpty else {
            throw LLMError.configurationError("OpenRouter API key not configured")
        }

        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            throw LLMError.configurationError("Invalid OpenRouter URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("https://talkie.to", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("Talkie", forHTTPHeaderField: "X-Title")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var messages: [[String: String]] = []
        if let system = options.systemPrompt {
            messages.append(["role": "system", "content": system])
        }
        messages.append(["role": "user", "content": prompt])

        let payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "temperature": options.temperature,
            "max_tokens": options.maxTokens,
            "stream": false
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let errorText = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw LLMError.generationFailed("OpenRouter request failed: \(errorText)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw LLMError.generationFailed("Invalid response format from OpenRouter")
        }

        return content
    }

    public func streamGenerate(
        prompt: String,
        model: String,
        options: LLMGenerationOptions = .default
    ) async throws -> AsyncThrowingStream<String, Error> {
        guard let apiKey = LLMAPIKeyStore.shared.get(.openrouter), !apiKey.isEmpty else {
            throw LLMError.configurationError("OpenRouter API key not configured")
        }

        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            throw LLMError.configurationError("Invalid OpenRouter URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("https://talkie.to", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("Talkie", forHTTPHeaderField: "X-Title")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var messages: [[String: String]] = []
        if let system = options.systemPrompt {
            messages.append(["role": "system", "content": system])
        }
        messages.append(["role": "user", "content": prompt])

        let payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "temperature": options.temperature,
            "max_tokens": options.maxTokens,
            "stream": true
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (asyncBytes, response) = try await URLSession.shared.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw LLMError.generationFailed("OpenRouter stream failed")
        }

        return AsyncThrowingStream { continuation in
            Task {
                do {
                    for try await line in asyncBytes.lines {
                        guard line.hasPrefix("data: ") else { continue }
                        let jsonStr = String(line.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if jsonStr == "[DONE]" { break }

                        guard let data = jsonStr.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let choices = json["choices"] as? [[String: Any]],
                              let delta = choices.first?["delta"] as? [String: Any],
                              let text = delta["content"] as? String else {
                            continue
                        }

                        continuation.yield(text)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}
