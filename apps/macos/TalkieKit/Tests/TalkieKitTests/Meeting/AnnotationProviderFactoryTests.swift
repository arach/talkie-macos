import Foundation
import Testing
@testable import TalkieKit

@Suite("Meeting annotation — provider selection")
struct AnnotationProviderFactoryTests {

    /// Isolated defaults so the suite never reads or writes the real shared suite.
    private func makeDefaults() throws -> UserDefaults {
        let name = "to.talkie.tests.annotation.\(UUID().uuidString)"
        return try #require(UserDefaults(suiteName: name))
    }

    @Test("defaults to ElevenLabs when the setting is absent")
    func defaultsToElevenLabs() throws {
        let defaults = try makeDefaults()
        #expect(MeetingAnnotationSettings.providerKind(settings: defaults) == .elevenlabs)
        #expect(AnnotationProviderKind.default == .elevenlabs)
    }

    @Test("parses provider names tolerantly and falls back to the default")
    func parsesProviderNames() {
        #expect(AnnotationProviderKind.parse("elevenlabs") == .elevenlabs)
        #expect(AnnotationProviderKind.parse("ElevenLabs") == .elevenlabs)
        #expect(AnnotationProviderKind.parse("scribe_v2") == .elevenlabs)
        #expect(AnnotationProviderKind.parse("deepgram") == .deepgram)
        #expect(AnnotationProviderKind.parse("  Deepgram  ") == .deepgram)
        #expect(AnnotationProviderKind.parse("nova-3") == .deepgram)
        #expect(AnnotationProviderKind.parse("assemblyai") == .elevenlabs)
        #expect(AnnotationProviderKind.parse(nil) == .elevenlabs)
        #expect(AnnotationProviderKind.parse("") == .elevenlabs)
    }

    @Test("round-trips the provider setting through the shared key")
    func roundTripsSetting() throws {
        let defaults = try makeDefaults()
        MeetingAnnotationSettings.setProviderKind(.deepgram, settings: defaults)

        #expect(defaults.string(forKey: AgentSettingsKey.meetingAnnotationProvider) == "deepgram")
        #expect(AgentSettingsKey.meetingAnnotationProvider == "meeting.annotation.provider")
        #expect(MeetingAnnotationSettings.providerKind(settings: defaults) == .deepgram)
    }

    @Test("diarizeMic defaults to false and round-trips")
    func diarizeMicSetting() throws {
        let defaults = try makeDefaults()
        #expect(AgentSettingsKey.meetingAnnotationDiarizeMic == "meeting.annotation.diarizeMic")
        #expect(MeetingAnnotationSettings.diarizeMic(settings: defaults) == false)

        MeetingAnnotationSettings.setDiarizeMic(true, settings: defaults)
        #expect(MeetingAnnotationSettings.diarizeMic(settings: defaults))

        MeetingAnnotationSettings.setDiarizeMic(false, settings: defaults)
        #expect(MeetingAnnotationSettings.diarizeMic(settings: defaults) == false)
    }

    @Test("builds the provider instance matching the kind")
    func buildsMatchingProvider() {
        let eleven = AnnotationProviderFactory.make(kind: .elevenlabs, apiKey: "k")
        #expect(eleven.id == "elevenlabs.scribe_v2")
        #expect(eleven is VoxAnnotationProvider)

        let deepgram = AnnotationProviderFactory.make(kind: .deepgram, apiKey: "k")
        #expect(deepgram.id == "deepgram.nova_3")
        #expect(deepgram is VoxAnnotationProvider)

        // Kind metadata stays in step with the concrete providers.
        for kind in AnnotationProviderKind.allCases {
            let provider = AnnotationProviderFactory.make(kind: kind, apiKey: "k")
            #expect(kind.runProviderID == provider.id)
            #expect(kind.costPerAudioHourUSD == provider.capabilities.costPerAudioHourUSD)
        }
    }

    @Test("makeConfigured resolves the selected kind's credential")
    func makeConfiguredUsesSelectedKind() throws {
        let defaults = try makeDefaults()
        MeetingAnnotationSettings.setProviderKind(.deepgram, settings: defaults)

        var asked: [String] = []
        let provider = try AnnotationProviderFactory.makeConfigured(settings: defaults) { kind in
            asked.append(kind.apiKeyProviderID)
            return "deepgram-key"
        }

        #expect(asked == ["deepgram"])
        #expect(provider.id == "deepgram.nova_3")
    }

    @Test("makeConfigured throws when the selected provider has no key")
    func makeConfiguredThrowsWithoutKey() throws {
        let defaults = try makeDefaults()
        MeetingAnnotationSettings.setProviderKind(.deepgram, settings: defaults)

        #expect(throws: AnnotationProviderFactory.FactoryError.missingAPIKey(.deepgram)) {
            _ = try AnnotationProviderFactory.makeConfigured(settings: defaults) { _ in nil }
        }
        #expect(throws: AnnotationProviderFactory.FactoryError.missingAPIKey(.deepgram)) {
            _ = try AnnotationProviderFactory.makeConfigured(settings: defaults) { _ in "" }
        }
    }
}
