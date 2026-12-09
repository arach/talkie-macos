import Foundation
import Testing
import TalkieKit
import VoxCore
import VoxEngine
@testable import TalkieEngineCore

/// Real models on real hardware. Opt in with TALKIE_LIVE_VOX=1; models must already be installed
/// unless TALKIE_LIVE_VOX_STREAMING=1 also allows the streaming model to download.
@MainActor
struct EmbeddedVoxLiveTests {
    static let enabled = ProcessInfo.processInfo.environment["TALKIE_LIVE_VOX"] == "1"
    static let streaming = ProcessInfo.processInfo.environment["TALKIE_LIVE_VOX_STREAMING"] == "1"
    static let phrase = "Talkie runs speech recognition on the neural engine."

    @Test(.enabled(if: enabled)) func batchTranscriptionRunsInProcess() async throws {
        let audio = try Self.speak()
        defer { try? FileManager.default.removeItem(at: audio) }
        let engine = EngineService()
        try await engine.preloadModel(VoxSpeechModelPolicy.batchModelId)
        let result = try await engine.transcribeWithTimings(audioPath: audio.path, modelId: VoxSpeechModelPolicy.batchModelId, externalRefId: nil, priority: .userInitiated, postProcess: .none)
        print("LIVE batch:", result.text, "words:", result.timedTranscription?.words.count ?? 0)
        let placement = await EmbeddedVox.engine.models().first { $0.id == VoxSpeechModelPolicy.batchModelId }?.computePlacement
        print("LIVE batch placement:", placement.map { "ane=\($0.neuralEngineComputeOperations) cpu=\($0.cpuComputeOperations) aneCost=\($0.neuralEngineCostFraction ?? -1)" } ?? "unreported")
        #expect(result.text.lowercased().contains("neural engine"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TALKIE_TEST_MODEL_SWITCH"] == "1"))
    func switchesFinalModelWithoutRestarting() async throws {
        let audio = try Self.speak()
        defer { try? FileManager.default.removeItem(at: audio) }
        let engine = EngineService()
        let parakeet = VoxSpeechModelPolicy.batchModelId
        let cohere = VoxSpeechModelPolicy.cohereNanoModelId
        let catalog = await engine.availableModelsSnapshot()
        #expect(catalog.contains { $0.id == cohere })
        #expect(VoxSpeechModelPolicy.resolveStreaming(cohere) == VoxSpeechModelPolicy.defaultModelId)
        for id in [parakeet, cohere, parakeet] {
            try await engine.preloadModel(id)
            let text = try await engine.transcribe(audioPath: audio.path, modelId: id, externalRefId: nil,
                                                   priority: .userInitiated, postProcess: .none)
            #expect(text.localizedCaseInsensitiveContains("neural engine"))
            let status = await engine.statusSnapshot()
            #expect(status.loadedModelId == id)
        }
        await engine.unloadModel()
    }

    @Test(.enabled(if: enabled && streaming)) func streamingDictationRunsInProcess() async throws {
        let audio = try Self.speak()
        defer { try? FileManager.default.removeItem(at: audio) }
        let pcm = try Self.float32PCM(audio)
        let service = StreamingASRService()
        let id = try await service.startSession(modelId: VoxSpeechModelPolicy.defaultModelId)
        print("LIVE streaming placement:", await NativeStreamingASR.shared.status().placement.map { "ane=\($0.neuralEngineComputeOperations) cpu=\($0.cpuComputeOperations) aneCost=\($0.neuralEngineCostFraction ?? -1)" } ?? "unreported")
        for start in stride(from: 0, to: pcm.count, by: 5_120) {
            _ = try await service.feedAudio(sessionId: id, audioData: pcm.subdata(in: start..<min(start + 5_120, pcm.count)))
        }
        let text = try await service.stopSession(sessionId: id)
        print("LIVE streaming:", text)
        #expect(text.lowercased().contains("neural engine"))
    }

    /// Compares models on a list of local recordings. Transcripts go only to the
    /// output file; the console gets timings. TALKIE_VOX_BENCH_LIST names one path per line.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TALKIE_VOX_BENCH_LIST"] != nil)) func benchmarkRecordings() async throws {
        let env = ProcessInfo.processInfo.environment
        let files = try String(contentsOfFile: env["TALKIE_VOX_BENCH_LIST"]!, encoding: .utf8).split(separator: "\n").map(String.init)
        let out = URL(fileURLWithPath: try #require(env["TALKIE_VOX_BENCH_OUT"]))
        FileManager.default.createFile(atPath: out.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }
        for model in (env["TALKIE_VOX_BENCH_MODELS"] ?? "parakeet:v3,nemotron:unified-560ms").split(separator: ",").map(String.init) {
            let loadStart = ContinuousClock.now
            _ = try await EmbeddedVox.engine.preload(modelId: model) { _ in }
            print("BENCH preload", model, ContinuousClock.now - loadStart)
            for file in files {
                let raw = try await EmbeddedVox.engine.transcribe(url: URL(fileURLWithPath: file), modelId: model)
                let row: [String: Any] = ["model": model, "file": file, "audioMs": raw.metrics.audioDurationMs, "totalMs": raw.metrics.totalMs,
                                          "inferenceMs": raw.metrics.inferenceMs, "loadMs": raw.metrics.modelLoadMs, "words": raw.words.count, "text": raw.text]
                handle.write(try JSONSerialization.data(withJSONObject: row) + Data([10]))
                print("BENCH", model, "audio=\(raw.metrics.audioDurationMs)ms total=\(raw.metrics.totalMs)ms words=\(raw.words.count)")
            }
        }
    }

    /// Streams raw 16 kHz float32 files at real time in 250 ms batches, as the
    /// memo preview does. TALKIE_STREAM_BENCH_LIST names one file per line.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TALKIE_STREAM_BENCH_LIST"] != nil)) func benchmarkLiveStreaming() async throws {
        let env = ProcessInfo.processInfo.environment
        let files = try String(contentsOfFile: env["TALKIE_STREAM_BENCH_LIST"]!, encoding: .utf8).split(separator: "\n").map(String.init)
        let out = URL(fileURLWithPath: try #require(env["TALKIE_VOX_BENCH_OUT"]))
        FileManager.default.createFile(atPath: out.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }
        let model = env["TALKIE_VOX_BENCH_MODELS"] ?? VoxSpeechModelPolicy.defaultModelId
        let clock = ContinuousClock()
        for file in files {
            let pcm = try Data(contentsOf: URL(fileURLWithPath: file))
            let service = StreamingASRService()
            let opened = clock.now
            let id = try await service.startSession(modelId: model)
            let openMs = (clock.now - opened) / .milliseconds(1)
            let began = clock.now
            var firstPartialMs: Double?
            var partials = 0
            for (index, start) in stride(from: 0, to: pcm.count, by: 16_000).enumerated() {
                try await clock.sleep(until: began + .milliseconds(250 * (index + 1)))
                let events = try await service.feedAudio(sessionId: id, audioData: pcm.subdata(in: start..<min(start + 16_000, pcm.count))) ?? []
                let text = events.filter { $0.type == "transcript" }
                partials += text.count
                if firstPartialMs == nil, !text.isEmpty { firstPartialMs = (clock.now - began) / .milliseconds(1) }
            }
            let stopped = clock.now
            let final = try await service.stopSession(sessionId: id)
            let finishMs = (clock.now - stopped) / .milliseconds(1)
            let row: [String: Any] = ["model": model, "file": file, "audioMs": pcm.count / 64, "openMs": openMs, "firstPartialMs": firstPartialMs ?? -1,
                                      "partials": partials, "finishMs": finishMs, "text": final]
            handle.write(try JSONSerialization.data(withJSONObject: row) + Data([10]))
            print("STREAM", model, "audio=\(pcm.count / 64)ms open=\(Int(openMs))ms first=\(Int(firstPartialMs ?? -1))ms partials=\(partials) finish=\(Int(finishMs))ms")
        }
    }

    /// 16 kHz mono 16-bit speech from the system voice.
    private static func speak() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "talkie-live-\(UUID().uuidString).wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", url.path, "--data-format=LEI16@16000", phrase]
        try say.run()
        say.waitUntilExit()
        try #require(say.terminationStatus == 0)
        return url
    }

    /// The WAV body as little-endian float32, which is what the agent streams.
    private static func float32PCM(_ url: URL) throws -> Data {
        let wav = try Data(contentsOf: url)
        let marker = Data("data".utf8)
        let found = try #require(wav.range(of: marker))
        let body = wav.subdata(in: (found.upperBound + 4)..<wav.count)
        var out = Data(capacity: body.count * 2)
        for offset in stride(from: 0, to: body.count - 1, by: 2) {
            let value = Int16(littleEndian: body.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Int16.self) })
            var bits = (Float(value) / 32_768).bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { out.append(contentsOf: $0) }
        }
        return out
    }
}
