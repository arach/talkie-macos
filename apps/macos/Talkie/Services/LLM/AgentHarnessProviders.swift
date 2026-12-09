//
//  AgentHarnessProviders.swift
//  Talkie
//
//  Providers that run on the agents you already have instead of API keys.
//  An agent session in TalkieAgent drives a ready harness (Claude Code,
//  Codex, OpenCode) on your own subscriptions; Herdr prompts an agent already live in a pane.
//  Both are agent turns — seconds, not milliseconds — so they suit roles
//  like Coding, and the catalog never picks them automatically.
//

import Foundation
import TalkieKit

private let log = Log(.system)

// MARK: - CLI runner

private enum AgentCLI {
    struct Output {
        let stdout: Data
        let stderr: String
        let status: Int32
    }

    /// Where agent sessions start — Talkie's durable agent home.
    static var workingDirectory: URL {
        let url = TalkieEnvironment.current.appSupportDirectory
            .appending(path: "Agent", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func run(
        _ executable: URL,
        _ arguments: [String],
        timeout: TimeInterval,
        environment: [String: String]? = nil
    ) async throws -> Output {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = workingDirectory
            process.environment = environment ?? ExecutableResolver.enrichedEnvironment()

            // Stdout goes to a file, not a pipe: Node CLIs exit before a pipe
            // drains, so anything past the first 64KB (a runtime catalog) is lost.
            let stdoutURL = FileManager.default.temporaryDirectory
                .appending(path: "talkie-agent-cli-\(UUID().uuidString).out")
            FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
            defer { try? FileManager.default.removeItem(at: stdoutURL) }
            let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
            defer { try? stdoutHandle.close() }

            let stderrPipe = Pipe()
            process.standardOutput = stdoutHandle
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            try process.run()

            let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)

            // Drain stderr before waiting so a chatty child can't deadlock.
            let stderr = String(decoding: (try stderrPipe.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
            process.waitUntilExit()
            deadline.cancel()
            let stdout = (try? Data(contentsOf: stdoutURL)) ?? Data()

            return Output(stdout: stdout, stderr: stderr, status: process.terminationStatus)
        }.value
    }

    static func json(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func singleChunk(_ work: @escaping () async throws -> String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    continuation.yield(try await work())
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func prompt(_ prompt: String, options: GenerationOptions) -> String {
        guard let system = options.systemPrompt, !system.isEmpty else { return prompt }
        return "\(system)\n\n\(prompt)"
    }
}

// MARK: - Agent sessions

/// Generation through an agent session in TalkieAgent: the agent-sessions
/// runtime drives Claude Code, Codex or OpenCode directly, with no Scout
/// broker in the path. Models are the harness/model pairs the runtime catalog
/// lists as ready on this Mac. The id stays "scout" so saved picks survive.
class ScoutProvider: LLMProvider {
    let id = "scout"
    let name = "Agent session"

    var isAvailable: Bool {
        get async { (try? await runtimeCatalog())?.harnesses.isEmpty == false }
    }

    var models: [LLMModel] {
        get async throws {
            guard let catalog = try await runtimeCatalog() else { return [] }
            return catalog.harnesses.flatMap { harness -> [LLMModel] in
                guard !harness.models.isEmpty else {
                    // Harnesses without a model catalog run on their own default.
                    return [model(id: harness.id, displayName: harness.label)]
                }
                return harness.models.map { entry in
                    model(id: "\(harness.id)/\(entry.id)", displayName: "\(entry.label) · \(harness.label)")
                }
            }
        }
    }

    /// The ready harnesses with their models and effort ladder, from the
    /// Agent's runtime catalog. Nil when the Agent is not running.
    func runtimeCatalog() async throws -> ScoutRuntimeCatalog? {
        guard let data = await ServiceManager.shared.agent.agentRuntimes(),
              let capabilities = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return ScoutRuntimeCatalog(capabilities: capabilities)
    }

    private func model(id: String, displayName: String) -> LLMModel {
        LLMModel(
            id: id,
            name: id,
            displayName: displayName,
            size: "Agent",
            type: .cloud,
            provider: self.id,
            downloadURL: nil,
            isInstalled: true
        )
    }

    /// `model` is "claude/claude-opus-5-5" or a bare harness id. Harness ids
    /// never contain "/", so the first one splits; model ids may keep theirs
    /// ("opencode/opencode-go/glm-5.2").
    func generate(prompt: String, model: String, options: GenerationOptions) async throws -> String {
        let parts = model.split(separator: "/", maxSplits: 1).map(String.init)
        return try await generate(
            prompt: prompt,
            harness: parts[0],
            model: parts.count > 1 ? parts[1] : nil,
            effort: nil,
            options: options
        ).text
    }

    /// A task pinned to one harness, optionally a model and effort. A failed
    /// session falls back to a saved key, then on-device, and the result's
    /// `routing.note` says so.
    func generate(
        prompt: String,
        harness: String,
        model: String?,
        effort: String?,
        options: GenerationOptions,
        kind: String = "generate"
    ) async throws -> TalkieAgentTaskResult {
        let result = try await ServiceManager.shared.agent.runAgentTask(
            TalkieAgentTask(
                kind: kind,
                prompt: prompt,
                system: options.systemPrompt,
                harness: harness,
                model: model,
                effort: effort
            )
        )
        log.info("Agent task → \(result.routing.answeredBy ?? result.routing.route) in \(result.routing.ms) ms")
        return result
    }

    func streamGenerate(prompt: String, model: String, options: GenerationOptions) async throws -> AsyncThrowingStream<String, Error> {
        AgentCLI.singleChunk { try await self.generate(prompt: prompt, model: model, options: options) }
    }
}

// MARK: - Agent runtime catalog

/// What the Agent's runtime catalog says can run here: ready harnesses, the
/// models each one takes, and the effort ladder. Empty model and effort mean the
/// harness's own default.
struct ScoutRuntimeCatalog: Equatable {
    struct Model: Equatable {
        let id: String
        let label: String
        /// "Opus" and "5.5" when the catalog splits the name; nil otherwise.
        let family: String?
        let version: String?
        let detail: String?
        let isDefault: Bool
    }

    struct Harness: Equatable {
        let id: String
        let label: String
        let models: [Model]
        let defaultModel: String?
        let defaultEffort: String?
    }

    struct Effort: Equatable {
        let id: String
        let label: String
        let harnesses: [String]
    }

    let harnesses: [Harness]
    let efforts: [Effort]
    /// The catalog's default harness.
    let defaultHarness: String?

    init(capabilities: [String: Any]) {
        let catalog = capabilities["models"] as? [[String: Any]] ?? []
        let defaults = capabilities["defaultsByHarness"] as? [String: [String: Any]] ?? [:]

        harnesses = (capabilities["harnesses"] as? [[String: Any]] ?? [])
            .filter { $0["ready"] as? Bool == true }
            .compactMap { entry in
                guard let id = entry["id"] as? String else { return nil }
                let models = catalog
                    .filter { ($0["harnesses"] as? [String])?.contains(id) == true }
                    .compactMap { model -> Model? in
                        guard let modelId = model["id"] as? String else { return nil }
                        return Model(
                            id: modelId,
                            label: model["label"] as? String ?? modelId,
                            family: model["family"] as? String,
                            version: model["version"] as? String,
                            detail: (model["presentation"] as? [String: Any])?["detail"] as? String,
                            isDefault: model["isDefault"] as? Bool ?? false
                        )
                    }
                return Harness(
                    id: id,
                    label: entry["label"] as? String ?? id,
                    models: models,
                    defaultModel: defaults[id]?["model"] as? String,
                    defaultEffort: defaults[id]?["reasoningEffort"] as? String
                )
            }

        efforts = (capabilities["efforts"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let id = entry["id"] as? String else { return nil }
            return Effort(
                id: id,
                label: entry["label"] as? String ?? id,
                harnesses: entry["harnesses"] as? [String] ?? []
            )
        }

        defaultHarness = (capabilities["defaults"] as? [String: Any])?["harness"] as? String
    }
}

// MARK: - Herdr

/// Prompts an agent already running in a Herdr pane. Models are the live
/// agents (`herdr agent list`); the reply is read back from the pane, so it
/// carries whatever the agent printed for that turn.
class HerdrProvider: LLMProvider {
    let id = "herdr"
    let name = "Herdr"

    private let turnTimeout: TimeInterval = 600
    private let readLines = 400

    private var executable: URL? { ExecutableResolver.resolve("herdr") }

    /// Available only while a Herdr server is up with agents in it.
    var isAvailable: Bool {
        get async { (try? await liveAgents().isEmpty == false) ?? false }
    }

    var models: [LLMModel] {
        get async throws {
            try await liveAgents().map { agent in
                LLMModel(
                    id: agent.target,
                    name: agent.target,
                    displayName: agent.displayName,
                    size: "Agent",
                    type: .local,
                    provider: id,
                    downloadURL: nil,
                    isInstalled: true
                )
            }
        }
    }

    private struct LiveAgent {
        let target: String
        let displayName: String
    }

    private func liveAgents() async throws -> [LiveAgent] {
        guard let executable else { return [] }
        let output = try await AgentCLI.run(executable, ["agent", "list"], timeout: 10)
        guard output.status == 0,
              let root = AgentCLI.json(output.stdout),
              let result = root["result"] as? [String: Any],
              let agents = result["agents"] as? [[String: Any]]
        else { return [] }

        return agents.compactMap { agent in
            // Agent commands take a live name or the hosting pane id.
            guard let target = (agent["name"] as? String) ?? (agent["pane_id"] as? String) else { return nil }
            let kind = (agent["display_agent"] as? String) ?? (agent["agent"] as? String)
            let label = (agent["name"] as? String) ?? (agent["title"] as? String) ?? target
            return LiveAgent(target: target, displayName: kind.map { "\(label) · \($0)" } ?? label)
        }
    }

    func generate(prompt: String, model: String, options: GenerationOptions) async throws -> String {
        guard let executable else { throw LLMError.providerNotAvailable(name) }
        let readArgs = ["agent", "read", model, "--source", "recent-unwrapped", "--lines", String(readLines)]

        let before = try await AgentCLI.run(executable, readArgs, timeout: 10)
        let prompted = try await AgentCLI.run(
            executable,
            ["agent", "prompt", model, AgentCLI.prompt(prompt, options: options),
             "--wait", "--timeout", String(Int(turnTimeout * 1000))],
            timeout: turnTimeout + 30
        )
        guard prompted.status == 0 else {
            throw LLMError.generationFailed("Herdr agent \(model): \(prompted.stderr.suffix(300))")
        }
        let after = try await AgentCLI.run(executable, readArgs, timeout: 10)

        let reply = Self.newOutput(
            before: Self.text(before.stdout),
            after: Self.text(after.stdout),
            prompt: prompt
        )
        guard !reply.isEmpty else {
            throw LLMError.generationFailed("Herdr agent \(model) printed nothing new")
        }
        return reply
    }

    func streamGenerate(prompt: String, model: String, options: GenerationOptions) async throws -> AsyncThrowingStream<String, Error> {
        AgentCLI.singleChunk { try await self.generate(prompt: prompt, model: model, options: options) }
    }

    /// `agent read` answers in JSON when it can; fall back to raw text.
    private static func text(_ data: Data) -> String {
        if let root = AgentCLI.json(data),
           let result = root["result"] as? [String: Any],
           let text = (result["text"] as? String)
            ?? ((result["read"] as? [String: Any])?["text"] as? String) {
            return text
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The pane text the turn added: what follows the echoed prompt, or
    /// failing that, the lines not already on screen before it.
    private static func newOutput(before: String, after: String, prompt: String) -> String {
        let promptTail = prompt.split(separator: "\n").last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if !promptTail.isEmpty, let range = after.range(of: promptTail, options: .backwards) {
            return after[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let seen = Set(before.split(separator: "\n"))
        return after.split(separator: "\n")
            .filter { !seen.contains($0) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
