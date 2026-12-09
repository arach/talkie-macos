#if DEBUG
import AVFoundation
import Darwin
import Foundation
import TalkieKit

/// Explicit reduced-boot diagnostic in the real dev Agent executable. Never
/// registers hotkeys/XPC, captures a microphone, or claims the
/// installed Agent's launchd service. Not a normal-UI footprint measurement.
@MainActor
enum AgentVoxSpeechVerification {
    static func startIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard args.contains("--vox-verify-audio") else { return false }
        Task { @MainActor in
            do {
                guard TalkieEnvironment.current == .dev,
                      ProcessInfo.processInfo.environment["TALKIE_VOX_VERIFICATION"] == "1" else {
                    throw VerificationError.invalid("Verification requires an explicit dev process environment")
                }
                func argument(_ flag: String) throws -> String {
                    guard let index = args.firstIndex(of: flag), index + 1 < args.count else { throw VerificationError.invalid("Missing verification argument") }
                    return args[index + 1]
                }
                try await run(audio: URL(fileURLWithPath: argument("--vox-verify-audio")), output: URL(fileURLWithPath: argument("--vox-verify-output")))
                Darwin.exit(0)
            } catch {
                let data = (try? JSONSerialization.data(withJSONObject: ["error": error.localizedDescription])) ?? Data()
                FileHandle.standardError.write(data + Data([10]))
                Darwin.exit(1)
            }
        }
        return true
    }

    private static func run(audio: URL, output: URL) async throws {
        var info = stat()
        guard lstat(output.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw VerificationError.invalid("Verification output must be an existing private same-user directory")
        }
        let file = try AVAudioFile(forReading: audio)
        guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1,
              file.length > 0, file.length <= 90 * 16000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw VerificationError.invalid("Use synthetic mono 16 kHz audio under 90 seconds")
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { throw VerificationError.invalid("Expected Float32 PCM") }
        let count = Int(buffer.frameLength)
        let pcm = Data(bytes: channel, count: count * 4)
        let engine = EmbeddedEngineCoordinator.shared
        let client = VoxSpeechClient(clientId: "talkie-agent-verification")
        let health = try JSONSerialization.jsonObject(with: await client.request("health")) as? [String: Any]
        guard let daemonPID = health?["pid"] as? Int else { throw VerificationError.invalid("No private daemon PID") }
        let clock = ContinuousClock()
        var report: [String: Any] = [
            "scope": "actual dev Agent executable, reduced boot; AppKit and AppDelegate initialized, no normal UI/hotkeys/XPC/capture",
            "pid": ProcessInfo.processInfo.processIdentifier,
            "executable": Bundle.main.executableURL?.path ?? "unknown",
            "daemonPID": daemonPID, "audioSeconds": Double(count) / 16000,
            "streamingModelId": VoxSpeechModelPolicy.defaultModelId,
            "batchModelId": VoxSpeechModelPolicy.batchModelId,
        ]
        func snapshot(_ stage: String) async throws {
            let state = await engine.statusSnapshot()
            report[stage] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state))
            for (name, pid) in [("agent", Int(ProcessInfo.processInfo.processIdentifier)), ("voxd", daemonPID)] {
                let url = output.appending(path: "\(stage)-\(name)-vmmap.txt")
                guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw VerificationError.invalid("Could not create footprint artifact") }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
                process.arguments = ["-summary", String(pid)]
                process.standardOutput = handle
                process.standardError = handle
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw VerificationError.invalid("Could not measure process footprint") }
            }
            try write(report, to: output.appending(path: "agent-report.json"))
        }
        try await snapshot("cold")
        var began = clock.now
        _ = try await client.request("models.preload", parameters: ["modelId": VoxSpeechModelPolicy.defaultModelId])
        report["streamingPreloadMs"] = milliseconds(began.duration(to: clock.now))
        try await snapshot("warmStreaming")
        began = clock.now
        let session = try await engine.startStreamingASR()
        report["streamStartMs"] = milliseconds(began.duration(to: clock.now))
        let captureBegan = clock.now
        var partials = 0
        var firstPartial: Double?
        var speechEnds = 0
        for offset in stride(from: 0, to: count, by: 1280) {
            let end = min(offset + 1280, count)
            let due = captureBegan.advanced(by: .seconds(Double(end) / 16000))
            if clock.now < due { try await Task.sleep(until: due, clock: .continuous) }
            let events = try await engine.feedStreamingASR(sessionId: session, audio: pcm.subdata(in: (offset * 4)..<(end * 4))) ?? []
            for event in events {
                if event.type == "transcript", let text = event.text, !text.isEmpty {
                    partials += 1
                    if firstPartial == nil { firstPartial = milliseconds(captureBegan.duration(to: clock.now)) }
                }
                if event.type == "speechEnd" { speechEnds += 1 }
            }
        }
        began = clock.now
        let streamed = try await engine.stopStreamingASR(sessionId: session)
        report["stopToFinalMs"] = milliseconds(began.duration(to: clock.now))
        report["streamElapsedMs"] = milliseconds(captureBegan.duration(to: clock.now))
        report["firstPartialMs"] = (firstPartial as Any?) ?? NSNull()
        report["partialEvents"] = partials
        report["speechEndEvents"] = speechEnds
        report["streamFinalWordMatches"] = matchesTail(streamed)
        guard partials > 0, speechEnds > 0, matchesTail(streamed) else { throw VerificationError.invalid("Streaming partial/endpoint/final-tail verification failed") }
        try await snapshot("afterStreaming")
        began = clock.now
        _ = try await client.request("models.preload", parameters: ["modelId": VoxSpeechModelPolicy.batchModelId])
        report["batchSwitchPreloadMs"] = milliseconds(began.duration(to: clock.now))
        try await snapshot("warmBatch")
        began = clock.now
        let result = try await engine.transcribeWithTimings(audioPath: audio.path, modelId: VoxSpeechModelPolicy.batchModelId, postProcess: .none)
        report["batchEndToEndMs"] = milliseconds(began.duration(to: clock.now))
        report["batchWords"] = result.text.split(whereSeparator: \.isWhitespace).count
        report["batchTimedWords"] = result.timedTranscription?.words.count ?? 0
        report["batchFinalWordMatches"] = matchesTail(result.text)
        guard matchesTail(result.text) else { throw VerificationError.invalid("Batch final word was not preserved") }
        try await snapshot("afterBatch")
        try write(report, to: output.appending(path: "agent-report.json"))
        FileHandle.standardOutput.write(Data("Agent Vox verification completed; reduced-boot scope recorded in agent-report.json\n".utf8))
    }

    private static func matchesTail(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).last.map(String.init)?.trimmingCharacters(in: .punctuationCharacters).lowercased() == "watermelon"
    }
    private static func write(_ report: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
    }
    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
    private enum VerificationError: LocalizedError {
        case invalid(String)
        var errorDescription: String? { switch self { case .invalid(let message): return message } }
    }
}
#endif
