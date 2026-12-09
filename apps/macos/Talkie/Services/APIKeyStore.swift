//
//  APIKeyStore.swift
//  Talkie
//
//  Encrypted-file storage for API keys, with a write-through to the shared
//  Keychain access group (TLK-039). The file remains the app's fast local cache
//  and the migration source; the Keychain item is what TalkieAgent reads, so
//  credentials never have to travel through the plaintext TalkieSharedSettings
//  mirror.
//

import Foundation
import CryptoKit
import TalkieKit

private let logger = Log(.system)

/// Encrypted storage for API keys - simpler than Keychain, no prompts
final class APIKeyStore {
    static let shared = APIKeyStore()

    // Provider keys
    enum Provider: String, CaseIterable, Codable {
        case openai
        case anthropic
        case gemini
        case groq
        case openrouter
        case elevenLabs = "elevenlabs"
        case deepgram

        var displayName: String {
            switch self {
            case .openai: return "OpenAI"
            case .anthropic: return "Anthropic"
            case .gemini: return "Google Gemini"
            case .groq: return "Groq"
            case .openrouter: return "OpenRouter"
            case .elevenLabs: return "ElevenLabs"
            case .deepgram: return "Deepgram"
            }
        }

        var icon: String {
            switch self {
            case .openai: return "brain.head.profile"
            case .anthropic: return "sparkles"
            case .gemini: return "diamond"
            case .groq: return "bolt"
            case .openrouter: return "network"
            case .elevenLabs: return "speaker.wave.3"
            case .deepgram: return "waveform.badge.magnifyingglass"
            }
        }

        /// What Talkie uses the provider for — the row's caption.
        var purpose: String {
            switch self {
            case .openai: return "Language models · voice · transcription"
            case .anthropic: return "Claude language models"
            case .gemini: return "Gemini language models"
            case .groq: return "Fast open-weight language models"
            case .openrouter: return "Hundreds of models behind one key"
            case .elevenLabs: return "Voices for speaking text aloud"
            case .deepgram: return "Cloud transcription"
            }
        }

        /// Brand mark in `ProviderLogos` (vector; mono marks render as templates).
        var logo: String {
            switch self {
            case .openai: return "ProviderLogos/OpenAI"
            case .anthropic: return "ProviderLogos/Anthropic"
            case .gemini: return "ProviderLogos/Google"
            case .groq: return "ProviderLogos/Groq"
            case .openrouter: return "ProviderLogos/OpenRouter"
            case .elevenLabs: return "ProviderLogos/ElevenLabs"
            case .deepgram: return "ProviderLogos/Deepgram"
            }
        }

        var helpURL: URL? {
            switch self {
            case .openai: return URL(string: "https://platform.openai.com/api-keys")
            case .anthropic: return URL(string: "https://console.anthropic.com/settings/keys")
            case .gemini: return URL(string: "https://aistudio.google.com/apikey")
            case .groq: return URL(string: "https://console.groq.com/keys")
            case .openrouter: return URL(string: "https://openrouter.ai/keys")
            case .elevenLabs: return URL(string: "https://elevenlabs.io/app/settings/api-keys")
            case .deepgram: return URL(string: "https://console.deepgram.com/")
            }
        }

        var placeholder: String {
            switch self {
            case .openai: return "sk-..."
            case .anthropic: return "sk-ant-..."
            case .gemini: return "AI..."
            case .groq: return "gsk_..."
            case .openrouter: return "sk-or-..."
            case .elevenLabs: return "sk_..."
            case .deepgram: return "Deepgram API key"
            }
        }

        var slot: ProviderSlot {
            ProviderSlot(
                id: rawValue,
                displayName: displayName,
                icon: icon,
                placeholder: placeholder,
                helpURL: helpURL
            )
        }
    }

    struct ProviderSlot: Identifiable, Hashable {
        let id: String
        let displayName: String
        let icon: String
        let placeholder: String
        let helpURL: URL?

        /// Known providers carry a brand mark; custom slots fall back to `icon`.
        var logo: String? { Provider(rawValue: id)?.logo }
        var purpose: String? { Provider(rawValue: id)?.purpose }
    }

    // MARK: - Storage

    private var cache: [String: String] = [:]
    private let fileURL: URL
    private let encryptionKey: SymmetricKey
    /// Shared access group (TLK-039). Degrades to the ungrouped item when the
    /// running binary has no `keychain-access-groups` entitlement.
    private let keychain = TalkieSharedKeychain.shared

    private init() {
        // Store in Application Support
        let talkieDir = TalkieEnvironment.current.appSupportDirectory

        // Ensure directory exists
        try? FileManager.default.createDirectory(at: talkieDir, withIntermediateDirectories: true)

        self.fileURL = talkieDir.appendingPathComponent(".apikeys")

        // Derive encryption key from machine + app
        self.encryptionKey = Self.deriveKey()

        // Load existing keys
        load()

        // TLK-039 B9 — ordering is the safety argument, do not reorder:
        //   1. publish every cached key into the shared Keychain, then
        //   2. remove the plaintext mirror entries the Keychain now covers.
        // Step 2 verifies each Keychain item with the same ungrouped query
        // TalkieAgent runs, and leaves the mirror alone when that read fails,
        // so the Agent's transitional fallback is never cut out from under it.
        syncAllToKeychain()
        pruneLegacyMirrors()
    }

    /// One-time (per launch) teardown of the plaintext `TalkieSharedSettings`
    /// key mirror. Idempotent: once a machine has converged it finds nothing.
    private func pruneLegacyMirrors() {
        TalkieProviderCredentials.pruneAllLegacyMirrors(
            additionalProviderIDs: cache.keys.map(Self.normalizeProviderId)
        )
    }

    /// One-way publish of every cached key into the shared Keychain group.
    /// Idempotent: `write` upserts.
    private func syncAllToKeychain() {
        var published = 0
        for (providerId, value) in cache where !value.isEmpty {
            if keychain.write(value, account: TalkieCredentialAccount.apiKey(providerID: providerId)) {
                published += 1
            }
        }
        logger.debug("Published \(published) API keys to the shared keychain group")
    }

    /// Captures a snapshot of current keys and returns a worker closure
    /// that writes them through to the shared Keychain off the main thread.
    func makeKeychainPublishJob() -> @Sendable () -> Void {
        let keys = cache
        let kc = keychain
        return {
            for (providerId, value) in keys where !value.isEmpty {
                _ = kc.write(value, account: TalkieCredentialAccount.apiKey(providerID: providerId))
            }
        }
    }


    // MARK: - Public API

    /// Get API key for a provider
    func get(_ provider: Provider) -> String? {
        get(providerId: provider.rawValue)
    }

    func get(providerId: String) -> String? {
        let normalizedProviderId = Self.normalizeProviderId(providerId)
        if let cached = cache[normalizedProviderId], !cached.isEmpty {
            return cached
        }
        // Not in the encrypted file: the Keychain may hold it (written by a
        // newer build, another Talkie process, or migrated from a legacy item).
        guard let stored = keychain.read(
            account: TalkieCredentialAccount.apiKey(providerID: normalizedProviderId)
        ), !stored.isEmpty else {
            return nil
        }
        cache[normalizedProviderId] = stored
        save()
        return stored
    }

    /// Set API key for a provider (empty string or nil removes it)
    func set(_ value: String?, for provider: Provider) {
        set(value, forProviderId: provider.rawValue)
    }

    func set(_ value: String?, forProviderId providerId: String) {
        let normalizedProviderId = Self.normalizeProviderId(providerId)
        if let value = value, !value.isEmpty {
            cache[normalizedProviderId] = value
        } else {
            cache.removeValue(forKey: normalizedProviderId)
        }
        save()
        // Keychain first, mirror teardown second (see `pruneLegacyMirrors`).
        syncToKeychain(providerId: normalizedProviderId, value: value)
        retireSharedSettingsMirror(providerId: normalizedProviderId, clearedKey: value == nil || value?.isEmpty == true)
    }

    /// Write-through to the shared Keychain group. This is the only path
    /// TalkieAgent reads credentials from.
    private func syncToKeychain(providerId: String, value: String?) {
        let account = TalkieCredentialAccount.apiKey(providerID: providerId)
        if let value = value, !value.isEmpty {
            if keychain.write(value, account: account) {
                logger.debug("Wrote \(providerId) API key to the shared keychain group")
            }
        } else {
            keychain.delete(account: account)
            logger.debug("Removed \(providerId) API key from the shared keychain group")
        }
    }

    /// TLK-039 B9: nothing writes a credential into `TalkieSharedSettings` any
    /// more. This only ever *removes*.
    ///
    /// - When the key was cleared there is no credential left to strand, so the
    ///   mirror entry goes unconditionally.
    /// - When a key was just stored, the entry is removed only after the shared
    ///   Keychain item is confirmed readable through the ungrouped query
    ///   TalkieAgent uses. If that check fails the plaintext entry survives and
    ///   the Agent keeps resolving through its transitional fallback.
    private func retireSharedSettingsMirror(providerId: String, clearedKey: Bool) {
        let normalizedProviderId = Self.normalizeProviderId(providerId)
        guard !normalizedProviderId.isEmpty else { return }

        if clearedKey {
            TalkieProviderCredentials.removeLegacyMirror(providerID: normalizedProviderId)
            logger.debug("Removed \(normalizedProviderId) API key mirror from shared settings")
            return
        }

        let outcome = TalkieProviderCredentials.pruneLegacyMirror(providerID: normalizedProviderId)
        logger.debug("Mirror prune for \(normalizedProviderId): \(outcome.rawValue)")
    }

    /// Check if a provider has a key configured
    func hasKey(for provider: Provider) -> Bool {
        hasKey(forProviderId: provider.rawValue)
    }

    func hasKey(forProviderId providerId: String) -> Bool {
        guard let key = get(providerId: providerId) else { return false }
        return !key.isEmpty
    }

    /// Get all configured providers
    var configuredProviders: [Provider] {
        Provider.allCases.filter { hasKey(for: $0) }
    }

    var configuredProviderIDs: [String] {
        cache.keys
            .map(Self.normalizeProviderId)
            .filter { !$0.isEmpty && hasKey(forProviderId: $0) }
            .sorted()
    }

    func providerSlots(includePresets: Bool = true, additionalProviderIDs: [String] = []) -> [ProviderSlot] {
        var seen = Set<String>()
        var slots: [ProviderSlot] = []

        func appendSlot(for providerId: String) {
            let normalizedProviderId = Self.normalizeProviderId(providerId)
            guard !normalizedProviderId.isEmpty, seen.insert(normalizedProviderId).inserted else { return }
            slots.append(Self.providerSlot(forProviderId: normalizedProviderId))
        }

        if includePresets {
            Provider.allCases.forEach { appendSlot(for: $0.rawValue) }
        }

        configuredProviderIDs.forEach(appendSlot)
        additionalProviderIDs.forEach(appendSlot)
        return slots
    }

    static func providerSlot(forProviderId providerId: String) -> ProviderSlot {
        let normalizedProviderId = normalizeProviderId(providerId)
        if let provider = Provider(rawValue: normalizedProviderId) {
            return provider.slot
        }

        return ProviderSlot(
            id: normalizedProviderId,
            displayName: normalizedProviderId
                .split(separator: "_")
                .map { $0.capitalized }
                .joined(separator: " "),
            icon: "key",
            placeholder: "API key",
            helpURL: nil
        )
    }

    static func normalizeProviderId(_ providerId: String) -> String {
        let trimmed = providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalized = String(trimmed.map { character in
            character.isLetter || character.isNumber ? character : "_"
        })
            .split(separator: "_")
            .joined(separator: "_")

        switch normalized {
        case "google", "google_gemini":
            return Provider.gemini.rawValue
        case "eleven_labs", "eleven_labs_io":
            return Provider.elevenLabs.rawValue
        default:
            return normalized
        }
    }

    /// Delete all stored keys
    func deleteAll() {
        for providerId in cache.keys {
            syncToKeychain(providerId: providerId, value: nil)
            retireSharedSettingsMirror(providerId: providerId, clearedKey: true)
        }
        // Sweep any mirror entry left by an older build for a provider that is
        // no longer in the cache.
        for providerId in TalkieProviderCredentials.mirroredProviderIDs {
            TalkieProviderCredentials.removeLegacyMirror(providerID: providerId)
        }
        cache.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
        logger.info("All API keys deleted")
    }

    // MARK: - Migration from Keychain

    /// Migrate keys from KeychainManager to this store
    func migrateFromKeychain() {
        let keychain = KeychainManager.shared

        var migrated = 0

        // Migrate each key if not already in new store
        if !hasKey(for: .openai), let key = keychain.retrieve(for: .openaiApiKey), !key.isEmpty {
            set(key, for: .openai)
            keychain.delete(.openaiApiKey)
            migrated += 1
        }

        if !hasKey(for: .anthropic), let key = keychain.retrieve(for: .anthropicApiKey), !key.isEmpty {
            set(key, for: .anthropic)
            keychain.delete(.anthropicApiKey)
            migrated += 1
        }

        if !hasKey(for: .gemini), let key = keychain.retrieve(for: .geminiApiKey), !key.isEmpty {
            set(key, for: .gemini)
            keychain.delete(.geminiApiKey)
            migrated += 1
        }

        if !hasKey(for: .groq), let key = keychain.retrieve(for: .groqApiKey), !key.isEmpty {
            set(key, for: .groq)
            keychain.delete(.groqApiKey)
            migrated += 1
        }

        if migrated > 0 {
            logger.info("Migrated \(migrated) API keys from Keychain")
        }
    }

    // MARK: - Encryption

    private static func deriveKey() -> SymmetricKey {
        // Derive key from machine UUID + bundle ID
        // This isn't Fort Knox security, but it's good enough for API keys
        var seed = "to.talkie.app.apikeys"

        // Add hardware UUID if available
        if let uuid = getHardwareUUID() {
            seed += ".\(uuid)"
        }

        // Hash to get consistent 256-bit key
        let hash = SHA256.hash(data: Data(seed.utf8))
        return SymmetricKey(data: hash)
    }

    private static func getHardwareUUID() -> String? {
        let platformExpert = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("IOPlatformExpertDevice")
        )

        guard platformExpert != 0 else { return nil }
        defer { IOObjectRelease(platformExpert) }

        guard let uuid = IORegistryEntryCreateCFProperty(
            platformExpert,
            kIOPlatformUUIDKey as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? String else {
            return nil
        }

        return uuid
    }

    // MARK: - Persistence

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            logger.debug("No existing API keys file")
            return
        }

        do {
            let encryptedData = try Data(contentsOf: fileURL)
            let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
            let decryptedData = try AES.GCM.open(sealedBox, using: encryptionKey)

            if let decoded = try? JSONDecoder().decode([String: String].self, from: decryptedData) {
                cache = decoded
                logger.debug("Loaded \(decoded.count) API keys")
            }
        } catch {
            logger.error("Failed to load API keys: \(error.localizedDescription)")
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(cache)
            let sealedBox = try AES.GCM.seal(data, using: encryptionKey)

            guard let combined = sealedBox.combined else {
                logger.error("Failed to get combined sealed box")
                return
            }

            try combined.write(to: fileURL, options: [.atomic, .completeFileProtection])
            logger.debug("Saved \(self.cache.count) API keys")
        } catch {
            logger.error("Failed to save API keys: \(error.localizedDescription)")
        }
    }
}
