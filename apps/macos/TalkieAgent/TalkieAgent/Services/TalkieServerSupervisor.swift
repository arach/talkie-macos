//
//  TalkieAgentServerSupervisor.swift
//  TalkieAgent
//
//  Supervises the TalkieServer (Bun/TypeScript) sidecar process.
//  Spawns on agent boot, health-checks periodically, restarts with
//  exponential backoff, and reports status via XPC to Talkie.app.
//

import Foundation
import TalkieKit
import UserNotifications

@MainActor
final class TalkieAgentServerSupervisor {
    enum PairingNotification {
        static let categoryIdentifier = "talkie-agent-bridge-pairing"
        static let approveActionIdentifier = "talkie-agent-bridge-pairing-approve"
        static let rejectActionIdentifier = "talkie-agent-bridge-pairing-reject"
        static let deviceIDUserInfoKey = "talkieBridgeDeviceID"
    }

    private struct PendingPairing: Decodable {
        let deviceId: String
        let name: String
        let requestedAt: String?
    }

    private struct PendingPairingEnvelope: Decodable {
        let pending: [PendingPairing]
    }

    private struct ServerHealthSnapshot: Decodable {
        let status: String
        let version: String
        let hostname: String
        let port: Int
        let mode: String
        let pairingReady: Bool
        let instanceId: String
        let time: Int
        let timestamp: String
    }

    private enum HealthProbeResult {
        case ready
        case conflict(String)
        case notReady
    }

    static let shared = TalkieAgentServerSupervisor()

    private let log = Log(.system)
    private let port = TalkieNetworkPorts.gateway

    // Process
    private var process: Process?
    private var startedAt: Date?

    // Health
    private var healthTimer: Timer?
    private var pairingTimer: Timer?
    private var consecutiveFailures = 0
    private var restartCount = 0
    private var backoffInterval: TimeInterval = 10
    private var lastHealthCheckOk = false
    private var lastError: String?
    private var processState: TalkieAgentServerStatus.ProcessState = .stopped
    private var isRefreshingPairings = false
    private var notifiedPendingPairingIDs: Set<String> = []
    private let pairingRetryPolicy = RetryBackoffPolicy(
        initialDelay: 5,
        maximumDelay: 5 * 60,
        jitterFraction: 0.2
    )
    private var pairingFailureCount = 0
    private var pairingNextEligibleAt: Date?
    private var pairingDormantReason: RetryBackoffPolicy.DormantReason?
    private var pairingRejectedAuthToken: String?
    private var pairingPollingErrorMessage: String?

    // Guards
    private var isStarting = false
    private let maxConsecutiveFailures = 10
    private let healthyProbeInterval: TimeInterval = 30
    private let pairingProbeInterval: TimeInterval = 5
    private let minBackoff: TimeInterval = 10
    private let maxBackoff: TimeInterval = 300
    private let rolloverAdoptionAttempts = 24
    private let rolloverAdoptionDelayMs: UInt64 = 250

    private init() {}

    // MARK: - Public

    var currentStatus: TalkieAgentServerStatus {
        TalkieAgentServerStatus(
            processState: processState,
            pid: process?.processIdentifier,
            uptime: startedAt.map { Date().timeIntervalSince($0) },
            lastHealthCheckOk: lastHealthCheckOk,
            consecutiveFailures: consecutiveFailures,
            restartCount: restartCount,
            lastError: lastError,
            tailscaleReady: false,
            backoffSeconds: consecutiveFailures > 0 ? backoffInterval : nil
        )
    }

    func start() async {
        guard !isStarting else { return }
        if processState == .running, lastHealthCheckOk {
            log.info("TalkieAgentServerSupervisor: server already running")
            startHealthTimer()
            return
        }

        isStarting = true
        defer { isStarting = false }

        log.info("TalkieAgentServerSupervisor: starting")
        updateState(.starting)

        // A healthy bridge may outlive the Agent process that launched it.
        // Adopt it before resolving local development tooling so a missing or
        // relocated checkout cannot turn a live bridge into a false error.
        switch await probeServerHealth(timeout: 2) {
        case .ready:
            log.info("TalkieAgentServerSupervisor: found existing healthy bridge, adopting it")
            markServerRunning()
            startHealthTimer()
            return
        case .conflict(let reason):
            log.error("TalkieServer startup conflict: \(reason)")
            updateState(.error, error: reason)
            return
        case .notReady:
            break
        }

        // Resolve how this build reaches the server before requiring any
        // developer tooling. A shipped build runs the compiled helper embedded
        // in this app and needs neither a checkout nor bun on the machine.
        guard let runtime = Self.resolveRuntime() else {
            #if DEBUG
            log.error("TalkieAgentServerSupervisor: no TalkieServer working tree found; set TALKIE_SERVER_SOURCE_PATH to point at one")
            #else
            log.error("TalkieAgentServerSupervisor: this build ships no TalkieServer helper at \(Self.bundledServerExecutableURL.path)")
            #endif
            updateState(.error, error: "TalkieServer not installed")
            return
        }
        log.info("TalkieAgentServerSupervisor: using \(runtime.description)")

        let launchExecutable: String
        switch runtime {
        case .bundled(let executable):
            launchExecutable = executable.path

        case .checkout(let sourcePath):
            // Only a checkout needs bun and a populated node_modules; the
            // compiled helper carries its runtime and dependencies inside.
            guard let bunPath = BunResolver.findBunPath() else {
                log.error("TalkieAgentServerSupervisor: bun not found")
                updateState(.error, error: "Bun runtime not found")
                return
            }
            launchExecutable = bunPath

            let nodeModules = "\(sourcePath)/node_modules"
            if !FileManager.default.fileExists(atPath: nodeModules) {
                log.info("TalkieAgentServerSupervisor: installing dependencies")
                await installDependencies(bunPath: bunPath, sourcePath: sourcePath)
            }
        }

        // A bridge adopted by an earlier Agent run has no Process handle and
        // can survive that app's termination. During the port migration, stop
        // only a positively identified TalkieServer still holding the legacy
        // gateway port so the old listener does not remain exposed.
        await stopOwnedLegacyGateway(runtime: runtime)

        switch await probeServerHealth(timeout: 2) {
        case .ready:
            log.info("TalkieAgentServerSupervisor: found existing healthy bridge, adopting it")
            markServerRunning()
            startHealthTimer()
            return
        case .conflict(let reason):
            log.error("TalkieServer startup conflict: \(reason)")
            updateState(.error, error: reason)
            return
        case .notReady:
            break
        }

        // The supervised bridge is reachable on local LAN. Agent startup must
        // never launch or revive optional network providers.
        let args = runtime.launchArguments(port: port)
        let instanceID = UUID().uuidString
        // Spawn
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchExecutable)
        proc.arguments = args
        proc.currentDirectoryURL = URL(fileURLWithPath: runtime.workingDirectory)

        var env = ExecutableResolver.enrichedEnvironment()

        env["TALKIE_SERVER_ENABLE_BRIDGE"] = "1"
        env["TALKIE_SERVER_ENABLE_EXTENSIONS"] = "1"
        env["TALKIE_APP_HTTP_PORT"] = String(TalkieNetworkPorts.appHTTP)
        env["TALKIE_AGENT_HTTP_PORT"] = String(TalkieNetworkPorts.agentHTTP)
        env["TALKIE_HEADLESS_PORT"] = String(TalkieNetworkPorts.headless)
        env["TALKIE_ENV"] = TalkieEnvironment.current.rawValue
        env["TALKIE_SHARED_SETTINGS_SUITE"] = TalkieEnvironment.current.sharedSettingsSuite
        env["TALKIE_APP_SUPPORT_PATH"] = TalkieEnvironment.current.appSupportDirectory.path
        env["TALKIE_SETTINGS_CONFIG_PATH"] = TalkieEnvironment.current.appSupportDirectory
            .appending(path: "settings", directoryHint: .isDirectory)
            .appending(path: "config.json")
            .path
        env["TALKIE_SERVER_INSTANCE_ID"] = instanceID
        // The compiled helper cannot find its vendored scripts on its own: they
        // are sealed as bundle resources, not laid out beside the executable.
        if case .bundled = runtime, let resourceDirectory = Bundle.main.resourceURL?.path {
            env["TALKIE_SERVER_RESOURCE_DIR"] = resourceDirectory
        }
        env["TALKIE_COMPUTER_TYPE"] = Self.computerType
        // TLK-039 B9 follow-up: hand provider keys to the server through its
        // spawn environment. This process resolves the shared Keychain
        // silently; the bun server cannot carry entitlements, and its
        // `security` CLI fallback raises the login-keychain ACL prompt on
        // every restart. A handed value IS the keychain-first resolution
        // (mirror fallback included), so the server's ordering is unchanged —
        // it only shells out to `security` for a provider absent here.
        for providerID in TalkieProviderCredentials.mirroredProviderIDs {
            guard let key = TalkieProviderCredentials.resolution(providerID: providerID).value else { continue }
            let account = TalkieCredentialAccount.apiKey(providerID: providerID)
            env["TALKIE_KEYCHAIN_\(account.uppercased())"] = key
        }
        #if DEBUG
        env["TALKIE_DEBUG"] = "1"
        #endif
        proc.environment = env

        // Capture output
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        proc.standardOutput = outputPipe
        proc.standardError = errorPipe

        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                Task { @MainActor in
                    self?.log.debug("TalkieServer stdout: \(text)")
                }
            }
        }
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                Task { @MainActor in
                    self?.log.warning("TalkieServer stderr: \(text)")
                }
            }
        }

        // Termination handler — detect unexpected exits. A zero-code exit may
        // also mean another TalkieServer requested a graceful rollover and is
        // taking ownership of the port, so give the replacement a short window
        // to become healthy before treating it as a crash.
        proc.terminationHandler = { [weak self] terminatedProcess in
            Task { @MainActor in
                await self?.handleProcessTermination(terminatedProcess)
            }
        }

        do {
            try proc.run()
            process = proc
            startedAt = Date()
            log.info("TalkieServer started: PID \(proc.processIdentifier)")

            // Wait for health
            let readiness = await waitForReady(maxAttempts: 10, delayMs: 500)
            var shouldStartHealthTimer = false
            switch readiness {
            case .ready:
                markServerRunning()
                shouldStartHealthTimer = true

            case .conflict(let reason):
                log.error("TalkieServer startup conflict: \(reason)")
                NearbyBridgeAdvertiser.shared.stop()
                proc.terminationHandler = nil
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGTERM)
                }
                process = nil
                startedAt = nil
                updateState(.error, error: reason)

            case .notReady:
                log.error("TalkieServer started but not responding")
                NearbyBridgeAdvertiser.shared.stop()
                updateState(.degraded, error: "Started but not responding to health checks")
                shouldStartHealthTimer = true
            }

            if shouldStartHealthTimer {
                startHealthTimer()
            }
        } catch {
            log.error("TalkieAgentServerSupervisor: failed to start: \(error)")
            switch await probeServerHealth(timeout: 2) {
            case .ready:
                log.info("TalkieAgentServerSupervisor: start failed because bridge is already running, adopting it")
                process = nil
                startedAt = nil
                markServerRunning()
                startHealthTimer()
            case .conflict(let reason):
                updateState(.error, error: reason)
            case .notReady:
                updateState(.error, error: error.localizedDescription)
            }
        }
    }

    func stop() async {
        log.info("TalkieAgentServerSupervisor: stopping")
        stopHealthTimer()
        stopPairingTimer()
        NearbyBridgeAdvertiser.shared.stop()
        updateState(.stopped)

        guard let proc = process, proc.isRunning else {
            process = nil
            startedAt = nil
            return
        }

        // SIGTERM first
        kill(proc.processIdentifier, SIGTERM)

        // Wait up to 3s for graceful exit
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            if !proc.isRunning { break }
        }

        // SIGKILL if still alive
        if proc.isRunning {
            log.warning("TalkieServer didn't exit gracefully, sending SIGKILL")
            kill(proc.processIdentifier, SIGKILL)
        }

        process = nil
        startedAt = nil
    }

    /// Synchronous stop for applicationWillTerminate
    func stopSync() {
        stopHealthTimer()
        stopPairingTimer()
        NearbyBridgeAdvertiser.shared.stop()
        processState = .stopped

        if let proc = process, proc.isRunning {
            kill(proc.processIdentifier, SIGTERM)
            // Brief synchronous wait
            usleep(500_000) // 500ms
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
        process = nil
    }

    func restart() async {
        await stop()
        try? await Task.sleep(for: .seconds(1))
        await start()
    }

    @discardableResult
    func approvePairing(_ deviceID: String) async -> Bool {
        await respondToPairing(deviceID, action: "approve")
    }

    @discardableResult
    func rejectPairing(_ deviceID: String) async -> Bool {
        await respondToPairing(deviceID, action: "reject")
    }

    // MARK: - Health Check

    private func startHealthTimer() {
        stopHealthTimer()
        let interval = consecutiveFailures == 0 ? healthyProbeInterval : backoffInterval
        healthTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                await self?.performHealthCheck()
            }
        }
    }

    private func stopHealthTimer() {
        healthTimer?.invalidate()
        healthTimer = nil
    }

    private func performHealthCheck() async {
        switch await probeServerHealth(timeout: 5) {
        case .ready:
            if processState != .running {
                markServerRunning()
            } else {
                resumePairingPollingIfCredentialChanged()
            }

            startHealthTimer()

        case .conflict(let reason):
            NearbyBridgeAdvertiser.shared.stop()
            stopPairingTimer()
            lastHealthCheckOk = false
            lastError = reason
            process = nil
            startedAt = nil
            stopHealthTimer()
            updateState(.error, error: reason)

        case .notReady:
            await handleHealthFailure("Health check returned non-200 or could not validate server identity")
        }
    }

    private func handleHealthFailure(_ reason: String) async {
        stopPairingTimer()
        consecutiveFailures += 1
        lastHealthCheckOk = false
        lastError = reason

        log.warning("TalkieServer health check failed (\(consecutiveFailures)/\(maxConsecutiveFailures)): \(reason)")

        // Check if process is still alive
        let processAlive = process?.isRunning ?? false

        if !processAlive {
            // Process died — restart with backoff
            process = nil
            startedAt = nil
            updateState(.error, error: reason)

            if consecutiveFailures >= maxConsecutiveFailures {
                log.error("TalkieServer: max failures reached, going dormant")
                return
            }

            scheduleRestart()
        } else {
            // Process alive but not responding
            updateState(.degraded, error: reason)
            backoffInterval = min(backoffInterval * 2, maxBackoff)
            startHealthTimer()
        }
    }

    private func scheduleRestart() {
        backoffInterval = min(backoffInterval * 2, maxBackoff)
        restartCount += 1
        log.info("TalkieServer: scheduling restart in \(backoffInterval)s (attempt \(restartCount))")

        broadcastStatus()

        healthTimer = Timer.scheduledTimer(withTimeInterval: backoffInterval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                await self?.start()
            }
        }
    }

    // MARK: - Process Helpers

    private func stopOwnedLegacyGateway(runtime: TalkieServerRuntime) async {
        guard !VoxOperatorTestProfile.isEnabled else { return }
        let legacyPort = TalkieNetworkPorts.legacyGateway
        guard legacyPort != port else { return }

        let processIDs = await listenerProcessIDs(on: legacyPort)
        for processID in processIDs {
            guard await isOwnedTalkieServerProcess(processID, runtime: runtime) else {
                log.warning("Legacy gateway port \(legacyPort) is occupied by an unrelated process; leaving it untouched")
                continue
            }

            log.info("Stopping migrated TalkieServer on legacy gateway port \(legacyPort): PID \(processID)")
            kill(processID, SIGTERM)

            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(100))
                if kill(processID, 0) != 0 { break }
            }

            if kill(processID, 0) == 0 {
                log.warning("Legacy TalkieServer did not exit gracefully; sending SIGKILL to PID \(processID)")
                kill(processID, SIGKILL)
            }
        }
    }

    private func listenerProcessIDs(on port: Int) async -> [pid_t] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        proc.arguments = ["-nP", "-t", "-iTCP:\(port)", "-sTCP:LISTEN"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()

        do {
            _ = try await Self.runProcess(proc)
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return output
                .components(separatedBy: .newlines)
                .compactMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        } catch {
            log.warning("Could not inspect legacy gateway port \(port): \(error)")
            return []
        }
    }

    private func isOwnedTalkieServerProcess(_ processID: pid_t, runtime: TalkieServerRuntime) async -> Bool {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-p", "\(processID)", "-o", "command="]
        let commandPipe = Pipe()
        ps.standardOutput = commandPipe
        ps.standardError = Pipe()

        let cwd = Process()
        cwd.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        cwd.arguments = ["-a", "-p", "\(processID)", "-d", "cwd", "-Fn"]
        let cwdPipe = Pipe()
        cwd.standardOutput = cwdPipe
        cwd.standardError = Pipe()

        do {
            async let psStatus = Self.runProcess(ps)
            async let cwdStatus = Self.runProcess(cwd)
            guard try await psStatus == 0, try await cwdStatus == 0 else { return false }

            let command = String(
                data: commandPipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            ) ?? ""
            let cwdOutput = String(
                data: cwdPipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            ) ?? ""
            let processWorkingDirectory = cwdOutput
                .components(separatedBy: .newlines)
                .first(where: { $0.hasPrefix("n") })
                .map { String($0.dropFirst()) }

            return runtime.matchesProcess(
                command: command,
                workingDirectory: processWorkingDirectory
            )
        } catch {
            return false
        }
    }

    private func handleProcessTermination(_ terminatedProcess: Process) async {
        let code = terminatedProcess.terminationStatus
        log.warning("TalkieServer exited with code \(code)")
        process = nil
        startedAt = nil

        // Don't restart if we intentionally stopped.
        if processState == .stopped { return }

        if code == 0 {
            switch await waitForReady(maxAttempts: rolloverAdoptionAttempts, delayMs: rolloverAdoptionDelayMs) {
            case .ready:
                log.info("TalkieServer exited cleanly and a replacement bridge is healthy; adopting rollover")
                markServerRunning()
                startHealthTimer()
                return

            case .conflict(let reason):
                NearbyBridgeAdvertiser.shared.stop()
                stopPairingTimer()
                updateState(.error, error: reason)
                return

            case .notReady:
                break
            }
        }

        updateState(.error, error: "Process exited with code \(code)")
        scheduleRestart()
    }

    private func waitForReady(maxAttempts: Int, delayMs: UInt64) async -> HealthProbeResult {
        for attempt in 1...maxAttempts {
            switch await probeServerHealth(timeout: 3) {
            case .ready:
                log.info("TalkieServer ready after \(attempt) attempt(s)")
                return .ready

            case .conflict(let reason):
                return .conflict(reason)

            case .notReady:
                break
            }
            try? await Task.sleep(for: .milliseconds(Int(delayMs)))
        }
        return .notReady
    }

    private func probeServerHealth(timeout: TimeInterval) async -> HealthProbeResult {
        let url = URL(string: "http://localhost:\(port)/health")!

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = timeout
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return .notReady
            }

            let snapshot = try JSONDecoder().decode(ServerHealthSnapshot.self, from: data)
            if !snapshot.pairingReady {
                let occupant = await portOccupantDescription()
                let suffix = occupant.map { " (\($0))" } ?? ""
                return .conflict("Port \(port) is serving a bridge that is not pairable\(suffix). Stop the other bridge before pairing devices.")
            }

            return .ready
        } catch {
            return .notReady
        }
    }

    private func portOccupantDescription() async -> String? {
        do {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            proc.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            _ = try await Self.runProcess(proc)

            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            var pid: String?
            var command: String?

            for line in output.components(separatedBy: .newlines) {
                guard let prefix = line.first else { continue }
                let value = String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                switch prefix {
                case "p" where pid == nil:
                    pid = value
                case "c" where command == nil:
                    command = value
                default:
                    continue
                }
            }

            switch (pid, command) {
            case let (pid?, command?) where !pid.isEmpty && !command.isEmpty:
                return "PID \(pid), \(command)"
            case let (pid?, _):
                return "PID \(pid)"
            case let (_, command?) where !command.isEmpty:
                return command
            default:
                return nil
            }
        } catch {
            return nil
        }
    }

    private func installDependencies(bunPath: String, sourcePath: String) async {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bunPath)
        proc.arguments = ["install", "--ignore-scripts"]
        proc.currentDirectoryURL = URL(fileURLWithPath: sourcePath)
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            let status = try await Self.runProcess(proc)
            if status == 0 {
                log.info("TalkieServer dependencies installed")
            } else {
                log.error("TalkieServer bun install failed with code \(status)")
            }
        } catch {
            log.error("TalkieServer bun install error: \(error)")
        }
    }

    private nonisolated static func runProcess(_ process: Process) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { terminatedProcess in
                continuation.resume(returning: terminatedProcess.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - State

    private func updateState(_ state: TalkieAgentServerStatus.ProcessState, error: String? = nil) {
        processState = state
        lastError = error
        broadcastStatus()
    }

    private func markServerRunning() {
        updateState(.running)
        consecutiveFailures = 0
        backoffInterval = minBackoff
        lastHealthCheckOk = true
        startAdvertiser()
        startPairingTimer()
    }

    // MARK: - Pairing Approval

    private func startPairingTimer() {
        stopPairingTimer()
        resetPairingPollingState(clearError: true)
        Task { @MainActor [weak self] in
            await self?.refreshPendingPairings()
        }
    }

    private func schedulePairingRefresh(after delay: TimeInterval) {
        pairingTimer?.invalidate()
        pairingTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshPendingPairings()
            }
        }
    }

    private func stopPairingTimer() {
        pairingTimer?.invalidate()
        pairingTimer = nil
        notifiedPendingPairingIDs = []
        BridgePairingInbox.shared.replace([])
    }

    private func refreshPendingPairings() async {
        guard processState == .running, !isRefreshingPairings else { return }
        guard pairingPollIsEligible(at: Date()) else { return }
        pairingTimer?.invalidate()
        pairingTimer = nil
        isRefreshingPairings = true
        defer { isRefreshingPairings = false }

        do {
            let (data, response) = try await bridgeRequest(path: "/pair/pending")
            guard (200..<300).contains(response.statusCode) else {
                handlePairingHTTPFailure(data: data, response: response)
                return
            }

            let decoded = try JSONDecoder().decode(PendingPairingEnvelope.self, from: data)
            let pendingIDs = Set(decoded.pending.map(\.deviceId))
            let pairedIDs = Self.pairedDeviceIDs()
            let newPairings = decoded.pending.filter { !notifiedPendingPairingIDs.contains($0.deviceId) }
            let resolvedPairingIDs = notifiedPendingPairingIDs.subtracting(pendingIDs)
            notifiedPendingPairingIDs.formIntersection(pendingIDs)

            BridgePairingInbox.shared.replace(
                decoded.pending.map { pairing in
                    BridgePairingInbox.Request(
                        deviceId: pairing.deviceId,
                        name: pairing.name,
                        requestedAt: pairing.requestedAt.flatMap(TalkieDate.fromISO8601),
                        isExistingDevice: pairedIDs.contains(pairing.deviceId)
                    )
                }
            )

            if !resolvedPairingIDs.isEmpty {
                let notificationIDs = resolvedPairingIDs.map { "talkie-agent-bridge-pairing-\($0)" }
                let center = UNUserNotificationCenter.current()
                center.removeDeliveredNotifications(withIdentifiers: notificationIDs)
                center.removePendingNotificationRequests(withIdentifiers: notificationIDs)
            }

            for pairing in newPairings {
                postPairingNotification(pairing)
                notifiedPendingPairingIDs.insert(pairing.deviceId)
            }
            resetPairingPollingState(clearError: true)
            schedulePairingRefresh(after: pairingProbeInterval)
        } catch {
            if let urlError = error as? URLError,
               urlError.code == .userAuthenticationRequired {
                pausePairingPolling(reason: .authentication, statusCode: nil)
                return
            }
            deferPairingRefresh(after: nil, error: error)
        }
    }

    private func pairingPollIsEligible(at now: Date) -> Bool {
        if let dormantReason = pairingDormantReason {
            switch dormantReason {
            case .authentication, .authorization:
                let currentToken = try? readLocalAuthToken()
                guard currentToken != pairingRejectedAuthToken else { return false }
                resetPairingPollingState(clearError: true)
            case .quota, .requestRejected:
                return false
            }
        }

        guard let pairingNextEligibleAt else { return true }
        return pairingNextEligibleAt <= now
    }

    private func handlePairingHTTPFailure(data: Data, response: HTTPURLResponse) {
        let responseBody = Self.bridgeErrorMessage(from: data)
        let retryAfter = RetryBackoffPolicy.retryAfterDelay(
            headerValue: response.value(forHTTPHeaderField: "Retry-After")
        )
        switch pairingRetryPolicy.disposition(
            statusCode: response.statusCode,
            responseBody: responseBody,
            retryAfter: retryAfter
        ) {
        case .retry(let minimumDelay):
            deferPairingRefresh(
                after: minimumDelay,
                error: HTTPResponseFailure(
                    statusCode: response.statusCode,
                    responseBody: responseBody,
                    retryAfter: retryAfter
                )
            )
        case .dormant(let reason):
            pausePairingPolling(reason: reason, statusCode: response.statusCode)
        }
    }

    private func pausePairingPolling(
        reason: RetryBackoffPolicy.DormantReason,
        statusCode: Int?
    ) {
        pairingFailureCount = 0
        pairingNextEligibleAt = nil
        pairingDormantReason = reason
        pairingRejectedAuthToken = {
            switch reason {
            case .authentication, .authorization: return try? readLocalAuthToken()
            case .quota, .requestRejected: return nil
            }
        }()
        BridgePairingInbox.shared.replace([])

        let message: String
        switch reason {
        case .authentication, .authorization:
            message = "Bridge authorization is out of date. Restart or reconnect Bridge to refresh its local authorization."
        case .quota:
            message = "Bridge pairing checks are paused because the server reported an exhausted quota."
        case .requestRejected:
            let status = statusCode.map { "HTTP \($0)" } ?? "a rejected request"
            message = "Bridge pairing checks stopped after \(status). Restart Bridge after resolving the server error."
        }
        pairingPollingErrorMessage = message
        lastError = message
        log.error(
            "TalkieAgentServerSupervisor: pairing polling is dormant",
            detail: "status=\(statusCode.map { String($0) } ?? "none") reason=\(reason.rawValue)"
        )
        broadcastStatus()
    }

    private func deferPairingRefresh(after minimumDelay: TimeInterval?, error: Error) {
        pairingFailureCount += 1
        let delay = pairingRetryPolicy.delay(
            failureCount: pairingFailureCount,
            minimumDelay: minimumDelay,
            randomUnit: Double.random(in: 0...1)
        )
        pairingNextEligibleAt = Date().addingTimeInterval(delay)
        pairingDormantReason = nil
        log.warning(
            "TalkieAgentServerSupervisor: pending pairing refresh deferred",
            detail: "attempt=\(pairingFailureCount) retrySeconds=\(Int(delay.rounded())) error=\(error.localizedDescription)"
        )
        schedulePairingRefresh(after: delay)
    }

    private func resetPairingPollingState(clearError: Bool) {
        pairingFailureCount = 0
        pairingNextEligibleAt = nil
        pairingDormantReason = nil
        pairingRejectedAuthToken = nil
        guard clearError else { return }

        let previousMessage = pairingPollingErrorMessage
        pairingPollingErrorMessage = nil
        if lastError == previousMessage {
            lastError = nil
            broadcastStatus()
        }
    }

    private func resumePairingPollingIfCredentialChanged() {
        guard pairingTimer == nil, pairingDormantReason != nil else { return }
        guard pairingPollIsEligible(at: Date()) else { return }
        schedulePairingRefresh(after: 0)
    }

    private func respondToPairing(_ deviceID: String, action: String) async -> Bool {
        let encodedDeviceID = deviceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? deviceID
        do {
            let (_, response) = try await bridgeRequest(
                path: "/pair/\(encodedDeviceID)/\(action)",
                method: "POST"
            )
            guard (200..<300).contains(response.statusCode) else {
                throw URLError(.badServerResponse)
            }

            notifiedPendingPairingIDs.remove(deviceID)
            let completedAction = action == "approve" ? "Approved" : "Rejected"
            log.info("TalkieAgentServerSupervisor: \(completedAction) pairing for device \(deviceID)")
            await refreshPendingPairings()
            return true
        } catch {
            log.error("TalkieAgentServerSupervisor: failed to \(action) pairing for device \(deviceID): \(error.localizedDescription)")
            return false
        }
    }

    private func postPairingNotification(_ pairing: PendingPairing) {
        let content = UNMutableNotificationContent()
        content.title = "Approve Talkie device?"
        content.body = notificationBody(for: pairing)
        content.sound = .default
        content.threadIdentifier = PairingNotification.categoryIdentifier
        content.categoryIdentifier = PairingNotification.categoryIdentifier
        content.userInfo = [PairingNotification.deviceIDUserInfoKey: pairing.deviceId]

        let request = UNNotificationRequest(
            identifier: "talkie-agent-bridge-pairing-\(pairing.deviceId)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                self?.log.warning("TalkieAgentServerSupervisor: failed to show pairing notification: \(error.localizedDescription)")
            }
        }
    }

    private func notificationBody(for pairing: PendingPairing) -> String {
        let host = Host.current().localizedName ?? "this Mac"
        return "\(pairing.name) is asking to use Mac Bridge on \(host). The request stays visible in Talkie Agent until you approve or decline."
    }

    private static func pairedDeviceIDs() -> Set<String> {
        struct Registry: Decodable {
            var devices: [Device]

            struct Device: Decodable {
                var id: String
            }
        }

        let url = TalkieEnvironment.current.appSupportDirectory
            .appending(path: "Bridge", directoryHint: .isDirectory)
            .appending(path: ".config", directoryHint: .isDirectory)
            .appending(path: "devices.json")
        guard let data = try? Data(contentsOf: url),
              let registry = try? JSONDecoder().decode(Registry.self, from: data) else {
            return []
        }
        return Set(registry.devices.map(\.id))
    }

    private func bridgeRequest(
        path: String,
        method: String = "GET"
    ) async throws -> (Data, HTTPURLResponse) {
        let endpoint = TalkieLocalBridgeEndpoint.read(
            appSupportDirectory: TalkieEnvironment.current.appSupportDirectory
        )
        let host = endpoint?.host ?? "127.0.0.1"
        let requestPort = endpoint?.port ?? port
        guard let url = URL(string: "http://\(host):\(requestPort)\(path)") else {
            throw URLError(.badURL)
        }

        let token = try readLocalAuthToken()

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 5
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, response)
    }

    private func readLocalAuthToken() throws -> String {
        let tokenURL = TalkieEnvironment.current.appSupportDirectory
            .appending(path: "Bridge", directoryHint: .isDirectory)
            .appending(path: ".config", directoryHint: .isDirectory)
            .appending(path: ".local-auth-token")
        let token = try String(contentsOf: tokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw URLError(.userAuthenticationRequired) }
        return token
    }

    private static func bridgeErrorMessage(from data: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["error", "message", "detail"] {
                if let value = object[key] as? String, !value.isEmpty {
                    return value
                }
            }
        }

        let body = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return body?.isEmpty == false ? body : nil
    }

    private func startAdvertiser() {
        NearbyBridgeAdvertiser.shared.start(
            port: Int32(port),
            route: "local",
            mode: "nearby"
        )
    }

    private func broadcastStatus() {
        let status = currentStatus
        TalkieAgentXPCService.shared.broadcastTalkieAgentServerStatus(status)
    }

    // MARK: - Source Path

    private static var computerType: String {
        let hint = [Host.current().localizedName, ProcessInfo.processInfo.hostName]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()

        if hint.contains("macbook air") { return "macbook_air" }
        if hint.contains("macbook pro") { return "macbook_pro" }
        if hint.contains("macbook") { return "laptop" }
        if hint.contains("mac mini") || hint.contains("mac-mini") { return "mini_pc" }
        if hint.contains("imac") { return "all_in_one" }
        if hint.contains("mac studio") { return "mac_studio" }
        if hint.contains("mac pro") { return "desktop_tower" }
        return "unknown"
    }

    /// Where packaging puts the compiled server inside this app.
    private static var bundledServerExecutableURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers", isDirectory: true)
            .appendingPathComponent(TalkieServerRuntime.bundledExecutableName, isDirectory: false)
    }

    /// Decide how to reach TalkieServer on this machine.
    ///
    /// The two build configurations are deliberately different answers, not a
    /// single search order:
    ///
    /// - A development build runs the TypeScript entry point straight from the
    ///   working tree, so edits are live without a rebuild.
    /// - A release build runs the compiled helper shipped inside this app, and
    ///   nothing else. It never consults a checkout, because a path that
    ///   happens to exist on the machine that built it is not something a user
    ///   can have. Two releases shipped exactly that — a deleted worktree, then
    ///   a CI runner directory — and reported ERROR next to paired devices.
    ///
    /// Every branch is verified against the filesystem, so an unresolvable
    /// location returns nil rather than a path that cannot exist.
    static func resolveRuntime(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> TalkieServerRuntime? {
        #if DEBUG
        if let override = environment["TALKIE_SERVER_SOURCE_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty,
           hasEntryPoint(atSourcePath: override) {
            return .checkout(sourcePath: override)
        }

        if let sourcePath = LocalCheckoutLocator
            .talkieServerSourceURL(compileTimeFilePath: #filePath, environment: environment)?
            .path {
            return .checkout(sourcePath: sourcePath)
        }

        // A development build with no working tree can still fall back to a
        // helper if one was copied in, which is how the shipped path gets
        // exercised without cutting a release.
        return bundledRuntime()
        #else
        return bundledRuntime()
        #endif
    }

    /// The compiled helper, if this app actually carries an executable one.
    private static func bundledRuntime() -> TalkieServerRuntime? {
        let bundled = bundledServerExecutableURL
        guard FileManager.default.isExecutableFile(atPath: bundled.path) else { return nil }
        return .bundled(executable: bundled)
    }

    #if DEBUG
    private static func hasEntryPoint(atSourcePath sourcePath: String) -> Bool {
        FileManager.default.isReadableFile(
            atPath: URL(fileURLWithPath: sourcePath)
                .appendingPathComponent("src/server.ts", isDirectory: false)
                .path
        )
    }
    #endif
}

// MARK: - Runtime Location

/// How a build reaches TalkieServer.
///
/// A shipped app runs the compiled single-file helper embedded in
/// `TalkieAgent.app/Contents/Helpers`, which carries its own JavaScript runtime
/// and dependencies: no checkout, no bun, no install on first launch. A
/// development build has no embedded helper and runs the TypeScript entry point
/// straight from the checkout, so edits stay hot.
enum TalkieServerRuntime {
    case bundled(executable: URL)
    case checkout(sourcePath: String)

    /// Filename packaging gives the compiled helper.
    static let bundledExecutableName = "TalkieServer"

    /// Flags shared by both layouts; only the leading entry point differs.
    private static func serverFlags(port: Int) -> [String] {
        ["--nearby", "--allow-lan", "--require-approval", "--port", "\(port)"]
    }

    func launchArguments(port: Int) -> [String] {
        switch self {
        case .bundled:
            return Self.serverFlags(port: port)
        case .checkout:
            return ["run", "src/server.ts"] + Self.serverFlags(port: port)
        }
    }

    /// Directory the spawned server runs in.
    ///
    /// The compiled helper reads and writes only absolute paths under
    /// Application Support, so it runs there rather than inside the read-only
    /// app bundle, which a later update would replace out from under it.
    var workingDirectory: String {
        switch self {
        case .bundled:
            return TalkieEnvironment.current.appSupportDirectory.path
        case .checkout(let sourcePath):
            return sourcePath
        }
    }

    var description: String {
        switch self {
        case .bundled(let executable):
            return "bundled helper at \(executable.path)"
        case .checkout(let sourcePath):
            return "checkout at \(sourcePath)"
        }
    }

    /// Whether a running process is the server this runtime describes.
    ///
    /// The two layouts are unrelated on the command line, so each needs its own
    /// predicate: a checkout is `bun run src/server.ts` in the source directory,
    /// while the helper is its own executable and shares a working directory
    /// with anything else rooted in Application Support.
    func matchesProcess(command: String, workingDirectory processWorkingDirectory: String?) -> Bool {
        switch self {
        case .bundled(let executable):
            return command.contains(executable.path)

        case .checkout(let sourcePath):
            let isBunServer = command.localizedCaseInsensitiveContains("bun")
                && command.contains("run src/server.ts")
            let expectedDirectory = URL(fileURLWithPath: sourcePath).standardizedFileURL.path
            let actualDirectory = processWorkingDirectory
                .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            return isBunServer && actualDirectory == expectedDirectory
        }
    }
}
