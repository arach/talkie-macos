// TLK-039 review finding B9: close the credential boundary around the plaintext
// `TalkieSharedSettings` mirror.
//
// Lane F put the destination in place (`TalkieSharedKeychain` +
// `TalkieCredentials`). This file is the transition layer that lets every
// process stop *depending* on the mirror without a flag-day cutover:
//
//   read  →  shared Keychain first, plaintext mirror second (warned)
//   write →  shared Keychain only; the mirror is never written again
//   prune →  a mirrored value is deleted only once the shared Keychain item
//            for that provider is confirmed readable and byte-identical
//
// Ordering matters, and it is the whole safety argument:
//
//   1. Talkie writes the credential through to the shared Keychain
//      (`APIKeyStore.syncToKeychain`). This is a write-through, not a move —
//      the encrypted `.apikeys` file stays the app's local cache.
//   2. Talkie re-reads that Keychain item through the *ungrouped* query, which
//      is exactly the query TalkieAgent uses today (neither binary carries the
//      `keychain-access-groups` entitlement yet). Confirming the value round
//      trips proves the Agent has something to read.
//   3. Only then does Talkie remove the plaintext mirror entry.
//
// So the mirror outlives the Keychain item, never the other way round. If step
// 2 fails for any reason — no entitlement, denied ACL, failed write — the
// mirror is left in place and the Agent's fallback keeps dictation and TTS
// working. A machine converges to "no plaintext keys" on the first launch where
// the Keychain round trip succeeds.

import Foundation
import Security

private let log = Log(.system)

// MARK: - Resolution

/// Which store produced a provider credential.
public enum TalkieCredentialSource: String, Sendable, Equatable {
    /// The shared Keychain item (grouped or ungrouped). The supported path.
    case sharedKeychain
    /// The legacy plaintext `TalkieSharedSettings` mirror. Transitional only.
    case plaintextMirror
}

/// A resolved credential plus where it came from.
public struct TalkieCredentialResolution: Sendable, Equatable {
    public let value: String?
    public let source: TalkieCredentialSource?

    public init(value: String?, source: TalkieCredentialSource?) {
        self.value = value
        self.source = source
    }

    /// True when the plaintext mirror is what produced the key — the condition
    /// this whole file exists to drive to zero.
    public var usedPlaintextMirror: Bool { source == .plaintextMirror }

    public static let none = TalkieCredentialResolution(value: nil, source: nil)
}

/// What a mirror-prune pass did for one provider.
public enum TalkieMirrorPruneOutcome: String, Sendable, Equatable {
    /// Nothing mirrored for this provider — already clean.
    case noMirror
    /// The plaintext entry was removed; the Keychain item covers it.
    case pruned
    /// A mirrored value exists but the shared Keychain item is not readable (or
    /// disagrees), so the entry stays and the Agent fallback keeps working.
    case keptKeychainUnverified
}

// MARK: - Provider credentials

/// Keychain-first provider credential access for every Talkie process.
///
/// `TalkieCredentials.apiKey(providerID:)` (Lane F) is the Keychain-only read.
/// This type wraps it with the transitional plaintext fallback so call sites
/// that used to read `TalkieSharedSettings` directly can switch over in one
/// step and still resolve keys written by an older build.
public enum TalkieProviderCredentials {

    // MARK: Mirror key naming

    /// The legacy plaintext mirror key for a provider id.
    ///
    /// The mirror keys in `AgentSettingsKey` all follow `<providerID>_api_key`
    /// (`openai_api_key`, `elevenlabs_api_key`, …), which is the same shape as
    /// the Keychain account name. Derive rather than switch so a provider added
    /// to `APIKeyStore` cannot silently miss the prune pass.
    public static func legacyMirrorKey(providerID: String) -> String {
        TalkieCredentialAccount.apiKey(providerID: providerID)
    }

    /// Providers that ever had a plaintext mirror written for them. Used by the
    /// one-time cleanup so it can sweep entries whose key is no longer in any
    /// live code path.
    public static let mirroredProviderIDs: [String] = [
        "openai", "anthropic", "gemini", "groq", "minimax", "elevenlabs"
    ]

    // MARK: Pure resolution (unit tested)

    /// Keychain wins; the mirror is the fallback. Empty and whitespace-only
    /// values count as absent so a blanked-out setting does not shadow a real
    /// credential in the other store.
    public static func resolve(
        keychainValue: String?,
        mirrorValue: String?
    ) -> TalkieCredentialResolution {
        if let keychainValue = normalized(keychainValue) {
            return TalkieCredentialResolution(value: keychainValue, source: .sharedKeychain)
        }
        if let mirrorValue = normalized(mirrorValue) {
            return TalkieCredentialResolution(value: mirrorValue, source: .plaintextMirror)
        }
        return .none
    }

    /// The prune decision, separated from Keychain and defaults I/O so the
    /// ordering rule is testable: never remove plaintext the Keychain cannot
    /// reproduce.
    public static func pruneDecision(
        mirrorValue: String?,
        keychainValue: String?
    ) -> TalkieMirrorPruneOutcome {
        guard let mirrorValue = normalized(mirrorValue) else { return .noMirror }
        guard let keychainValue = normalized(keychainValue),
              keychainValue == mirrorValue else {
            return .keptKeychainUnverified
        }
        return .pruned
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    // MARK: Production read

    /// Shared Keychain first, plaintext mirror second.
    ///
    /// Call this instead of `TalkieSharedSettings.string(forKey: …ApiKey)`. The
    /// fallback is transitional: it logs a warning (once per provider per
    /// process) so any machine still leaning on the mirror shows up in the log
    /// rather than staying invisible.
    public static func apiKey(
        providerID: String,
        settings: UserDefaults = TalkieSharedSettings
    ) -> String? {
        let resolution = resolution(providerID: providerID, settings: settings)
        if resolution.usedPlaintextMirror {
            warnOnceAboutMirror(providerID: providerID)
        }
        return resolution.value
    }

    /// Same lookup as `apiKey(providerID:settings:)` but without the warning, for
    /// callers that want the provenance.
    public static func resolution(
        providerID: String,
        settings: UserDefaults = TalkieSharedSettings
    ) -> TalkieCredentialResolution {
        // Debug "no harness, no key": every provider key reads as absent.
        if IntelligenceOverride.noHarnessNoKey { return .none }
        return resolve(
            keychainValue: TalkieCredentials.apiKey(providerID: providerID),
            mirrorValue: settings.string(forKey: legacyMirrorKey(providerID: providerID))
        )
    }

    public static func hasAPIKey(
        providerID: String,
        settings: UserDefaults = TalkieSharedSettings
    ) -> Bool {
        apiKey(providerID: providerID, settings: settings) != nil
    }

    // MARK: Mirror teardown

    /// The value TalkieAgent would find in the shared Keychain today.
    ///
    /// Deliberately the *ungrouped* item under the shared service only:
    ///   - ungrouped, because neither binary has the `keychain-access-groups`
    ///     entitlement yet, so this is the query the Agent actually runs;
    ///   - shared service only (not `legacyReadServices`), because the legacy
    ///     `to.talkie.app.mac` items are a migration source, not a place the
    ///     Agent should be relied on to reach.
    /// Both restrictions make the check strictly more conservative than the
    /// Agent's own read path, which is the direction that cannot strand it.
    ///
    /// This stays correct after the entitlement flip: `TalkieSharedKeychain`
    /// migrates by copying, not moving, so any credential that was ever
    /// published pre-flip keeps its ungrouped item. A credential first stored
    /// after the flip is grouped-only and has no mirror to prune, because
    /// nothing writes the mirror any more.
    public static func agentVisibleKeychainValue(
        providerID: String,
        keychain: TalkieSharedKeychain = .shared
    ) -> String? {
        let query = TalkieSharedKeychain.readQuery(
            service: keychain.service,
            account: TalkieCredentialAccount.apiKey(providerID: providerID),
            accessGroup: nil
        )
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    /// Remove one provider's plaintext mirror entry, but only once the shared
    /// Keychain item is confirmed readable and identical.
    ///
    /// Call this *after* the Keychain write-through, never before — see the
    /// ordering note at the top of this file.
    @discardableResult
    public static func pruneLegacyMirror(
        providerID: String,
        settings: UserDefaults = TalkieSharedSettings,
        keychain: TalkieSharedKeychain = .shared
    ) -> TalkieMirrorPruneOutcome {
        let mirrorKey = legacyMirrorKey(providerID: providerID)
        let mirrorValue = settings.string(forKey: mirrorKey)
        let outcome = pruneDecision(
            mirrorValue: mirrorValue,
            keychainValue: agentVisibleKeychainValue(providerID: providerID, keychain: keychain)
        )

        switch outcome {
        case .noMirror:
            break
        case .pruned:
            settings.removeObject(forKey: mirrorKey)
            log.info(
                "Removed plaintext API key mirror",
                detail: "provider=\(providerID) (shared keychain item verified)"
            )
        case .keptKeychainUnverified:
            log.warning(
                "Keeping plaintext API key mirror",
                detail: "provider=\(providerID) — shared keychain item is not readable "
                    + "by the ungrouped query TalkieAgent uses, so removing it would "
                    + "strand the Agent"
            )
        }
        return outcome
    }

    /// Force-remove a mirror entry regardless of Keychain state. Only for the
    /// delete paths, where there is no credential left to strand.
    public static func removeLegacyMirror(
        providerID: String,
        settings: UserDefaults = TalkieSharedSettings
    ) {
        settings.removeObject(forKey: legacyMirrorKey(providerID: providerID))
    }

    /// One-time cleanup across every provider that ever mirrored, plus anything
    /// the caller knows about (custom provider ids from `APIKeyStore`).
    @discardableResult
    public static func pruneAllLegacyMirrors(
        additionalProviderIDs: [String] = [],
        settings: UserDefaults = TalkieSharedSettings,
        keychain: TalkieSharedKeychain = .shared
    ) -> [String: TalkieMirrorPruneOutcome] {
        var outcomes: [String: TalkieMirrorPruneOutcome] = [:]
        for providerID in Set(mirroredProviderIDs + additionalProviderIDs).sorted() {
            outcomes[providerID] = pruneLegacyMirror(
                providerID: providerID, settings: settings, keychain: keychain
            )
        }
        let pruned = outcomes.values.filter { $0 == .pruned }.count
        let kept = outcomes.values.filter { $0 == .keptKeychainUnverified }.count
        if pruned > 0 || kept > 0 {
            log.info(
                "Plaintext API key mirror cleanup",
                detail: "pruned=\(pruned) kept=\(kept)"
            )
        }
        return outcomes
    }

    // MARK: Fallback observability

    private static let warnedLock = NSLock()
    private nonisolated(unsafe) static var warnedProviderIDs: Set<String> = []

    /// Once per provider per process: enough to make the mirror's remaining use
    /// visible in the log without flooding hot paths (voice-candidate lookup
    /// runs on every selection readout).
    private static func warnOnceAboutMirror(providerID: String) {
        warnedLock.lock()
        let isNew = warnedProviderIDs.insert(providerID).inserted
        warnedLock.unlock()
        guard isNew else { return }
        log.warning(
            "Provider credential came from the plaintext shared-settings mirror",
            detail: "provider=\(providerID) — the shared keychain item is missing or "
                + "unreadable in this process; run Talkie once to publish it"
        )
    }
}
