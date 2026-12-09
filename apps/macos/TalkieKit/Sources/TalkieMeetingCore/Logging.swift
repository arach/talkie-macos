// TalkieMeetingCore's logging front.
//
// This module runs in two very different hosts: the full apps (which carry
// TalkieKit's unified TalkieLogger) and the detached meeting recorder (which
// deliberately links almost nothing). Rather than dragging the unified logger
// and its environment plumbing into every host, the module logs through this
// minimal `Log` with a process-wide pluggable sink: TalkieKit installs
// TalkieLogger as the sink when it configures logging, the recorder installs
// its own lightweight sink, and an unconfigured process still gets every entry
// through os.log so nothing is silently dropped.
//
// The API shape (category init, `detail:`/`error:` parameters) deliberately
// matches TalkieKit's `Log` so sources moved between the modules do not change.

import Foundation
import os

public enum MeetingLogLevel: Int, Sendable, Comparable {
    case debug = 0, info, warning, error, fault

    public static func < (lhs: MeetingLogLevel, rhs: MeetingLogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct Log: Sendable {

    public enum Category: String, Sendable {
        case audio
    }

    public typealias Sink = @Sendable (
        _ level: MeetingLogLevel, _ category: Category,
        _ message: String, _ detail: String?, _ error: Error?) -> Void

    /// Install the host's logger. Call once at process start, before any
    /// capture work begins; the reference is read without synchronization on
    /// hot paths after that.
    public static func installSink(_ sink: @escaping Sink) {
        self.sink = sink
    }

    nonisolated(unsafe) private static var sink: Sink?

    private static let fallback = Logger(subsystem: "to.talkie.meetingcore", category: "audio")

    private let category: Category

    public init(_ category: Category) {
        self.category = category
    }

    public func debug(_ message: String, detail: String? = nil) {
        emit(.debug, message, detail: detail, error: nil)
    }

    public func info(_ message: String, detail: String? = nil) {
        emit(.info, message, detail: detail, error: nil)
    }

    public func warning(_ message: String, detail: String? = nil, error: Error? = nil) {
        emit(.warning, message, detail: detail, error: error)
    }

    public func error(_ message: String, detail: String? = nil, error: Error? = nil) {
        emit(.error, message, detail: detail, error: error)
    }

    public func fault(_ message: String, detail: String? = nil, error: Error? = nil) {
        emit(.fault, message, detail: detail, error: error)
    }

    private func emit(_ level: MeetingLogLevel, _ message: String, detail: String?, error: Error?) {
        if let sink = Self.sink {
            sink(level, category, message, detail, error)
            return
        }
        var line = message
        if let detail { line += " — \(detail)" }
        if let error { line += " [\(error)]" }
        switch level {
        case .debug: Self.fallback.debug("\(line, privacy: .public)")
        case .info: Self.fallback.info("\(line, privacy: .public)")
        case .warning: Self.fallback.warning("\(line, privacy: .public)")
        case .error: Self.fallback.error("\(line, privacy: .public)")
        case .fault: Self.fallback.fault("\(line, privacy: .public)")
        }
    }
}
