import Foundation
import Observation
import os.signpost

private let transcriptionSignpostLog = OSLog(subsystem: "to.talkie.app.engine", category: .pointsOfInterest)

struct EngineLogEntry: Identifiable {
    enum LogLevel {
        case debug
        case info
        case warning
        case error
    }

    let id = UUID()
    let timestamp: Date
    let level: LogLevel
    let category: String
    let message: String
}

struct TranscriptionStep {
    let name: String
    let startMs: Int
    let durationMs: Int
    let metadata: String?
}

final class TranscriptionTrace {
    let jobId = UUID()
    private let startTicks: UInt64 = mach_absolute_time()
    private static let timebaseInfo: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    var externalRefId: String?
    private var steps: [TranscriptionStep] = []
    private var stepStartTicks: UInt64 = 0
    private var currentStepName: String?
    private let signpostLog = transcriptionSignpostLog
    private var currentSignpostID: OSSignpostID?

    private func ticksToMs(_ ticks: UInt64) -> Int {
        let nanos = ticks * UInt64(Self.timebaseInfo.numer) / UInt64(Self.timebaseInfo.denom)
        return Int(nanos / 1_000_000)
    }

    func begin(_ name: String) {
        if let previousName = currentStepName, stepStartTicks > 0 {
            let now = mach_absolute_time()
            let durationMs = ticksToMs(now - stepStartTicks)
            if let signpostID = currentSignpostID {
                os_signpost(.end, log: signpostLog, name: "Transcription Step", signpostID: signpostID, "%{public}s", previousName)
            }
            endStep(previousName, startTicks: stepStartTicks, durationMs: durationMs)
        }

        currentStepName = name
        stepStartTicks = mach_absolute_time()
        let signpostID = OSSignpostID(log: signpostLog)
        currentSignpostID = signpostID
        os_signpost(.begin, log: signpostLog, name: "Transcription Step", signpostID: signpostID, "%{public}s", name)
    }

    @discardableResult
    func end(_ metadata: String? = nil) -> Int {
        guard let name = currentStepName, stepStartTicks > 0 else { return 0 }

        let now = mach_absolute_time()
        let durationMs = ticksToMs(now - stepStartTicks)

        if let signpostID = currentSignpostID {
            if let metadata {
                os_signpost(.end, log: signpostLog, name: "Transcription Step", signpostID: signpostID, "%{public}s: %{public}s", name, metadata)
            } else {
                os_signpost(.end, log: signpostLog, name: "Transcription Step", signpostID: signpostID, "%{public}s", name)
            }
            currentSignpostID = nil
        }

        endStep(name, startTicks: stepStartTicks, durationMs: durationMs, metadata: metadata)
        currentStepName = nil
        stepStartTicks = 0
        return durationMs
    }

    func mark(_ name: String, metadata: String? = nil) {
        let startMs = ticksToMs(mach_absolute_time() - startTicks)
        steps.append(
            TranscriptionStep(
                name: name,
                startMs: startMs,
                durationMs: 0,
                metadata: metadata
            )
        )

        if let metadata {
            os_signpost(.event, log: signpostLog, name: "Transcription Mark", "%{public}s: %{public}s", name, metadata)
        } else {
            os_signpost(.event, log: signpostLog, name: "Transcription Mark", "%{public}s", name)
        }
    }

    func getSteps() -> [TranscriptionStep] {
        steps.sorted { $0.startMs < $1.startMs }
    }

    var elapsedMs: Int {
        ticksToMs(mach_absolute_time() - startTicks)
    }

    var elapsedSeconds: Double {
        Double(elapsedMs) / 1000.0
    }

    var summary: String {
        let traceID = externalRefId ?? jobId.uuidString.prefix(8).lowercased()
        let stepSummary = steps.map { "\($0.name)=\($0.durationMs)ms" }.joined(separator: ", ")
        return "[\(traceID)] \(elapsedMs)ms total: \(stepSummary)"
    }

    private func endStep(_ name: String, startTicks: UInt64, durationMs: Int, metadata: String? = nil) {
        let startMs = ticksToMs(startTicks - self.startTicks)
        steps.append(
            TranscriptionStep(
                name: name,
                startMs: startMs,
                durationMs: durationMs,
                metadata: metadata
            )
        )
    }
}

struct TranscriptionMetric: Identifiable {
    let id = UUID()
    let timestamp: Date
    let elapsedSeconds: Double
    let audioDurationSeconds: Double?
    let wordCount: Int
    let transcriptPreview: String?
    let steps: [TranscriptionStep]
    let modelId: String?
    let audioFilename: String?
    let audioSamples: Int?
    let externalRefId: String?
}

@MainActor
@Observable
final class EngineStatusManager {
    static let shared = EngineStatusManager()

    var logs: [EngineLogEntry] = []
    var isTranscribing = false
    var currentModel: String?
    var totalTranscriptions = 0
    var recentMetrics: [TranscriptionMetric] = []

    private let maxLogs = 500
    private let maxMetrics = 100

    private init() {}

    func log(_ level: EngineLogEntry.LogLevel, _ category: String, _ message: String) {
        logs.insert(
            EngineLogEntry(timestamp: Date(), level: level, category: category, message: message),
            at: 0
        )
        if logs.count > maxLogs {
            logs = Array(logs.prefix(maxLogs))
        }
    }

    func recordMetric(
        elapsed: Double,
        audioDuration: Double? = nil,
        wordCount: Int,
        transcript: String? = nil,
        trace: TranscriptionTrace?,
        modelId: String?,
        audioFilename: String?,
        audioSamples: Int?
    ) {
        recentMetrics.insert(
            TranscriptionMetric(
                timestamp: Date(),
                elapsedSeconds: elapsed,
                audioDurationSeconds: audioDuration,
                wordCount: wordCount,
                transcriptPreview: transcript.map { String($0.prefix(40)) },
                steps: trace?.getSteps() ?? [],
                modelId: modelId,
                audioFilename: audioFilename,
                audioSamples: audioSamples,
                externalRefId: trace?.externalRefId
            ),
            at: 0
        )
        if recentMetrics.count > maxMetrics {
            recentMetrics = Array(recentMetrics.prefix(maxMetrics))
        }
    }
}

// MARK: - System Snapshot

/// What the machine was doing when an inference ran long. Parakeet stalls
/// (40-300s for audio that normally takes ~1s) sit entirely inside CoreML
/// prediction, so the useful evidence is outside the process: an ANE compile
/// in flight, memory pressure and swap, thermal throttling, load.
enum EngineSystemSnapshot {
    private static let aneCompilerName = "ANECompilerService"

    static func summary() -> String {
        var parts: [String] = []
        parts.append("thermal=\(thermalLabel(ProcessInfo.processInfo.thermalState))")
        parts.append("pressure=\(memoryPressureLabel())")
        if let swap = swapUsedMB() { parts.append("swap=\(swap)MB") }
        if let load = loadAverage() { parts.append("load=\(load)") }
        parts.append("aneCompiler=\(isProcessRunning(named: aneCompilerName) ? "running" : "idle")")
        return parts.joined(separator: " ")
    }

    private static func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    /// kern.memorystatus_vm_pressure_level: 1 normal, 2 warn, 4 critical.
    private static func memoryPressureLabel() -> String {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return "unknown"
        }
        switch level {
        case 1: return "normal"
        case 2: return "warn"
        case 4: return "critical"
        default: return "level\(level)"
        }
    }

    private static func swapUsedMB() -> Int? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return Int(usage.xsu_used / 1_048_576)
    }

    private static func loadAverage() -> String? {
        var loads = [Double](repeating: 0, count: 3)
        guard getloadavg(&loads, 3) == 3 else { return nil }
        return loads.map { String(format: "%.1f", $0) }.joined(separator: "/")
    }

    private static func isProcessRunning(named name: String) -> Bool {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(capacity) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: 256)
        for pid in pids.prefix(Int(count)) where pid > 0 {
            guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            if String(cString: buffer) == name { return true }
        }
        return false
    }
}
