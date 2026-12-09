//
//  TalkieEditorSupervisor.swift
//  TalkieAgent
//
//  Owns the loopback Workflow Editor service for the lifetime of TalkieAgent.
//

import Darwin
import Foundation
import Security
import TalkieKit

@MainActor
final class TalkieEditorSupervisor {
    struct EndpointManifest: Codable, Equatable {
        let schemaVersion: Int
        let baseURL: String
        let healthPath: String
        let tokenPath: String
        let port: Int
        let pid: Int32
        let environment: String
        let updatedAt: Date
    }

    static let shared = TalkieEditorSupervisor()

    nonisolated static let defaultPort = VoxOperatorTestProfile.port(43_128)
    nonisolated static let endpointFilename = "endpoint.json"
    nonisolated static let tokenFilename = "token"

    private let log = Log(.system)
    private let port: Int
    private let healthyProbeInterval: Duration = .seconds(15)
    private let minimumRestartDelay: Duration = .seconds(2)
    private let maximumRestartDelay: Duration = .seconds(60)
    private let maximumConsecutiveFailures = 3

    private var process: Process?
    private var healthTask: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
    private var consecutiveFailures = 0
    private var restartDelay: Duration = .seconds(2)
    private var isStarting = false
    private var isStopping = false

    init(port: Int = TalkieEditorSupervisor.defaultPort) {
        self.port = port
    }

    func start() async {
        guard !isStarting, !isStopping else { return }
        if let process, process.isRunning { return }

        isStarting = true
        defer { isStarting = false }
        restartTask?.cancel()
        restartTask = nil
        removeStaleEndpointManifest()

        do {
            let dataDirectory = try prepareDataDirectory()
            let token = try loadOrCreateToken(in: dataDirectory)

            guard let bunURL = BunResolver.findBunPath().map({ URL(fileURLWithPath: $0) }) else {
                throw StartupError.missingExecutable("bun")
            }
            guard let sourceDirectory = Self.bundledSourceDirectory(),
                  FileManager.default.fileExists(
                    atPath: sourceDirectory.appending(path: "src/server.ts").path
                  ) else {
                throw StartupError.missingEditorResources
            }
            // The CLI feeds recordings to test runs. The Agent ships its own
            // copy beside the editor; an installed `talkie` is the fallback.
            let bundledCLIURL = sourceDirectory.appending(path: "cli/talkie")
            let talkieCLIURL = FileManager.default.isExecutableFile(atPath: bundledCLIURL.path)
                ? bundledCLIURL
                : ExecutableResolver.resolve("talkie")
            if talkieCLIURL == nil {
                log.warning("talkie CLI not found; workflow test runs cannot load recordings")
            }
            guard let resourceURL = Bundle.main.resourceURL else {
                throw StartupError.missingAgentRuntime
            }
            let agentRuntimeURL = resourceURL.appending(path: "Runtime/node/index.mjs")
            guard FileManager.default.fileExists(atPath: agentRuntimeURL.path) else {
                throw StartupError.missingAgentRuntime
            }
            guard let ownerStartedAt = processStartIdentity(pid: ProcessInfo.processInfo.processIdentifier) else {
                throw StartupError.missingOwnerIdentity
            }

            if await isHealthy(token: token, timeout: 1) {
                throw StartupError.portOccupied(port)
            }

            let child = Process()
            child.executableURL = bunURL
            child.arguments = ["run", "src/server.ts"]
            child.currentDirectoryURL = sourceDirectory

            var environment = ExecutableResolver.enrichedEnvironment()
            environment["TALKIE_EDITOR_DATA"] = dataDirectory.path
            environment["TALKIE_EDITOR_TOKEN"] = token
            environment["TALKIE_EDITOR_PORT"] = String(port)
            if let talkieCLIURL { environment["TALKIE_CLI"] = talkieCLIURL.path }
            environment["TALKIE_EDITOR_AGENT_RUNTIME"] = agentRuntimeURL.path
            environment["TALKIE_EDITOR_NODE"] = bunURL.path
            environment["TALKIE_EDITOR_OWNER_PID"] = String(ProcessInfo.processInfo.processIdentifier)
            environment["TALKIE_EDITOR_OWNER_STARTED_AT"] = ownerStartedAt
            environment["TALKIE_ENV"] = TalkieEnvironment.current.rawValue
            environment["TALKIE_DB"] = TalkieEnvironment.current.appSupportDirectory
                .appending(path: "talkie.sqlite").path
            child.environment = environment

            attachOutput(to: child)
            child.terminationHandler = { [weak self] terminatedProcess in
                Task { @MainActor in
                    self?.processDidTerminate(terminatedProcess)
                }
            }

            try child.run()
            process = child
            log.info("TalkieEditor started: PID \(child.processIdentifier)")

            guard await waitUntilHealthy(token: token) else {
                await stopOwnedProcess(child)
                if process === child { process = nil }
                throw StartupError.healthCheckFailed
            }

            try writeEndpointManifest(
                in: dataDirectory,
                tokenURL: dataDirectory.appending(path: Self.tokenFilename),
                pid: child.processIdentifier
            )
            log.info("TalkieEditor endpoint manifest written: \(endpointURL.path)")
            consecutiveFailures = 0
            restartDelay = minimumRestartDelay
            startHealthLoop(token: token)
        } catch {
            log.error("TalkieEditor failed to start: \(error)")
            scheduleRestart()
        }
    }

    func stop() async {
        guard !isStopping else { return }
        isStopping = true
        healthTask?.cancel()
        healthTask = nil
        restartTask?.cancel()
        restartTask = nil
        if let process {
            // Only the instance that owns an editor may retire the manifest.
            // A second TalkieAgent that boots, sees the LaunchAgent owns XPC,
            // and hands off never started one — and its exit must not strip
            // the endpoint Talkie is reading from under the surviving agent.
            removeEndpointManifest()
            process.terminationHandler = nil
            await stopOwnedProcess(process)
        }
        process = nil
        consecutiveFailures = 0
        restartDelay = minimumRestartDelay
        isStopping = false
    }

    /// Bounded teardown for applicationWillTerminate. The editor belongs to
    /// TalkieAgent, so closing a Talkie editor window does not call this path.
    func stopSync() {
        isStopping = true
        healthTask?.cancel()
        restartTask?.cancel()
        healthTask = nil
        restartTask = nil

        if let process {
            // See `stop()`: a handing-off duplicate owns no editor and must
            // leave the surviving agent's manifest alone.
            removeEndpointManifest()
            process.terminationHandler = nil
            let descendants = descendantProcessIDs(of: process.processIdentifier)
            Darwin.kill(process.processIdentifier, SIGTERM)
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning, Date() < deadline {
                usleep(50_000)
            }
            if process.isRunning {
                terminateCapturedProcessTree(
                    rootPID: process.processIdentifier,
                    descendants: descendants,
                    signal: SIGKILL
                )
            }
        }
        process = nil
    }
}

private extension TalkieEditorSupervisor {
    enum StartupError: LocalizedError {
        case missingExecutable(String)
        case missingEditorResources
        case missingAgentRuntime
        case missingOwnerIdentity
        case healthCheckFailed
        case portOccupied(Int)

        var errorDescription: String? {
            switch self {
            case .missingExecutable(let name):
                return "Required \(name) executable was not found."
            case .missingEditorResources:
                return "Bundled Editor/src/server.ts was not found."
            case .missingAgentRuntime:
                return "Bundled Runtime/node/index.mjs was not found."
            case .missingOwnerIdentity:
                return "TalkieAgent process start identity could not be read."
            case .healthCheckFailed:
                return "Editor did not become healthy before the startup deadline."
            case .portOccupied(let port):
                return "Editor port \(port) is already occupied."
            }
        }
    }

    static func bundledSourceDirectory(bundle: Bundle = .main) -> URL? {
        guard let resourceURL = bundle.resourceURL else { return nil }
        return resourceURL.appending(path: "Editor", directoryHint: .isDirectory)
    }

    var dataDirectory: URL {
        TalkieEnvironment.current.appSupportDirectory
            .appending(path: "Editor", directoryHint: .isDirectory)
    }

    var endpointURL: URL {
        dataDirectory.appending(path: Self.endpointFilename)
    }

    func prepareDataDirectory() throws -> URL {
        let url = dataDirectory
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    func loadOrCreateToken(in directory: URL) throws -> String {
        let tokenURL = directory.appending(path: Self.tokenFilename)
        if let token = try? String(contentsOf: tokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           token.count >= 43 {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
            return token
        }

        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        let token = Data(bytes).base64EncodedString()
        try Data((token + "\n").utf8).write(to: tokenURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
        return token
    }

    func writeEndpointManifest(in directory: URL, tokenURL: URL, pid: Int32) throws {
        let manifest = EndpointManifest(
            schemaVersion: 1,
            baseURL: "http://127.0.0.1:\(port)",
            healthPath: "/api/health",
            tokenPath: tokenURL.path,
            port: port,
            pid: pid,
            environment: TalkieEnvironment.current.rawValue,
            updatedAt: Date()
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var encoded = try encoder.encode(manifest)
        encoded.append(0x0A)
        let url = directory.appending(path: Self.endpointFilename)
        try encoded.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func removeEndpointManifest() {
        guard FileManager.default.fileExists(atPath: endpointURL.path) else { return }
        log.info("TalkieEditor endpoint manifest removed: \(endpointURL.path)")
        try? FileManager.default.removeItem(at: endpointURL)
    }

    /// Drop a manifest whose editor is gone. One whose pid still answers
    /// belongs to a live agent — this instance is about to learn the port
    /// is occupied and back off, so the manifest must survive.
    func removeStaleEndpointManifest() {
        guard let data = try? Data(contentsOf: endpointURL),
              let manifest = try? JSONDecoder().decode(EndpointManifestPid.self, from: data) else {
            removeEndpointManifest()
            return
        }
        if Darwin.kill(manifest.pid, 0) == 0 {
            log.info("TalkieEditor manifest belongs to live PID \(manifest.pid); leaving it")
            return
        }
        removeEndpointManifest()
    }

    private struct EndpointManifestPid: Decodable {
        let pid: Int32
    }

    func waitUntilHealthy(token: String) async -> Bool {
        for _ in 0..<20 {
            if await isHealthy(token: token, timeout: 1) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    func isHealthy(token: String, timeout: TimeInterval) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    func startHealthLoop(token: String) {
        healthTask?.cancel()
        healthTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: healthyProbeInterval)
                guard !Task.isCancelled else { return }

                if await isHealthy(token: token, timeout: 2) {
                    consecutiveFailures = 0
                    continue
                }

                consecutiveFailures += 1
                log.warning(
                    "TalkieEditor health check failed (\(consecutiveFailures)/\(maximumConsecutiveFailures))"
                )
                if consecutiveFailures >= maximumConsecutiveFailures {
                    removeEndpointManifest()
                    if let process {
                        process.terminationHandler = nil
                        await stopOwnedProcess(process)
                        self.process = nil
                    }
                    scheduleRestart()
                    return
                }
            }
        }
    }

    func processDidTerminate(_ terminatedProcess: Process) {
        guard process === terminatedProcess else { return }
        let status = terminatedProcess.terminationStatus
        process = nil
        removeEndpointManifest()
        log.warning("TalkieEditor exited with code \(status)")
        guard !isStopping else { return }
        scheduleRestart()
    }

    func scheduleRestart() {
        guard !isStopping, restartTask == nil else { return }
        let delay = restartDelay
        restartDelay = min(restartDelay * 2, maximumRestartDelay)
        restartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            restartTask = nil
            await start()
        }
    }

    func attachOutput(to child: Process) {
        let stdout = Pipe()
        let stderr = Pipe()
        child.standardOutput = stdout
        child.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.logOutput(handle.availableData, level: .debug)
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.logOutput(handle.availableData, level: .warning)
        }
    }

    enum OutputLevel: Sendable {
        case debug
        case warning
    }

    nonisolated func logOutput(_ data: Data, level: OutputLevel) {
        guard !data.isEmpty,
              let output = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !output.isEmpty else { return }
        Task { @MainActor [weak self] in
            switch level {
            case .debug: self?.log.debug("TalkieEditor stdout: \(output)")
            case .warning: self?.log.warning("TalkieEditor stderr: \(output)")
            }
        }
    }

    func stopOwnedProcess(_ ownedProcess: Process) async {
        guard ownedProcess.isRunning else { return }
        let descendants = descendantProcessIDs(of: ownedProcess.processIdentifier)
        Darwin.kill(ownedProcess.processIdentifier, SIGTERM)
        for _ in 0..<20 {
            if !ownedProcess.isRunning { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if ownedProcess.isRunning {
            terminateCapturedProcessTree(
                rootPID: ownedProcess.processIdentifier,
                descendants: descendants,
                signal: SIGKILL
            )
        }
    }

    func terminateCapturedProcessTree(rootPID: pid_t, descendants: [pid_t], signal: Int32) {
        for pid in descendants.reversed() {
            Darwin.kill(pid, signal)
        }
        Darwin.kill(rootPID, signal)
    }

    func processStartIdentity(pid: pid_t) -> String? {
        let lookup = Process()
        lookup.executableURL = URL(fileURLWithPath: "/bin/ps")
        lookup.arguments = ["-p", String(pid), "-o", "lstart="]
        let output = Pipe()
        lookup.standardOutput = output
        lookup.standardError = Pipe()
        do {
            try lookup.run()
            lookup.waitUntilExit()
            guard lookup.terminationStatus == 0 else { return nil }
            let value = String(
                data: output.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        } catch {
            log.warning("TalkieEditor could not read owner identity", detail: error.localizedDescription)
            return nil
        }
    }

    func descendantProcessIDs(of rootPID: pid_t) -> [pid_t] {
        var discovered: [pid_t] = []
        var pending = [rootPID]
        while let parent = pending.popLast() {
            let childLookup = Process()
            childLookup.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            childLookup.arguments = ["-P", String(parent)]
            let output = Pipe()
            childLookup.standardOutput = output
            childLookup.standardError = Pipe()
            do {
                try childLookup.run()
                childLookup.waitUntilExit()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let children = String(data: data, encoding: .utf8)?
                    .split(separator: "\n")
                    .compactMap { pid_t(String($0)) } ?? []
                discovered.append(contentsOf: children)
                pending.append(contentsOf: children)
            } catch {
                log.warning("TalkieEditor could not inspect child processes", detail: error.localizedDescription)
            }
        }
        return discovered
    }
}
