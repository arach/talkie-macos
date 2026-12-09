import Foundation
import Testing
@testable import TalkieEngineCore

/// Opt in only after the local runtime is packaged and the verified Q8 model
/// has been imported. No downloads, real recordings, or app/service restarts.
struct GraniteLiveTests {
    private static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: environment["TALKIE_LIVE_GRANITE_LONG"] == "1"))
    func nativeLongSyntheticCoverageAndUnload() async throws {
        let directory = try #require(Self.environment["TALKIE_GRANITE_MODEL_DIRECTORY"])
        let fixture = try #require(Self.environment["TALKIE_GRANITE_LONG_FIXTURE"])
        let store = GraniteModelStore(directory: URL(fileURLWithPath: directory))
        let session = GraniteSession(store: store)
        let provider = TalkieASRProvider(coordinator: GraniteProviderCoordinator(granite: session))
        do {
            let output = try await provider.transcribe(url: URL(fileURLWithPath: fixture), modelId: TalkieASRProvider.graniteModelId)
            #expect(output.metrics.audioDurationMs >= 110_000)
            #expect(output.words.isEmpty)
            let words = output.text.lowercased()
            let markers = ["orchard", "compass", "lantern", "dolphin", "mountain", "telescope",
                           "penguin", "violin", "umbrella", "cinnamon", "satellite", "watermelon"]
            var cursor = words.startIndex
            for marker in markers {
                let range = try #require(words.range(of: marker, range: cursor..<words.endIndex), "Missing or reordered synthetic marker: \(marker)")
                cursor = range.upperBound
                #expect(words.components(separatedBy: marker).count == 2, "Duplicated synthetic marker: \(marker)")
            }
            #expect(words.components(separatedBy: "clear speech").count == 13)
            #expect(words.components(separatedBy: "careful boundaries").count == 13)
            var windowFrames: [Int] = []
            _ = try GraniteAudioLoader.stream(URL(fileURLWithPath: fixture)) { windowFrames.append($0.count) }
            #expect(windowFrames.reduce(0, +) == 1_926_000)
            #expect(windowFrames.allSatisfy { $0 <= 480_000 })
            await provider.unloadGranite()
            #expect(await session.info().preloaded == false)
            // Metadata only; never log fixture or user transcription text.
            let metrics = "durationMs=\(output.metrics.audioDurationMs) elapsedMs=\(output.elapsedMs) characters=\(output.text.count) orderedMarkers=12 completePhrases=12 windowFrames=\(windowFrames) inferenceMs=\(output.metrics.inferenceMs) audioLoadMs=\(output.metrics.audioLoadMs) modelLoadMs=\(output.metrics.modelLoadMs) unloaded=true"
            if let report = Self.environment["TALKIE_GRANITE_LONG_REPORT"] {
                try metrics.write(toFile: report, atomically: true, encoding: .utf8)
            }
        } catch {
            await provider.unloadGranite()
            throw error
        }
    }

    @Test(.enabled(if: environment["TALKIE_LIVE_GRANITE"] == "1"))
    func nativeRuntimeTranscribesSyntheticAudioAndUnloads() async throws {
        let directory = try #require(Self.environment["TALKIE_GRANITE_MODEL_DIRECTORY"])
        let store = GraniteModelStore(directory: URL(fileURLWithPath: directory))
        try #require(store.isInstalled, "Explicitly import the pinned Q8 model before opting in")
        try #require(GraniteRuntimeLocation.libraryURL() != nil, "Use the bundled runtime or DEBUG runtime override")
        let url = FileManager.default.temporaryDirectory.appending(path: "talkie-granite-live-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let speech = Process()
        speech.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        speech.arguments = ["-o", url.path, "--data-format=LEI16@16000", "Granite runs speech recognition locally."]
        try speech.run()
        speech.waitUntilExit()
        try #require(speech.terminationStatus == 0)
        let session = GraniteSession(store: store)
        let provider = TalkieASRProvider(coordinator: GraniteProviderCoordinator(granite: session))
        do {
            _ = try await provider.preload(modelId: TalkieASRProvider.graniteModelId) { _ in }
            let output = try await provider.transcribe(url: url, modelId: TalkieASRProvider.graniteModelId)
            #expect(output.text.lowercased().contains("speech recognition"))
            #expect(output.words.isEmpty)
            #expect(output.metrics.wasPreloaded)
            let repeatOutput = try await provider.transcribe(url: url, modelId: TalkieASRProvider.graniteModelId)
            #expect(repeatOutput.text == output.text)
            await provider.unloadGranite()
            #expect(await session.info().preloaded == false)
        } catch {
            await provider.unloadGranite()
            throw error
        }
    }
}
