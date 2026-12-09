#if os(macOS)
//
//  ScreenCaptureOverlay.swift
//  Talkie
//
//  Clean V2 baseline for screenshot selection UX:
//  - Region mode: drag rectangle + size label
//  - Window mode: lightweight hover highlight + click select
//  - No magnifier/live preview/watermark
//

import AppKit
import ScreenCaptureKit

private let log = Log(.ui)

public extension Notification.Name {
    static let talkieScreenCaptureOverlayDidBecomeVisible = Notification.Name(
        "to.talkie.screenCaptureOverlayDidBecomeVisible"
    )
}

private enum OverlayMode {
    case region
    case window
    case display
}

@MainActor
public final class ScreenCaptureOverlay {
    private let isVisibleInScreenCapture: Bool
    private var overlayWindow: NSWindow?
    private var overlayView: OverlayView?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?

    /// Visible in screen capture by default. The selection overlay is part of
    /// what Talkie does, so recordings and demos should show it. Surfaces that
    /// turn shareable announce themselves via
    /// `talkieScreenCaptureOverlayDidBecomeVisible`, so Talkie's own recordings
    /// still exclude them and never film their own chrome.
    public init(isVisibleInScreenCapture: Bool = true) {
        self.isVisibleInScreenCapture = isVisibleInScreenCapture
    }

    public func selectRegion(
        freezesDesktop: Bool = false,
        keyboardSelection: Bool = true,
        onModeSwitch: ((CaptureBarMode) -> Void)? = nil
    ) async -> CGRect? {
        await selectRegionSelection(
            freezesDesktop: freezesDesktop,
            allowsScrollingCapture: false,
            keyboardSelection: keyboardSelection,
            onModeSwitch: onModeSwitch
        )?.rect
    }

    /// Select a screen region while optionally exposing Shift as a modifier
    /// for capturing the scrollable content underneath the selected viewport.
    ///
    /// `keyboardSelection` enables the TLK-037 keyboard grammar (arrows move,
    /// H/J/K/L resize, Return confirms). HUD-armed overlays pass false so the
    /// HUD keeps ownership of plain arrow keys while it is on screen.
    public func selectRegionSelection(
        freezesDesktop: Bool = false,
        allowsScrollingCapture: Bool = true,
        keyboardSelection: Bool = true,
        onModeSwitch: ((CaptureBarMode) -> Void)? = nil
    ) async -> CaptureRegionSelection? {
        let prearmedCursor = CursorLease(cursor: OverlayView.cursor(for: .region))
        prearmedCursor.activate()

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens[0]

        // Freeze-first: grab (or await) a full-display still before the overlay
        // becomes key. Taking key focus dismisses menus/popovers, so the still
        // must be ready before showOverlay().
        var frozenBackground: NSImage?
        if freezesDesktop {
            if !CaptureFreezeStore.shared.isPrimed {
                CaptureFreezeStore.shared.prime(for: screen)
            }
            frozenBackground = await CaptureFreezeStore.shared.displayImage(forScreenFrame: screen.frame)
        }

        return await withCheckedContinuation { continuation in
            let view = OverlayView(mode: .region)
            var didResume = false
            let resume: (CaptureRegionSelection?) -> Void = { result in
                guard !didResume else { return }
                didResume = true
                prearmedCursor.deactivate()
                continuation.resume(returning: result)
            }
            view.onRegionSelected = { resume($0) }
            view.onCancelled = { resume(nil) }
            view.onModeSwitch = onModeSwitch
            view.allowsScrollingCapture = allowsScrollingCapture
            view.keyboardSelectionEnabled = keyboardSelection
            view.frozenSnapshot = frozenBackground
            showOverlay(with: view, on: screen)
            prearmedCursor.deactivate()
        }
    }

    public func cancel() {
        overlayView?.cancel()
    }

    public func selectWindow(keyboardSelection: Bool = true) async -> CGWindowID? {
        let prearmedCursor = CursorLease(cursor: OverlayView.cursor(for: .window))
        prearmedCursor.activate()

        // Capture semantic focus before the overlay becomes key. Reading AX
        // focus after showOverlay() can report Talkie itself instead of the
        // window the user was looking at when they invoked capture.
        let initialFocusedWindow = keyboardSelection ? CaptureAXFocusReader.focusedWindow() : nil

        return await withCheckedContinuation { continuation in
            let view = OverlayView(mode: .window)
            view.keyboardSelectionEnabled = keyboardSelection
            view.initialAXFocusedWindow = initialFocusedWindow
            var didResume = false
            let resume: (CGWindowID?) -> Void = { result in
                guard !didResume else { return }
                didResume = true
                prearmedCursor.deactivate()
                continuation.resume(returning: result)
            }
            view.onWindowSelected = { resume($0) }
            view.onCancelled = { resume(nil) }
            showOverlay(with: view)
            prearmedCursor.deactivate()
        }
    }

    /// Keyboard-cycle through displays and confirm one for full-screen
    /// capture. The overlay re-homes onto each display as it is selected so
    /// the entire chosen display is visibly highlighted before capture.
    public func selectDisplay() async -> UInt32? {
        await withCheckedContinuation { continuation in
            let view = OverlayView(mode: .display)
            view.keyboardSelectionEnabled = true
            var didResume = false
            let resume: (UInt32?) -> Void = { result in
                guard !didResume else { return }
                didResume = true
                continuation.resume(returning: result)
            }
            view.onDisplaySelected = { resume($0) }
            view.onCancelled = { resume(nil) }
            showOverlay(with: view)
        }
    }

    private func showOverlay(with view: OverlayView, on targetScreen: NSScreen? = nil) {
        let mouse = NSEvent.mouseLocation
        let screen = targetScreen
            ?? NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens[0]

        let window = OverlayPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.level = .statusBar
        window.animationBehavior = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true
        window.sharingType = isVisibleInScreenCapture ? .readOnly : .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false

        view.frame = NSRect(origin: .zero, size: screen.frame.size)
        view.screenOrigin = screen.frame.origin
        view.autoresizingMask = [.width, .height]
        view.onDismiss = { [weak self] in self?.dismiss() }

        window.contentView = view
        window.orderFrontRegardless()
        window.makeKey()
        window.makeFirstResponder(view)

        log.info(
            "Presenting screen capture selection overlay",
            detail: "mode=\(view.modeDescription) "
                + "keyboard=\(view.keyboardSelectionEnabled) "
                + "sharing=\(isVisibleInScreenCapture ? "shareable" : "excluded")"
        )

        overlayWindow = window
        overlayView = view
        installKeyMonitors()
        view.prepareSelectionModel()
        view.activateCursor()
        if isVisibleInScreenCapture {
            NotificationCenter.default.post(
                name: .talkieScreenCaptureOverlayDidBecomeVisible,
                object: NSNumber(value: window.windowNumber)
            )
        }
        Task { @MainActor [weak view] in
            view?.activateCursor()
            view?.seedWindowHighlightUnderCursor()
        }
    }

    private func dismiss() {
        removeKeyMonitors()
        overlayView?.releaseTransientResources()
        overlayWindow?.orderOut(nil)
        overlayWindow?.contentView = nil
        overlayWindow = nil
        overlayView = nil
    }

    private func installKeyMonitors() {
        removeKeyMonitors()
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                _ = self?.handleKeyEvent(event, fromGlobalMonitor: true)
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                self?.handleKeyEvent(event, fromGlobalMonitor: false) ?? false
            }
            return handled ? nil : event
        }
    }

    private func removeKeyMonitors() {
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    private func handleKeyEvent(_ event: NSEvent, fromGlobalMonitor: Bool) -> Bool {
        guard let overlayView else { return false }
        if fromGlobalMonitor, overlayView.keyboardSelectionEnabled {
            // The event was delivered to another app: key focus escaped the
            // overlay. A global monitor observes without consuming, so
            // navigation keys must not be acted on here — the other app is
            // typing them too. Reacquire key focus, keep Escape working.
            if event.keyCode == 53 {
                overlayView.cancel()
                return true
            }
            overlayWindow?.makeKey()
            if let overlayWindow {
                overlayWindow.makeFirstResponder(overlayView)
            }
            return false
        }
        return overlayView.handleControlKey(event)
    }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class CursorLease {
    private let cursor: NSCursor
    private var isActive = false

    init(cursor: NSCursor) {
        self.cursor = cursor
    }

    func activate() {
        guard !isActive else {
            cursor.set()
            return
        }
        cursor.push()
        cursor.set()
        isActive = true
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        NSCursor.pop()
    }

    deinit {
        deactivate()
    }
}

private final class OverlayView: NSView {
    private struct WindowCandidate: Sendable {
        let id: CGWindowID
        let frameCG: CGRect
        let snapFrameCocoa: CGRect
        let highlightFrameCocoa: CGRect
        let ownerPID: pid_t
        let appName: String?
        let title: String?
    }

    let mode: OverlayMode

    var onRegionSelected: ((CaptureRegionSelection) -> Void)?
    var onWindowSelected: ((CGWindowID) -> Void)?
    var onDisplaySelected: ((UInt32) -> Void)?
    var onCancelled: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onModeSwitch: ((CaptureBarMode) -> Void)?

    var screenOrigin: CGPoint = .zero
    var allowsScrollingCapture = false

    /// TLK-037: keyboard-complete target selection. When enabled the view
    /// owns a CaptureSelectionModel; keyboard and pointer input dispatch the
    /// same commands into it and drawing observes it.
    var keyboardSelectionEnabled = false
    var initialAXFocusedWindow: CaptureAXFocusReader.FocusedWindow?

    var modeDescription: String {
        switch mode {
        case .region: "region"
        case .window: "window"
        case .display: "display"
        }
    }

    private var selectionModel: CaptureSelectionModel?
    /// Flips on the first keyboard geometry command. While active, a pointer
    /// drag re-shapes the shared rectangle instead of committing on release,
    /// and Return is the single confirmation path.
    private var keyboardRegionSessionActive = false
    private var showsCompactLegend = false
    private var sessionKeyboardCommands = 0
    private var pendingAnnouncementTask: Task<Void, Never>?
    private var pendingAnnouncementText: String?
    private var screenParamsObserver: (any NSObjectProtocol)?

    /// Pre-captured still of the desktop the overlay is sitting on. When
    /// present (region mode), it's painted as the view background so the
    /// user crops a frozen image — windows can't reflow under them, the
    /// menu bar clock can't tick mid-drag. Loaded just after the overlay is
    /// armed; nil falls back to live-desktop behavior.
    var frozenSnapshot: NSImage?

    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?
    private var lastDragDrawRect: NSRect = .zero
    private var suppressWindowSnapping = false
    private var scrollingModifierActive = false
    private var highlightedWindowID: CGWindowID?
    private var highlightedWindowFrame: CGRect?
    private var pendingWindowHoverUpdate = false
    private var lastWindowHoverUpdateAt: CFAbsoluteTime = 0
    private var windowCandidatesRefreshTask: Task<Void, Never>?
    private var windowCandidates: [WindowCandidate] = []
    private var windowCandidatesUpdatedAtNs: UInt64 = 0
    private var completed = false
    private var didPushCursor = false

    private let windowHoverUpdateInterval: CFAbsoluteTime = 1.0 / 90.0
    private let windowCacheRefreshIntervalNs: UInt64 = 1_200_000_000 // 1.2s
    private let windowSnapDistance: CGFloat = 12
    private var richCaptureUIEnabled: Bool { false }
    private var selectionAccent: NSColor {
        NSColor(calibratedRed: 0.96, green: 0.66, blue: 0.34, alpha: 1)
    }
    private var overlayCursor: NSCursor {
        Self.cursor(for: mode)
    }

    fileprivate static func cursor(for mode: OverlayMode) -> NSCursor {
        switch mode {
        case .region: regionCursor
        case .window: cameraCursor
        case .display: .arrow
        }
    }

    private static let regionCursor: NSCursor = {
        let size = NSSize(width: 28, height: 28)
        let center = NSPoint(x: size.width / 2, y: size.height / 2)
        let image = NSImage(size: size)
        image.lockFocus()

        func strokeCrosshair(color: NSColor, lineWidth: CGFloat) {
            color.setStroke()
            let path = NSBezierPath()
            path.lineWidth = lineWidth
            path.lineCapStyle = .round

            path.move(to: NSPoint(x: center.x, y: 3))
            path.line(to: NSPoint(x: center.x, y: 10))
            path.move(to: NSPoint(x: center.x, y: 18))
            path.line(to: NSPoint(x: center.x, y: 25))
            path.move(to: NSPoint(x: 3, y: center.y))
            path.line(to: NSPoint(x: 10, y: center.y))
            path.move(to: NSPoint(x: 18, y: center.y))
            path.line(to: NSPoint(x: 25, y: center.y))
            path.stroke()

            let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6))
            ring.lineWidth = lineWidth
            ring.stroke()
        }

        strokeCrosshair(color: NSColor.black.withAlphaComponent(0.55), lineWidth: 3)
        strokeCrosshair(color: NSColor.white.withAlphaComponent(0.96), lineWidth: 1.2)

        image.unlockFocus()
        return NSCursor(image: image, hotSpot: center)
    }()

    private static let cameraCursor: NSCursor = {
        let size = NSSize(width: 24, height: 24)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(white: 0.12, alpha: 0.88).setFill()
        NSBezierPath(ovalIn: NSRect(origin: .zero, size: size)).fill()
        if let symbol = NSImage(systemSymbolName: "camera.fill", accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            let rendered = symbol.withSymbolConfiguration(config) ?? symbol
            rendered.isTemplate = true
            NSColor.white.set()
            rendered.draw(in: NSRect(x: 6, y: 6, width: 12, height: 12))
        }
        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
    }()

    init(mode: OverlayMode) {
        self.mode = mode
        super.init(frame: .zero)
        setupTrackingArea()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: overlayCursor)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        activateCursor()
        refreshWindowCandidatesForCurrentScreen(forceRefresh: false)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }

    override func removeFromSuperview() {
        releaseTransientResources()
        super.removeFromSuperview()
    }

    func releaseTransientResources() {
        pendingWindowHoverUpdate = false
        windowCandidatesRefreshTask?.cancel()
        windowCandidatesRefreshTask = nil
        pendingAnnouncementTask?.cancel()
        pendingAnnouncementTask = nil
        pendingAnnouncementText = nil
        initialAXFocusedWindow = nil
        if let screenParamsObserver {
            NotificationCenter.default.removeObserver(screenParamsObserver)
            self.screenParamsObserver = nil
        }
        selectionModel = nil
        keyboardRegionSessionActive = false
        frozenSnapshot = nil
        windowCandidates.removeAll(keepingCapacity: false)
        highlightedWindowID = nil
        highlightedWindowFrame = nil
        dragStart = nil
        dragCurrent = nil
        lastDragDrawRect = .zero
        suppressWindowSnapping = false
        scrollingModifierActive = false
        deactivateCursor()
    }

    override func draw(_ dirtyRect: NSRect) {
        clearDirtyRect(dirtyRect)
        paintFrozenSnapshot()
        switch mode {
        case .region:
            drawRegionSelection()
        case .window:
            drawWindowHighlight()
        case .display:
            drawDisplaySelection()
        }
        drawKeyboardLegend()
    }

    private func clearDirtyRect(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .clear
        dirtyRect.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    func installFrozenSnapshot(_ snapshot: NSImage?) {
        guard mode == .region, !completed, dragStart == nil, dragCurrent == nil else { return }
        frozenSnapshot = snapshot
        if snapshot != nil {
            needsDisplay = true
        }
    }

    /// Paints the frozen desktop snapshot as the view background for
    /// the region-selection session once it is available. If the user
    /// starts dragging before the snapshot returns, region mode keeps the
    /// live desktop rather than changing the background mid-drag. Window
    /// mode keeps live behaviour because it relies on hovering real windows,
    /// not cropping pixels.
    private func paintFrozenSnapshot() {
        guard mode == .region, let snapshot = frozenSnapshot else { return }
        snapshot.draw(in: bounds, from: .zero, operation: .copy, fraction: 1.0)
    }

    private func drawRegionSelection() {
        guard let start = dragStart, let current = dragCurrent else {
            drawKeyboardRegionSelection()
            return
        }
        let selection = regionSelection(start: start, current: current)
        let rect = selection.rect
        guard rect.width > 2, rect.height > 2 else { return }

        let border = NSBezierPath(rect: rect.insetBy(dx: 0.75, dy: 0.75))
        selectionAccent.withAlphaComponent(selection.didSnap ? 0.95 : 0.88).setStroke()
        border.lineWidth = selection.didSnap ? 2 : 1.5
        border.stroke()

        if richCaptureUIEnabled {
            let crosshairLength: CGFloat = 6
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let crosshair = NSBezierPath()
            crosshair.move(to: NSPoint(x: center.x - crosshairLength, y: center.y))
            crosshair.line(to: NSPoint(x: center.x + crosshairLength, y: center.y))
            crosshair.move(to: NSPoint(x: center.x, y: center.y - crosshairLength))
            crosshair.line(to: NSPoint(x: center.x, y: center.y + crosshairLength))
            NSColor.white.withAlphaComponent(0.72).setStroke()
            crosshair.lineWidth = 1
            crosshair.stroke()
        }

        let sizeLabel = "\(Int(rect.width)) x \(Int(rect.height))"
        let label: String
        if allowsScrollingCapture {
            label = scrollingModifierActive
                ? "\(sizeLabel)  ·  Scrolling capture  ·  Esc stops"
                : "\(sizeLabel)  ·  Hold ⇧ to scroll"
        } else {
            label = sizeLabel
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
            .backgroundColor: NSColor(white: 0, alpha: 0.6),
        ]
        let size = label.size(withAttributes: attrs)
        let point = NSPoint(x: rect.midX - size.width / 2, y: rect.maxY + 6)
        label.draw(at: point, withAttributes: attrs)
    }

    private func regionSelection(
        start: NSPoint,
        current: NSPoint,
        allowsWindowSnapping: Bool? = nil
    ) -> (rect: NSRect, didSnap: Bool) {
        let rawRect = Self.dragRect(start: start, current: current)
        let shouldSnap = allowsWindowSnapping ?? !suppressWindowSnapping
        guard shouldSnap, rawRect.width > 2, rawRect.height > 2 else {
            return (rawRect, false)
        }

        return snappedRegionSelection(for: rawRect)
    }

    private func snappedRegionSelection(for rawRect: NSRect) -> (rect: NSRect, didSnap: Bool) {
        guard !windowCandidates.isEmpty else { return (rawRect, false) }

        var bestLeft: (value: CGFloat, distance: CGFloat)?
        var bestRight: (value: CGFloat, distance: CGFloat)?
        var bestBottom: (value: CGFloat, distance: CGFloat)?
        var bestTop: (value: CGFloat, distance: CGFloat)?

        func consider(_ target: CGFloat, for edge: CGFloat, best: inout (value: CGFloat, distance: CGFloat)?) {
            let distance = abs(target - edge)
            guard distance <= windowSnapDistance else { return }
            if let currentBest = best {
                guard distance < currentBest.distance else { return }
            }
            best = (target, distance)
        }

        for candidate in windowCandidates {
            guard let frame = localSnapFrame(for: candidate) else { continue }

            let overlapsSelectionVertically = frame.maxY >= rawRect.minY - windowSnapDistance
                && frame.minY <= rawRect.maxY + windowSnapDistance
            if overlapsSelectionVertically {
                consider(frame.minX, for: rawRect.minX, best: &bestLeft)
                consider(frame.maxX, for: rawRect.minX, best: &bestLeft)
                consider(frame.minX, for: rawRect.maxX, best: &bestRight)
                consider(frame.maxX, for: rawRect.maxX, best: &bestRight)
            }

            let overlapsSelectionHorizontally = frame.maxX >= rawRect.minX - windowSnapDistance
                && frame.minX <= rawRect.maxX + windowSnapDistance
            if overlapsSelectionHorizontally {
                consider(frame.minY, for: rawRect.minY, best: &bestBottom)
                consider(frame.maxY, for: rawRect.minY, best: &bestBottom)
                consider(frame.minY, for: rawRect.maxY, best: &bestTop)
                consider(frame.maxY, for: rawRect.maxY, best: &bestTop)
            }
        }

        let left = bestLeft?.value ?? rawRect.minX
        let right = bestRight?.value ?? rawRect.maxX
        let bottom = bestBottom?.value ?? rawRect.minY
        let top = bestTop?.value ?? rawRect.maxY
        guard right - left > 5, top - bottom > 5 else { return (rawRect, false) }

        let snappedRect = NSRect(x: left, y: bottom, width: right - left, height: top - bottom).standardized
        let didSnap = bestLeft != nil || bestRight != nil || bestBottom != nil || bestTop != nil
        return (snappedRect, didSnap)
    }

    private func localSnapFrame(for candidate: WindowCandidate) -> NSRect? {
        let screenRect = NSRect(origin: screenOrigin, size: bounds.size)
        let clippedFrame = candidate.snapFrameCocoa.intersection(screenRect)
        guard !clippedFrame.isNull, clippedFrame.width > 4, clippedFrame.height > 4 else { return nil }
        return NSRect(
            x: clippedFrame.minX - screenOrigin.x,
            y: clippedFrame.minY - screenOrigin.y,
            width: clippedFrame.width,
            height: clippedFrame.height
        ).standardized
    }

    private static func dragRect(start: NSPoint, current: NSPoint) -> NSRect {
        NSRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        ).standardized
    }

    private func drawWindowHighlight() {
        guard let frame = highlightedWindowFrame else { return }

        let local = NSRect(
            x: frame.origin.x - screenOrigin.x,
            y: frame.origin.y - screenOrigin.y,
            width: frame.width,
            height: frame.height
        )
        drawRegionBackdrop(excluding: local)

        let fill = NSBezierPath(roundedRect: local, xRadius: 6, yRadius: 6)
        selectionAccent.withAlphaComponent(0.07).setFill()
        fill.fill()

        let border = NSBezierPath(roundedRect: local, xRadius: 6, yRadius: 6)
        selectionAccent.withAlphaComponent(keyboardSelectionEnabled ? 0.95 : 0.82).setStroke()
        border.lineWidth = keyboardSelectionEnabled ? 2 : 1
        border.stroke()

        drawWindowMetadataCard(near: local)
    }

    private func drawRegionBackdrop(excluding rect: NSRect) {
        NSColor(white: 0, alpha: 0.16).setFill()

        let top = NSRect(x: 0, y: rect.maxY, width: bounds.width, height: max(0, bounds.maxY - rect.maxY))
        let bottom = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, rect.minY))
        let left = NSRect(x: 0, y: rect.minY, width: max(0, rect.minX), height: rect.height)
        let right = NSRect(x: rect.maxX, y: rect.minY, width: max(0, bounds.maxX - rect.maxX), height: rect.height)

        top.fill()
        bottom.fill()
        left.fill()
        right.fill()
    }

    // MARK: Keyboard-selection drawing (TLK-037)

    /// The keyboard-owned rectangle, drawn whenever no pointer drag is in
    /// flight. Same accent and label language as the drag path, plus corner
    /// ticks that mark it as an adjustable, not-yet-committed selection.
    private func drawKeyboardRegionSelection() {
        guard keyboardSelectionEnabled, let globalRect = selectionModel?.regionRect else { return }
        let rect = NSRect(
            x: globalRect.minX - screenOrigin.x,
            y: globalRect.minY - screenOrigin.y,
            width: globalRect.width,
            height: globalRect.height
        )

        drawRegionBackdrop(excluding: rect)

        let border = NSBezierPath(rect: rect.insetBy(dx: 0.75, dy: 0.75))
        selectionAccent.withAlphaComponent(0.95).setStroke()
        border.lineWidth = 2
        border.stroke()

        // Corner ticks: geometry is live and editable.
        let tick: CGFloat = 14
        let ticks = NSBezierPath()
        for (corner, dx, dy) in [
            (NSPoint(x: rect.minX, y: rect.minY), tick, tick),
            (NSPoint(x: rect.maxX, y: rect.minY), -tick, tick),
            (NSPoint(x: rect.minX, y: rect.maxY), tick, -tick),
            (NSPoint(x: rect.maxX, y: rect.maxY), -tick, -tick),
        ] {
            ticks.move(to: NSPoint(x: corner.x + dx, y: corner.y))
            ticks.line(to: corner)
            ticks.line(to: NSPoint(x: corner.x, y: corner.y + dy))
        }
        selectionAccent.setStroke()
        ticks.lineWidth = 3
        ticks.stroke()

        drawInfoPill(
            "\(Int(rect.width)) x \(Int(rect.height))  ·  ↵ capture",
            centeredAt: NSPoint(x: rect.midX, y: min(rect.maxY + 6, bounds.maxY - 24))
        )
    }

    private func drawDisplaySelection() {
        guard let model = selectionModel, let display = model.activeDisplay else {
            drawCenterCard(["No displays available", "esc cancel"])
            return
        }

        let inset = bounds.insetBy(dx: 5, dy: 5)
        let border = NSBezierPath(rect: inset)
        selectionAccent.withAlphaComponent(0.92).setStroke()
        border.lineWidth = 6
        border.stroke()

        var lines: [String] = []
        if model.displays.count > 1, let ordinal = model.activeDisplayOrdinal {
            lines.append("Display \(ordinal) of \(model.displays.count)")
        } else {
            lines.append("Display")
        }
        if let name = display.name {
            lines.append(name)
        }
        lines.append("\(Int(display.frame.width)) x \(Int(display.frame.height))")
        drawCenterCard(lines)
    }

    /// App, title, dimensions, and position in the candidate set for the
    /// selected window. White-on-scrim so it stays legible over bright and
    /// dark content; information is text, never color alone.
    private func drawWindowMetadataCard(near local: NSRect) {
        guard keyboardSelectionEnabled, let model = selectionModel,
              let window = model.selectedWindow else { return }

        var title = window.appName ?? "Window"
        if let windowTitle = window.title, !windowTitle.isEmpty {
            title += " — \(windowTitle)"
        }
        if title.count > 70 {
            title = String(title.prefix(69)) + "…"
        }
        var detail = "\(Int(window.frame.width)) x \(Int(window.frame.height))"
        if let ordinal = model.selectedWindowOrdinal {
            detail += "  ·  \(ordinal) of \(model.windows.count)"
        }
        detail += "  ·  ↵ capture"

        let anchor = NSPoint(
            x: local.midX,
            y: min(local.maxY + 8, bounds.maxY - 44)
        )
        drawInfoPill(title, centeredAt: NSPoint(x: anchor.x, y: anchor.y + 19))
        drawInfoPill(detail, centeredAt: anchor)
    }

    private func drawKeyboardLegend() {
        guard keyboardSelectionEnabled, selectionModel != nil else { return }

        let lines: [String]
        switch mode {
        case .region:
            if showsCompactLegend {
                lines = ["arrows move · H J K L size · ↵ capture · esc"]
            } else {
                var confirm = "↵ capture · esc cancel"
                if allowsScrollingCapture {
                    confirm = "↵ capture · ⇧↵ scrolling · esc cancel"
                }
                lines = [
                    "↑ ↓ ← → move · ⇧ fast · ⌥ precise",
                    "H J K L grow · ⇧ shrink",
                    confirm,
                ]
            }
        case .window:
            if selectionModel?.windows.isEmpty == true {
                drawCenterCard(["No capturable windows", "esc cancel"])
                return
            }
            if showsCompactLegend {
                lines = ["⇥ cycle · arrows nearest · ↵ capture · esc"]
            } else {
                lines = [
                    "⇥ next · ⇧⇥ previous · ↑ ↓ ← → nearest",
                    "↵ capture · esc cancel",
                ]
            }
        case .display:
            lines = ["⇥ / → next · ⇧⇥ / ← previous · ↵ capture · esc cancel"]
        }

        drawLegendCard(lines)
    }

    // MARK: Text chrome primitives

    private func drawInfoPill(_ text: String, centeredAt point: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
            .backgroundColor: NSColor(white: 0, alpha: 0.6),
        ]
        let size = text.size(withAttributes: attrs)
        var origin = NSPoint(x: point.x - size.width / 2, y: point.y)
        origin.x = max(4, min(origin.x, bounds.maxX - size.width - 4))
        origin.y = max(4, min(origin.y, bounds.maxY - size.height - 4))
        text.draw(at: origin, withAttributes: attrs)
    }

    private func drawLegendCard(_ lines: [String]) {
        drawTextCard(lines, centerX: bounds.midX, bottomY: 48, emphasizeFirstLine: false)
    }

    private func drawCenterCard(_ lines: [String]) {
        let lineHeight: CGFloat = 20
        let totalHeight = CGFloat(lines.count) * lineHeight + 24
        drawTextCard(
            lines,
            centerX: bounds.midX,
            bottomY: bounds.midY - totalHeight / 2,
            emphasizeFirstLine: true
        )
    }

    private func drawTextCard(_ lines: [String], centerX: CGFloat, bottomY: CGFloat, emphasizeFirstLine: Bool) {
        guard !lines.isEmpty else { return }
        let bodyFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        let headFont = emphasizeFirstLine
            ? NSFont.systemFont(ofSize: 14, weight: .semibold)
            : bodyFont

        var lineSizes: [NSSize] = []
        for (index, line) in lines.enumerated() {
            let font = index == 0 ? headFont : bodyFont
            lineSizes.append(line.size(withAttributes: [.font: font]))
        }
        let lineHeight: CGFloat = emphasizeFirstLine ? 20 : 17
        let width = (lineSizes.map(\.width).max() ?? 0) + 28
        let height = CGFloat(lines.count) * lineHeight + 18

        let card = NSRect(
            x: (centerX - width / 2).rounded(),
            y: bottomY.rounded(),
            width: width.rounded(),
            height: height.rounded()
        )
        let path = NSBezierPath(roundedRect: card, xRadius: 9, yRadius: 9)
        NSColor(white: 0, alpha: 0.68).setFill()
        path.fill()
        NSColor(white: 1, alpha: 0.14).setStroke()
        path.lineWidth = 1
        path.stroke()

        // Draw top line first (lines[0] at the top of the card).
        for (index, line) in lines.enumerated() {
            let font = index == 0 ? headFont : bodyFont
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor(white: 1, alpha: index == 0 ? 0.96 : 0.85),
            ]
            let size = lineSizes[index]
            let y = card.maxY - 12 - CGFloat(index + 1) * lineHeight + (lineHeight - size.height) / 2
            let x = card.midX - size.width / 2
            line.draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        overlayCursor.set()
        if mode == .display {
            // Pointer confirmation of the highlighted display.
            confirmKeyboardSelection(scrollingRequested: false)
            return
        }
        guard mode == .region else {
            handleWindowClick()
            return
        }

        let point = convert(event.locationInWindow, from: nil)
        refreshWindowCandidatesForCurrentScreen(forceRefresh: true)
        suppressWindowSnapping = event.modifierFlags.contains(.option)
        scrollingModifierActive = allowsScrollingCapture && event.modifierFlags.contains(.shift)
        dragStart = point
        dragCurrent = point
        lastDragDrawRect = dragInvalidationRect(
            for: point,
            current: point,
            allowsWindowSnapping: !suppressWindowSnapping
        )
        // Full-view invalidate so the frozen snapshot paints across the
        // whole desktop on the first draw of the drag. Without this the
        // snapshot would only paint inside the small drag-region rect.
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .region, let start = dragStart else { return }
        overlayCursor.set()
        refreshWindowCandidatesForCurrentScreen(forceRefresh: false)
        let previousRect = lastDragDrawRect
        let nextPoint = convert(event.locationInWindow, from: nil)
        suppressWindowSnapping = event.modifierFlags.contains(.option)
        scrollingModifierActive = allowsScrollingCapture && event.modifierFlags.contains(.shift)
        dragCurrent = nextPoint
        let nextRect = dragInvalidationRect(
            for: start,
            current: nextPoint,
            allowsWindowSnapping: !suppressWindowSnapping
        )
        lastDragDrawRect = nextRect
        invalidateDragRegion(previous: previousRect, current: nextRect)
    }

    override func mouseUp(with event: NSEvent) {
        guard mode == .region, let start = dragStart, let current = dragCurrent else { return }
        overlayCursor.set()
        refreshWindowCandidatesForCurrentScreen(forceRefresh: false)
        suppressWindowSnapping = event.modifierFlags.contains(.option)
        scrollingModifierActive = allowsScrollingCapture && event.modifierFlags.contains(.shift)

        let rect = regionSelection(start: start, current: current).rect
        guard rect.width > 5, rect.height > 5 else {
            dragStart = nil
            dragCurrent = nil
            suppressWindowSnapping = false
            let previousRect = lastDragDrawRect
            lastDragDrawRect = .zero
            invalidateDragRegion(previous: previousRect, current: .zero)
            return
        }

        let screenRect = CGRect(
            x: rect.origin.x + screenOrigin.x,
            y: rect.origin.y + screenOrigin.y,
            width: rect.width,
            height: rect.height
        )

        // Once a keyboard session owns the rectangle, a drag re-shapes that
        // same shared rectangle and Return stays the single commit path. A
        // pure pointer flow keeps its original release-to-capture behavior.
        if keyboardRegionSessionActive, var model = selectionModel {
            model.setRegionRect(screenRect)
            selectionModel = model
            dragStart = nil
            dragCurrent = nil
            suppressWindowSnapping = false
            lastDragDrawRect = .zero
            needsDisplay = true
            announceSelectionChange()
            return
        }

        let behavior: RegionCaptureBehavior = scrollingModifierActive ? .scrollingContent : .visibleContent
        complete()
        onRegionSelected?(CaptureRegionSelection(rect: screenRect, behavior: behavior))
    }

    override func flagsChanged(with event: NSEvent) {
        guard mode == .region, let start = dragStart, let current = dragCurrent else {
            super.flagsChanged(with: event)
            return
        }

        overlayCursor.set()
        let previousRect = lastDragDrawRect
        suppressWindowSnapping = event.modifierFlags.contains(.option)
        scrollingModifierActive = allowsScrollingCapture && event.modifierFlags.contains(.shift)
        let nextRect = dragInvalidationRect(
            for: start,
            current: current,
            allowsWindowSnapping: !suppressWindowSnapping
        )
        lastDragDrawRect = nextRect
        invalidateDragRegion(previous: previousRect, current: nextRect)
    }

    override func mouseMoved(with event: NSEvent) {
        overlayCursor.set()
        guard mode == .window else { return }
        scheduleWindowHoverUpdate()
    }

    override func mouseEntered(with event: NSEvent) {
        activateCursor()
    }

    private func handleWindowClick() {
        guard mode == .window else { return }
        if keyboardSelectionEnabled, var model = selectionModel {
            // A click must preserve the pointer contract even when the model
            // was initially seeded from the AX-focused window. Mouse movement
            // may never have fired before this first click, so synchronize the
            // model with the window under the pointer before confirming it.
            let pointer = NSEvent.mouseLocation
            if let under = model.windows.first(where: { $0.frame.contains(pointer) }) {
                _ = model.selectWindow(id: under.id)
                selectionModel = model
                syncWindowHighlightFromModel()
            }

            // Confirm through the same validated path as Return so pointer and
            // keyboard share invalidation and completion behavior.
            confirmKeyboardSelection(scrollingRequested: false)
            return
        }
        let selectedID = highlightedWindowID ?? windowIDUnderCursor(forceRefresh: true)
        guard let selectedID else { return }
        complete()
        onWindowSelected?(selectedID)
    }

    private func updateWindowUnderCursor(forceRefresh: Bool = false) {
        if keyboardSelectionEnabled, var model = selectionModel {
            // Hover shares selection state with the keyboard: pointing at a
            // frozen candidate selects it in the same model. Empty space
            // keeps the current selection instead of clearing the contract.
            let pointer = NSEvent.mouseLocation
            if let under = model.windows.first(where: { $0.frame.contains(pointer) }),
               model.selectedWindowID != under.id {
                _ = model.selectWindow(id: under.id)
                selectionModel = model
                syncWindowHighlightFromModel()
                announceSelectionChange()
            }
            return
        }
        guard let windowID = windowIDUnderCursor(includeFrame: true, forceRefresh: forceRefresh) else {
            if highlightedWindowID != nil {
                highlightedWindowID = nil
                highlightedWindowFrame = nil
                needsDisplay = true
            }
            return
        }

        if highlightedWindowID != windowID {
            highlightedWindowID = windowID
            needsDisplay = true
        }
    }

    private func scheduleWindowHoverUpdate() {
        guard !pendingWindowHoverUpdate else { return }
        pendingWindowHoverUpdate = true

        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastWindowHoverUpdateAt
        let delay = max(0, windowHoverUpdateInterval - elapsed)

        if delay == 0 {
            runWindowHoverUpdate()
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.runWindowHoverUpdate()
        }
    }

    private func runWindowHoverUpdate() {
        guard pendingWindowHoverUpdate else { return }
        pendingWindowHoverUpdate = false
        lastWindowHoverUpdateAt = CFAbsoluteTimeGetCurrent()
        updateWindowUnderCursor()
    }

    private func windowIDUnderCursor(includeFrame: Bool = false, forceRefresh: Bool) -> CGWindowID? {
        let screenPoint = NSEvent.mouseLocation
        let referenceHeight = Self.windowCoordinateReferenceHeight()
        let cgPoint = Self.cgPoint(forCocoaPoint: screenPoint, referenceHeight: referenceHeight)

        refreshWindowCandidatesIfNeeded(referenceHeight: referenceHeight, forceRefresh: forceRefresh)

        for candidate in windowCandidates {
            let frame = candidate.frameCG
            if cgPoint.x >= frame.minX, cgPoint.x <= frame.maxX,
               cgPoint.y >= frame.minY, cgPoint.y <= frame.maxY {
                if includeFrame {
                    highlightedWindowFrame = candidate.highlightFrameCocoa
                }
                return candidate.id
            }
        }

        return nil
    }

    private func refreshWindowCandidatesForCurrentScreen(forceRefresh: Bool) {
        let referenceHeight = Self.windowCoordinateReferenceHeight()
        refreshWindowCandidatesIfNeeded(referenceHeight: referenceHeight, forceRefresh: forceRefresh)
    }

    private func refreshWindowCandidatesIfNeeded(referenceHeight: CGFloat, forceRefresh: Bool) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        if !forceRefresh, nowNs - windowCandidatesUpdatedAtNs < windowCacheRefreshIntervalNs {
            return
        }

        let overlayWindowID = window.map { CGWindowID($0.windowNumber) }

        if forceRefresh {
            windowCandidates = Self.buildWindowCandidates(referenceHeight: referenceHeight, overlayWindowID: overlayWindowID)
            windowCandidatesUpdatedAtNs = nowNs
            return
        }

        if windowCandidatesRefreshTask != nil {
            return
        }

        // Stamp refresh start time to avoid launching many refresh tasks while this one is in flight.
        windowCandidatesUpdatedAtNs = nowNs
        windowCandidatesRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let candidates = await Task.detached(priority: .utility) {
                Self.buildWindowCandidates(referenceHeight: referenceHeight, overlayWindowID: overlayWindowID)
            }.value

            guard !Task.isCancelled else { return }
            self.windowCandidates = candidates
            self.windowCandidatesUpdatedAtNs = DispatchTime.now().uptimeNanoseconds
            self.windowCandidatesRefreshTask = nil
        }
    }

    private static func windowCoordinateReferenceHeight() -> CGFloat {
        NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? 0
    }

    nonisolated private static func cgPoint(forCocoaPoint point: CGPoint, referenceHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: referenceHeight - point.y)
    }

    nonisolated private static func cocoaFrame(forCGWindowFrame frame: CGRect, referenceHeight: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: referenceHeight - frame.minY - frame.height, width: frame.width, height: frame.height)
            .standardized
    }

    nonisolated private static func buildWindowCandidates(referenceHeight: CGFloat, overlayWindowID: CGWindowID?) -> [WindowCandidate] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var candidates: [WindowCandidate] = []
        candidates.reserveCapacity(16)

        for item in info {
            guard let layer = item[kCGWindowLayer as String] as? Int, layer == 0,
                  let windowID = item[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = item[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let w = bounds["Width"], let h = bounds["Height"] else { continue }

            if let overlayWindowID, windowID == overlayWindowID { continue }
            if w < 4 || h < 4 { continue }

            let frameCG = CGRect(x: x, y: y, width: w, height: h)
            let frameCocoa = Self.cocoaFrame(forCGWindowFrame: frameCG, referenceHeight: referenceHeight)
            candidates.append(
                WindowCandidate(
                    id: windowID,
                    frameCG: frameCG,
                    snapFrameCocoa: frameCocoa.standardized,
                    highlightFrameCocoa: frameCocoa.standardized,
                    ownerPID: item[kCGWindowOwnerPID as String] as? pid_t ?? 0,
                    appName: item[kCGWindowOwnerName as String] as? String,
                    title: item[kCGWindowName as String] as? String
                )
            )
        }

        return candidates
    }

    // MARK: - Keyboard selection (TLK-037)

    /// Builds the selection model once the view is installed in its window.
    /// Candidates are frozen for the session; they refresh only when the
    /// selected target becomes invalid or displays change.
    func prepareSelectionModel() {
        guard keyboardSelectionEnabled, selectionModel == nil else { return }
        let displays = CaptureSelectionDisplays.current()
        let activeID = displays.first(where: { $0.frame.origin == screenOrigin })?.id

        showsCompactLegend = Self.keyboardFluencyCount >= Self.fluencyThreshold

        switch mode {
        case .region:
            selectionModel = CaptureSelectionModel(
                mode: .region,
                displays: displays,
                activeDisplayID: activeID
            )

        case .window:
            refreshWindowCandidatesForCurrentScreen(forceRefresh: true)
            var model = CaptureSelectionModel(
                mode: .window,
                displays: displays,
                activeDisplayID: activeID,
                windows: selectionWindows(from: windowCandidates)
            )
            let focused = initialAXFocusedWindow
            initialAXFocusedWindow = nil
            let focusedID = focused.flatMap {
                CaptureAXWindowMatcher.match(pid: $0.pid, frame: $0.frame, title: $0.title, in: model.windows)?.id
            }
            model.seedWindowSelection(
                focusedWindowID: focusedID,
                pointerLocation: NSEvent.mouseLocation
            )
            selectionModel = model
            syncWindowHighlightFromModel()
            log.info(
                "Keyboard window selection seeded",
                detail: "candidates=\(model.windows.count) axMatched=\(focusedID != nil) "
                    + "axAvailable=\(focused != nil)"
            )

        case .display:
            selectionModel = CaptureSelectionModel(
                mode: .display,
                displays: displays,
                activeDisplayID: activeID
            )
            observeScreenParameterChanges()
        }

        needsDisplay = true
        announceSelectionChange(initial: true)
    }

    /// Keep every on-screen candidate in the frozen session list. The overlay
    /// re-homes to the selected window's display as keyboard navigation moves
    /// across displays, so the highlighted target remains the capture contract.
    private func selectionWindows(from candidates: [WindowCandidate]) -> [CaptureSelectionWindow] {
        candidates.map { candidate in
            CaptureSelectionWindow(
                id: UInt32(candidate.id),
                frame: candidate.snapFrameCocoa,
                ownerPID: candidate.ownerPID,
                appName: candidate.appName,
                title: candidate.title
            )
        }
    }

    private func syncWindowHighlightFromModel() {
        guard let model = selectionModel else { return }
        rehomeToSelectedWindowIfNeeded()
        highlightedWindowID = model.selectedWindow.map { CGWindowID($0.id) }
        highlightedWindowFrame = model.selectedWindow?.frame
        needsDisplay = true
    }

    private func rehomeToSelectedWindowIfNeeded() {
        guard mode == .window,
              let selectedFrame = selectionModel?.selectedWindow?.frame,
              let window else { return }

        let bestDisplay = CaptureSelectionDisplays.current()
            .compactMap { display -> (display: CaptureSelectionDisplay, area: CGFloat)? in
                let intersection = display.frame.intersection(selectedFrame)
                guard !intersection.isNull else { return nil }
                return (display, intersection.width * intersection.height)
            }
            .max(by: { $0.area < $1.area })?
            .display

        guard let bestDisplay, bestDisplay.frame.origin != screenOrigin else { return }
        window.setFrame(bestDisplay.frame, display: true)
        screenOrigin = bestDisplay.frame.origin
    }

    func handleControlKey(_ event: NSEvent) -> Bool {
        let selectionActive = keyboardSelectionEnabled && selectionModel != nil

        // While keyboard selection owns plain arrows, mode switching keeps
        // working through the Hyper-modified arrows only.
        if let onModeSwitch, event.isCaptureModeSwitchArrow, !selectionActive || event.hasHyperModifiers {
            onModeSwitch(event.keyCode == 123 ? .screenshot : .video)
            return true
        }

        if event.keyCode == 53 {
            cancel()
            return true
        }

        guard selectionActive else { return false }
        return handleSelectionKey(event)
    }

    private func handleSelectionKey(_ event: NSEvent) -> Bool {
        // A pointer drag in flight owns the geometry.
        guard dragStart == nil else { return false }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Leave ⌘/⌃ chords to the app and system.
        guard !flags.contains(.command), !flags.contains(.control) else { return false }

        switch event.keyCode {
        case 36, 76: // Return / keypad Enter
            confirmKeyboardSelection(scrollingRequested: flags.contains(.shift))
            return true
        case 48: // Tab
            return handleTabCommand(backward: flags.contains(.shift))
        case 123: return handleArrowCommand(.left, flags: flags)
        case 124: return handleArrowCommand(.right, flags: flags)
        case 125: return handleArrowCommand(.down, flags: flags)
        case 126: return handleArrowCommand(.up, flags: flags)
        default: break
        }

        guard mode == .region else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "h": return handleResizeCommand(.left, flags: flags)
        case "j": return handleResizeCommand(.down, flags: flags)
        case "k": return handleResizeCommand(.up, flags: flags)
        case "l": return handleResizeCommand(.right, flags: flags)
        default: return false
        }
    }

    /// Movement grammar: plain = 8pt, ⇧ = fast travel (40pt), ⌥ = precise (1pt).
    private func moveStep(for flags: NSEvent.ModifierFlags) -> CaptureRegionStep {
        if flags.contains(.option) { return .fine }
        if flags.contains(.shift) { return .coarse }
        return .normal
    }

    private func handleArrowCommand(_ direction: CaptureDirection, flags: NSEvent.ModifierFlags) -> Bool {
        guard var model = selectionModel else { return false }
        switch mode {
        case .region:
            let seeded = model.regionRect == nil
            _ = model.moveRegion(direction, step: moveStep(for: flags))
            selectionModel = model
            keyboardRegionSessionActive = true
            recordKeyboardCommand(seeded ? "region.seed" : "region.move")
            needsDisplay = true
            announceSelectionChange()
            return true
        case .window:
            let changed = model.selectWindow(inDirection: direction)
            selectionModel = model
            if changed {
                syncWindowHighlightFromModel()
                recordKeyboardCommand("window.spatial")
                announceSelectionChange()
            }
            return true
        case .display:
            let backward = direction == .left || direction == .down
            let changed = backward ? model.selectPreviousDisplay() : model.selectNextDisplay()
            selectionModel = model
            if changed {
                rehomeToActiveDisplay()
                recordKeyboardCommand("display.cycle")
                announceSelectionChange()
            }
            return true
        }
    }

    /// Resize grammar (region): H/J/K/L push the left/bottom/top/right edge
    /// outward; ⇧ pulls that edge inward instead; ⌥ makes the step precise.
    private func handleResizeCommand(_ direction: CaptureDirection, flags: NSEvent.ModifierFlags) -> Bool {
        guard var model = selectionModel, mode == .region else { return false }
        let step: CaptureRegionStep = flags.contains(.option) ? .fine : .normal
        _ = model.resizeRegion(direction, outward: !flags.contains(.shift), step: step)
        selectionModel = model
        keyboardRegionSessionActive = true
        recordKeyboardCommand("region.resize")
        needsDisplay = true
        announceSelectionChange()
        return true
    }

    private func handleTabCommand(backward: Bool) -> Bool {
        guard var model = selectionModel else { return false }
        switch mode {
        case .region:
            // A region session has a single target; Tab has nothing to cycle.
            return true
        case .window:
            let changed = backward ? model.selectPreviousWindow() : model.selectNextWindow()
            selectionModel = model
            if changed {
                syncWindowHighlightFromModel()
                recordKeyboardCommand("window.cycle")
                announceSelectionChange()
            }
            return true
        case .display:
            let changed = backward ? model.selectPreviousDisplay() : model.selectNextDisplay()
            selectionModel = model
            if changed {
                rehomeToActiveDisplay()
                recordKeyboardCommand("display.cycle")
                announceSelectionChange()
            }
            return true
        }
    }

    /// Return captures exactly the highlighted target, or refuses. A target
    /// that went invalid selects its deterministic successor and announces
    /// the change instead of silently capturing something else.
    private func confirmKeyboardSelection(scrollingRequested: Bool) {
        guard var model = selectionModel else { return }
        guard let target = model.confirmationTarget else {
            log.info("Keyboard capture confirm refused", detail: "mode=\(modeDescription) reason=no-valid-target")
            announceSelectionChange()
            return
        }

        switch target {
        case .region(let rect, _):
            let behavior: RegionCaptureBehavior =
                (allowsScrollingCapture && scrollingRequested) ? .scrollingContent : .visibleContent
            log.info(
                "Keyboard capture confirmed",
                detail: "mode=region size=\(Int(rect.width))x\(Int(rect.height)) behavior=\(behavior.rawValue)"
            )
            complete()
            onRegionSelected?(CaptureRegionSelection(rect: rect, behavior: behavior))

        case .window(let window):
            guard Self.isWindowStillCapturable(CGWindowID(window.id)) else {
                let successor = model.removeWindow(id: window.id)
                selectionModel = model
                syncWindowHighlightFromModel()
                log.warning(
                    "Keyboard capture confirm refused",
                    detail: "mode=window reason=selected-window-invalidated "
                        + "remaining=\(model.windows.count)"
                )
                announceSelectionChange(force: true)
                _ = successor
                return
            }
            log.info("Keyboard capture confirmed", detail: "mode=window")
            complete()
            onWindowSelected?(CGWindowID(window.id))

        case .display(let display):
            log.info("Keyboard capture confirmed", detail: "mode=display id=\(display.id)")
            complete()
            onDisplaySelected?(display.id)
        }
    }

    private static func isWindowStillCapturable(_ id: CGWindowID) -> Bool {
        guard let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return info.contains { item in
            (item[kCGWindowNumber as String] as? CGWindowID) == id
                && (item[kCGWindowLayer as String] as? Int) == 0
        }
    }

    // MARK: Display cycling

    private func rehomeToActiveDisplay() {
        guard let display = selectionModel?.activeDisplay, let window else { return }
        window.setFrame(display.frame, display: true)
        screenOrigin = display.frame.origin
        needsDisplay = true
    }

    private func observeScreenParameterChanges() {
        guard screenParamsObserver == nil else { return }
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, var model = self.selectionModel, !self.completed else { return }
                let previousActive = model.activeDisplayID
                model.replaceDisplays(CaptureSelectionDisplays.current())
                self.selectionModel = model
                if model.activeDisplay == nil {
                    log.warning("Capture display selection emptied by disconnect")
                    self.cancel()
                    return
                }
                if model.activeDisplayID != previousActive {
                    log.info("Capture display selection re-seeded after display change")
                }
                self.rehomeToActiveDisplay()
                self.announceSelectionChange(force: true)
            }
        }
    }

    // MARK: Fluency + accessibility

    private static let fluencyDefaultsKey = "talkie.capture.keyboardSelectionCommandCount"
    private static let fluencyThreshold = 30

    private static var keyboardFluencyCount: Int {
        UserDefaults.standard.integer(forKey: fluencyDefaultsKey)
    }

    private func recordKeyboardCommand(_ command: String) {
        sessionKeyboardCommands += 1
        UserDefaults.standard.set(Self.keyboardFluencyCount + 1, forKey: Self.fluencyDefaultsKey)
        log.debug("Capture selection command", detail: "mode=\(modeDescription) command=\(command)")
    }

    override func isAccessibilityElement() -> Bool {
        keyboardSelectionEnabled
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .group
    }

    override func accessibilityLabel() -> String? {
        guard keyboardSelectionEnabled else { return nil }
        return accessibilitySummary(includeCommands: true)
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction] {
        guard keyboardSelectionEnabled else { return [] }
        var actions = [
            NSAccessibilityCustomAction(name: "Cancel Capture") { [weak self] in
                self?.cancel()
                return true
            }
        ]
        if selectionModel?.canConfirm == true {
            actions.insert(
                NSAccessibilityCustomAction(name: "Capture Selected Target") { [weak self] in
                    self?.confirmKeyboardSelection(scrollingRequested: false)
                    return true
                },
                at: 0
            )
        }
        return actions
    }

    private func accessibilitySummary(includeCommands: Bool = false) -> String {
        guard let model = selectionModel else { return "Screen capture selection" }
        var parts: [String] = []
        switch mode {
        case .region:
            if let rect = model.regionRect {
                parts.append("Region \(Int(rect.width)) by \(Int(rect.height))")
            } else {
                parts.append("Region selection. Press an arrow key to place a rectangle")
            }
            if includeCommands {
                parts.append("Arrows move. H J K L resize, Shift shrinks, Option is precise. Return captures. Escape cancels")
            }
        case .window:
            if let window = model.selectedWindow {
                var label = window.appName ?? "Window"
                if let title = window.title, !title.isEmpty {
                    label += ", \(title)"
                }
                label += ", \(Int(window.frame.width)) by \(Int(window.frame.height))"
                if let ordinal = model.selectedWindowOrdinal {
                    label += ", window \(ordinal) of \(model.windows.count)"
                }
                parts.append(label)
            } else {
                parts.append("No capturable windows")
            }
            if includeCommands {
                parts.append("Tab cycles windows, arrows pick the nearest window. Return captures. Escape cancels")
            }
        case .display:
            if let display = model.activeDisplay {
                var label = display.name ?? "Display"
                if let ordinal = model.activeDisplayOrdinal {
                    label += ", display \(ordinal) of \(model.displays.count)"
                }
                parts.append(label)
            } else {
                parts.append("No displays available")
            }
            if includeCommands {
                parts.append("Tab or arrows change display. Return captures. Escape cancels")
            }
        }
        return parts.joined(separator: ". ")
    }

    /// VoiceOver announcements are coalesced so key repeat doesn't flood
    /// speech: the latest state wins after a short quiet window.
    private func announceSelectionChange(initial: Bool = false, force: Bool = false) {
        guard keyboardSelectionEnabled else { return }
        pendingAnnouncementText = accessibilitySummary(includeCommands: initial)
        if force {
            pendingAnnouncementTask?.cancel()
            pendingAnnouncementTask = nil
        }
        guard pendingAnnouncementTask == nil else { return }
        pendingAnnouncementTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            self.pendingAnnouncementTask = nil
            guard let text = self.pendingAnnouncementText, !self.completed else { return }
            self.pendingAnnouncementText = nil
            NSAccessibility.post(
                element: self,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: text,
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ]
            )
        }
    }

    override func keyDown(with event: NSEvent) {
        if handleControlKey(event) {
            return
        }
        super.keyDown(with: event)
    }

    public func cancel() {
        complete()
        onCancelled?()
    }

    private func setupTrackingArea() {
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    func activateCursor() {
        guard window != nil, !completed else { return }
        window?.invalidateCursorRects(for: self)
        overlayCursor.set()
        if didPushCursor {
            return
        }
        overlayCursor.push()
        didPushCursor = true
    }

    func seedWindowHighlightUnderCursor() {
        guard mode == .window, window != nil, !completed else { return }
        // Keyboard selection seeds through the model (AX focus first, then
        // pointer, then frontmost); don't let the cursor overwrite that.
        guard !(keyboardSelectionEnabled && selectionModel != nil) else { return }
        // `viewDidMoveToWindow()` begins an asynchronous candidate refresh.
        // The first seed can otherwise observe the still-empty cache, decide it
        // is fresh, and remain blank until the cursor moves. Force this initial
        // lookup so a stationary cursor highlights its window immediately.
        updateWindowUnderCursor(forceRefresh: true)
    }

    func deactivateCursor() {
        guard didPushCursor else { return }
        didPushCursor = false
        NSCursor.pop()
    }

    private func dragInvalidationRect(
        for start: NSPoint,
        current: NSPoint,
        allowsWindowSnapping: Bool = true
    ) -> NSRect {
        let rect = regionSelection(
            start: start,
            current: current,
            allowsWindowSnapping: allowsWindowSnapping
        ).rect
        // Include border + size label area.
        return rect.insetBy(dx: -4, dy: -24)
    }

    private func invalidateDragRegion(previous: NSRect, current: NSRect) {
        if richCaptureUIEnabled || keyboardRegionSessionActive {
            // Keyboard sessions dim the backdrop and draw a legend; partial
            // invalidation would leave stale chrome behind the drag.
            needsDisplay = true
            return
        }

        let dirty: NSRect
        if previous.isEmpty {
            dirty = current
        } else if current.isEmpty {
            dirty = previous
        } else {
            dirty = previous.union(current)
        }

        if dirty.isEmpty {
            needsDisplay = true
        } else {
            needsDisplay = false
            setNeedsDisplay(dirty)
        }
    }

    private func complete() {
        guard !completed else { return }
        completed = true
        onDismiss?()
    }
}

private extension NSEvent {
    var isCaptureModeSwitchArrow: Bool {
        guard keyCode == 123 || keyCode == 124 else { return false }
        let activeModifiers = captureRelevantModifiers
        let hyperModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        return activeModifiers.isEmpty || activeModifiers.isSuperset(of: hyperModifiers)
    }

    var hasHyperModifiers: Bool {
        captureRelevantModifiers.isSuperset(of: [.command, .option, .control, .shift])
    }

    private var captureRelevantModifiers: NSEvent.ModifierFlags {
        let synthesizedArrowFlags: NSEvent.ModifierFlags = [.numericPad, .function]
        return modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting(synthesizedArrowFlags)
    }
}

#endif
