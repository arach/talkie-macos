//
//  OpenRouterProvider.swift
//  Talkie
//
//  OpenRouter dynamic multi-provider API client.
//  Fetches available models dynamically from https://openrouter.ai/api/v1/models
//

import Foundation
import TalkieKit

private let log = Log(.system)

final class OpenRouterProvider: LLMProvider {
    let id = "openrouter"
    let name = "OpenRouter"

    private let baseURL = URL(string: "https://openrouter.ai/api/v1")!
    private let modelsKey = "OpenRouter_CachedModels"
    private let lastFetchKey = "OpenRouter_LastFetchTime"
    private let cacheTimeout: TimeInterval = 86400 // 24 hours

    private var apiKey: String {
        APIKeyStore.shared.get(.openrouter) ?? ""
    }

    var isAvailable: Bool {
        get async {
            !apiKey.isEmpty
        }
    }

    var models: [LLMModel] {
        get async throws {
            let configuredModels = LLMConfig.shared.models(for: id).map { $0.llmModel(for: id) }

            // If we have valid cached models, return them (merged with any configured ones)
            if let cached = loadPersistedModels(),
               let fetchTime = UserDefaults.standard.object(forKey: lastFetchKey) as? Date,
               Date().timeIntervalSince(fetchTime) < cacheTimeout {
                return mergedModels(primary: cached, configured: configuredModels)
            }

            // Attempt dynamic fetch from OpenRouter API
            do {
                let fetched = try await fetchModelsFromAPI()
                persistModels(fetched)
                return mergedModels(primary: fetched, configured: configuredModels)
            } catch {
                log.warning("Failed to fetch models from OpenRouter API: \(error.localizedDescription)")
                if let cached = loadPersistedModels() {
                    return mergedModels(primary: cached, configured: configuredModels)
                }
                if !configuredModels.isEmpty {
                    return configuredModels
                }
                return Self.defaultModels
            }
        }
    }

    // MARK: - Dynamic Model Fetching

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

    private func fetchModelsFromAPI() async throws -> [LLMModel] {
        let url = baseURL.appendingPathComponent("models")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15

        let key = apiKey
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("https://talkie.to", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("Talkie", forHTTPHeaderField: "X-Title")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw LLMError.generationFailed("OpenRouter models request failed with status \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }

        let decoded = try JSONDecoder().decode(OpenRouterModelResponse.self, from: data)
        var models: [LLMModel] = []

        for item in decoded.data {
            let displayName = item.name ?? item.id
            let model = LLMModel(
                id: item.id,
                name: item.id,
                displayName: displayName,
                size: item.contextLength != nil ? "\(item.contextLength! / 1000)k ctx" : "Cloud",
                type: .cloud,
                provider: id,
                downloadURL: nil,
                isInstalled: true
            )
            models.append(model)
        }

        // Put popular flagship models at the top
        let priorityPrefixes = ["deepseek/deepseek-v4", "google/gemini-3.8", "zhipu/glm", "x-ai/grok", "meta-llama/llama-4", "openai/gpt-5.6", "anthropic/claude-fable", "anthropic/claude-sonnet-5", "google/gemini-2.5-flash", "meta-llama/llama-3.3"]
        models.sort { a, b in
            let aScore = priorityPrefixes.firstIndex(where: { a.id.hasPrefix($0) }) ?? 999
            let bScore = priorityPrefixes.firstIndex(where: { b.id.hasPrefix($0) }) ?? 999
            if aScore != bScore {
                return aScore < bScore
            }
            return a.displayName < b.displayName
        }

        log.info("Fetched \(models.count) models dynamically from OpenRouter")
        return models
    }

    private func loadPersistedModels() -> [LLMModel]? {
        guard let data = UserDefaults.standard.data(forKey: modelsKey),
              let models = try? JSONDecoder().decode([LLMModel].self, from: data) else {
            return nil
        }
        return models
    }

    private func persistModels(_ models: [LLMModel]) {
        if let data = try? JSONEncoder().encode(models) {
            UserDefaults.standard.set(data, forKey: modelsKey)
            UserDefaults.standard.set(Date(), forKey: lastFetchKey)
        }
    }

    private func mergedModels(primary: [LLMModel], configured: [LLMModel]) -> [LLMModel] {
        var seen = Set<String>()
        var merged: [LLMModel] = []
        for model in configured + primary {
            if seen.insert(model.id).inserted {
                merged.append(model)
            }
        }
        return merged
    }

    // Default models used before first live fetch
    static let defaultModels: [LLMModel] = [
        LLMModel(id: "deepseek/deepseek-v4", name: "deepseek/deepseek-v4", displayName: "DeepSeek: DeepSeek V4", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "google/gemini-3.8-flash", name: "google/gemini-3.8-flash", displayName: "Google: Gemini 3.8 Flash", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "zhipu/glm-5", name: "zhipu/glm-5", displayName: "Zhipu: GLM-5", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "x-ai/grok-4", name: "x-ai/grok-4", displayName: "xAI: Grok 4", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "x-ai/grok-4-fast", name: "x-ai/grok-4-fast", displayName: "xAI: Grok 4 Fast", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "meta-llama/llama-4-70b-instruct", name: "meta-llama/llama-4-70b-instruct", displayName: "Meta: Llama 4 70B", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "openai/gpt-5.6-sol", name: "openai/gpt-5.6-sol", displayName: "OpenAI: GPT-5.6 Sol", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "openai/gpt-5.6-terra", name: "openai/gpt-5.6-terra", displayName: "OpenAI: GPT-5.6 Terra", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "openai/gpt-5.6-luna", name: "openai/gpt-5.6-luna", displayName: "OpenAI: GPT-5.6 Luna", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "anthropic/claude-fable-5-1", name: "anthropic/claude-fable-5-1", displayName: "Anthropic: Claude Fable 5.1", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "anthropic/claude-sonnet-5", name: "anthropic/claude-sonnet-5", displayName: "Anthropic: Claude Sonnet 5", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "google/gemini-2.5-flash", name: "google/gemini-2.5-flash", displayName: "Google: Gemini 2.5 Flash", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
        LLMModel(id: "meta-llama/llama-3.3-70b-instruct", name: "meta-llama/llama-3.3-70b-instruct", displayName: "Meta: Llama 3.3 70B", size: "Cloud", type: .cloud, provider: "openrouter", downloadURL: nil, isInstalled: true),
    ]

    // MARK: - Generation

    func generate(
        prompt: String,
        model: String,
        options: GenerationOptions = .default
    ) async throws -> String {
        let key = apiKey
        guard !key.isEmpty else {
            throw LLMError.configurationError("OpenRouter API key not configured")
        }

        let url = baseURL.appendingPathComponent("chat/completions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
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

    func streamGenerate(
        prompt: String,
        model: String,
        options: GenerationOptions = .default
    ) async throws -> AsyncThrowingStream<String, Error> {
        let key = apiKey
        guard !key.isEmpty else {
            throw LLMError.configurationError("OpenRouter API key not configured")
        }

        let url = baseURL.appendingPathComponent("chat/completions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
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
