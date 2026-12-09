import Foundation
import TalkieKit

/// Exercises the real Vox wire/backend independently from installed Agent state.
/// This mode never starts a daemon, alters launchd or changes an app installation.
struct DaemonSpeechProbe {
    static func run(command: String, path: String?, modelId: String, expectedTail: String?, verifyWordTimings: Bool = false, voxTest: Bool = false) async throws -> [String: Any] {
        let environment = VoxOperatorTestProfile.speechEnvironment(ProcessInfo.processInfo.environment, enabled: voxTest)
        let endpoint = try VoxSpeechClient.discoverEndpoint(environment: environment)
        let client = VoxSpeechClient(clientId: "talkie-daemon-verification", endpoint: endpoint)
        var result: [String: Any] = ["command": command, "modelId": modelId]
        result["health"] = try JSONSerialization.jsonObject(with: await client.request("health"))
        result["before"] = try JSONSerialization.jsonObject(with: await client.request("transcribe.stream.status"))
        if command == "daemon-status" {
            result["models"] = try JSONSerialization.jsonObject(with: await client.request("models.list"))
            return result
        }
        let clock = ContinuousClock()
        let warm = clock.now
        _ = try await client.request("models.preload", parameters: ["modelId": modelId])
        result["preloadMs"] = milliseconds(warm.duration(to: clock.now))
        result["ready"] = try JSONSerialization.jsonObject(with: await client.request("transcribe.stream.status"))
        if command == "daemon-file" {
            guard let path else { throw ProbeError.message("Supply a synthetic audio file.") }
            let began = clock.now
            let output = try await client.transcribe(path: URL(fileURLWithPath: path).path, modelId: modelId)
            result["elapsedMs"] = milliseconds(began.duration(to: clock.now))
            result["textLength"] = output.text.count
            result["wordCount"] = output.text.split(separator: " ").count
            result["timedWords"] = output.words?.count ?? 0
            if verifyWordTimings {
                guard let words = output.words, let audioMs = output.metrics?.audioDurationMs else { throw ProbeError.message("Vox omitted word/audio timing evidence.") }
                result["wordTimingVerification"] = try ProbeTranscript.verifyWordTimings(text: output.text, words: words, audioSeconds: audioMs / 1000)
            }
            if let expectedTail { result["finalWordMatches"] = try ProbeTranscript.verifyTail(output.text, expected: expectedTail) }
            result["audioDurationMs"] = output.metrics?.audioDurationMs
            result["inferenceMs"] = output.metrics?.inferenceMs
        } else if command == "daemon-stream" {
            guard let path else { throw ProbeError.message("Supply a synthetic audio file.") }
            let audio = try ProbeAudio(path: path)
            let stream = VoxPCMStream(client: client)
            let start = clock.now
            _ = try await stream.start(modelId: modelId)
            result["startMs"] = milliseconds(start.duration(to: clock.now))
            let captureBegan = clock.now
            var partialEvents = 0
            var firstPartialMs: Double?
            var chunkLatencies: [Double] = []
            var endpoints = 0
            var endpointSources = Set<String>()
            do {
                for offset in stride(from: 0, to: audio.sampleCount, by: 1280) {
                    try await audio.pace(offset: offset, startedAt: captureBegan)
                    let updates = try await stream.append(audio.packet(offset: offset))
                    for update in updates {
                        chunkLatencies.append(update.chunkLatencyMs)
                        if update.endOfUtterance {
                            endpoints += 1
                            if let source = update.endpointSource { endpointSources.insert(source) }
                        }
                        guard !update.text.isEmpty else { continue }
                        partialEvents += 1
                        if firstPartialMs == nil { firstPartialMs = milliseconds(captureBegan.duration(to: clock.now)) }
                    }
                }
                let stop = clock.now
                let final = try await stream.finish()
                result["finishMs"] = milliseconds(stop.duration(to: clock.now))
                result["elapsedMs"] = milliseconds(captureBegan.duration(to: clock.now))
                result["audioSeconds"] = audio.duration
                result["firstPartialMs"] = (firstPartialMs as Any?) ?? NSNull()
                result["partialEvents"] = partialEvents
                result["endOfUtteranceEvents"] = endpoints
                result["endpointSources"] = endpointSources.sorted()
                if !chunkLatencies.isEmpty {
                    result["chunkMeanMs"] = chunkLatencies.reduce(0, +) / Double(chunkLatencies.count)
                    result["chunkP95Ms"] = chunkLatencies.sorted()[min(chunkLatencies.count - 1, Int((Double(chunkLatencies.count) * 0.95).rounded(.up)) - 1)]
                }
                result["textLength"] = final.text.count
                result["wordCount"] = final.text.split(separator: " ").count
                result["timedWords"] = final.words.count
                if let expectedTail { result["finalWordMatches"] = try ProbeTranscript.verifyTail(final.text, expected: expectedTail) }
                guard partialEvents > 0 else { throw ProbeError.message("Real daemon emitted no transcript partial before stop.") }
            } catch { await stream.cancel(); throw error }
        }
        result["after"] = try JSONSerialization.jsonObject(with: await client.request("transcribe.stream.status"))
        return result
    }
    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}
