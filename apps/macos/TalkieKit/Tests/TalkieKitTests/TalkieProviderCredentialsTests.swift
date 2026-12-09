import Foundation
import Testing
@testable import TalkieKit

/// TLK-039 review finding B9: the credential boundary around the plaintext
/// `TalkieSharedSettings` mirror.
///
/// Two things are proved here without touching the real Keychain:
///   1. resolution order — the shared Keychain wins, the plaintext mirror is
///      only ever a fallback, and using it is reported as such;
///   2. teardown order — a mirrored value is removed only when the Keychain can
///      reproduce it, so the transition can never strand TalkieAgent.
@Suite("Provider credential boundary")
struct TalkieProviderCredentialsTests {

    // MARK: Mirror key naming

    @Test("mirror key matches the shipped AgentSettingsKey values")
    func mirrorKeyMatchesShippedKeys() {
        // These are the exact strings older builds wrote into the plaintext
        // suite. If the derivation drifts, the cleanup silently misses entries.
        #expect(TalkieProviderCredentials.legacyMirrorKey(providerID: "openai")
            == AgentSettingsKey.openaiApiKey)
        #expect(TalkieProviderCredentials.legacyMirrorKey(providerID: "anthropic")
            == AgentSettingsKey.anthropicApiKey)
        #expect(TalkieProviderCredentials.legacyMirrorKey(providerID: "gemini")
            == AgentSettingsKey.geminiApiKey)
        #expect(TalkieProviderCredentials.legacyMirrorKey(providerID: "groq")
            == AgentSettingsKey.groqApiKey)
        #expect(TalkieProviderCredentials.legacyMirrorKey(providerID: "minimax")
            == AgentSettingsKey.minimaxApiKey)
        #expect(TalkieProviderCredentials.legacyMirrorKey(providerID: "elevenlabs")
            == AgentSettingsKey.elevenLabsApiKey)
    }

    @Test("every provider that ever mirrored is in the cleanup sweep")
    func cleanupSweepCoversEveryMirroredProvider() {
        let sweep = Set(TalkieProviderCredentials.mirroredProviderIDs)
        #expect(sweep == ["openai", "anthropic", "gemini", "groq", "minimax", "elevenlabs"])
        // Deepgram (the meeting annotation second provider) was never mirrored
        // and must never be added.
        #expect(!sweep.contains("deepgram"))
    }

    // MARK: Resolution order

    @Test("the shared keychain wins over the plaintext mirror")
    func keychainWinsOverMirror() {
        let resolution = TalkieProviderCredentials.resolve(
            keychainValue: "from-keychain",
            mirrorValue: "from-mirror"
        )
        #expect(resolution.value == "from-keychain")
        #expect(resolution.source == .sharedKeychain)
        #expect(resolution.usedPlaintextMirror == false)
    }

    @Test("the mirror is used only when the keychain has nothing")
    func mirrorIsFallbackOnly() {
        let resolution = TalkieProviderCredentials.resolve(
            keychainValue: nil,
            mirrorValue: "from-mirror"
        )
        #expect(resolution.value == "from-mirror")
        #expect(resolution.usedPlaintextMirror)
    }

    @Test("blank values in either store count as absent")
    func blankValuesAreAbsent() {
        // An empty keychain item must not shadow a real mirrored key, and a
        // whitespace-only mirror must not look like a configured credential.
        #expect(TalkieProviderCredentials.resolve(
            keychainValue: "   ", mirrorValue: "real"
        ).value == "real")
        #expect(TalkieProviderCredentials.resolve(
            keychainValue: nil, mirrorValue: "\n "
        ) == .none)
        #expect(TalkieProviderCredentials.resolve(
            keychainValue: nil, mirrorValue: nil
        ).source == nil)
    }

    // MARK: Teardown order

    @Test("a mirrored value survives when the keychain cannot reproduce it")
    func mirrorSurvivesUnverifiedKeychain() {
        // This is the case that would strand TalkieAgent: plaintext deleted,
        // keychain unreadable, no credential anywhere.
        #expect(TalkieProviderCredentials.pruneDecision(
            mirrorValue: "key", keychainValue: nil
        ) == .keptKeychainUnverified)

        // Disagreeing values mean the write-through did not land this key.
        #expect(TalkieProviderCredentials.pruneDecision(
            mirrorValue: "key", keychainValue: "different-key"
        ) == .keptKeychainUnverified)

        #expect(TalkieProviderCredentials.pruneDecision(
            mirrorValue: "key", keychainValue: "   "
        ) == .keptKeychainUnverified)
    }

    @Test("a mirrored value is removed once the keychain reproduces it")
    func mirrorPrunedAfterVerifiedKeychain() {
        #expect(TalkieProviderCredentials.pruneDecision(
            mirrorValue: "key", keychainValue: "key"
        ) == .pruned)
    }

    @Test("a clean machine reports nothing to prune")
    func cleanMachineIsIdempotent() {
        #expect(TalkieProviderCredentials.pruneDecision(
            mirrorValue: nil, keychainValue: "key"
        ) == .noMirror)
        #expect(TalkieProviderCredentials.pruneDecision(
            mirrorValue: "", keychainValue: nil
        ) == .noMirror)
    }

    // MARK: End-to-end over a throwaway defaults suite

    @Test("prune leaves the mirror alone when no keychain item exists")
    func pruneOverRealDefaultsKeepsUnbackedMirror() throws {
        let suiteName = "to.talkie.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let providerID = "elevenlabs"
        defaults.set("plaintext-key", forKey: "elevenlabs_api_key")

        // A keychain scoped to a random service holds nothing for this account,
        // which is the "write-through has not landed" state.
        let keychain = TalkieSharedKeychain(
            service: "to.talkie.tests.\(UUID().uuidString)",
            legacyReadServices: [],
            accessGroup: nil
        )

        let outcome = TalkieProviderCredentials.pruneLegacyMirror(
            providerID: providerID, settings: defaults, keychain: keychain
        )
        #expect(outcome == .keptKeychainUnverified)
        #expect(defaults.string(forKey: "elevenlabs_api_key") == "plaintext-key")
    }

    @Test("the delete path removes the mirror unconditionally")
    func removeLegacyMirrorIsUnconditional() throws {
        let suiteName = "to.talkie.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("plaintext-key", forKey: "openai_api_key")
        TalkieProviderCredentials.removeLegacyMirror(providerID: "openai", settings: defaults)
        #expect(defaults.string(forKey: "openai_api_key") == nil)
    }

    // MARK: Meeting annotation boundary

    /// B9 requires that the meeting annotation path never reaches for key
    /// material in the plaintext suite. It is structural, not conventional:
    /// `AnnotationProviderFactory.makeConfigured` takes the settings suite for
    /// the *provider choice* only and receives the credential through an
    /// injected closure, so a suite with a mirrored key in it cannot supply one.
    @Test("meeting annotation never reads key material from shared settings")
    func meetingAnnotationIgnoresMirroredKeys() throws {
        let suiteName = "to.talkie.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Every plaintext mirror key populated, including the annotation
        // providers'. None of it may become a credential.
        for providerID in TalkieProviderCredentials.mirroredProviderIDs + ["deepgram"] {
            defaults.set(
                "mirrored-\(providerID)",
                forKey: TalkieProviderCredentials.legacyMirrorKey(providerID: providerID)
            )
        }
        MeetingAnnotationSettings.setProviderKind(.elevenlabs, settings: defaults)

        // The settings suite is consulted for the provider kind...
        #expect(MeetingAnnotationSettings.providerKind(settings: defaults) == .elevenlabs)

        // ...but with no resolver key the factory refuses, rather than falling
        // back to the mirrored value sitting in the same suite.
        #expect(throws: AnnotationProviderFactory.FactoryError.missingAPIKey(.elevenlabs)) {
            _ = try AnnotationProviderFactory.makeConfigured(settings: defaults) { _ in nil }
        }

        MeetingAnnotationSettings.setProviderKind(.deepgram, settings: defaults)
        #expect(throws: AnnotationProviderFactory.FactoryError.missingAPIKey(.deepgram)) {
            _ = try AnnotationProviderFactory.makeConfigured(settings: defaults) { _ in "" }
        }

        // The credential can only arrive through the injected resolver, which
        // the app backs with `APIKeyStore` (encrypted file + shared Keychain).
        let provider = try AnnotationProviderFactory.makeConfigured(settings: defaults) { kind in
            #expect(kind == .deepgram)
            return "from-api-key-store"
        }
        #expect(provider.id == AnnotationProviderKind.deepgram.runProviderID)
    }
}
