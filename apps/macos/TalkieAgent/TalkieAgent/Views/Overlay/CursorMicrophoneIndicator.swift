import AppKit
import CoreText
import SwiftUI
import TalkieKit

/// A passive recording cue that follows the pointer without taking focus or clicks.
@MainActor
final class CursorMicrophoneIndicator {
    static let shared = CursorMicrophoneIndicator()

    private var panel: NSPanel?
    private var expandedPreview = false
    private weak var previewHost: NSView?
    private var embeddedView: NSView?
    var simulatedPointer: NSPoint?

    init(previewHost: NSView? = nil) { self.previewHost = previewHost }

    private func installContent(_ view: NSView) {
        if let previewHost {
            embeddedView?.removeFromSuperview()
            embeddedView = view
            view.isHidden = !enabled
            previewHost.addSubview(view)
        } else { panel?.contentView = view }
    }

    private func showPresentation() {
        if previewHost != nil { embeddedView?.isHidden = false; syncEmbeddedFrame() }
        else { panel?.orderFrontRegardless() }
    }

    private func syncEmbeddedFrame() {
        guard let host = previewHost, let window = host.window, let panel else { return }
        embeddedView?.frame = host.convert(window.convertFromScreen(panel.frame), from: nil)
    }

    private var presentationBounds: NSRect? {
        guard let host = previewHost, let window = host.window else { return nil }
        return window.convertToScreen(host.convert(host.bounds, to: nil))
    }

    private var trackingTask: Task<Void, Never>?
    private let meter = CursorMicrophoneMeter()
    private var velocity = CGVector.zero
    private var lastUpdateTime: TimeInterval = 0
    private var currentScreen: NSScreen?

    private var completionTask: Task<Void, Never>?
    private var completionStartedAt: TimeInterval?
    private var screenshotPulseStartedAt: TimeInterval?
    private let log = Log(.ui)

    static let enabledKey = "cursorCompanionEnabled"
    private var enabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    func refreshVisibility() {
        guard trackingTask != nil else { return }
        if enabled { showPresentation() }
        else { panel?.orderOut(nil); embeddedView?.isHidden = true }
    }

    /// Expand the same window, keeping capture actions reachable while the pointer moves.
    func presentCapturePreview(_ view: NSView, visibleInScreenCapture: Bool) -> Bool {
        guard enabled, trackingTask != nil, !meter.isComplete, let panel else { return false }
        expandedPreview = true
        velocity = .zero
        let origin = panel.frame.origin
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 144, height: 144))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.96).cgColor
        container.layer?.cornerRadius = 12
        view.frame = NSRect(x: 0, y: 40, width: 144, height: 104)
        container.addSubview(view)
        let badge = NSHostingView(rootView: CursorMicrophoneBadge(meter: meter))
        badge.frame = NSRect(x: 52, y: 0, width: 40, height: 40)
        container.addSubview(badge)
        installContent(container)
        panel.ignoresMouseEvents = false
        panel.sharingType = visibleInScreenCapture ? .readOnly : .none
        let bounds = presentationBounds ?? (currentScreen ?? NSScreen.main)?.visibleFrame ?? panel.frame
        let frame = NSRect(x: max(bounds.minX, min(origin.x - 52, bounds.maxX - 144)),
                           y: max(bounds.minY, min(origin.y, bounds.maxY - 144)),
                           width: 144, height: 144)
        panel.setFrame(frame, display: true)
        showPresentation()
        if visibleInScreenCapture && previewHost == nil {
            NotificationCenter.default.post(name: .talkieScreenCaptureOverlayDidBecomeVisible,
                                            object: NSNumber(value: panel.windowNumber))
        }
        return true
    }

    func collapseCapturePreview() {
        guard expandedPreview, let panel else { return }
        expandedPreview = false
        let origin = panel.frame.origin
        installContent(NSHostingView(rootView: CursorMicrophoneBadge(meter: meter)))
        panel.ignoresMouseEvents = true
        panel.sharingType = .readOnly
        panel.setFrame(NSRect(x: origin.x + 52, y: origin.y, width: 40, height: 40), display: true)
        syncEmbeddedFrame()
        velocity = .zero
    }

    var captureTreatmentName: String { meter.captureTreatment.title }

    /// Every treatment title, in menu order.
    var captureTreatmentOptions: [String] { CursorCaptureTreatment.allCases.map(\.title) }

    func cycleCaptureTreatment() {
        let choices = CursorCaptureTreatment.allCases
        let index = choices.firstIndex(of: meter.captureTreatment) ?? 0
        apply(choices[(index + 1) % choices.count])
    }

    /// Picks a treatment by its display title. Unknown titles are ignored.
    func selectCaptureTreatment(named title: String) {
        guard let choice = CursorCaptureTreatment.allCases.first(where: { $0.title == title }) else { return }
        apply(choice)
    }

    private func apply(_ treatment: CursorCaptureTreatment) {
        meter.captureTreatment = treatment
        UserDefaults.standard.set(treatment.rawValue, forKey: "cursorCaptureTreatmentV2")
        log.info("Cursor capture treatment: \(treatment.title)")
    }

    func updateState(_ state: LiveState) {
        completionTask?.cancel()
        completionTask = nil
        if state == .listening {
            meter.screenshotCount = 0
            meter.screenshotRipple = 1
            screenshotPulseStartedAt = nil
        }
        meter.isComplete = false
        meter.completionProgress = 0
        completionStartedAt = nil
        meter.isProcessing = state != .listening && state != .idle
        meter.visibility = 1
        setVisible(state != .idle)
    }

    func screenshotCaptured(count: Int) {
        guard trackingTask != nil, !meter.isComplete else {
            log.debug("Cursor screenshot cue ignored: tracking=\(trackingTask != nil), complete=\(meter.isComplete)")
            return
        }
        meter.screenshotCount = count
        meter.screenshotRipple = 0
        screenshotPulseStartedAt = ProcessInfo.processInfo.systemUptime
        log.info("Cursor screenshot cue: count=\(count), panel=\(String(describing: panel?.frame)), content=\(String(describing: panel?.contentView?.frame))")
    }

    /// Called only by successful processing paths, never cancellation or recovery.
    func showCompleted() {
        completionTask?.cancel()
        collapseCapturePreview()
        meter.isProcessing = false
        meter.isComplete = true
        meter.completionProgress = 0
        completionStartedAt = ProcessInfo.processInfo.systemUptime
        meter.visibility = 1
        setVisible(true)
        completionTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(450))
                guard let self else { return }
                self.meter.visibility = 0
                try await Task.sleep(for: .milliseconds(180))
                self.setVisible(false)
            } catch { return }
        }
    }

    private func setVisible(_ recording: Bool) {
        guard recording else {
            collapseCapturePreview()
            trackingTask?.cancel()
            trackingTask = nil
            panel?.orderOut(nil)
            embeddedView?.isHidden = true
            meter.level = 0
            meter.screenshotCount = 0
            meter.screenshotRipple = 1
            screenshotPulseStartedAt = nil
            completionStartedAt = nil
            meter.completionProgress = 0
            velocity = .zero
            currentScreen = nil
            return
        }
        guard trackingTask == nil else { return }

        if panel == nil {
            TalkieKitFonts.registerBundledFonts()
            let panel = CursorMicrophonePanel(
                contentRect: NSRect(x: 0, y: 0, width: 40, height: 40),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            self.panel = panel
            installContent(NSHostingView(rootView: CursorMicrophoneBadge(meter: meter)))
        }

        lastUpdateTime = ProcessInfo.processInfo.systemUptime
        updatePosition(immediate: true)
        if enabled { showPresentation() }
        // Poll only during capture. Reading the pointer requires no global event tap.
        trackingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(16))
                } catch {
                    return
                }
                self?.updatePosition()
            }
        }
    }

    private func updatePosition(immediate: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.05, max(0.001, now - lastUpdateTime))
        lastUpdateTime = now
        if let startedAt = screenshotPulseStartedAt {
            meter.screenshotRipple = min(1, (now - startedAt) / 0.9)
            if meter.screenshotRipple >= 1 { screenshotPulseStartedAt = nil }
        }
        let input = previewHost == nil ? AudioLevelMonitor.shared.level : Float(0.25 + 0.2 * sin(now * 5))
        let targetLevel = meter.isProcessing || meter.isComplete || (previewHost == nil && AudioLevelMonitor.shared.isSilent) || !input.isFinite
            ? 0 : sqrt(CGFloat(max(0, min(1, input))))
        let response = targetLevel > meter.level ? 0.065 : 0.24
        meter.level += (targetLevel - meter.level) * (1 - exp(-dt / response))
        if meter.isProcessing {
            meter.particleTime = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : now
        }
        if meter.isComplete, let startedAt = completionStartedAt {
            meter.completionProgress = min(1, (now - startedAt) / 0.45)
        }
        guard let panel, !expandedPreview else { return }
        let pointer = simulatedPointer ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) else {
            return
        }
        let bounds = (presentationBounds ?? screen.frame).insetBy(dx: 4, dy: 4)
        let size = panel.frame.size
        let gap: CGFloat = 10 // Eight points of transparent ripple space preserve the bubble gap.
        var x = pointer.x + gap
        var y = pointer.y - gap - size.height
        if x + size.width > bounds.maxX { x = pointer.x - gap - size.width }
        if y < bounds.minY { y = pointer.y + gap }
        let origin = NSPoint(
            x: max(bounds.minX, min(x, bounds.maxX - size.width)),
            y: max(bounds.minY, min(y, bounds.maxY - size.height))
        )
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let next: NSPoint
        if immediate || reduceMotion || currentScreen !== screen {
            next = origin
            velocity = .zero
        } else {
            // Critically damped spring: preserve momentum through turns, without bounce.
            // Pull harder as the gap grows, then soften the last stretch of the arrival.
            let delta = NSPoint(x: panel.frame.minX - origin.x, y: panel.frame.minY - origin.y)
            let distance = hypot(delta.x, delta.y)
            let omega: CGFloat = 12 + 8 * min(1, distance / 140)
            let decay = exp(-omega * dt)
            let carry = CGVector(dx: velocity.dx + omega * delta.x,
                                 dy: velocity.dy + omega * delta.y)
            next = NSPoint(x: origin.x + (delta.x + carry.dx * dt) * decay,
                           y: origin.y + (delta.y + carry.dy * dt) * decay)
            velocity = CGVector(dx: (velocity.dx - omega * carry.dx * dt) * decay,
                                dy: (velocity.dy - omega * carry.dy * dt) * decay)
        }
        currentScreen = screen
        let clamped = NSPoint(x: max(bounds.minX, min(next.x, bounds.maxX - size.width)),
                              y: max(bounds.minY, min(next.y, bounds.maxY - size.height)))
        if panel.frame.origin != clamped { panel.setFrameOrigin(clamped) }
        syncEmbeddedFrame()
    }
}

private final class CursorMicrophonePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Observable
private final class CursorMicrophoneMeter {
    var level: CGFloat = 0
    var isProcessing = false
    var isComplete = false
    var completionProgress: Double = 0
    var particleTime: TimeInterval = 0
    var visibility: Double = 1
    var captureTreatment = CursorCaptureTreatment(rawValue: UserDefaults.standard.object(forKey: "cursorCaptureTreatmentV2") as? Int ?? 3) ?? .orbit
    var screenshotCount = 0
    var screenshotRipple: Double = 1
}

private struct CursorMicrophoneBadge: View {
    let meter: CursorMicrophoneMeter
    private let markSize = CGSize(width: 9.5, height: 12)
    private let mark = CursorTalkieMark()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if meter.isComplete {
                CursorProcessingParticles(time: meter.particleTime,
                                          settle: meter.completionProgress,
                                          reduceMotion: reduceMotion)
                    .frame(width: 18, height: 18)
            } else if meter.isProcessing {
                CursorProcessingParticles(time: meter.particleTime)
                    .frame(width: 18, height: 18)
            } else {
                mark.fill(Ink.primary)
                    .overlay(alignment: .bottom) {
                        Accent.solid
                            .frame(height: markSize.height * meter.level)
                            .frame(width: markSize.width, height: markSize.height, alignment: .bottom)
                            .mask(mark)
                    }
                    .frame(width: markSize.width, height: markSize.height)
                    // Optical balance for the bold glyph's rightward foot.
                    .offset(x: -0.25, y: 0.25)
            }
        }
        .frame(width: 24, height: 24)
        .background(Surface.surface, in: Circle())
        .overlay(Circle().strokeBorder(Stroke.normal, lineWidth: 0.5))
        .frame(width: 40, height: 40)
        .overlay {
            CursorScreenshotFrame(count: meter.screenshotCount,
                                    treatment: meter.captureTreatment,
                                    progress: meter.screenshotRipple,
                                    reduceMotion: reduceMotion)
        }
        .animation(.easeOut(duration: 0.14), value: meter.isProcessing)
        .animation(.easeOut(duration: 0.14), value: meter.isComplete)
        .scaleEffect(reduceMotion ? 1 : 0.86 + 0.14 * meter.visibility)
        .opacity(meter.visibility)
        .animation(.easeOut(duration: 0.18), value: meter.visibility)
        .accessibilityLabel(Text(meter.isComplete ? "Done" : (meter.isProcessing ? "Processing" : "Recording")))
        .allowsHitTesting(false)
    }
}

/// Fit the actual JetBrains Mono glyph bounds, excluding font side bearings and line padding.
private struct CursorTalkieMark: Shape {
    private let outline: Path

    init() {
        let font = CTFontCreateWithName("JetBrainsMono-Bold" as CFString, 100, nil)
        var character: UniChar = 116 // lowercase t
        var glyph: CGGlyph = 0
        if CTFontGetGlyphsForCharacters(font, &character, &glyph, 1),
           let path = CTFontCreatePathForGlyph(font, glyph, nil) {
            outline = Path(path)
        } else {
            outline = Path()
        }
    }

    func path(in rect: CGRect) -> Path {
        let bounds = outline.boundingRect
        guard bounds.width > 0, bounds.height > 0 else { return Path() }
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        return outline.applying(CGAffineTransform(
            a: scale, b: 0, c: 0, d: -scale,
            tx: rect.midX - bounds.midX * scale,
            ty: rect.midY + bounds.midY * scale
        ))
    }
}

/// A contained mixing motion, driven by the indicator's existing capture-only clock.
/// `settle` gathers the particles toward the center as a completion cue.
private struct CursorProcessingParticles: View {
    let time: TimeInterval
    var settle: Double = 0
    var reduceMotion = false

    var body: some View {
        Canvas { context, size in
            let gather = 1 - settle * 0.85
            for index in 0..<9 {
                let seed = Double(index) * 2.399963
                let drift = reduceMotion ? 0 : settle * 0.9
                let phase = time * (index.isMultiple(of: 2) ? 1.7 : -1.35) + seed + drift
                let radius = (3.0 + Double(index % 3) * 1.8) * gather
                let x = size.width / 2 + cos(phase) * radius
                let y = size.height / 2 + sin(phase * 1.13 + seed) * radius * 0.8
                let diameter = (1.6 + Double(index % 3) * 0.35) * (1 - settle * 0.3)
                let dot = Path(ellipseIn: CGRect(x: x - diameter / 2, y: y - diameter / 2,
                                                width: diameter, height: diameter))
                let color = index.isMultiple(of: 3) ? Ink.primary : Accent.solid
                let opacity = 0.65 + Double(index % 3) * 0.15
                context.fill(dot, with: .color(color.opacity(min(1, opacity + settle * 0.35))))
            }
        }
    }
}

private enum CursorCaptureTreatment: Int, CaseIterable {
    case film, angles, box, orbit

    var title: String {
        switch self {
        case .orbit: "Border Ticks"
        case .film: "Thin Film"
        case .angles: "Two Angles"
        case .box: "Thin Box"
        }
    }
}

/// Three separate live treatments share a small count and lower-right anchor.
private struct CursorScreenshotFrame: View {
    let count: Int
    let treatment: CursorCaptureTreatment
    let progress: Double
    let reduceMotion: Bool

    var body: some View {
        Canvas { context, size in
            guard count > 0 else { return }
            if treatment == .orbit {
                let angles: [Double] = [-90, 30, 150, -30, 90, 210]
                for index in 0..<min(count, angles.count) {
                    let angle = angles[index] * .pi / 180
                    let phase = min(1, progress * 5)
                    let pop = reduceMotion || index != min(count, angles.count) - 1
                        ? 1 : phase + 0.18 * sin(phase * .pi)
                    let diameter = 3 * pop
                    let center = CGPoint(x: size.width / 2 + cos(angle) * 12,
                                         y: size.height / 2 + sin(angle) * 12)
                    context.fill(Path(ellipseIn: CGRect(x: center.x - diameter / 2,
                                                        y: center.y - diameter / 2,
                                                        width: diameter, height: diameter)),
                                 with: .color(Color(red: 0.27, green: 0.34, blue: 1)))
                }
                if count > 6 {
                    context.draw(Text(count > 99 ? "99+" : count.formatted())
                        .font(.custom("JetBrainsMono-Regular", size: 6.5))
                        .foregroundStyle(Ink.primary),
                        at: CGPoint(x: size.width / 2, y: size.height - 3))
                }
                return
            }
            let label = count > 99 ? "99+" : count.formatted()
            let width: CGFloat = count > 99 ? 19 : (count > 9 ? 15 : 11)
            let badge = CGRect(x: size.width - 2 - width, y: size.height - 10,
                               width: width, height: 9)
            let snap = reduceMotion ? 1 : min(1, progress * 3)
            let inset = 0.3 * sin(snap * .pi)
            let frame = badge.insetBy(dx: inset, dy: inset)
            let ink = Ink.primary
            if treatment == .angles {
                var brackets = Path()
                brackets.move(to: CGPoint(x: frame.minX, y: frame.minY + 3))
                brackets.addLine(to: CGPoint(x: frame.minX, y: frame.minY))
                brackets.addLine(to: CGPoint(x: frame.minX + 3, y: frame.minY))
                brackets.move(to: CGPoint(x: frame.maxX - 3, y: frame.maxY))
                brackets.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY))
                brackets.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY - 3))
                context.stroke(brackets, with: .color(ink),
                               style: StrokeStyle(lineWidth: 0.6, lineCap: .square))
            } else {
                context.stroke(Path(roundedRect: frame, cornerRadius: 0.6),
                               with: .color(ink), lineWidth: 0.6)
            }
            if treatment == .film {
                for x in [frame.minX + 1.5, frame.maxX - 1.5] {
                    for offset in [2.5, 4.5, 6.5] {
                        let hole = CGRect(x: x - 0.35, y: frame.minY + offset - 0.45,
                                          width: 0.7, height: 0.9)
                        context.fill(Path(roundedRect: hole, cornerRadius: 0.1),
                                     with: .color(ink.opacity(0.7)))
                    }
                }
            }
            let text = Text(label)
                .font(.custom("JetBrainsMono-Regular", size: 6.5))
                .foregroundStyle(ink)
            context.draw(text, at: CGPoint(x: badge.midX, y: badge.midY), anchor: .center)
        }
    }
}

