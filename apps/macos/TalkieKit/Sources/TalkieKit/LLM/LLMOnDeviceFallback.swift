//
//  LLMOnDeviceFallback.swift
//  TalkieKit
//
//  A saved key can resolve and still fail: revoked (401/403), out of quota,
//  offline, or naming a model the provider dropped. When it does, the request
//  runs again on Apple's on-device model and the caller gets a short note to
//  show beside the result ("OpenAI key failed; answered on-device"). Talkie
//  never asks for a key here; keys stay varlock's business.
//

import Foundation

private let fallbackLog = Log(.system)

public enum LLMOnDeviceFallback {

    public struct Result: Sendable {
        public let text: String
        /// Who answered: the picked provider, or `apple-local` after a fallback.
        public let providerId: String
        public let modelId: String
        /// Set only when the picked provider failed and on-device answered.
        public let note: String?

        public var fellBack: Bool { note != nil }
    }

    /// "OpenAI key failed; answered on-device".
    public static func note(failedProvider name: String) -> String {
        "\(name) key failed; answered on-device"
    }

    /// Runs `generate` on the picked provider. When a keyed provider throws
    /// (anything but cancellation), the same prompt goes to Apple's on-device
    /// model. If that can't run either, the original error surfaces.
    public static func generate(
        provider: any LLMProvider,
        model: String,
        prompt: String,
        options: LLMGenerationOptions
    ) async throws -> Result {
        do {
            let text = try await provider.generate(prompt: prompt, model: model, options: options)
            return Result(text: text, providerId: provider.id, modelId: model, note: nil)
        } catch {
            guard !(error is CancellationError), !Task.isCancelled,
                  provider.id != LLMAppleOnDeviceProvider.providerId
            else { throw error }
            let text = try await onDevice(after: error, from: provider.name, prompt: prompt, options: options)
            return Result(
                text: text,
                providerId: LLMAppleOnDeviceProvider.providerId,
                modelId: LLMAppleOnDeviceProvider.modelId,
                note: note(failedProvider: provider.name)
            )
        }
    }

    /// The retry itself, for callers that run the keyed request their own way
    /// (streaming, custom timeouts). Rethrows `error` when on-device can't run.
    public static func onDevice(
        after error: any Error,
        from providerName: String,
        prompt: String,
        options: LLMGenerationOptions
    ) async throws -> String {
        if let reason = LLMAppleOnDeviceProvider.unavailableReason {
            fallbackLog.warning("\(providerName) failed and on-device can't run (\(reason)): \(error.localizedDescription)")
            throw error
        }
        fallbackLog.warning("\(providerName) failed, answering on-device: \(error.localizedDescription)")
        let text = try await LLMAppleOnDeviceProvider().generate(
            prompt: prompt,
            model: LLMAppleOnDeviceProvider.modelId,
            options: options
        )
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw error }
        return text
    }
}
