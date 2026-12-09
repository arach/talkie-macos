import AVFoundation
import Darwin
import Foundation
import TalkieKit

/// Explicit development-only XPC probe. Never launches/replaces an app and never
/// emits transcript contents; use synthetic audio for reproducible comparisons.
@main struct TalkieSpeechProbe {
    @MainActor static func main() async {
        do { try await run() }
        catch {
            let data = (try? JSONSerialization.data(withJSONObject: ["error": error.localizedDescription], options: [.sortedKeys])) ?? Data()
            FileHandle.standardError.write(data + Data([10]))
            Darwin.exit(1)
        }
    }
    @MainActor private static func run() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first, ["status", "warmup", "unload", "file", "stream", "daemon-status", "daemon-warmup", "daemon-file", "daemon-stream", "daemon-tts", "daemon-annotation"].contains(command) else {
            throw ProbeError.message("Usage: talkie-speech-probe status | (warmup|unload|file AUDIO|stream WAV16K) --expected-agent EXECUTABLE [--model ID] [--expect-tail WORD] | (daemon-status|daemon-warmup|daemon-file AUDIO|daemon-stream WAV16K|daemon-tts|daemon-annotation AUDIO) [--model ID] [--expect-tail WORD]")
        }
        let voxTest = args.contains("--vox-test")
        guard !voxTest || !["daemon-tts", "daemon-annotation"].contains(command) else {
            throw ProbeError.message("--vox-test is restricted to native ASR/status probes.")
        }
        let verifyTimings = args.contains("--verify-word-timings")
        guard !verifyTimings || ["file", "daemon-file"].contains(command) else {
            throw ProbeError.message("Word-timing verification requires file or daemon-file.")
        }
        if command == "daemon-annotation" {
            guard args.count > 1 else { throw ProbeError.message("Supply the synthetic fixture WAV.") }
            let result = try await AnnotationSpeechProbe.run(path: args[1])
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) + Data([10]))
            return
        }
        if command == "daemon-tts" {
            let result = try await TTSSpeechProbe.run()
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) + Data([10]))
            return
        }
        if command.hasPrefix("daemon-") {
            let model: String
            if let flag = args.firstIndex(of: "--model"), flag + 1 < args.count { model = args[flag + 1] }
            else { model = command == "daemon-file" ? VoxSpeechModelPolicy.batchModelId : VoxSpeechModelPolicy.defaultModelId }
            let expectedTail: String?
            if let flag = args.firstIndex(of: "--expect-tail"), flag + 1 < args.count { expectedTail = args[flag + 1] }
            else { expectedTail = nil }
            let output = try await DaemonSpeechProbe.run(command: command, path: args.count > 1 ? args[1] : nil, modelId: model, expectedTail: expectedTail, verifyWordTimings: verifyTimings, voxTest: voxTest)
            let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
            FileHandle.standardOutput.write(data + Data([10]))
            return
        }
        let probe = AgentProbe(voxTest: voxTest)
        let modelFlag = args.firstIndex(of: "--model")
        let modelId = modelFlag.flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? VoxSpeechModelPolicy.batchModelId
        let before = try await probe.status()
        var output: [String: Any] = ["before": before, "service": TalkieHelper.agent.xpcServiceName(for: .dev, voxTest: voxTest), "command": command]
        if command != "status" {
            guard let flag = args.firstIndex(of: "--expected-agent"), flag + 1 < args.count,
                  let pid = before["pid"] as? Int else { throw ProbeError.message("Supply --expected-agent with the exact verified dev executable path before any inference.") }
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/ps")
            process.arguments = ["-p", String(pid), "-o", "comm="]
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let actual = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard actual == args[flag + 1] else { throw ProbeError.message("Agent executable does not match --expected-agent; refusing inference.") }
            let inventory: Data = try await probe.request { proxy, done in
                proxy.getAvailableModels { done($0, $0 == nil ? "No Agent model inventory" : nil) }
            }
            guard let models = try JSONSerialization.jsonObject(with: inventory) as? [[String: Any]],
                  command == "unload" || command == "stream" || models.contains(where: { $0["id"] as? String == modelId }) else {
                throw ProbeError.message("The installed Agent does not expose the requested local model.")
            }
            output["executable"] = actual
            output["modelId"] = modelId
            let clock = ContinuousClock()
            let began = clock.now
            switch command {
            case "warmup":
                let _: Bool = try await probe.request(timeout: .seconds(SpeechProcessingBudget.preparationSeconds)) { proxy, done in
                    proxy.preloadModel(modelId) { error in done(error == nil, error) }
                }
            case "unload":
                let _: Bool = try await probe.request { proxy, done in proxy.unloadModel { done(true, nil) } }
            case "file":
                guard args.count > 1 else { throw ProbeError.message("Supply a synthetic audio file.") }
                let result: (String, Data?) = try await probe.request(timeout: .seconds(SpeechProcessingBudget.requestSeconds)) { proxy, done in
                    proxy.transcribeWithTimings(audioPath: URL(fileURLWithPath: args[1]).path, modelId: modelId,
                        externalRefId: "vox-migration-probe", priority: .userInitiated, postProcess: .none) { text, timing, error in
                        done(text.map { ($0, timing) }, error)
                    }
                }
                output["textLength"] = result.0.count
                output["wordCount"] = result.0.split(whereSeparator: \.isWhitespace).count
                guard !result.0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ProbeError.message("The Agent returned an empty transcript for the synthetic fixture.")
                }
                if let flag = args.firstIndex(of: "--expect-tail"), flag + 1 < args.count {
                    let tail = result.0.split(whereSeparator: \.isWhitespace).last.map(String.init)?.trimmingCharacters(in: .punctuationCharacters).lowercased()
                    guard tail == args[flag + 1].lowercased() else { throw ProbeError.message("The expected final word was not preserved.") }
                    output["expectedTailMatches"] = true
                }
                if verifyTimings {
                    guard let data = result.1, let timed = TimedTranscription.from(data: data) else {
                        throw ProbeError.message("The Agent did not return word timing evidence.")
                    }
                    let audio = try ProbeAudio(path: args[1])
                    output["wordTimingVerification"] = try ProbeTranscript.verifyWordTimings(text: result.0, words: timed.words, audioSeconds: audio.duration)
                }
            case "stream":
                guard args.count > 1 else { throw ProbeError.message("Supply a synthetic 16 kHz mono WAV.") }
                let audio = try ProbeAudio(path: args[1])
                let id: String = try await probe.request(timeout: .seconds(SpeechProcessingBudget.requestSeconds)) { proxy, done in proxy.startStreamingASR(done) }
                var firstPartialMs: Double?
                var partials = 0
                let captureBegan = clock.now
                for offset in stride(from: 0, to: audio.sampleCount, by: 1280) {
                    try await audio.pace(offset: offset, startedAt: captureBegan)
                    let pcm = audio.packet(offset: offset)
                    let events: Data? = try await probe.optionalRequest { proxy, done in proxy.feedStreamingASR(sessionId: id, audio: pcm, done) }
                    if let events {
                        for event in try JSONDecoder().decode([StreamingASREvent].self, from: events) where event.type == "transcript" {
                            partials += 1
                            if firstPartialMs == nil { firstPartialMs = milliseconds(captureBegan.duration(to: clock.now)) }
                        }
                    }
                }
                let finishBegan = clock.now
                let text: String = try await probe.request { proxy, done in proxy.stopStreamingASR(sessionId: id, done) }
                output["firstPartialMs"] = (firstPartialMs as Any?) ?? NSNull()
                output["partialEvents"] = partials
                output["finishMs"] = milliseconds(finishBegan.duration(to: clock.now))
                output["audioSeconds"] = audio.duration
                output["textLength"] = text.count
                output["wordCount"] = text.split(separator: " ").count
                guard partials > 0 else { throw ProbeError.message("No transcript partial arrived before stop.") }
            default: break
            }
            output["elapsedMs"] = milliseconds(began.duration(to: clock.now))
            output["after"] = try await probe.status()
        }
        let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(data + Data([10]))
    }
    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}
