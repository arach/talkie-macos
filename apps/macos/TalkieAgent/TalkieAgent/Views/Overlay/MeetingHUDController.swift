import AppKit
import SwiftUI
import TalkieKit

private let log = Log(.ui)

extension Notification.Name {
    static let meetingHUDAppearanceDidChange = Notification.Name("TalkieMeetingHUDAppearanceDidChange")
}

/// Floating During surface for an in-progress meeting. Lives in TalkieAgent
/// because the session does. Hide collapses it to the menu-bar pill.
@available(macOS 14.4, *)
@MainActor
final class MeetingHUDController: NSObject, NSWindowDelegate {
    static let shared = MeetingHUDController()

    let model = MeetingHUDModel()
    private(set) var isDiscreet = false
    private(set) var isVisible = false

    private var panel: NSPanel?
    private var hostingView: NSHostingView<MeetingHUDView>?
    private var pollTask: Task<Void, Never>?
    private var confirmingDiscard = false
    private var lastPostedElapsed = ""
    private var lastPostedDiscreet = false

    private override init() {
        super.init()
        startPolling()
    }

    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func hide() {
        isDiscreet = true
        dismissPanel()
        postAppearance()
    }

    func reveal() {
        isDiscreet = false
        let state = MeetingSessionController.shared.status().state
        log.info("Meeting HUD reveal", detail: "state=\(state) visible=\(isVisible)")
        if state == "recording" {
            showPanel()
        }
        postAppearance()
    }

    // MARK: - Poll

    private func tick() {
        let status = MeetingSessionController.shared.status()
        guard status.state == "recording" else {
            if isVisible || isDiscreet || confirmingDiscard {
                confirmingDiscard = false
                isDiscreet = false
                dismissPanel()
                postAppearance()
            }
            return
        }

        apply(status: status)

        if isDiscreet {
            if isVisible { dismissPanel() }
            postAppearance()
            return
        }

        if !isVisible { showPanel() }
        resizeToFit()
    }

    private func apply(status: MeetingCaptureStatus) {
        if !confirmingDiscard {
            model.phase = status.paused ? .paused : .recording
        }
        model.elapsed = status.durationSeconds ?? 0
        model.micHealth = Self.health(
            packets: status.micPacketCount,
            secondsSincePacket: status.secondsSinceMicPacket,
            rms: status.micRMS,
            duration: status.durationSeconds ?? 0,
            bindingLost: false
        )
        model.sysHealth = Self.health(
            packets: status.tapPacketCount,
            secondsSincePacket: status.secondsSinceSystemPacket,
            rms: status.systemRMS,
            duration: status.durationSeconds ?? 0,
            bindingLost: status.tapBinding == "lost"
        )
        model.micLevel = status.paused ? 0.03 : MeetingHUDModel.meterLevel(rms: status.micRMS)
        model.sysLevel = status.paused ? 0.03 : MeetingHUDModel.meterLevel(rms: status.systemRMS)

        let report = MeetingSignalMonitor.shared.report()
        if let candidate = report.candidate {
            model.appName = candidate.displayName
        } else if model.appName == "Meeting" {
            model.appName = Self.appName(from: status.tapScope) ?? "Meeting"
        }
        if model.sysHealth == .dead, (status.durationSeconds ?? 0) >= MeetingMenuController.feedGraceSeconds {
            model.scopeLine = "mic only — system audio denied"
        } else {
            model.scopeLine = "mic + \(model.appName)'s audio"
        }
    }

    private func makeRootView() -> MeetingHUDView {
        MeetingHUDView(
            model: model,
            onPause: { [weak self] in self?.pauseOrResume() },
            onResume: { [weak self] in self?.pauseOrResume() },
            onStop: { [weak self] in self?.stop() },
            onDiscard: { [weak self] in self?.discardTapped() },
            onKeep: { [weak self] in self?.keepRecording() },
            onHide: { [weak self] in self?.hide() }
        )
    }

    static func health(
        packets: Int?,
        secondsSincePacket: Double?,
        rms: Double?,
        duration: Double,
        bindingLost: Bool
    ) -> MeetingHUDFeedHealth {
        if bindingLost { return .dead }
        let early = duration < MeetingMenuController.feedGraceSeconds
        let hasPackets = (packets ?? 0) > 0
        if !hasPackets { return early ? .low : .dead }
        if let rms, rms > 0, rms < MeetingFeedActivityTracker.defaultRMSThreshold * 1.4 {
            return .low
        }
        if (secondsSincePacket ?? 0) > 8 { return .low }
        return .ok
    }

    private static func appName(from tapScope: String?) -> String? {
        guard let tapScope, !tapScope.isEmpty else { return nil }
        if tapScope.localizedCaseInsensitiveContains("zoom") { return "Zoom" }
        if tapScope.localizedCaseInsensitiveContains("teams") { return "Teams" }
        if tapScope.localizedCaseInsensitiveContains("meet") { return "Meet" }
        if tapScope.localizedCaseInsensitiveContains("webex") { return "Webex" }
        if tapScope.localizedCaseInsensitiveContains("FaceTime") { return "FaceTime" }
        return nil
    }

    // MARK: - Panel

    private func showPanel() {
        if panel != nil {
            isVisible = true
            return
        }

        let hosting = NSHostingView(rootView: makeRootView())
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.wantsLayer = true
        hosting.layer?.isOpaque = false
        hosting.layer?.backgroundColor = NSColor.clear.cgColor

        var size = hosting.fittingSize
        if size.width < 100 || size.height < 80 {
            size = CGSize(width: MeetingHUDModel.width, height: 160)
        }
        let origin = Self.topRightOrigin(size: size)
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = hosting
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.sharingType = .readOnly
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.delegate = self
        panel.alphaValue = 0
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        self.hostingView = hosting
        self.panel = panel
        isVisible = true
        log.info("Meeting HUD shown")
    }

    private func dismissPanel() {
        guard let panel else {
            isVisible = false
            return
        }
        panel.orderOut(nil)
        self.panel = nil
        hostingView = nil
        isVisible = false
    }

    private func resizeToFit() {
        guard let panel, let hostingView else { return }
        let size = hostingView.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        if abs(panel.frame.size.height - size.height) < 1,
           abs(panel.frame.size.width - size.width) < 1 {
            return
        }
        var frame = panel.frame
        let maxY = frame.maxY
        frame.size = size
        frame.origin.y = maxY - size.height
        panel.setFrame(frame, display: true)
    }

    private static func topRightOrigin(size: CGSize) -> NSPoint {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let margin: CGFloat = 16
        return NSPoint(
            x: visible.maxX - size.width - margin,
            y: visible.maxY - size.height - margin
        )
    }

    private func postAppearance() {
        let elapsed = MeetingHUDModel.formatElapsed(model.elapsed)
        guard isDiscreet != lastPostedDiscreet || elapsed != lastPostedElapsed else { return }
        lastPostedDiscreet = isDiscreet
        lastPostedElapsed = elapsed
        NotificationCenter.default.post(
            name: .meetingHUDAppearanceDidChange,
            object: nil,
            userInfo: [
                "discreet": isDiscreet,
                "paused": model.phase == .paused,
                "elapsed": elapsed,
            ]
        )
    }

    // MARK: - Actions

    private var actionInFlight = false

    private func performAction(_ action: @escaping @MainActor () async throws -> Void) {
        guard !actionInFlight else { return }
        actionInFlight = true
        Task { @MainActor in
            defer {
                actionInFlight = false
                MeetingMenuController.shared.refresh()
            }
            do {
                try await action()
            } catch {
                log.error("Meeting HUD action failed", detail: "\(error)")
                presentFailure(error)
            }
        }
    }

    /// The HUD is the only surface a user is looking at when a meeting action
    /// fails, so it must say what happened in words. Core Audio and the
    /// recorder's control socket both speak in codes; `MeetingCaptureErrorCopy`
    /// is where those become sentences.
    private func presentFailure(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = Self.isDiskShortfall(error)
            ? "This meeting is safe, but it needs disk space to finish"
            : "Could not finish that meeting action"
        alert.informativeText = MeetingCaptureErrorCopy.userFacingMessage(from: error)
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private static func isDiskShortfall(_ error: Error) -> Bool {
        MeetingDiskSpaceShortfall.parse(String(describing: error)) != nil
            || MeetingDiskSpaceShortfall.parse(error.localizedDescription) != nil
    }

    private func pauseOrResume() {
        performAction {
            if MeetingSessionController.shared.status().paused {
                try await MeetingSessionController.shared.resume()
            } else {
                try await MeetingSessionController.shared.pause()
            }
        }
    }

    private func stop() {
        performAction { [self] in
            _ = try await MeetingSessionController.shared.stop(reason: .user)
            MeetingSignalMonitor.shared.noteSessionEnded()
            finishCaptureAction()
        }
    }

    private func discardTapped() {
        if confirmingDiscard {
            performAction { [self] in
                try await MeetingSessionController.shared.discard()
                MeetingSignalMonitor.shared.noteSessionEnded()
                finishCaptureAction()
            }
            return
        }
        confirmingDiscard = true
        model.phase = .discard
        resizeToFit()
    }

    private func finishCaptureAction() {
        confirmingDiscard = false
        isDiscreet = false
        dismissPanel()
        postAppearance()
    }

    private func keepRecording() {
        confirmingDiscard = false
        model.phase = MeetingSessionController.shared.status().paused ? .paused : .recording
        resizeToFit()
    }
}
