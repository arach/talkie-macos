//
//  StartupProfiler.swift
//  Talkie
//
//  Launch timeline, measured from the kernel's process start time.
//
//  Design goals:
//    • Cheap. `mark()` is a lock + array append + one os_signpost event.
//      No logging on the hot path unless TALKIE_STARTUP_TRACE=1 is set,
//      so marks can sit in view bodies and singleton inits for free.
//    • Exec-relative. The zero point comes from `kinfo_proc.p_starttime`,
//      not from the first Swift access, so dyld/pre-main time is visible
//      as the gap before the first mark.
//    • Complete. One `markReady` (or the fallback timer) finalizes the
//      timeline: it is printed once through TalkieLogger (file + os_log)
//      and appended as one JSON line to logs/startup-timeline.jsonl so
//      launches can be compared over time.
//    • Marks after finalization are ignored, so callers do not need
//      "is this the first appearance" guards.
//

import Foundation
import AppKit
import Darwin
import OSLog
import TalkieKit

private let profilerLog = Log(.system)
private let signposter = OSSignposter(subsystem: "to.talkie.app.performance", category: "Startup")

/// Centralized startup profiler.
/// Usage: `StartupProfiler.shared.mark("milestone-name")`, then
/// `StartupProfiler.shared.markReady(reason:)` when the first useful screen has data.
final class StartupProfiler: @unchecked Sendable {
    static let shared = StartupProfiler()

    struct Milestone: Sendable {
        let name: String
        let time: CFAbsoluteTime
        /// Milliseconds since process exec.
        let ms: Double
    }

    /// Kernel-reported process start (exec), as CFAbsoluteTime.
    let processStart: CFAbsoluteTime

    private let lock = NSLock()
    private var _milestones: [Milestone] = []
    private var _isFinalized = false
    private var fallbackTimer: DispatchSourceTimer?
    private var intervalState: OSSignpostIntervalState?
    private var windowObservers: [NSObjectProtocol] = []

    /// Inline NSLog per mark. Off by default; enable with TALKIE_STARTUP_TRACE=1
    /// when launching from a terminal to watch the timeline live.
    private let traceInline: Bool = ProcessInfo.processInfo.environment["TALKIE_STARTUP_TRACE"] == "1"

    var milestones: [Milestone] {
        lock.lock(); defer { lock.unlock() }
        return _milestones
    }

    var isFinalized: Bool {
        lock.lock(); defer { lock.unlock() }
        return _isFinalized
    }

    /// Milliseconds since exec, right now.
    var elapsedMs: Double {
        (CFAbsoluteTimeGetCurrent() - processStart) * 1000
    }

    private init() {
        processStart = Self.kernelProcessStart() ?? CFAbsoluteTimeGetCurrent()
        intervalState = signposter.beginInterval("Launch")
    }

    // MARK: - Marks

    /// Record a milestone. Thread-safe, O(1), no I/O.
    func mark(_ name: String) {
        let now = CFAbsoluteTimeGetCurrent()
        let ms = (now - processStart) * 1000

        lock.lock()
        if _isFinalized {
            lock.unlock()
            return
        }
        _milestones.append(Milestone(name: name, time: now, ms: ms))
        lock.unlock()

        signposter.emitEvent("Mark", "\(name, privacy: .public)")
        if traceInline {
            NSLog("⏱️ [%7.1fms] %@", ms, name)
        }
    }

    /// Kept for source compatibility; identical to `mark`.
    func markEarly(_ name: String) { mark(name) }

    // MARK: - Window milestones

    /// Observe AppKit for the first key window and the first visible window.
    /// Safe to call before NSApplication exists; observers remove themselves.
    func observeWindowMilestones() {
        let center = NotificationCenter.default
        var keyToken: NSObjectProtocol?
        keyToken = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { [weak self] _ in
            self?.mark("window.firstKey")
            if let keyToken { center.removeObserver(keyToken) }
        }
        var visibleToken: NSObjectProtocol?
        visibleToken = center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: nil) { [weak self] note in
            guard let window = note.object as? NSWindow, window.occlusionState.contains(.visible) else { return }
            self?.mark("window.firstVisible")
            if let visibleToken { center.removeObserver(visibleToken) }
        }
        var activeToken: NSObjectProtocol?
        activeToken = center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            self?.mark("app.active")
            if let activeToken { center.removeObserver(activeToken) }
        }
        lock.lock()
        windowObservers = [keyToken, visibleToken, activeToken].compactMap { $0 }
        lock.unlock()
    }

    // MARK: - Finalization

    /// Finalize the timeline if nothing calls `markReady` within `seconds`.
    /// Covers launches that restore to a screen other than Home.
    func armFallback(after seconds: TimeInterval) {
        lock.lock()
        guard !_isFinalized, fallbackTimer == nil else { lock.unlock(); return }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        fallbackTimer = timer
        lock.unlock()

        timer.schedule(deadline: .now() + seconds)
        timer.setEventHandler { [weak self] in
            self?.markReady(reason: "fallback after \(Int(seconds))s")
        }
        timer.resume()
    }

    /// Declare the app ready: first useful screen has its data.
    /// Idempotent; the first caller wins.
    func markReady(reason: String) {
        let now = CFAbsoluteTimeGetCurrent()
        let ms = (now - processStart) * 1000

        lock.lock()
        guard !_isFinalized else { lock.unlock(); return }
        _isFinalized = true
        _milestones.append(Milestone(name: "ready (\(reason))", time: now, ms: ms))
        let snapshot = _milestones
        fallbackTimer?.cancel()
        fallbackTimer = nil
        let observers = windowObservers
        windowObservers = []
        let interval = intervalState
        intervalState = nil
        lock.unlock()

        observers.forEach { NotificationCenter.default.removeObserver($0) }
        if let interval {
            signposter.endInterval("Launch", interval, "\(reason, privacy: .public)")
        }

        // Summary and persistence are off the main thread; the timeline is already frozen.
        DispatchQueue.global(qos: .utility).async {
            Self.logSummary(snapshot)
            Self.appendRecord(snapshot, reason: reason)
        }
    }

    /// Kept for source compatibility with older call sites.
    func printSummary() {
        markReady(reason: "printSummary")
    }

    // MARK: - Output

    private static func logSummary(_ milestones: [Milestone]) {
        var lines: [String] = []
        lines.append("STARTUP TIMELINE (ms since exec)")
        var last: Double = 0
        for m in milestones {
            let delta = m.ms - last
            let deltaStr = delta > 0.5 ? String(format: "+%.1f", delta) : ""
            lines.append(String(format: "%8.1f  %@ %@", m.ms, m.name.padding(toLength: 44, withPad: " ", startingAt: 0), deltaStr))
            last = m.ms
        }
        if let ready = milestones.last {
            lines.append(String(format: "%8.1f  TOTAL TO READY", ready.ms))
        }
        profilerLog.info(lines.joined(separator: "\n"), critical: true)
    }

    /// One JSON object per launch, appended to logs/startup-timeline.jsonl.
    private static func appendRecord(_ milestones: [Milestone], reason: String) {
        let info = Bundle.main.infoDictionary
        let marks = milestones.map { ["n": $0.name, "ms": Int($0.ms.rounded())] as [String: Any] }
        let record: [String: Any] = [
            "at": ISO8601DateFormatter().string(from: Date()),
            "version": info?["CFBundleShortVersionString"] as? String ?? "?",
            "build": info?["CFBundleVersion"] as? String ?? "?",
            "env": TalkieEnvironment.current.displayName,
            "configuration": buildConfiguration,
            "readyMs": Int((milestones.last?.ms ?? 0).rounded()),
            "reason": reason,
            "marks": marks,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }

        let directory = TalkieLogFileWriter.logsDirectory(for: .talkie)
        let url = directory.appendingPathComponent("startup-timeline.jsonl")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data + Data([0x0A]))
        } catch {
            profilerLog.warning("Startup timeline record not written: \(error.localizedDescription)")
        }
    }

    private static var buildConfiguration: String {
        #if DEBUG
        return "debug"
        #else
        return "release"
        #endif
    }

    // MARK: - Process start

    /// `kinfo_proc.p_starttime` for the current pid, converted to CFAbsoluteTime.
    private static func kernelProcessStart() -> CFAbsoluteTime? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let tv = info.kp_proc.p_starttime
        let unix = Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
        return unix - kCFAbsoluteTimeIntervalSince1970
    }
}
