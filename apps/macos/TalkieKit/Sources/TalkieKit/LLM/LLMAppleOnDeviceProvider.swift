//
//  LLMAppleOnDeviceProvider.swift
//  TalkieKit
//
//  Apple's on-device model (FoundationModels, macOS 26+). No key, no network,
//  no harness: the floor every LLM feature falls back to when nothing else
//  resolves. Talkie.app has its own AppleLocalProvider on its own protocol;
//  this is the same model for TalkieAgent and anything else on TalkieKit.
//

import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

private let onDeviceLog = Log(.system)

public final class LLMAppleOnDeviceProvider: LLMProvider, @unchecked Sendable {
    public static let providerId = "apple-local"
    public static let modelId = "apple-on-device"

    public let id = LLMAppleOnDeviceProvider.providerId
    public let name = "Apple Intelligence"

    /// The on-device model's context window is small; longer prompts are cut.
    private let promptLimit = 6000

    public init() {}

    public var models: [LLMModel] {
        get async throws {
            guard await isAvailable else { return [] }
            return [
                LLMModel(
                    id: Self.modelId,
                    name: Self.modelId,
                    displayName: "Apple Intelligence (On-Device)",
                    size: "On-Device",
                    type: .local,
                    provider: id
                )
            ]
        }
    }

    public var isAvailable: Bool {
        get async { Self.unavailableReason == nil }
    }

    /// Nil when the model can run; otherwise why not, in words.
    public static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(let reason):
                return "Apple Intelligence is unavailable (\(reason))"
            @unknown default:
                return "Apple Intelligence is unavailable"
            }
        }
        return "Apple Intelligence needs macOS 26"
        #else
        return "This build has no FoundationModels"
        #endif
    }

    public func generate(prompt: String, model: String, options: LLMGenerationOptions) async throws -> String {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else {
            throw LLMError.providerNotAvailable(name)
        }
        if let reason = Self.unavailableReason {
            throw LLMError.configurationError(reason)
        }
        let session = Self.session(systemPrompt: options.systemPrompt)
        let started = Date()
        let response = try await session.respond(
            to: String(prompt.prefix(promptLimit)),
            options: Self.nativeOptions(options)
        )
        onDeviceLog.info("On-device answer in \(Int(Date().timeIntervalSince(started) * 1000))ms")
        return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        #else
        throw LLMError.providerNotAvailable(name)
        #endif
    }

    public func streamGenerate(
        prompt: String,
        model: String,
        options: LLMGenerationOptions
    ) async throws -> AsyncThrowingStream<String, Error> {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else {
            throw LLMError.providerNotAvailable(name)
        }
        if let reason = Self.unavailableReason {
            throw LLMError.configurationError(reason)
        }
        let session = Self.session(systemPrompt: options.systemPrompt)
        let stream = session.streamResponse(
            to: String(prompt.prefix(promptLimit)),
            options: Self.nativeOptions(options)
        )
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var previous = ""
                    for try await snapshot in stream {
                        let content = snapshot.content
                        if content.count > previous.count, content.hasPrefix(previous) {
                            continuation.yield(String(content.dropFirst(previous.count)))
                        }
                        previous = content
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        #else
        throw LLMError.providerNotAvailable(name)
        #endif
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func session(systemPrompt: String?) -> LanguageModelSession {
        if let systemPrompt, !systemPrompt.isEmpty {
            return LanguageModelSession(instructions: systemPrompt)
        }
        return LanguageModelSession()
    }

    @available(macOS 26.0, *)
    private static func nativeOptions(_ options: LLMGenerationOptions) -> GenerationOptions {
        GenerationOptions(
            temperature: options.temperature,
            maximumResponseTokens: options.maxTokens
        )
    }
    #endif
}
