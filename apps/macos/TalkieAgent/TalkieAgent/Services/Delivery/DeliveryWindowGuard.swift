//
//  DeliveryWindowGuard.swift
//  TalkieAgent
//
//  A dictation is pasted only into the window it started in. The window is
//  read when the hotkey fires; at paste time the focused window must still be
//  that one, or the transcript stays on the clipboard. Enter is re-checked the
//  same way. Focus is never moved to make a match.
//

import CoreGraphics
import Foundation
import TalkieKit

private let log = Log(.system)

/// The app and window a dictation must land in.
struct DeliveryWindow: Equatable, Sendable {
    let pid: pid_t
    /// nil when the app showed no readable window; the match is then app-level only.
    let windowID: CGWindowID?
    let appName: String?
    let title: String?

    init(pid: pid_t, windowID: CGWindowID?, appName: String?, title: String? = nil) {
        self.pid = pid
        self.windowID = windowID
        self.appName = appName
        self.title = title
    }

    /// Log form: app and window number. Never the title (it can hold document names).
    var label: String { "\(appName ?? "pid \(pid)")#\(windowID.map { String($0) } ?? "none")" }

    /// User-facing name for notices.
    var displayName: String {
        if let title, !title.isEmpty { return title }
        return appName ?? "the start window"
    }
}

/// Where a transcript may be pasted.
enum PasteDestination: Equatable, Sendable {
    /// Whatever has focus at paste time (explicit actions such as Quick Action "type again").
    case frontmost
    /// Only the window the dictation started in. nil: the start window is unknown, nothing is pasted.
    case origin(DeliveryWindow?)

    var label: String {
        switch self {
        case .frontmost: return "frontmost"
        case .origin(let window): return "origin:\(window?.label ?? "unknown")"
        }
    }
}

/// Reads which app and window hold keyboard focus. Injected so tests need no real windows.
protocol FocusedWindowReading {
    @MainActor func focusedWindow() -> DeliveryWindow?
}

enum DeliveryVerdict: Equatable, Sendable {
    case allow
    /// Same app, but its window could not be identified at the start: paste, don't submit.
    case allowNoSubmit(reason: String)
    case hold(reason: String)
}

enum DeliveryWindowGuard {
    static let matchTimeout: TimeInterval = 0.25
    static let matchPollInterval: Duration = .milliseconds(25)

    static func verdict(origin: DeliveryWindow?, current: DeliveryWindow?) -> DeliveryVerdict {
        guard let origin else { return .hold(reason: "start window unknown") }
        guard let current else { return .hold(reason: "no focused app") }
        guard current.pid == origin.pid else { return .hold(reason: "app changed") }
        guard let originWindow = origin.windowID else {
            return .allowNoSubmit(reason: "start window unreadable")
        }
        guard let currentWindow = current.windowID else { return .hold(reason: "focused window unreadable") }
        guard currentWindow == originWindow else { return .hold(reason: "window changed") }
        return .allow
    }

    /// Polls briefly for the origin window, so a focus change that is still
    /// settling does not hold a transcript that belongs there. Returns the
    /// last verdict and the window it was read from.
    @MainActor
    static func waitForMatch(
        _ origin: DeliveryWindow?,
        reader: any FocusedWindowReading,
        timeout: TimeInterval = matchTimeout,
        pollInterval: Duration = matchPollInterval,
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async -> (verdict: DeliveryVerdict, current: DeliveryWindow?) {
        let deadline = now() + timeout
        while true {
            let current = reader.focusedWindow()
            let verdict = verdict(origin: origin, current: current)
            if case .hold = verdict, origin != nil, now() < deadline, !Task.isCancelled {
                await sleep(pollInterval)
                continue
            }
            return (verdict, current)
        }
    }
}

/// Paste, then optional Enter, each gated on the destination window still having focus.
struct GuardedPaste {
    enum Outcome: Equatable {
        case held(reason: String)
        case pasteFailed
        case pasted
        case pastedAndSubmitted
        case pastedEnterSkipped(reason: String)
    }

    let reader: any FocusedWindowReading
    let submitDelay: Duration
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    @MainActor
    func run(
        destination: PasteDestination,
        pressEnter: Bool,
        paste: () -> Bool,
        enter: () -> Bool
    ) async -> Outcome {
        // The window the paste lands in; Enter must land in the same one.
        let pasteWindow: DeliveryWindow?
        var submitAllowed = pressEnter
        var skipReason: String?

        switch destination {
        case .frontmost:
            pasteWindow = reader.focusedWindow()
        case .origin(let origin):
            let (verdict, current) = await DeliveryWindowGuard.waitForMatch(
                origin, reader: reader, now: now, sleep: sleep
            )
            log.info("Delivery verdict", detail: "\(Self.describe(verdict)) \(destination.label) current=\(current?.label ?? "none")")
            switch verdict {
            case .hold(let reason):
                log.warning("Holding transcript on clipboard", detail: "reason=\(reason) \(destination.label) current=\(current?.label ?? "none")")
                return .held(reason: reason)
            case .allowNoSubmit(let reason):
                submitAllowed = false
                skipReason = reason
            case .allow:
                break
            }
            pasteWindow = current
        }

        guard paste() else { return .pasteFailed }
        guard pressEnter else { return .pasted }
        if !submitAllowed {
            let reason = skipReason ?? "not allowed"
            log.warning("Skipped Enter after paste", detail: "reason=\(reason) \(destination.label)")
            return .pastedEnterSkipped(reason: reason)
        }

        await sleep(submitDelay)
        let atEnter = reader.focusedWindow()
        if let reason = Self.enterMismatch(pasteWindow: pasteWindow, atEnter: atEnter, destination: destination) {
            log.warning("Skipped Enter after paste", detail: "reason=\(reason) \(destination.label) current=\(atEnter?.label ?? "none")")
            return .pastedEnterSkipped(reason: reason)
        }
        return enter() ? .pastedAndSubmitted : .pasted
    }

    /// Why Enter must not be sent, or nil when the paste window still has focus.
    /// Frontmost pastes only skip on a positive mismatch, so an unreadable window keeps the old behavior.
    static func enterMismatch(
        pasteWindow: DeliveryWindow?,
        atEnter: DeliveryWindow?,
        destination: PasteDestination
    ) -> String? {
        switch destination {
        case .origin:
            if case .hold(let reason) = DeliveryWindowGuard.verdict(origin: pasteWindow, current: atEnter) {
                return reason
            }
            return nil
        case .frontmost:
            guard let pasteWindow, let atEnter else { return nil }
            if pasteWindow.pid != atEnter.pid { return "app changed" }
            if let before = pasteWindow.windowID, let after = atEnter.windowID, before != after {
                return "window changed"
            }
            return nil
        }
    }

    private static func describe(_ verdict: DeliveryVerdict) -> String {
        switch verdict {
        case .allow: return "allow"
        case .allowNoSubmit(let reason): return "allow-no-submit(\(reason))"
        case .hold(let reason): return "hold(\(reason))"
        }
    }
}
