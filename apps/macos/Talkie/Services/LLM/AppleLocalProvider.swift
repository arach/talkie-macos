//
//  AppleLocalProvider.swift
//  Talkie
//
//  On-device LLM provider using Apple FoundationModels (macOS 26+)
//  Zero cost, zero latency, zero network. Runs entirely on Apple Silicon.
//

import Foundation
import IOKit.ps
import TalkieKit

#if canImport(FoundationModels)
import FoundationModels
#endif

private let log = Log(.system)

class AppleLocalProvider: LLMProvider {
    let id = "apple-local"
    let name = "Apple Intelligence"
    #if canImport(FoundationModels)
    private let warmupController = AppleLocalWarmupController()
    #endif

    init() {
        #if canImport(FoundationModels)
        Task { [warmupController] in
            await warmupController.prewarmIfNeeded()
        }
        #endif
    }

    var models: [LLMModel] {
        get async throws {
            guard await isAvailable else { return [] }
            return [
                LLMModel(
                    id: "apple-on-device",
                    name: "apple-on-device",
                    displayName: "Apple Intelligence (On-Device)",
                    size: "On-Device",
                    type: .local,
                    provider: id,
                    downloadURL: nil,
                    isInstalled: true
                )
            ]
        }
    }

    var isAvailable: Bool {
        get async {
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                let availability = SystemLanguageModel.default.availability
                switch availability {
                case .available:
                    return true
                case .unavailable(let reason):
                    log.debug("Apple Intelligence unavailable: \(reason)")
                    return false
                @unknown default:
                    return false
                }
            }
            #endif
            return false
        }
    }

    func generate(
        prompt: String,
        model: String,
        options: GenerationOptions  // Talkie's GenerationOptions
    ) async throws -> String {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else {
            throw LLMError.providerNotAvailable("Requires macOS 26+")
        }

        guard await isAvailable else {
            throw LLMError.providerNotAvailable("Apple Intelligence is not enabled")
        }

        await warmupController.prewarmIfNeeded()

        let session = makeSession(systemPrompt: options.systemPrompt)
        let trimmedPrompt = String(prompt.prefix(3000))

        let response = try await session.respond(
            to: trimmedPrompt,
            options: makeNativeOptions(from: options)
        )
        return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        #else
        throw LLMError.providerNotAvailable("FoundationModels not available")
        #endif
    }

    func streamGenerate(
        prompt: String,
        model: String,
        options: GenerationOptions  // Talkie's GenerationOptions
    ) async throws -> AsyncThrowingStream<String, Error> {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else {
            throw LLMError.providerNotAvailable("Requires macOS 26+")
        }

        guard await isAvailable else {
            throw LLMError.providerNotAvailable("Apple Intelligence is not enabled")
        }

        await warmupController.prewarmIfNeeded()

        let session = makeSession(systemPrompt: options.systemPrompt)
        let trimmedPrompt = String(prompt.prefix(3000))
        let nativeOpts = makeNativeOptions(from: options)

        return AsyncThrowingStream { continuation in
            Task {
                do {
                    let stream = session.streamResponse(to: trimmedPrompt, options: nativeOpts)
                    var prev = ""

                    for try await snapshot in stream {
                        let content = snapshot.content
                        if content.count > prev.count {
                            let idx = content.index(content.startIndex, offsetBy: prev.count)
                            let delta = String(content[idx...])
                            continuation.yield(delta)
                        }
                        prev = content
                    }

                    continuation.finish()
                } catch {
                    log.error("Apple Intelligence streaming failed: \(error.localizedDescription)")
                    continuation.finish(throwing: error)
                }
            }
        }
        #else
        throw LLMError.providerNotAvailable("FoundationModels not available")
        #endif
    }

    // MARK: - Private

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private func makeSession(systemPrompt: String?) -> LanguageModelSession {
        guard let systemPrompt, !systemPrompt.isEmpty else {
            return LanguageModelSession()
        }
        let instructions = "You are a helpful assistant. " + systemPrompt
        return LanguageModelSession(instructions: instructions)
    }

    @available(macOS 26.0, *)
    private func makeNativeOptions(from options: GenerationOptions) -> FoundationModels.GenerationOptions {
        FoundationModels.GenerationOptions(temperature: options.temperature)
    }

    private func schedulePrewarmIfNeeded() {
        Task { [warmupController] in
            await warmupController.prewarmIfNeeded()
        }
    }
    #endif
}

#if canImport(FoundationModels)
private actor AppleLocalWarmupController {
    private let refreshInterval: TimeInterval = 300
    private var warmSession: Any?
    private var lastPrewarmAt: Date?

    func prewarmIfNeeded() {
        guard #available(macOS 26.0, *) else { return }
        guard modelIsAvailable else { return }

        let now = Date()
        if let lastPrewarmAt,
           now.timeIntervalSince(lastPrewarmAt) < refreshInterval {
            return
        }

        let session = (warmSession as? LanguageModelSession) ?? LanguageModelSession()
        session.prewarm()
        warmSession = session
        lastPrewarmAt = now
        log.debug("Apple Intelligence prewarmed")
    }

    @available(macOS 26.0, *)
    private var modelIsAvailable: Bool {
        switch SystemLanguageModel.default.availability {
        case .available:
            return true
        default:
            return false
        }
    }
}
#endif

// MARK: - Apple Intelligence doctor

/// One typed diagnosis of everything that can keep the on-device model from
/// running, with a concrete fix per failing check. Shared by the app's
/// `/doctor` bridge (so `talkie doctor ai` renders and applies it), the Learn
/// setup checklist, and the agent hand-off prompt — one source of truth.
struct AppleIntelligenceDiagnosis: Codable, Sendable {
    enum CheckID: String, Codable, Sendable {
        case macOS, appleSilicon, appleIntelligence, language, disk, power, fmLicense, model, smokeTest
    }

    enum Status: String, Codable, Sendable {
        case ok, warn, fail, pending, skipped
    }

    struct Fix: Codable, Sendable, Hashable {
        enum Kind: String, Codable, Sendable {
            /// `target` is an `x-apple.systempreferences:` URL.
            case openSettings
            /// `target` is a shell command the user (or agent) runs.
            case runCommand
            /// Nothing to do but wait; re-run the diagnosis.
            case wait
            /// Pick another provider in Talkie.
            case chooseProvider
        }

        let kind: Kind
        let title: String
        let target: String?
    }

    struct Check: Codable, Sendable, Identifiable {
        let id: CheckID
        let title: String
        let status: Status
        let detail: String
        let fix: Fix?
    }

    let ready: Bool
    let summary: String
    let checks: [Check]
}

enum AppleIntelligenceDoctor {
    static let siriSettingsURL = "x-apple.systempreferences:com.apple.Siri-Settings.extension"
    static let languageSettingsURL = "x-apple.systempreferences:com.apple.Localization-Settings.extension"
    /// Apple's stated free-space need for Apple Intelligence assets.
    static let requiredFreeBytes: Int64 = 7 * 1_000_000_000

    static func diagnose(smokeTest: Bool = false) async -> AppleIntelligenceDiagnosis {
        var checks: [AppleIntelligenceDiagnosis.Check] = []

        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osOK = os.majorVersion >= 26
        checks.append(.init(
            id: .macOS, title: "macOS 26 or later", status: osOK ? .ok : .fail,
            detail: "macOS \(os.majorVersion).\(os.minorVersion)",
            fix: osOK ? nil : .init(kind: .openSettings, title: "Update macOS",
                                    target: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")
        ))

        let arm = isAppleSilicon
        checks.append(.init(
            id: .appleSilicon, title: "Apple silicon", status: arm ? .ok : .fail,
            detail: arm ? "arm64" : "Intel Macs can't run Apple Intelligence",
            fix: arm ? nil : .init(kind: .chooseProvider, title: "Use a cloud provider", target: "talkie://settings/providers")
        ))

        // Language parity: the silent blocker. Siri's session language must
        // equal the Mac's primary language, region included.
        let mac = macLanguage
        let siri = siriLanguage
        let languageStatus: AppleIntelligenceDiagnosis.Status
        let languageDetail: String
        if let mac, let siri {
            let match = normalize(mac) == normalize(siri)
            languageStatus = match ? .ok : .fail
            languageDetail = match ? "Mac and Siri: \(mac)" : "Mac is \(mac), Siri is \(siri)"
        } else {
            languageStatus = .skipped
            languageDetail = "Couldn't read the Siri language"
        }
        checks.append(.init(
            id: .language, title: "Mac and Siri languages match", status: languageStatus, detail: languageDetail,
            fix: languageStatus == .fail
                ? .init(kind: .openSettings, title: "Set Siri → Language to \(mac ?? "the Mac's language")", target: siriSettingsURL)
                : nil
        ))

        let free = freeDiskBytes
        let diskOK = (free ?? requiredFreeBytes) >= requiredFreeBytes
        checks.append(.init(
            id: .disk, title: "7 GB free for model assets", status: diskOK ? .ok : .warn,
            detail: free.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " free" } ?? "unknown",
            fix: diskOK ? nil : .init(kind: .openSettings, title: "Free up disk space",
                                      target: "x-apple.systempreferences:com.apple.settings.Storage")
        ))

        // Model state last — it's the outcome the checks above explain.
        var ready = false
        var modelCheck = AppleIntelligenceDiagnosis.Check(
            id: .model, title: "On-device model ready", status: .fail, detail: "FoundationModels unavailable", fix: nil)
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                ready = true
                modelCheck = .init(id: .model, title: "On-device model ready", status: .ok, detail: "available", fix: nil)
            case .unavailable(.appleIntelligenceNotEnabled):
                modelCheck = .init(id: .model, title: "On-device model ready", status: .fail,
                                   detail: "Apple Intelligence is off",
                                   fix: .init(kind: .openSettings, title: "Turn on Apple Intelligence", target: siriSettingsURL))
            case .unavailable(.modelNotReady):
                // Not ready + mismatched languages means it will never finish;
                // otherwise it's downloading.
                let blocked = languageStatus == .fail
                modelCheck = .init(id: .model, title: "On-device model ready", status: blocked ? .fail : .pending,
                                   detail: blocked ? "blocked by the language mismatch" : "downloading model assets",
                                   fix: blocked ? nil : .init(kind: .wait, title: "Keep the Mac on Wi-Fi and power", target: nil))
            case .unavailable(.deviceNotEligible):
                modelCheck = .init(id: .model, title: "On-device model ready", status: .fail,
                                   detail: "this Mac isn't eligible",
                                   fix: .init(kind: .chooseProvider, title: "Use a cloud provider", target: "talkie://settings/providers"))
            case .unavailable(let other):
                modelCheck = .init(id: .model, title: "On-device model ready", status: .fail,
                                   detail: String(describing: other), fix: nil)
            }
        }
        #endif
        checks.append(modelCheck)

        // Power only matters while assets are still downloading.
        if modelCheck.status == .pending {
            let battery = onBatteryPower
            checks.append(.init(
                id: .power, title: "Connected to power", status: battery ? .warn : .ok,
                detail: battery ? "on battery — downloads may pause" : "on AC power",
                fix: battery ? .init(kind: .wait, title: "Plug in the Mac", target: nil) : nil
            ))
        }

        // The `fm` CLI's own terms gate Terminal use only, not Talkie's.
        if let license = fmLicenseAgreed {
            checks.append(.init(
                id: .fmLicense, title: "fm CLI license accepted", status: license ? .ok : .warn,
                detail: license ? "accepted" : "needed for Terminal use only",
                fix: license ? nil : .init(kind: .runCommand, title: "Review and accept the terms", target: "fm license")
            ))
        }

        if smokeTest, ready {
            checks.append(await runSmokeTest())
        }

        let blocking = checks.first { $0.status == .fail } ?? checks.first { $0.status == .pending }
        let summary = ready
            ? "Apple Intelligence is ready."
            : blocking.map { "\($0.title): \($0.detail)" } ?? "Apple Intelligence isn't ready."
        return AppleIntelligenceDiagnosis(ready: ready, summary: summary, checks: checks)
    }

    private static func runSmokeTest() async -> AppleIntelligenceDiagnosis.Check {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let start = Date()
            do {
                let reply = try await LanguageModelSession().respond(to: "Reply with exactly one word: ok")
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let text = reply.content.trimmingCharacters(in: .whitespacesAndNewlines)
                return .init(id: .smokeTest, title: "Smoke test", status: text.isEmpty ? .warn : .ok,
                             detail: "replied \"\(text.prefix(24))\" in \(ms) ms", fix: nil)
            } catch {
                return .init(id: .smokeTest, title: "Smoke test", status: .fail,
                             detail: error.localizedDescription, fix: nil)
            }
        }
        #endif
        return .init(id: .smokeTest, title: "Smoke test", status: .skipped, detail: "unavailable", fix: nil)
    }

    // MARK: Probes

    private static var isAppleSilicon: Bool {
        var size = 0
        guard sysctlbyname("hw.optional.arm64", nil, &size, nil, 0) == 0 else { return false }
        var value: Int32 = 0
        size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }

    private static var macLanguage: String? {
        (CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication,
                                kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String])?.first
    }

    private static var siriLanguage: String? {
        CFPreferencesCopyAppValue("Session Language" as CFString, "com.apple.assistant.backedup" as CFString) as? String
    }

    private static func normalize(_ tag: String) -> String {
        tag.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    private static var freeDiskBytes: Int64? {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private static var onBatteryPower: Bool {
        guard let source = IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() else { return false }
        return (source as String) == kIOPMBatteryPowerKey
    }

    /// nil when the `fm` CLI isn't installed (pre-macOS 27).
    private static var fmLicenseAgreed: Bool? {
        let fm = "/usr/bin/fm"
        guard FileManager.default.isExecutableFile(atPath: fm) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: fm)
        process.arguments = ["license", "--status"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return nil }
        process.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return out.localizedCaseInsensitiveContains("agreed to license")
    }
}
