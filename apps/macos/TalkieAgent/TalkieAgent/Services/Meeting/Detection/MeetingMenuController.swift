//
//  MeetingMenuController.swift
//  TalkieAgent
//
//  TLK-039 M4 start/stop surface.
//
//  The status item lives in TalkieAgent (Talkie itself has no `NSStatusItem`),
//  and so does the meeting session, so this section talks to
//  `MeetingSessionController` directly rather than round-tripping through the
//  bridge. It is the menu-bar half of the co-primary entry point: when Focus
//  mode swallows the notification banner, this is still here.
//
//  It owns its own `NSMenuItem`s and inserts them into the existing status
//  menu, so `AppDelegate` needs exactly two lines: `install(in:)` at menu
//  construction and `refresh()` when the menu is about to open.
//

import AppKit
import Foundation
import TalkieKit

@available(macOS 14.4, *)
@MainActor
final class MeetingMenuController: NSObject {

    static let shared = MeetingMenuController()

    private static let log = Log(.audio)

    private var headerItem: NSMenuItem?
    private var primaryItem: NSMenuItem?
    private var statusLineItem: NSMenuItem?
    /// Pause and Resume share one item: only one of them is ever the right
    /// action, and two items would leave a disabled one sitting there
    /// (TLK-039 review S7).
    private var pauseItem: NSMenuItem?
    private var stopItem: NSMenuItem?
    private var discardItem: NSMenuItem?
    private var hudItem: NSMenuItem?
    private var actionInFlight = false

    private override init() { super.init() }

    // MARK: - Install

    /// Appends the Meetings section to `menu`. Idempotent per menu instance:
    /// calling twice replaces the previously built items.
    func install(in menu: NSMenu) {
        removeInstalledItems(from: menu)

        menu.addItem(NSMenuItem.separator())

        let header = NSMenuItem(title: "Meetings", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        headerItem = header

        let primary = NSMenuItem(title: "Start Meeting Recording",
                                 action: #selector(primaryAction), keyEquivalent: "")
        primary.target = self
        primary.image = NSImage(systemSymbolName: "person.2.wave.2",
                                accessibilityDescription: "Meeting recording")
        menu.addItem(primary)
        primaryItem = primary

        let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        statusLineItem = statusLine

        let pause = NSMenuItem(title: "Pause Meeting Recording",
                               action: #selector(pauseAction), keyEquivalent: "")
        pause.target = self
        pause.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: "Pause")
        menu.addItem(pause)
        pauseItem = pause

        let stop = NSMenuItem(title: "Stop Meeting Recording",
                              action: #selector(stopAction), keyEquivalent: "")
        stop.target = self
        stop.image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: "Stop")
        menu.addItem(stop)
        stopItem = stop

        let discard = NSMenuItem(title: "Discard Meeting Recording",
                                 action: #selector(discardAction), keyEquivalent: "")
        discard.target = self
        discard.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Discard")
        menu.addItem(discard)
        discardItem = discard

        let hud = NSMenuItem(title: "Hide Meeting HUD",
                             action: #selector(hudAction), keyEquivalent: "")
        hud.target = self
        hud.image = NSImage(systemSymbolName: "rectangle.inset.filled",
                            accessibilityDescription: "Meeting HUD")
        menu.addItem(hud)
        hudItem = hud

        refresh()
    }

    private func removeInstalledItems(from menu: NSMenu) {
        for item in [headerItem, primaryItem, statusLineItem, pauseItem,
                     stopItem, discardItem, hudItem].compactMap({ $0 }) {
            if let index = menu.items.firstIndex(of: item) { menu.removeItem(at: index) }
        }
        headerItem = nil; primaryItem = nil; statusLineItem = nil
        pauseItem = nil; stopItem = nil; discardItem = nil; hudItem = nil
    }

    // MARK: - Refresh

    /// Repoints the section at current session and detection state. Called from
    /// `menuWillOpen`, so the elapsed time is correct as the menu appears.
    func refresh() {
        guard primaryItem != nil else { return }
        let status = MeetingSessionController.shared.status()
        if status.state == "recording" {
            applyRecording(status)
        } else {
            applyIdle()
        }
        if actionInFlight {
            for item in [primaryItem, pauseItem, stopItem, discardItem] {
                item?.isEnabled = false
            }
        }
    }

    private func applyRecording(_ status: MeetingSessionController.Status) {
        // `durationSeconds` already excludes paused stretches, so the elapsed
        // display freezes while paused instead of counting time that is not in
        // the recording.
        let elapsed = Self.formatElapsed(status.durationSeconds ?? 0)
        primaryItem?.title = status.paused ? "Paused — \(elapsed)" : "Recording — \(elapsed)"
        primaryItem?.isEnabled = false
        primaryItem?.image = NSImage(
            systemSymbolName: status.paused ? "pause.circle.fill" : "record.circle.fill",
            accessibilityDescription: status.paused ? "Paused" : "Recording")

        if status.paused {
            statusLineItem?.title = "⏸ Nothing is being recorded while paused"
        } else {
            let health = Self.feedHealth(status)
            statusLineItem?.title = "\(health.dot) \(health.text)"
        }
        statusLineItem?.isHidden = false
        primaryItem?.toolTip = nil

        pauseItem?.title = status.paused ? "Resume Meeting Recording" : "Pause Meeting Recording"
        pauseItem?.image = NSImage(
            systemSymbolName: status.paused ? "play.circle" : "pause.circle",
            accessibilityDescription: status.paused ? "Resume" : "Pause")
        pauseItem?.isHidden = false
        stopItem?.isHidden = false
        discardItem?.isHidden = false
        hudItem?.isHidden = false
        hudItem?.title = MeetingHUDController.shared.isDiscreet
            ? "Show Meeting HUD"
            : "Hide Meeting HUD"
    }

    private func applyIdle() {
        let report = MeetingSignalMonitor.shared.report()
        let settings = MeetingDetectionSettings()

        if let candidate = report.candidate, settings.shouldPrompt(for: candidate) {
            // Co-primary surface: the notification may never have been shown.
            primaryItem?.title = "Meeting detected in \(candidate.displayName) — Start Recording"
            primaryItem?.image = NSImage(systemSymbolName: "dot.radiowaves.left.and.right",
                                         accessibilityDescription: "Meeting detected")
            statusLineItem?.title = candidate.evidence.first ?? ""
            statusLineItem?.isHidden = candidate.evidence.isEmpty
            primaryItem?.toolTip = MeetingConsentCopy.scopeSentence(for: candidate)
        } else {
            primaryItem?.title = "Start Meeting Recording"
            primaryItem?.image = NSImage(systemSymbolName: "person.2.wave.2",
                                         accessibilityDescription: "Meeting recording")
            statusLineItem?.isHidden = true
            primaryItem?.toolTip = MeetingConsentCopy.globalScopeSentence
        }
        primaryItem?.isEnabled = true
        pauseItem?.isHidden = true
        stopItem?.isHidden = true
        discardItem?.isHidden = true
        hudItem?.isHidden = true
    }

    // MARK: - Actions

    func startRecordingFromUI() {
        primaryAction()
    }

    func stopRecordingFromUI() {
        stopAction()
    }

    /// Starts a meeting recording. Scoped to the detected app when there is a
    /// live candidate, otherwise the default meeting-app scope. This is a user
    /// action every time — the menu never fires it on its own.
    @objc private func primaryAction() {
        let report = MeetingSignalMonitor.shared.report()
        let scope: SystemAudioTapService.Scope?
        let scopeBundleIDs: [String]?
        if let candidate = report.candidate, !candidate.tapBundleIDs.isEmpty {
            scope = .processes(bundleIDs: candidate.tapBundleIDs)
            scopeBundleIDs = candidate.tapBundleIDs
        } else {
            scope = nil
            scopeBundleIDs = MeetingSessionController.meetingBundleIDs
        }

        beginAction { [self] in
            do {
                let sessionID = try await MeetingSessionController.shared.start(scopeOverride: scope)
                MeetingSignalMonitor.shared.noteSessionStarted(scopeBundleIDs: scopeBundleIDs)
                MeetingHUDController.shared.reveal()
                Self.log.info("Meeting recording started from the menu bar",
                              detail: sessionID.uuidString)
            } catch {
                Self.log.error("Meeting start from the menu bar failed", detail: "\(error)")
                presentFailure("Could not start the meeting recording.", error: error)
            }
        }
    }

    /// One item, two verbs: whichever of pause/resume the session is not
    /// currently in.
    @objc private func pauseAction() {
        let paused = MeetingSessionController.shared.status().paused
        beginAction { [self] in
            do {
                if paused {
                    try await MeetingSessionController.shared.resume()
                } else {
                    try await MeetingSessionController.shared.pause()
                }
                Self.log.info(paused ? "Meeting recording resumed from the menu bar"
                                     : "Meeting recording paused from the menu bar")
            } catch {
                Self.log.error("Meeting pause/resume from the menu bar failed", detail: "\(error)")
                presentFailure(paused ? "Could not resume the meeting recording."
                                      : "Could not pause the meeting recording.", error: error)
            }
        }
    }

    @objc private func hudAction() {
        if MeetingHUDController.shared.isDiscreet {
            MeetingHUDController.shared.reveal()
        } else {
            MeetingHUDController.shared.hide()
        }
        refresh()
    }

    @objc private func stopAction() {
        beginAction { [self] in
            do {
                // A person pressed stop, so the manifest records a user stop;
                // only auto-stop passes `.autoStopped` (review B5).
                let result = try await MeetingSessionController.shared.stop(reason: .user)
                MeetingSignalMonitor.shared.noteSessionEnded()
                Self.log.info("Meeting recording stopped from the menu bar",
                              detail: "\(result.sessionID) "
                                  + "\(result.durationSeconds.formatted(.number.precision(.fractionLength(1))))s")
            } catch {
                Self.log.error("Meeting stop from the menu bar failed", detail: "\(error)")
                presentFailure("Could not stop the meeting recording.", error: error)
            }
        }
    }

    /// Discard is destructive and unrecoverable, so it confirms first.
    @objc private func discardAction() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard this meeting recording?"
        alert.informativeText = "The audio captured so far will be deleted. This cannot be undone."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Keep Recording")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        beginAction {
            do {
                try await MeetingSessionController.shared.discard()
                MeetingSignalMonitor.shared.noteSessionEnded()
                Self.log.info("Meeting recording discarded from the menu bar")
            } catch {
                Self.log.error("Meeting discard from the menu bar failed", detail: "\(error)")
            }
        }
    }

    /// Starts one asynchronous recorder operation and keeps every destructive
    /// menu item disabled until the exact result or error returns to MainActor.
    private func beginAction(_ operation: @escaping @MainActor () async -> Void) {
        guard !actionInFlight else { return }
        actionInFlight = true
        refresh()
        Task { @MainActor [weak self] in
            await operation()
            guard let self else { return }
            actionInFlight = false
            refresh()
        }
    }

    private func presentFailure(_ message: String, error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = MeetingCaptureErrorCopy.userFacingMessage(from: error)
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Formatting

    static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// A feed that has delivered nothing for this long is not "starting up"
    /// (review N3). Packet counts cannot tell "not yet" from "never", so the
    /// copy stops promising after the session has had a fair chance.
    static let feedGraceSeconds: TimeInterval = 60

    /// Feed health from packet counts: both feeds delivering is green, one is
    /// amber (the recording is still worth keeping — it is just mono), neither
    /// is red.
    static func feedHealth(_ status: MeetingSessionController.Status) -> (dot: String, text: String) {
        let micLive = (status.micPacketCount ?? 0) > 0
        let systemLive = (status.tapPacketCount ?? 0) > 0
        let systemAudioUnavailable = status.tapBinding == MeetingTapBinding.Phase.lost.rawValue
        let early = (status.durationSeconds ?? 0) < feedGraceSeconds
        switch (micLive, systemLive) {
        case (true, true): return ("🟢", "Mic and system audio")
        case (true, false):
            if systemAudioUnavailable {
                return ("🟡", "Mic only — system audio unavailable")
            }
            return ("🟡", early ? "Mic only — no system audio yet"
                                : "Mic only — no system audio on this recording")
        case (false, true):
            return ("🟡", early ? "System audio only — no mic yet"
                                : "System audio only — no mic on this recording")
        case (false, false):
            if systemAudioUnavailable {
                return ("🔴", early ? "Waiting for mic — system audio unavailable"
                                     : "No mic audio — system audio unavailable")
            }
            return ("🔴", early ? "Waiting for audio" : "No audio is reaching this recording")
        }
    }
}
