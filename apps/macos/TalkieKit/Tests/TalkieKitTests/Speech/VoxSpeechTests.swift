import Darwin
import Foundation
import Testing
@testable import TalkieKit

struct VoxSpeechTests {
    @Test func selectedDefaultMatchesVoxMeasuredUnifiedDecision() {
        #expect(VoxSpeechModelPolicy.defaultModelId == "apple:speech-transcriber")
        #expect(VoxSpeechModelPolicy.resolve(VoxSpeechModelPolicy.defaultModelId) == VoxSpeechModelPolicy.defaultModelId)
    }

    @Test func batchAndStreamingUseTheVoxDecidedDefaults() {
        #expect(VoxSpeechModelPolicy.batchModelId == "parakeet:v3")
        for id in ["parakeet:v3", "parakeet:v2", "whisper:openai_whisper-small", "v3", "vox:default", "nemotron:unified-560ms", "apple:speech-transcriber"] {
            #expect(VoxSpeechModelPolicy.resolveBatch(id) == "parakeet:v3")
        }
        #expect(VoxSpeechModelPolicy.resolveBatch("unsupported") == "unsupported")
    }

    @Test func legacySelectionsUseOneSharedModel() {
        for id in ["parakeet:v3", "parakeet:v2", "whisper:openai_whisper-small", "v3", "vox:default", "nemotron:unified-560ms"] {
            #expect(VoxSpeechModelPolicy.resolve(id) == VoxSpeechModelPolicy.defaultModelId)
        }
        #expect(VoxSpeechModelPolicy.resolve("unsupported") == "unsupported")
        #expect(VoxSpeechModelPolicy.resolve("parakeet:eou-320ms") == "parakeet:eou-320ms")
        #expect(VoxSpeechModelPolicy.resolve("nemotron:en-streaming-560ms") == "nemotron:en-streaming-560ms")
    }

    @Test(arguments: [VoxSpeechModelPolicy.graniteModelId, VoxSpeechModelPolicy.cohereNanoModelId])
    func finalModelSelectionSurvivesSettingsRoundTripAndUsesApplePreview(modelId: String) throws {
        let suiteName = "talkie-final-selection-test-\(UUID().uuidString)"
        let settings = try #require(UserDefaults(suiteName: suiteName))
        defer { settings.removePersistentDomain(forName: suiteName) }
        settings.set(VoxSpeechModelPolicy.resolve(modelId), forKey: AgentSettingsKey.selectedModelId)
        let restoredSettings = try #require(UserDefaults(suiteName: suiteName))
        let restored = try #require(restoredSettings.string(forKey: AgentSettingsKey.selectedModelId))
        let reloaded = VoxSpeechModelPolicy.resolve(restored)

        #expect(reloaded == modelId)
        #expect(VoxSpeechModelPolicy.resolveBatch(reloaded) == reloaded)
        #expect(VoxSpeechModelPolicy.resolveStreaming(reloaded) == VoxSpeechModelPolicy.defaultModelId)
        #expect(VoxSpeechModelPolicy.selectionModelId(reloaded) == reloaded)
    }

    @Test func explicitStreamingAndLegacyRoutesRemainUnchanged() {
        for id in ["parakeet:eou-320ms", "nemotron:en-streaming-560ms"] {
            #expect(VoxSpeechModelPolicy.resolveStreaming(id) == id)
            #expect(VoxSpeechModelPolicy.resolveBatch(id) == VoxSpeechModelPolicy.batchModelId)
        }
        for id in [VoxSpeechModelPolicy.defaultModelId, VoxSpeechModelPolicy.batchModelId, "vox:default", "whisper:openai_whisper-small"] {
            #expect(VoxSpeechModelPolicy.resolveStreaming(id) == VoxSpeechModelPolicy.defaultModelId)
            #expect(VoxSpeechModelPolicy.resolveBatch(id) == VoxSpeechModelPolicy.batchModelId)
        }
        #expect(VoxSpeechModelPolicy.resolveStreaming("unsupported") == "unsupported")
    }

    @Test func selectableCatalogShowsFinalModelsWithoutDuplicatingParakeet() {
        #expect(!VoxSpeechModelPolicy.isSelectable(modelId: VoxSpeechModelPolicy.defaultModelId, backend: "apple-speech"))
        #expect(VoxSpeechModelPolicy.isSelectable(modelId: VoxSpeechModelPolicy.cohereNanoModelId, backend: "cohere"))
        #expect(VoxSpeechModelPolicy.isSelectable(modelId: VoxSpeechModelPolicy.graniteModelId, backend: "metal"))
        #expect(VoxSpeechModelPolicy.isSelectable(modelId: "parakeet:eou-320ms", backend: "coreml-streaming"))
        #expect(VoxSpeechModelPolicy.isSelectable(modelId: VoxSpeechModelPolicy.batchModelId, backend: "coreml"))
        #expect(!VoxSpeechModelPolicy.isSelectable(modelId: "unsupported", backend: "metal"))
        #expect(VoxSpeechModelPolicy.selectionModelId(VoxSpeechModelPolicy.defaultModelId) == VoxSpeechModelPolicy.batchModelId)
        #expect(VoxSpeechModelPolicy.selectionModelId(VoxSpeechModelPolicy.batchModelId) == VoxSpeechModelPolicy.batchModelId)
        #expect(VoxSpeechModelPolicy.selectionModelId("parakeet:eou-320ms") == "parakeet:eou-320ms")
    }

    @Test func transcriptUpdatesDoNotInventAcousticActivity() throws {
        var reducer = VoxStreamingEventReducer()
        let arrival = try reducer.consume(text: "synthetic delayed text", endOfUtterance: false)
        #expect(arrival.map(\.type) == ["transcript"])
        let endpoint = try reducer.consume(text: "synthetic delayed text", endOfUtterance: true)
        #expect(endpoint.allSatisfy { $0.type == "transcript" })
    }

    @Test func cumulativeUpdatesDoNotDuplicateConfirmedText() throws {
        var reducer = VoxStreamingEventReducer()
        let first = try reducer.consume(text: "hello", endOfUtterance: false)
        #expect(first.map(\.type) == ["transcript"])
        #expect(first.last?.text == "hello")
        #expect(first.last?.isFinal == false)
        #expect(try reducer.consume(text: "hello", endOfUtterance: false).isEmpty)
        let endpoint = try reducer.consume(text: "hello there", endOfUtterance: true)
        #expect(endpoint.map(\.type) == ["transcript"])
        #expect(endpoint.first?.text == "hello there")
        #expect(endpoint.first?.isFinal == true)
        let next = try reducer.consume(text: "hello there next sentence", endOfUtterance: true)
        #expect(next.first(where: { $0.type == "transcript" })?.text == "next sentence")
        #expect(try reducer.consume(text: "hello there next sentence", endOfUtterance: true).isEmpty)
        #expect(throws: (any Error).self) { try reducer.consume(text: "rewritten prefix", endOfUtterance: false) }
    }

    @Test func silenceDoesNotInventSpeech() throws {
        var reducer = VoxStreamingEventReducer()
        #expect(try reducer.consume(text: "", endOfUtterance: false).isEmpty)
        #expect(try reducer.consume(text: "", endOfUtterance: true).isEmpty)
    }

    @Test func explicitPrivateHostCapabilityRequiresBothFields() throws {
        let token = String(repeating: "e", count: 40)
        let value = try VoxSpeechClient.discoverEndpoint(environment: ["VOX_SOCKET_PATH": "/synthetic/voice.sock", "VOX_AUTH_TOKEN": token])
        #expect(value.socketPath == "/synthetic/voice.sock")
        #expect(value.token == token)
        #expect(throws: (any Error).self) { try VoxSpeechClient.discoverEndpoint(environment: ["VOX_SOCKET_PATH": "/synthetic/voice.sock"]) }
        #expect(throws: (any Error).self) { try VoxSpeechClient.discoverEndpoint(environment: ["VOX_AUTH_TOKEN": token]) }
    }

    @Test func rejectsPublicAndSymlinkCapabilities() throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "runtime.json")
        let token = String(repeating: "s", count: 40)
        let data = try JSONEncoder().encode(["socketPath": root.appending(path: "vox.sock").path, "authToken": token])
        try data.write(to: file)
        chmod(file.path, 0o600)
        let env = ["VOX_RUNTIME_PATH": file.path]
        #expect(try VoxSpeechClient.discoverEndpoint(environment: env).token == token)
        chmod(file.path, 0o644)
        #expect(throws: (any Error).self) { try VoxSpeechClient.discoverEndpoint(environment: env) }
        chmod(file.path, 0o600)
        let link = root.appending(path: "linked.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: (any Error).self) { try VoxSpeechClient.discoverEndpoint(environment: ["VOX_RUNTIME_PATH": link.path]) }
    }

    @Test func privateWireProgressPingAndExtendedFrames() async throws {
        try await withDaemon { endpoint in
            let connection = VoxDaemonConnection(endpoint: endpoint)
            let progress = ProgressCapture()
            let result = try await connection.call(method: "test.progress", parameters: Data("{}".utf8)) { event, _ in progress.append(event) }
            let object = try #require(JSONSerialization.jsonObject(with: result) as? [String: String])
            #expect(object["text"]?.count == 70000)
            #expect(progress.values == ["models.progress"])
            let next = try await connection.call(method: "test.echo", parameters: Data(#"{"sequence":1}"#.utf8))
            #expect(String(data: next, encoding: .utf8)?.contains("test.echo") == true)
            await connection.close()
        }
    }

    @Test func privateWireRejectsWrongTokenAndAmbiguousReplies() async throws {
        try await withDaemon { endpoint in
            let denied = VoxDaemonConnection(endpoint: .init(socketPath: endpoint.socketPath, token: String(repeating: "w", count: 40)))
            await #expect(throws: (any Error).self) { try await denied.call(method: "test.echo", parameters: Data("{}".utf8)) }
            let wrong = VoxDaemonConnection(endpoint: endpoint)
            await #expect(throws: (any Error).self) { try await wrong.call(method: "test.wrongID", parameters: Data("{}".utf8), timeout: .milliseconds(150)) }
            // The closed channel must not reconnect and replay the request.
            await #expect(throws: (any Error).self) { try await wrong.call(method: "test.echo", parameters: Data("{}".utf8)) }
            let remote = VoxDaemonConnection(endpoint: endpoint)
            do {
                _ = try await remote.call(method: "test.error", parameters: Data("{}".utf8))
                Issue.record("Expected a remote error")
            } catch { #expect(error.localizedDescription == "synthetic error") }
        }
    }

    @Test func privateWireCancellationIsBounded() async throws {
        try await withDaemon { endpoint in
            let connection = VoxDaemonConnection(endpoint: endpoint)
            let task = Task { try await connection.call(method: "test.hold", parameters: Data("{}".utf8)) }
            try await Task.sleep(for: .milliseconds(30))
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            await connection.close()
        }
    }

    @Test func explicitCloseWakesAnInFlightRequest() async throws {
        try await withDaemon { endpoint in
            let connection = VoxDaemonConnection(endpoint: endpoint)
            let task = Task { try await connection.call(method: "test.hold", parameters: Data("{}".utf8)) }
            try await Task.sleep(for: .milliseconds(50))
            let began = ContinuousClock.now
            await connection.close()
            await #expect(throws: (any Error).self) { try await task.value }
            #expect(began.duration(to: .now) < .seconds(1))
        }
    }

    @Test func pcmStreamSequencesSplitPacketsAndFlushesTail() async throws {
        try await withDaemon { endpoint in
            let stream = VoxPCMStream(client: VoxSpeechClient(clientId: "synthetic-test", endpoint: endpoint))
            #expect(try await stream.start() == "synthetic")
            // Two seconds are split into two acknowledged one-second packets.
            let updates = try await stream.append(Data(repeating: 0, count: 128000))
            #expect(updates.map(\.text) == ["preview 1", "preview 2"])
            #expect(try await stream.finish().text == "preview 2 final tail")
            await #expect(throws: (any Error).self) { try await stream.append(Data(repeating: 0, count: 4)) }
        }
    }

    @Test func pcmStreamRejectsMalformedAudioBeforeSending() async throws {
        try await withDaemon { endpoint in
            let stream = VoxPCMStream(client: VoxSpeechClient(clientId: "synthetic-test", endpoint: endpoint))
            _ = try await stream.start()
            await #expect(throws: (any Error).self) { try await stream.append(Data([0, 1])) }
            // Little-endian Float32 NaN.
            await #expect(throws: (any Error).self) { try await stream.append(Data([0, 0, 0xC0, 0x7F])) }
            #expect(try await stream.append(Data(repeating: 0, count: 4)).first?.text == "preview 1")
            await stream.cancel()
        }
    }

    @Test func ttsVoiceInventoryUsesOnlyTheSelectedLoan() async throws {
        try await withDaemon { endpoint in
            let client = VoxSpeechClient(clientId: "tts-voices", endpoint: endpoint)
            for account in ["a", "b"] {
                let voices = try await client.voices(modelId: "eleven_flash_v2_5", credentials: ["ELEVENLABS_API_KEY": "fixture-key-\(account)"])
                #expect(voices.first?.id == "voice-\(account)")
                #expect(voices.first?.available == true)
            }
            let keyless = try await client.voices(modelId: "eleven_flash_v2_5")
            #expect(keyless.first?.available == false)
        }
    }

    @Test func systemDefaultSelectionDelegatesTheConcreteVoiceToVox() async throws {
        try await withDaemon { endpoint in
            let client = VoxSpeechClient(clientId: "system-default-selection", endpoint: endpoint)
            let audio = try await client.synthesize(text: "synthetic default fixture", modelId: "avspeech:system", voiceId: "system")
            #expect(audio.prefix(4) == Data("RIFF".utf8))
        }
    }

    @Test func systemVoiceWireMetadataPreservesActualQualityAndOlderUnknownFields() async throws {
        try await withDaemon { endpoint in
            let client = VoxSpeechClient(clientId: "catalog-wire", endpoint: endpoint)
            let voices = try await client.voices(modelId: "avspeech:system")
            #expect(voices.count == 3)
            #expect(voices[0].quality == nil && voices[0].isDefault == true && voices[0].language == nil)
            #expect(voices[1].quality == "enhanced" && voices[1].language == "en-US" && voices[1].isDefault == false)
            #expect(voices[2].quality == "future-quality" && voices[2].isDefault == nil)
        }
    }

    @Test func diagnosticSystemSpeechUsesTheSharedPrivateHostWithoutCloudCredentials() async throws {
        try await withDaemon { endpoint in
            let client = VoxSpeechClient(clientId: "talkie-black-channel-test", endpoint: endpoint)
            let voices = try await client.voices(modelId: "avspeech:system")
            let voice = try #require(voices.first { $0.language == "en-US" && $0.available != false })
            let audio = try await client.synthesize(text: "synthetic diagnostic fixture", modelId: "avspeech:system", voiceId: voice.id, speed: 1)
            #expect(audio.prefix(4) == Data("RIFF".utf8))
            #expect(audio.subdata(in: 8..<12) == Data("WAVE".utf8))
        }
    }

    @Test func ttsGenerationDoesNotReuseAProviderKey() async throws {
        try await withDaemon { endpoint in
            let client = VoxSpeechClient(clientId: "tts-generation", endpoint: endpoint)
            let data = try await client.synthesize(text: "synthetic", modelId: "eleven_flash_v2_5", credentials: ["ELEVENLABS_API_KEY": "fixture-key-a"])
            #expect(data.prefix(4) == Data("RIFF".utf8))
            await #expect(throws: (any Error).self) { try await client.synthesize(text: "synthetic", modelId: "eleven_flash_v2_5") }
        }
    }

    @Test func ttsRejectsFalseWAVMetadata() async throws {
        try await withDaemon { endpoint in
            let client = VoxSpeechClient(clientId: "tts-wave", endpoint: endpoint)
            await #expect(throws: (any Error).self) {
                try await client.synthesize(text: "synthetic", modelId: "invalid-wave", credentials: ["ELEVENLABS_API_KEY": "fixture-key-a"])
            }
        }
    }

    @Test func ttsCancellationDisconnectsPromptly() async throws {
        try await withDaemon { endpoint in
            let client = VoxSpeechClient(clientId: "tts-cancel", endpoint: endpoint)
            let task = Task { try await client.synthesize(text: "hold-tts", modelId: "eleven_flash_v2_5", credentials: ["ELEVENLABS_API_KEY": "fixture-key-a"]) }
            try await Task.sleep(for: .milliseconds(30))
            let began = ContinuousClock.now
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(began.duration(to: .now) < .seconds(1))
        }
    }

    @Test func ttsErrorsDoNotExposeLoanedCredentialsOrText() async throws {
        try await withDaemon { endpoint in
            let client = VoxSpeechClient(clientId: "tts-privacy", endpoint: endpoint)
            let key = "fixture-key-a", text = "synthetic private text"
            do {
                _ = try await client.synthesize(text: text, modelId: "reflect-error", credentials: ["ELEVENLABS_API_KEY": key])
                Issue.record("Expected provider failure")
            } catch {
                #expect(!error.localizedDescription.contains(key))
                #expect(!error.localizedDescription.contains(text))
            }
            do {
                _ = try await client.voices(modelId: "reflect-voice-error", credentials: ["ELEVENLABS_API_KEY": key])
                Issue.record("Expected voice provider failure")
            } catch { #expect(!error.localizedDescription.contains(key)) }
        }
    }

    private func fixtureDirectory() throws -> URL {
        let root = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Caches/codex-builds/talkie-speech-test-fixtures/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root
    }

    private func withDaemon(_ body: (VoxDaemonConnection.Endpoint) async throws -> Void) async throws {
        // AF_UNIX has a short path limit. Use a short fixture beneath the user
        // home, not /tmp (a symlink on macOS, deliberately rejected by the client).
        let short = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".vox-test-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: short, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: short) }
        var repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: repo.appending(path: "scripts/tests/vox-private-fixture.py").path), repo.path != "/" { repo.deleteLastPathComponent() }
        let socketPath = short.appending(path: "v.sock").path
        let token = String(repeating: "t", count: 40) // Synthetic fixture, not a credential.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", repo.appending(path: "scripts/tests/vox-private-fixture.py").path, socketPath, token]
        try process.run()
        defer { if process.isRunning { process.terminate() }; process.waitUntilExit() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !FileManager.default.fileExists(atPath: socketPath + ".ready"), ContinuousClock.now < deadline, process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(FileManager.default.fileExists(atPath: socketPath + ".ready"))
        try await body(.init(socketPath: socketPath, token: token))
    }
}

private final class ProgressCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var values: [String] { lock.lock(); defer { lock.unlock() }; return storage }
    func append(_ value: String) { lock.lock(); defer { lock.unlock() }; storage.append(value) }
}
