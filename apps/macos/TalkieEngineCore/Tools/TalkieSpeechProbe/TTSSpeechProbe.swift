import AVFoundation
import Foundation
import TalkieKit

/// Real Vox daemon/provider interoperability, restricted to the opt-in local
/// vendor harness. Provider keys are supplied in memory, never CLI arguments.
@MainActor
struct TTSSpeechProbe {
    static func run() async throws -> [String: Any] {
        let env = ProcessInfo.processInfo.environment
        guard env["TALKIE_VOX_TTS_FIXTURE"] == "1",
              let expectedPID = env["TALKIE_TTS_FIXTURE_DAEMON_PID"].flatMap(Int.init),
              let base = env["ELEVENLABS_BASE_URL"].flatMap(URL.init(string:)),
              base.scheme == "http", base.host == "127.0.0.1",
              let openAIBase = env["OPENAI_BASE_URL"].flatMap(URL.init(string:)),
              openAIBase.scheme == "http", openAIBase.host == base.host, openAIBase.port == base.port,
              let first = env["TALKIE_TTS_FIXTURE_KEY_A"],
              let second = env["TALKIE_TTS_FIXTURE_KEY_B"],
              let invalid = env["TALKIE_TTS_FIXTURE_KEY_INVALID"] else {
            throw ProbeError.message("TTS verification requires the isolated local vendor harness.")
        }
        let client = VoxSpeechClient(clientId: "talkie-tts-verification")
        let health = try JSONSerialization.jsonObject(with: await client.request("health")) as? [String: Any]
        guard health?["pid"] as? Int == expectedPID, health?["port"] as? Int == 0 else {
            throw ProbeError.message("Refusing TTS verification against an unexpected daemon.")
        }
        let secrets = [first, second, invalid]
        let text = "Talkie synthetic TTS fixture."
        var report: [String: Any] = ["daemonPID": expectedPID, "paidVendorCalls": false]
        for (account, key) in [("a", first), ("b", second)] {
            let credentials = ["ELEVENLABS_API_KEY": key]
            let voices = try await client.voices(modelId: "eleven_flash_v2_5", credentials: credentials)
            guard voices.contains(where: { $0.id == "fixture-\(account)" && $0.available == true }) else {
                throw ProbeError.message("Selected-account voice discovery did not match the local fixture.")
            }
            let audio = try await client.synthesize(text: text, modelId: "eleven_flash_v2_5", voiceId: "fixture-\(account)", speed: 1.05, credentials: credentials)
            report["elevenLabsAccount\(account.uppercased())"] = try audioSummary(audio)
            let openAI = try await client.synthesize(text: text, modelId: "gpt-4o-mini-tts", voiceId: "alloy", credentials: ["OPENAI_API_KEY": key])
            report["openAIAccount\(account.uppercased())"] = try audioSummary(openAI)
        }
        report["invalidOpenAIKeyRejected"] = try await rejection(secrets: secrets, text: text) {
            _ = try await client.synthesize(text: text, modelId: "gpt-4o-mini-tts", voiceId: "alloy", credentials: ["OPENAI_API_KEY": invalid])
        }
        report["invalidElevenKeyRejected"] = try await rejection(secrets: secrets, text: text) {
            _ = try await client.synthesize(text: text, modelId: "eleven_flash_v2_5", voiceId: "fixture-a", credentials: ["ELEVENLABS_API_KEY": invalid])
        }
        report["invalidVoiceKeyRejected"] = try await rejection(secrets: secrets, text: text) {
            _ = try await client.voices(modelId: "eleven_flash_v2_5", credentials: ["ELEVENLABS_API_KEY": invalid])
        }
        report["keylessElevenRejectedAfterLoans"] = try await rejection(secrets: secrets, text: text) {
            _ = try await client.synthesize(text: text, modelId: "eleven_flash_v2_5", voiceId: "fixture-a")
        }
        let unconfiguredVoices = try await client.voices(modelId: "eleven_flash_v2_5")
        guard !unconfiguredVoices.isEmpty, unconfiguredVoices.allSatisfy({ $0.available == false }) else {
            throw ProbeError.message("Borrowed account leaked into later keyless voice inventory.")
        }
        report["keylessVoicesRemainUnavailable"] = true
        let nativeVoices = try await client.voices(modelId: "avspeech:system")
        guard !nativeVoices.isEmpty else { throw ProbeError.message("Vox system voice inventory was empty.") }
        report["nativeVoiceCount"] = nativeVoices.count
        report["nativeSystem"] = try audioSummary(await client.synthesize(text: text, modelId: "avspeech:system"))

        let delayedText = "Talkie synthetic delayed TTS fixture."
        for (provider, model, voice, credentialName) in [
            ("elevenlabs", "eleven_flash_v2_5", "fixture-a", "ELEVENLABS_API_KEY"),
            ("openai", "gpt-4o-mini-tts", "alloy", "OPENAI_API_KEY")
        ] {
            let pending = Task { try await client.synthesize(text: delayedText, modelId: model, voiceId: voice, credentials: [credentialName: first]) }
            let surviving = Task { try await client.synthesize(text: "Talkie synthetic surviving TTS fixture.", modelId: model, voiceId: provider == "elevenlabs" ? "fixture-b" : voice, credentials: [credentialName: second]) }
            defer { pending.cancel(); surviving.cancel() }
            guard var stateComponents = URLComponents(url: base.appending(path: "__fixture/state"), resolvingAgainstBaseURL: false) else {
                pending.cancel(); throw ProbeError.message("Invalid fixture state URL.")
            }
            stateComponents.queryItems = [URLQueryItem(name: "provider", value: provider)]
            guard let stateURL = stateComponents.url else { pending.cancel(); throw ProbeError.message("Invalid fixture provider URL.") }
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            var started = false
            do {
                while ContinuousClock.now < deadline {
                    let (data, _) = try await URLSession.shared.data(from: stateURL)
                    let state = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    if state?["delayedStarted"] as? Bool == true, state?["survivorStarted"] as? Bool == true { started = true; break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard started else { throw ProbeError.message("Delayed provider request did not start in the local fixture.") }
                let began = ContinuousClock.now
                pending.cancel()
                var cancelled = false
                do { _ = try await pending.value } catch {
                    try redacted(error, secrets: secrets, text: delayedText)
                    cancelled = true
                }
                let latency = began.duration(to: .now)
                guard cancelled, latency < .seconds(1) else { throw ProbeError.message("Client TTS cancellation was not bounded.") }
                report[provider == "elevenlabs" ? "clientCancellationMs" : "openAICancellationMs"] = Double(latency.components.seconds) * 1000 + Double(latency.components.attoseconds) / 1e15
                // B was already in flight when A cancelled. Its successful
                // result proves cancellation did not kill a shared provider.
                report[provider + "ConcurrentSurvivor"] = try audioSummary(await surviving.value)
            } catch { pending.cancel(); throw error }
        }
        return report
    }

    private static func rejection(secrets: [String], text: String, operation: () async throws -> Void) async throws -> Bool {
        var rejected = false
        do { try await operation() } catch { try redacted(error, secrets: secrets, text: text); rejected = true }
        guard rejected else { throw ProbeError.message("A missing/invalid provider credential unexpectedly succeeded.") }
        return true
    }
    private static func redacted(_ error: any Error, secrets: [String], text: String) throws {
        guard !secrets.contains(where: { error.localizedDescription.contains($0) }), !error.localizedDescription.contains(text) else {
            throw ProbeError.message("Vox reflected private fixture request data in an error.")
        }
    }
    private static func audioSummary(_ data: Data) throws -> [String: Any] {
        guard data.count >= 44, data.prefix(4) == Data("RIFF".utf8), data.subdata(in: 8..<12) == Data("WAVE".utf8) else {
            throw ProbeError.message("Vox did not return a WAV payload.")
        }
        let player = try AVAudioPlayer(data: data)
        guard player.duration > 0 else { throw ProbeError.message("Vox returned empty audio.") }
        // Inspect only. Never play sound during this verification.
        return ["bytes": data.count, "durationSeconds": player.duration, "channels": player.numberOfChannels, "validWAV": true]
    }
}
