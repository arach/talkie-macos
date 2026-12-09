//
//  PasteboardMonitor.swift
//  TalkieAgent
//
//  Tracks *when* the pasteboard last changed, which AppKit does not expose.
//  `NSPasteboard` offers `changeCount` but no timestamp, so the only way to
//  know that something was copied four seconds ago is to have been watching.
//
//  This exists for one question: when readout can't find a highlight, is the
//  thing on the clipboard plausibly what the user was trying to read? Editors
//  and TUIs that copy-on-select land within a couple of seconds. A paragraph
//  copied an hour ago is unrelated and must not be offered as a live guess.
//
//  Only `changeCount` is polled — never contents. The monitor knows when the
//  clipboard changed and which app was frontmost, and nothing about what it
//  holds.
//

import AppKit
import TalkieKit

private let log = Log(.system)

@MainActor
final class PasteboardMonitor {
    static let shared = PasteboardMonitor()

    /// Poll interval. Age accuracy is ±this, which is far finer than the
    /// distinction being drawn (seconds-ago vs. minutes-ago).
    private static let pollInterval: TimeInterval = 1.5

    private var timer: Timer?
    private var lastSeenCount: Int = NSPasteboard.general.changeCount
    private var lastChangeAt: Date?
    private var lastChangeAppName: String?

    private init() {}

    func start() {
        guard timer == nil else { return }
        lastSeenCount = NSPasteboard.general.changeCount
        let timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { _ in
            Task { @MainActor in PasteboardMonitor.shared.poll() }
        }
        timer.tolerance = Self.pollInterval / 3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        log.debug("PasteboardMonitor started")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Absorb a `changeCount` bump that Talkie itself caused.
    ///
    /// This is load-bearing, not hygiene. The readout fast path synthesizes
    /// ⌘C and then restores the previous contents; the restore bumps the
    /// count even when the copy captured nothing. That happens immediately
    /// before the picker opens, so without this call every picker would
    /// report "copied just now" for content that is actually ancient.
    ///
    /// Must be called synchronously after the last self-induced write.
    func noteSelfInducedChange() {
        lastSeenCount = NSPasteboard.general.changeCount
    }

    /// When the user last copied something, if it happened while we were
    /// watching. `nil` means the current contents predate monitoring — which
    /// is honestly reported as unknown rather than guessed at.
    var lastUserChange: (at: Date, appName: String?)? {
        guard let lastChangeAt else { return nil }
        return (lastChangeAt, lastChangeAppName)
    }

    /// Age-derived trust level for whatever is currently on the pasteboard.
    func freshness(asOf now: Date = Date()) -> ReadoutFreshness {
        guard let lastChangeAt else { return .unknown }
        let age = now.timeIntervalSince(lastChangeAt)
        return age <= ReadoutTuning.preselectableClipboardAge ? .recent(age) : .stale
    }

    private func poll() {
        let current = NSPasteboard.general.changeCount
        guard current != lastSeenCount else { return }
        lastSeenCount = current
        lastChangeAt = Date()
        lastChangeAppName = NSWorkspace.shared.frontmostApplication?.localizedName
    }
}
