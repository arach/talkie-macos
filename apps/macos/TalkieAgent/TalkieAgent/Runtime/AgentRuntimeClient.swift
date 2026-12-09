//
//  AgentRuntimeClient.swift
//  TalkieAgent
//

import Foundation
import TalkieKit

private let agentRuntimeClientLog = Log(.workflow)

enum AgentScoutBridgeStatus: String, Codable, Sendable {
    case pending
    case configured
}

struct AgentRuntimePing: Equatable, Sendable {
    let pid: Int?
    let version: String
    let runtimeId: String
    let runtimeName: String
    let capabilities: Set<AgentRuntimeCapability>
    let scoutBridge: AgentScoutBridgeStatus
    let agents: [AgentRuntimeAgentSnapshot]
}

struct AgentRuntimeAgentSnapshot: Identifiable, Decodable, Equatable, Sendable {
    let id: String
    let name: String
    let adapterType: String
    let status: String
    let isAvailable: Bool
    let isPreferred: Bool?
    let executable: String?
    let executablePath: String?
    let detail: String?
    let capabilities: [String]
    let activeSessions: Int?
    let lastSeenAt: String?
}

struct AgentRuntimeActivitySnapshot: Decodable, Equatable, Sendable {
    let id: String
    let sessionId: String
    let state: String
    let ack: String
    let providerId: String?
    let modelId: String?
    let effort: String?
    let topLevelProviderId: String?
    let topLevelProviderName: String?
    let topLevelModelId: String?
    let runtimeId: String?
    let runtimeName: String?
    let conversationId: String?
    let parentSessionId: String?
    let continuedFromSessionId: String?
    let source: String?
    let channelCode: String?
    let instruction: String?
    let transcript: String?
    let attachments: [AgentInvocationAttachment]?
    let output: String?
    let spokenSummary: String?
    let bridgeStatus: String?
    let agentSessionId: String?
    let agentSessionThreadId: String?
    let agentSessionStatus: String?
    let agentSessionName: String?
    let createdAt: String?
    let updatedAt: String?
    let error: String?
}

struct AgentRuntimeStatus: Equatable, Sendable {
    let ping: AgentRuntimePing
    let activities: [AgentRuntimeActivitySnapshot]
}

enum AgentRuntimeClientError: LocalizedError, Sendable {
    case missingNodeRuntime
    case missingNodeExecutable
    case runtimeFailed(String)
    case runtimeTimedOut
    case invalidResponse(String)
    case taskFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingNodeRuntime:
            return "Agent node runtime was not found."
        case .missingNodeExecutable:
            return "Bun or Node.js was not found."
        case .runtimeFailed(let detail):
            return "Agent node runtime failed: \(detail)"
        case .runtimeTimedOut:
            return "Agent node runtime timed out."
        case .invalidResponse(let detail):
            return "Agent node runtime returned an invalid response: \(detail)"
        case .taskFailed(let detail):
            return detail
        }
    }
}

actor AgentRuntimeClient {
    static let shared = AgentRuntimeClient()

    private let defaultTimeoutMs = 10_000
    private let invokeTimeoutMs = 30_000
    private let activityStatusTimeoutMs = 30_000
    /// Outlasts the runtime's own task timeout so its error, not ours, reaches the user.
    private let taskTimeoutMs = 180_000

    func ping() async -> AgentRuntimePing? {
        do {
            let response = try await send(NodeRuntimeRequest(op: "ping"))
            return try runtimePing(from: response)
        } catch {
            agentRuntimeClientLog.debug("Agent runtime ping failed", detail: error.localizedDescription)
            return nil
        }
    }

    func status() async throws -> AgentRuntimeStatus {
        let response = try await send(NodeRuntimeRequest(op: "status"))
        return AgentRuntimeStatus(
            ping: try runtimePing(from: response),
            activities: response.activities ?? response.jobs ?? []
        )
    }

    func invoke(_ invocation: AgentInvocation) async throws -> AgentRuntimeResult {
        let response = try await send(
            NodeRuntimeRequest(op: "invoke", invocation: invocation),
            timeoutMs: invokeTimeoutMs
        )
        guard let activity = response.activity ?? response.job else {
            throw AgentRuntimeClientError.invalidResponse("Missing activity object.")
        }

        return AgentRuntimeResult(
            ack: activity.ack,
            sessionId: activity.sessionId,
            providerId: activity.providerId,
            modelId: activity.modelId,
            jobState: AgentJobState(rawValue: activity.state) ?? .acked
        )
    }

    /// Run a short task and return its text. An agent session answers first
    /// (a harness found on this Mac, driven through agent-sessions; Scout's
    /// broker is never in the path). When none is installed or the session
    /// fails, a saved key answers, and when that fails too, Apple's on-device
    /// model. A fallback sets `routing.note` for the line beside the result.
    func runTask(_ task: TalkieAgentTask) async throws -> TalkieAgentTaskResult {
        let response: NodeRuntimeResponse
        do {
            response = try await send(NodeRuntimeRequest(op: "runTask", task: task), timeoutMs: taskTimeoutMs)
        } catch AgentRuntimeClientError.runtimeFailed(let detail) {
            throw AgentRuntimeClientError.taskFailed(detail)
        } catch AgentRuntimeClientError.missingNodeRuntime, AgentRuntimeClientError.missingNodeExecutable {
            // No runtime means no session either.
            return try await runWithoutSession(task, rule: -1, failed: nil)
        }
        if response.onDevice == true {
            let rule = response.routing?.rule ?? -1
            // A rule that names on-device skips the keys.
            if response.routing?.route == "on-device", response.routingReason == "rule" {
                return try await runOnDevice(task, rule: rule, note: nil)
            }
            return try await runWithoutSession(task, rule: rule, failed: response.routing?.failed)
        }
        guard let text = response.text, let routing = response.routing else {
            throw AgentRuntimeClientError.invalidResponse("Missing task text.")
        }
        return TalkieAgentTaskResult(text: text, routing: routing)
    }

    /// The catalog of harnesses, models and efforts, with readiness on this
    /// Mac, as JSON (the runtime's `runtimes` op).
    func runtimes() async throws -> Data {
        let data = try await sendData(NodeRuntimeRequest(op: "runtimes"), timeoutMs: defaultTimeoutMs)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["ok"] as? Bool == true,
              let runtimes = root["runtimes"]
        else {
            throw AgentRuntimeClientError.invalidResponse("The runtime returned no catalog.")
        }
        return try JSONSerialization.data(withJSONObject: runtimes)
    }

    /// No session answered: a saved key if one resolves, then on-device.
    /// `failed` names the harness whose session failed, for the note.
    private func runWithoutSession(_ task: TalkieAgentTask, rule: Int, failed: String?) async throws -> TalkieAgentTaskResult {
        let started = Date()
        let options = LLMGenerationOptions(temperature: 0.4, maxTokens: 4096, systemPrompt: task.system)
        let registry = LLMProviderRegistry.shared
        if !IntelligenceOverride.noHarnessNoKey,
           let keyed = await registry.firstAvailableProvider(),
           keyed.provider.id != LLMAppleOnDeviceProvider.providerId {
            do {
                let result = try await LLMOnDeviceFallback.generate(
                    provider: keyed.provider,
                    model: keyed.modelId,
                    prompt: task.prompt,
                    options: options
                )
                let keyAnswered = !result.fellBack
                let note: String? = if keyAnswered {
                    failed.map { "\($0) failed; answered with \(keyed.provider.name)" }
                } else if let failed {
                    "\(failed) and the \(keyed.provider.name) key failed; answered on-device"
                } else {
                    result.note
                }
                return TalkieAgentTaskResult(
                    text: result.text,
                    routing: .init(
                        rule: rule,
                        route: keyAnswered ? "key" : "on-device",
                        answeredBy: keyAnswered
                            ? "\(keyed.provider.name) · \(result.modelId)"
                            : Self.onDeviceLabel,
                        ms: Int(Date().timeIntervalSince(started) * 1000),
                        failed: failed,
                        note: note
                    )
                )
            } catch {
                throw AgentRuntimeClientError.taskFailed(error.localizedDescription)
            }
        }
        return try await runOnDevice(
            task,
            rule: rule,
            note: failed.map { "\($0) failed; answered on-device" } ?? "No harness or key set up; answered on-device"
        )
    }

    private static let onDeviceLabel = "Apple Intelligence · On-device"

    /// Apple's on-device model, the last step of the chain.
    func runOnDevice(_ task: TalkieAgentTask, rule: Int, note: String?) async throws -> TalkieAgentTaskResult {
        let started = Date()
        let provider = LLMAppleOnDeviceProvider()
        if let reason = LLMAppleOnDeviceProvider.unavailableReason {
            throw AgentRuntimeClientError.taskFailed(
                "No harness or key could answer, and the on-device model can't run: \(reason)."
            )
        }
        let text = try await provider.generate(
            prompt: task.prompt,
            model: LLMAppleOnDeviceProvider.modelId,
            options: LLMGenerationOptions(temperature: 0.4, maxTokens: 4096, systemPrompt: task.system)
        )
        guard !text.isEmpty else {
            throw AgentRuntimeClientError.taskFailed("The on-device model returned no text.")
        }
        return TalkieAgentTaskResult(
            text: text,
            routing: .init(
                rule: rule,
                route: "on-device",
                answeredBy: Self.onDeviceLabel,
                ms: Int(Date().timeIntervalSince(started) * 1000),
                note: note
            )
        )
    }

    func activityStatus(sessionId: String) async throws -> AgentRuntimeActivitySnapshot? {
        let response = try await send(
            NodeRuntimeRequest(op: "activityStatus", sessionId: sessionId),
            timeoutMs: activityStatusTimeoutMs
        )
        return response.activity ?? response.job
    }

    func cancel(sessionId: String) async {
        do {
            _ = try await send(NodeRuntimeRequest(op: "cancelInvocation", sessionId: sessionId))
        } catch {
            agentRuntimeClientLog.warning(
                "Agent runtime cancel failed",
                detail: "session=\(sessionId) error=\(error.localizedDescription)"
            )
        }
    }
}

private extension AgentRuntimeClient {
    struct NodeRuntimeRequest: Encodable {
        let op: String
        var invocation: AgentInvocation?
        var sessionId: String?
        var task: TalkieAgentTask?

        init(op: String, invocation: AgentInvocation? = nil, sessionId: String? = nil, task: TalkieAgentTask? = nil) {
            self.op = op
            self.invocation = invocation
            self.sessionId = sessionId
            self.task = task
        }
    }

    struct NodeRuntimeResponse: Decodable {
        let ok: Bool
        let error: String?
        let pid: Int?
        let version: String?
        let runtime: RuntimeInfo?
        let agents: [AgentRuntimeAgentSnapshot]?
        let activity: AgentRuntimeActivitySnapshot?
        let activities: [AgentRuntimeActivitySnapshot]?
        let job: AgentRuntimeActivitySnapshot?
        let jobs: [AgentRuntimeActivitySnapshot]?
        let text: String?
        let routing: TalkieAgentTaskResult.Routing?
        /// No session answered; this process runs the rest of the chain
        /// (a saved key, then Apple's on-device model).
        let onDevice: Bool?
        let rawRouting: RawRouting?

        var routingReason: String? { rawRouting?.reason }

        struct RawRouting: Decodable {
            let reason: String?
        }

        enum CodingKeys: String, CodingKey {
            case ok, error, pid, version, runtime, agents, activity, activities, job, jobs, text, routing, onDevice
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            ok = try container.decode(Bool.self, forKey: .ok)
            error = try container.decodeIfPresent(String.self, forKey: .error)
            pid = try container.decodeIfPresent(Int.self, forKey: .pid)
            version = try container.decodeIfPresent(String.self, forKey: .version)
            runtime = try container.decodeIfPresent(RuntimeInfo.self, forKey: .runtime)
            agents = try container.decodeIfPresent([AgentRuntimeAgentSnapshot].self, forKey: .agents)
            activity = try container.decodeIfPresent(AgentRuntimeActivitySnapshot.self, forKey: .activity)
            activities = try container.decodeIfPresent([AgentRuntimeActivitySnapshot].self, forKey: .activities)
            job = try container.decodeIfPresent(AgentRuntimeActivitySnapshot.self, forKey: .job)
            jobs = try container.decodeIfPresent([AgentRuntimeActivitySnapshot].self, forKey: .jobs)
            text = try container.decodeIfPresent(String.self, forKey: .text)
            routing = try container.decodeIfPresent(TalkieAgentTaskResult.Routing.self, forKey: .routing)
            onDevice = try container.decodeIfPresent(Bool.self, forKey: .onDevice)
            rawRouting = try container.decodeIfPresent(RawRouting.self, forKey: .routing)
        }
    }

    struct RuntimeInfo: Decodable {
        let id: String
        let name: String
        let capabilities: [String]
        let scoutBridge: AgentScoutBridgeStatus?
        let agents: [AgentRuntimeAgentSnapshot]?
    }

    struct Invocation: Sendable {
        let executableURL: URL
        let arguments: [String]
        let currentDirectoryURL: URL
    }

    final class ProcessBox: @unchecked Sendable {
        let process: Process

        init(_ process: Process) {
            self.process = process
        }
    }

    private final class FileHandleBox: @unchecked Sendable {
        let handle: FileHandle

        init(_ handle: FileHandle) {
            self.handle = handle
        }
    }

    func send(_ request: NodeRuntimeRequest, timeoutMs: Int? = nil) async throws -> NodeRuntimeResponse {
        let stdoutData = try await sendData(request, timeoutMs: timeoutMs)
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        do {
            let response = try JSONDecoder().decode(NodeRuntimeResponse.self, from: stdoutData)
            if response.ok {
                return response
            }
            throw AgentRuntimeClientError.runtimeFailed(response.error ?? "Unknown runtime error.")
        } catch let error as AgentRuntimeClientError {
            throw error
        } catch {
            throw AgentRuntimeClientError.invalidResponse(stdout.isEmpty ? error.localizedDescription : stdout)
        }
    }

    /// One request to a fresh runtime process; its stdout on a clean exit.
    func sendData(_ request: NodeRuntimeRequest, timeoutMs: Int? = nil) async throws -> Data {
        let invocation = try resolveInvocation()
        let process = Process()
        let processBox = ProcessBox(process)
        process.executableURL = invocation.executableURL
        process.arguments = invocation.arguments
        process.currentDirectoryURL = invocation.currentDirectoryURL
        process.environment = runtimeEnvironment()

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutTask = Task { try await collectOutput(from: stdoutPipe.fileHandleForReading) }
        let stderrTask = Task { try await collectOutput(from: stderrPipe.fileHandleForReading) }

        do {
            try process.run()
        } catch {
            stdoutTask.cancel()
            stderrTask.cancel()
            throw error
        }

        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            var data = try encoder.encode(request)
            data.append(0x0A)
            try stdinPipe.fileHandleForWriting.write(contentsOf: data)
            try stdinPipe.fileHandleForWriting.close()
        } catch {
            process.terminate()
            stdoutTask.cancel()
            stderrTask.cancel()
            throw error
        }

        let exitCode = try await awaitTermination(of: processBox, timeoutMs: timeoutMs ?? defaultTimeoutMs)
        let stdoutData = try await stdoutTask.value
        let stderrData = try await stderrTask.value
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""

        guard exitCode == 0 else {
            let detail = stderr.isEmpty ? stdout : stderr
            throw AgentRuntimeClientError.runtimeFailed(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return stdoutData
    }

    func runtimePing(from response: NodeRuntimeResponse) throws -> AgentRuntimePing {
        guard let runtime = response.runtime else {
            throw AgentRuntimeClientError.invalidResponse("Missing runtime object.")
        }

        return AgentRuntimePing(
            pid: response.pid,
            version: response.version ?? "0.0.0",
            runtimeId: runtime.id,
            runtimeName: runtime.name,
            capabilities: Set(runtime.capabilities.compactMap(AgentRuntimeCapability.init(rawValue:))),
            scoutBridge: runtime.scoutBridge ?? .pending,
            agents: runtime.agents ?? response.agents ?? []
        )
    }

    func resolveInvocation() throws -> Invocation {
        // The runtime compiled into Contents/Helpers needs no Bun or Node.
        // TALKIE_AGENT_RUNTIME_NODE still forces the script, for editing it live.
        let environment = ProcessInfo.processInfo.environment
        if (environment["TALKIE_AGENT_RUNTIME_NODE"] ?? environment["TALKIE_WALKIE_RUNTIME_NODE"] ?? "").isEmpty,
           let tools = Self.embeddedToolsURL {
            return Invocation(
                executableURL: tools,
                arguments: ["agent-runtime"],
                currentDirectoryURL: tools.deletingLastPathComponent()
            )
        }

        guard let runtimeURL = resolveRuntimeURL() else {
            throw AgentRuntimeClientError.missingNodeRuntime
        }

        if let bunURL = ExecutableResolver.resolve("bun") {
            return Invocation(
                executableURL: bunURL,
                arguments: [runtimeURL.path(percentEncoded: false)],
                currentDirectoryURL: runtimeURL.deletingLastPathComponent()
            )
        }

        if let nodeURL = ExecutableResolver.resolve("node") {
            return Invocation(
                executableURL: nodeURL,
                arguments: [runtimeURL.path(percentEncoded: false)],
                currentDirectoryURL: runtimeURL.deletingLastPathComponent()
            )
        }

        if FileManager.default.isExecutableFile(atPath: "/usr/bin/env") {
            return Invocation(
                executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                arguments: ["node", runtimeURL.path(percentEncoded: false)],
                currentDirectoryURL: runtimeURL.deletingLastPathComponent()
            )
        }

        throw AgentRuntimeClientError.missingNodeExecutable
    }

    /// Contents/Helpers/talkie-tools: the agent runtime with agent-sessions
    /// compiled in (TalkieAgent/EmbeddedTools).
    static var embeddedToolsURL: URL? {
        let url = Bundle.main.bundleURL.appending(path: "Contents/Helpers/talkie-tools")
        return FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    func runtimeEnvironment() -> [String: String] {
        var environment = ExecutableResolver.enrichedEnvironment()

        if IntelligenceOverride.noHarnessNoKey {
            environment["TALKIE_DEBUG_NO_HARNESS_NO_KEY"] = "1"
        }
        // Agent sessions start here, never inside the app bundle.
        if environment["TALKIE_AGENT_WORKSPACE"] == nil {
            let home = TalkieEnvironment.current.appSupportDirectory.appending(path: "Agent", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            environment["TALKIE_AGENT_WORKSPACE"] = home.path(percentEncoded: false)
        }

        if environment["TALKIE_AGENT_EXECUTOR_CWD"] == nil,
           environment["TALKIE_WALKIE_EXECUTOR_CWD"] == nil,
           let workspaceURL = resolveSourceWorkspaceURL() {
            environment["TALKIE_AGENT_EXECUTOR_CWD"] = workspaceURL.path(percentEncoded: false)
        }

        if let codexPath = ExecutableResolver.resolvePath("codex") {
            environment["OPENSCOUT_CODEX_BIN"] = environment["OPENSCOUT_CODEX_BIN"] ?? codexPath
            environment["CODEX_BIN"] = environment["CODEX_BIN"] ?? codexPath
        }

        return environment
    }

    func resolveSourceWorkspaceURL() -> URL? {
        let fileManager = FileManager.default
        var candidate = URL(fileURLWithPath: #filePath)

        for _ in 0..<12 {
            candidate.deleteLastPathComponent()
            let hasAgentInstructions = fileManager.fileExists(
                atPath: candidate.appending(path: "AGENTS.md").path(percentEncoded: false)
            )
            let hasMacApps = fileManager.fileExists(
                atPath: candidate.appending(path: "apps/macos").path(percentEncoded: false)
            )

            if hasAgentInstructions && hasMacApps {
                return candidate
            }
        }

        return nil
    }

    func resolveRuntimeURL() -> URL? {
        let fileManager = FileManager.default

        let environment = ProcessInfo.processInfo.environment
        if let override = environment["TALKIE_AGENT_RUNTIME_NODE"] ?? environment["TALKIE_WALKIE_RUNTIME_NODE"],
           !override.isEmpty,
           fileManager.fileExists(atPath: override) {
            return URL(fileURLWithPath: override)
        }

        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appending(path: "Runtime/node/index.mjs"))
        }

        let sourceFileURL = URL(fileURLWithPath: #filePath)
        let appSourceURL = sourceFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(appSourceURL.appending(path: "Runtime/node/index.mjs"))

        return candidates.first { fileManager.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    func awaitTermination(of processBox: ProcessBox, timeoutMs: Int) async throws -> Int32 {
        return try await withThrowingTaskGroup(of: Int32.self) { group in
            group.addTask {
                while processBox.process.isRunning {
                    try await Task.sleep(for: .milliseconds(25))
                }
                return processBox.process.terminationStatus
            }

            group.addTask {
                try await Task.sleep(for: .milliseconds(timeoutMs))
                if processBox.process.isRunning {
                    processBox.process.terminate()
                }
                throw AgentRuntimeClientError.runtimeTimedOut
            }

            defer { group.cancelAll() }

            guard let result = try await group.next() else {
                throw AgentRuntimeClientError.invalidResponse("Process ended without a termination result.")
            }

            return result
        }
    }

    /// Drains a pipe to EOF in buffer-sized chunks, off the actor.
    ///
    /// `handle.bytes` suspends once per byte and hops the actor's serial
    /// executor each time. A `status` response carrying the activity list runs
    /// ~90KB, so that drain cannot keep the 64KB pipe buffer clear: the child
    /// blocks writing stdout, never exits, and `awaitTermination` times out.
    /// The runtime then reads as offline even though it answered in 0.07s.
    nonisolated func collectOutput(from handle: FileHandle) async throws -> Data {
        let box = FileHandleBox(handle)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var data = Data()
                while true {
                    let chunk = box.handle.availableData
                    if chunk.isEmpty { break }
                    data.append(chunk)
                }
                continuation.resume(returning: data)
            }
        }
    }
}
