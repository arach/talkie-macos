#if DEBUG
import Darwin
import Foundation
import TalkieKit

/// Reduced-boot check of where Talkie's LLM features land. Staged text only:
/// no microphone, no hotkeys, no XPC, nothing written to the library.
///
///   TALKIE_INTELLIGENCE_VERIFICATION=1 TalkieAgent --intelligence-verify <private dir> [--no-harness-no-key]
///
/// With `--no-harness-no-key` every key and harness reads as absent, so each
/// feature must fall back to Apple's on-device model.
/// Writes `intelligence-report.json` into the directory.
@MainActor
enum AgentIntelligenceVerification {
    static func startIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--intelligence-verify") else { return false }
        Task { @MainActor in
            do {
                guard TalkieEnvironment.current == .dev,
                      ProcessInfo.processInfo.environment["TALKIE_INTELLIGENCE_VERIFICATION"] == "1" else {
                    throw VerificationError("Verification requires an explicit dev process environment")
                }
                guard flag + 1 < args.count else { throw VerificationError("Missing output directory") }
                if args.contains("--no-harness-no-key") {
                    IntelligenceOverride.forceNoHarnessNoKey = true
                }
                try await run(output: URL(fileURLWithPath: args[flag + 1]))
                Darwin.exit(0)
            } catch {
                let data = (try? JSONSerialization.data(withJSONObject: ["error": error.localizedDescription])) ?? Data()
                FileHandle.standardError.write(data + Data([10]))
                Darwin.exit(1)
            }
        }
        return true
    }

    private static func run(output: URL) async throws {
        var info = stat()
        guard lstat(output.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw VerificationError("Output must be an existing private same-user directory")
        }

        let runtimes = (try? await AgentRuntimeClient.shared.runtimes())
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let harnesses = (runtimes?["harnesses"] as? [[String: Any]] ?? []).map {
            ["id": $0["id"] ?? NSNull(), "ready": $0["ready"] ?? false, "detail": $0["detail"] ?? NSNull()]
        }
        let report: [String: Any] = [
            "pid": ProcessInfo.processInfo.processIdentifier,
            "executable": Bundle.main.executableURL?.path ?? "unknown",
            "noHarnessNoKey": IntelligenceOverride.noHarnessNoKey,
            "onDeviceUnavailableReason": LLMAppleOnDeviceProvider.unavailableReason ?? NSNull(),
            "harnesses": harnesses,
            "catalogRevision": runtimes?["catalogRevision"] ?? NSNull(),
        ]
        var results = report

        let staged = "so um I think we should uh move the launch to thursday because the build isn't ready and like the docs need another pass"

        // Polish and auto-refine resolve through the registry the same way,
        // and retry on-device when the key fails.
        results["polish"] = await measure {
            guard let resolved = await LLMProviderRegistry.shared.resolveProviderAndModel() else {
                throw VerificationError("No provider resolved")
            }
            let result = try await LLMOnDeviceFallback.generate(
                provider: resolved.provider,
                model: resolved.modelId,
                prompt: "Fix grammar and remove filler words. Return only the text.\n\nText:\n\(staged)",
                options: LLMGenerationOptions(temperature: 0.3, maxTokens: 512)
            )
            return ["provider": result.providerId, "model": result.modelId, "note": result.note ?? NSNull(), "text": result.text]
        }

        results["sidecar"] = await measure {
            let result = try await LiveSidecarTaskService.shared.run(
                request: LiveSidecarRequest(
                    captureSessionId: UUID(),
                    kind: .feedback,
                    targetSegmentIndex: 0,
                    requestedAtMs: 0,
                    appName: "Verification",
                    windowTitle: nil
                ),
                transcript: staged
            )
            return ["provider": result.providerName, "model": result.modelId, "note": result.note ?? NSNull(), "text": result.response]
        }

        results["agentVoice"] = await measure {
            let result = try await AgentVoiceOrchestrator.shared.run(
                draft: AgentVoiceTransmissionDraft(
                    userBody: "What day comes after Wednesday? Answer in a few words.",
                    userDurationMs: 2000,
                    source: "verification",
                    startedAt: Date()
                )
            )
            return [
                "provider": result.topLevelModel.providerId,
                "model": result.topLevelModel.modelId,
                "mode": result.route.mode.rawValue,
                "text": result.route.reply,
            ]
        }

        results["agentTask"] = await measure {
            try taskReport(await AgentRuntimeClient.shared.runTask(
                TalkieAgentTask(kind: "compose", prompt: "Reply with the single word: mango")
            ))
        }

        // A session that fails (a model Claude Code rejects) must fall through
        // to a saved key, then on-device, and say so.
        results["agentTaskFailedSession"] = await measure {
            try taskReport(await AgentRuntimeClient.shared.runTask(
                TalkieAgentTask(
                    kind: "compose",
                    prompt: "Reply with the single word: mango",
                    harness: "claude",
                    model: "talkie-verification-missing-model"
                )
            ))
        }

        let data = try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
        let file = output.appending(path: "intelligence-report.json")
        FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    private static func taskReport(_ result: TalkieAgentTaskResult) -> [String: Any] {
        [
            "route": result.routing.route,
            "answeredBy": result.routing.answeredBy ?? NSNull(),
            "note": result.routing.note ?? NSNull(),
            "routingMs": result.routing.ms,
            "text": result.text,
        ]
    }

    private static func measure(_ body: () async throws -> [String: Any]) async -> [String: Any] {
        let started = Date()
        do {
            var result = try await body()
            result["ms"] = Int(Date().timeIntervalSince(started) * 1000)
            return result
        } catch {
            return ["error": error.localizedDescription, "ms": Int(Date().timeIntervalSince(started) * 1000)]
        }
    }

    private struct VerificationError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
#endif
