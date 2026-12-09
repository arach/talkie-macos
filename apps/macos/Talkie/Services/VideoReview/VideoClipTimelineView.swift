//
//  VideoClipTimelineView.swift
//  Talkie
//
//  A focused, accessible in/out timeline for Talkie's native video editor.
//

import AppKit

@MainActor
final class VideoClipTimelineView: NSView {
    enum Handle {
        case start
        case end
    }

    var onRangeChanged: ((Double, Double, Handle) -> Void)?
    var onSeek: ((Double) -> Void)?
    var onTogglePlayback: (() -> Void)?
    var isEditorEnabled = true {
        didSet {
            startHandle.isEnabled = isEditorEnabled
            endHandle.isEnabled = isEditorEnabled
            alphaValue = isEditorEnabled ? 1 : 0.55
            if !isEditorEnabled,
               window?.firstResponder === self
                || window?.firstResponder === startHandle
                || window?.firstResponder === endHandle {
                window?.makeFirstResponder(nil)
            }
        }
    }

    private let startHandle = VideoClipRangeHandle(label: String(localized: "In point"))
    private let endHandle = VideoClipRangeHandle(label: String(localized: "Out point"))
    private var thumbnailImages: [NSImage] = []
    private var duration: Double = 1
    private var startSeconds: Double = 0
    private var endSeconds: Double = 1
    private var playheadSeconds: Double = 0
    private var frameDurationSeconds: Double = 1 / 30
    private var activeHandle: Handle?
    private var isScrubbing = false

    private let horizontalInset: CGFloat = 18
    private let verticalInset: CGFloat = 2
    private let handleHitWidth: CGFloat = 24
    private let handleVisualWidth: CGFloat = 10
    private let trackRadius: CGFloat = 6
    private let minimumSelectionSeconds: Double = 0.1

    /// Fraction of the track within which a handle's time chip flips to the
    /// inner side so it never renders off the edge of the strip.
    private let labelFlipMargin: Double = 0.075

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEditorEnabled }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Video range"))

        startHandle.onDrag = { [weak self] locationX in
            self?.moveHandle(.start, to: locationX)
        }
        startHandle.onNudge = { [weak self] direction in
            self?.nudgeHandle(.start, direction: direction)
        }
        endHandle.onDrag = { [weak self] locationX in
            self?.moveHandle(.end, to: locationX)
        }
        endHandle.onNudge = { [weak self] direction in
            self?.nudgeHandle(.end, direction: direction)
        }

        addSubview(startHandle)
        addSubview(endHandle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// True while a trim handle has keyboard focus, so the editor does not
    /// steal Left/Right for playhead stepping.
    var isHandleFirstResponder: Bool {
        window?.firstResponder === startHandle || window?.firstResponder === endHandle
    }

    func configure(duration: Double, frameDuration: Double) {
        self.duration = max(duration, 0)
        frameDurationSeconds = max(frameDuration, 1 / 240)
        startSeconds = 0
        endSeconds = self.duration
        playheadSeconds = 0
        updateAccessibilityValues()
        needsLayout = true
        needsDisplay = true
    }

    func setRange(start: Double, end: Double) {
        startSeconds = min(max(0, start), duration)
        endSeconds = min(max(startSeconds + selectionFloor, end), duration)
        if endSeconds > duration {
            endSeconds = duration
            startSeconds = max(0, duration - selectionFloor)
        }
        updateAccessibilityValues()
        needsLayout = true
        needsDisplay = true
    }

    func setPlayhead(_ seconds: Double) {
        playheadSeconds = min(max(0, seconds), duration)
        needsDisplay = true
    }

    func setThumbnails(_ images: [NSImage]) {
        thumbnailImages = images
        needsDisplay = true
    }

    /// Mark in/out at the current playhead. Exposed so the editor window can
    /// drive these from anywhere in its key handling, not only while the
    /// filmstrip happens to hold focus.
    func markInAtPlayhead() {
        setHandle(.start, seconds: playheadSeconds)
    }

    func markOutAtPlayhead() {
        setHandle(.end, seconds: playheadSeconds)
    }

    var playhead: Double { playheadSeconds }
    var frameStep: Double { frameDurationSeconds }
    var clipDuration: Double { duration }

    override func layout() {
        super.layout()
        let track = trackRect
        startHandle.frame = handleFrame(centeredAt: xPosition(for: startSeconds, in: track), in: track)
        endHandle.frame = handleFrame(centeredAt: xPosition(for: endSeconds, in: track), in: track)
    }

    /// At the very ends of the clip a centred handle would hang half off the
    /// filmstrip, which reads as a rendering bug. Tuck it inside instead — the
    /// same way the ends of a scrubber sit within their track.
    private func handleFrame(centeredAt x: CGFloat, in track: NSRect) -> NSRect {
        let inset = handleVisualWidth / 2
        let center = min(max(x, track.minX + inset), track.maxX - inset)
        return NSRect(
            x: center - handleHitWidth / 2,
            y: track.minY,
            width: handleHitWidth,
            height: track.height
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let track = snap(trackRect)
        let trackPath = NSBezierPath(roundedRect: track, xRadius: trackRadius, yRadius: trackRadius)
        VideoReviewChrome.mediaWell.setFill()
        trackPath.fill()

        let startX = snapX(xPosition(for: startSeconds, in: track))
        let endX = snapX(xPosition(for: endSeconds, in: track))

        NSGraphicsContext.saveGraphicsState()
        trackPath.addClip()
        drawThumbnails(in: track)

        // Everything outside the selection is excluded footage. Marking the
        // selection this way — by what's dimmed rather than by an outline
        // around it — avoids running an accent along an edge that the corner
        // radius would clip into a nub.
        VideoReviewChrome.mediaMask.setFill()
        NSRect(x: track.minX, y: track.minY, width: max(0, startX - track.minX), height: track.height).fill()
        NSRect(x: endX, y: track.minY, width: max(0, track.maxX - endX), height: track.height).fill()

        drawWellShading(in: track)
        NSGraphicsContext.restoreGraphicsState()

        VideoReviewChrome.mediaHairline.setStroke()
        let hairline = NSBezierPath(
            roundedRect: track.insetBy(dx: hairlineWidth / 2, dy: hairlineWidth / 2),
            xRadius: trackRadius - hairlineWidth / 2,
            yRadius: trackRadius - hairlineWidth / 2
        )
        hairline.lineWidth = hairlineWidth
        hairline.stroke()

        drawPlayhead(in: track)
        drawHandleLabel(Self.formatTime(startSeconds), at: startX, for: .start, in: track)
        drawHandleLabel(Self.formatTime(endSeconds), at: endX, for: .end, in: track)
    }

    // MARK: - Pixel snapping
    //
    // Every edge in this view is derived from a time fraction, so without
    // snapping the rails, playhead, mask edges and thumbnail seams all land on
    // fractional device pixels and render soft.

    private var backingScale: CGFloat { window?.backingScaleFactor ?? 2 }

    private var hairlineWidth: CGFloat { 1 / backingScale }

    private func snapX(_ x: CGFloat) -> CGFloat {
        (x * backingScale).rounded() / backingScale
    }

    private func snap(_ rect: NSRect) -> NSRect {
        backingAlignedRect(rect, options: [.alignAllEdgesNearest])
    }

    /// Subtle darkening under the top edge so the strip reads as recessed.
    private func drawWellShading(in track: NSRect) {
        let gradient = NSGradient(
            colors: [VideoReviewChrome.mediaWellShading, .clear]
        )
        gradient?.draw(
            in: NSRect(x: track.minX, y: track.minY, width: track.width, height: 8),
            angle: isFlipped ? 90 : -90
        )
    }

    override func mouseDown(with event: NSEvent) {
        guard isEditorEnabled else { return }
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        let startDistance = abs(location.x - xPosition(for: startSeconds, in: trackRect))
        let endDistance = abs(location.x - xPosition(for: endSeconds, in: trackRect))

        if min(startDistance, endDistance) <= 18 {
            activeHandle = startDistance <= endDistance ? .start : .end
            isScrubbing = false
            moveHandle(activeHandle ?? .start, to: location.x)
        } else {
            activeHandle = nil
            isScrubbing = true
            onSeek?(seconds(for: location.x, in: trackRect))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEditorEnabled else { return }
        let location = convert(event.locationInWindow, from: nil)
        if let activeHandle {
            moveHandle(activeHandle, to: location.x)
        } else if isScrubbing {
            onSeek?(seconds(for: location.x, in: trackRect))
        }
    }

    override func mouseUp(with event: NSEvent) {
        activeHandle = nil
        isScrubbing = false
    }

    override func keyDown(with event: NSEvent) {
        guard isEditorEnabled else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 49: // Space
            onTogglePlayback?()
        case 34: // I — set the in point at the playhead
            markInAtPlayhead()
        case 31: // O — set the out point at the playhead
            markOutAtPlayhead()
        case 123: // Left arrow
            onSeek?(max(0, playheadSeconds - frameDurationSeconds))
        case 124: // Right arrow
            onSeek?(min(duration, playheadSeconds + frameDurationSeconds))
        default:
            super.keyDown(with: event)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(trackRect, cursor: .pointingHand)
        addCursorRect(startHandle.frame, cursor: .resizeLeftRight)
        addCursorRect(endHandle.frame, cursor: .resizeLeftRight)
    }

    private var trackRect: NSRect {
        NSRect(
            x: horizontalInset,
            y: verticalInset,
            width: max(1, bounds.width - horizontalInset * 2),
            height: max(1, bounds.height - verticalInset * 2)
        )
    }

    private func drawThumbnails(in rect: NSRect) {
        guard !thumbnailImages.isEmpty else {
            VideoReviewChrome.mediaWell.setFill()
            NSBezierPath(rect: rect).fill()
            return
        }

        // Cells tile from shared, snapped boundaries. Computing each cell as
        // `origin + index * width` with a fractional width leaves visible seams
        // and overlaps between neighbours.
        let count = thumbnailImages.count
        let width = rect.width / CGFloat(count)
        for (index, image) in thumbnailImages.enumerated() {
            let leading = snapX(rect.minX + CGFloat(index) * width)
            let trailing = index == count - 1
                ? rect.maxX
                : snapX(rect.minX + CGFloat(index + 1) * width)
            let cell = NSRect(
                x: leading,
                y: rect.minY,
                width: max(hairlineWidth, trailing - leading),
                height: rect.height
            )
            let sourceAspect = max(image.size.width / max(image.size.height, 1), 0.01)
            let cellAspect = cell.width / max(cell.height, 1)
            let sourceRect: NSRect
            if sourceAspect > cellAspect {
                let sourceWidth = image.size.height * cellAspect
                sourceRect = NSRect(
                    x: (image.size.width - sourceWidth) / 2,
                    y: 0,
                    width: sourceWidth,
                    height: image.size.height
                )
            } else {
                let sourceHeight = image.size.width / cellAspect
                sourceRect = NSRect(
                    x: 0,
                    y: (image.size.height - sourceHeight) / 2,
                    width: image.size.width,
                    height: sourceHeight
                )
            }
            image.draw(in: cell, from: sourceRect, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        }
    }

    private func drawPlayhead(in track: NSRect) {
        let x = snapX(xPosition(for: playheadSeconds, in: track))
        let lineWidth = max(1, (1 * backingScale).rounded() / backingScale)

        NSGraphicsContext.saveGraphicsState()
        // A one-pixel white line disappears over a pale frame; the shadow keeps
        // it legible without thickening it.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = .zero
        shadow.set()

        VideoReviewChrome.playhead.setFill()
        NSRect(x: x - lineWidth / 2, y: track.minY, width: lineWidth, height: track.height).fill()

        // Downward cap so the playhead stays findable against a busy filmstrip.
        let cap = NSBezierPath()
        cap.move(to: NSPoint(x: x - 3.5, y: track.minY))
        cap.line(to: NSPoint(x: x + 3.5, y: track.minY))
        cap.line(to: NSPoint(x: x, y: track.minY + 5))
        cap.close()
        cap.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawHandleLabel(
        _ value: String,
        at x: CGFloat,
        for handle: Handle,
        in track: NSRect
    ) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: VideoReviewChrome.timecode(10.5),
            .foregroundColor: VideoReviewChrome.onMediaText,
        ]
        let size = value.size(withAttributes: attributes)
        let padding = NSSize(width: 6, height: 3)
        // Measured from the handle's edge, not its centre — otherwise the pill
        // eats most of the gap and the chip looks welded to it.
        let gap = handleVisualWidth / 2 + 9

        // Chips sit outside their handle so they never cover the selection —
        // except near the ends of the strip, where they flip inward.
        let fraction = handle == .start ? startSeconds / duration : endSeconds / duration
        let placeOutward: Bool
        switch handle {
        case .start:
            placeOutward = fraction >= labelFlipMargin
        case .end:
            placeOutward = fraction <= 1 - labelFlipMargin
        }
        let chipWidth = size.width + padding.width * 2
        let chipHeight = size.height + padding.height * 2
        let originX: CGFloat
        switch (handle, placeOutward) {
        case (.start, true), (.end, false):
            originX = x - gap - chipWidth
        default:
            originX = x + gap
        }

        let chip = snap(NSRect(
            x: min(max(originX, track.minX + 4), track.maxX - chipWidth - 4),
            y: track.midY - chipHeight / 2,
            width: chipWidth,
            height: chipHeight
        ))
        let chipPath = NSBezierPath(roundedRect: chip, xRadius: 4, yRadius: 4)
        VideoReviewChrome.onMediaChip.setFill()
        chipPath.fill()
        VideoReviewChrome.onMediaChipStroke.setStroke()
        chipPath.lineWidth = hairlineWidth
        chipPath.stroke()
        value.draw(
            at: NSPoint(x: chip.minX + padding.width, y: chip.minY + padding.height),
            withAttributes: attributes
        )
    }

    private func moveHandle(_ handle: Handle, to locationX: CGFloat) {
        setHandle(handle, seconds: seconds(for: locationX, in: trackRect))
    }

    private var selectionFloor: Double {
        min(minimumSelectionSeconds, max(duration, 0))
    }

    private func setHandle(_ handle: Handle, seconds proposed: Double) {
        switch handle {
        case .start:
            startSeconds = min(max(0, proposed), endSeconds - selectionFloor)
        case .end:
            endSeconds = max(min(duration, proposed), startSeconds + selectionFloor)
        }
        updateAccessibilityValues()
        needsLayout = true
        needsDisplay = true
        onRangeChanged?(startSeconds, endSeconds, handle)
    }

    private func nudgeHandle(_ handle: Handle, direction: Double) {
        let current = handle == .start ? startSeconds : endSeconds
        setHandle(handle, seconds: current + direction * frameDurationSeconds)
    }

    private func xPosition(for seconds: Double, in rect: NSRect) -> CGFloat {
        rect.minX + CGFloat(seconds / duration) * rect.width
    }

    private func seconds(for locationX: CGFloat, in rect: NSRect) -> Double {
        let fraction = min(max((locationX - rect.minX) / max(rect.width, 1), 0), 1)
        return Double(fraction) * duration
    }

    private func updateAccessibilityValues() {
        startHandle.configure(value: startSeconds, minimum: 0, maximum: max(0, endSeconds - selectionFloor))
        endHandle.configure(value: endSeconds, minimum: min(duration, startSeconds + selectionFloor), maximum: duration)
        setAccessibilityValue(String(localized: "\(Self.formatTime(startSeconds)) to \(Self.formatTime(endSeconds))"))
    }

    private static func formatTime(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(
            .time(pattern: .minuteSecond(padMinuteToLength: 2, fractionalSecondsLength: 1))
        )
    }
}

@MainActor
private final class VideoClipRangeHandle: NSControl {
    var onDrag: ((CGFloat) -> Void)?
    var onNudge: ((Double) -> Void)?

    private let accessibilityName: String
    private let visualWidth: CGFloat = 10

    init(label: String) {
        accessibilityName = label
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    func configure(value: Double, minimum: Double, maximum: Double) {
        setAccessibilityValue(value)
        setAccessibilityMinValue(minimum)
        setAccessibilityMaxValue(maximum)
        setAccessibilityValueDescription(String(localized: "\(accessibilityName) \(Self.formatTime(value))"))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let scale = window?.backingScaleFactor ?? 2
        let snapX: (CGFloat) -> CGFloat = { ($0 * scale).rounded() / scale }
        let lineWidth = max(1, (1 * scale).rounded() / scale)
        let centerX = snapX(bounds.midX)

        // The boundary itself is a hairline running the full height. The grip is
        // a separate inset pill: keeping them apart means the selection edge
        // stays precise while the draggable part stays obviously draggable, and
        // the pill's ends clear the track's corner radius.
        VideoReviewChrome.accent.setFill()
        NSRect(x: centerX - lineWidth / 2, y: bounds.minY, width: lineWidth, height: bounds.height).fill()

        let gripHeight = min(32, max(18, bounds.height - 26))
        let grip = NSRect(
            x: centerX - visualWidth / 2,
            y: (bounds.height - gripHeight) / 2,
            width: visualWidth,
            height: gripHeight
        )
        let gripPath = NSBezierPath(roundedRect: grip, xRadius: visualWidth / 2, yRadius: visualWidth / 2)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        VideoReviewChrome.accent.setFill()
        gripPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        // Twin ridges read as "draggable" the way a resize control does.
        NSColor.black.withAlphaComponent(0.32).setFill()
        for offset in [CGFloat(-1.5), CGFloat(1.5)] {
            NSRect(
                x: snapX(centerX + offset) - lineWidth / 2,
                y: grip.midY - 5,
                width: lineWidth,
                height: 10
            ).fill()
        }

        if window?.firstResponder === self {
            NSFocusRingPlacement.only.set()
            NSBezierPath(
                roundedRect: grip.insetBy(dx: -2, dy: -2),
                xRadius: visualWidth / 2 + 2,
                yRadius: visualWidth / 2 + 2
            ).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        onDrag?(superview?.convert(event.locationInWindow, from: nil).x ?? frame.midX)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        onDrag?(superview?.convert(event.locationInWindow, from: nil).x ?? frame.midX)
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 123:
            onNudge?(-1)
        case 124:
            onNudge?(1)
        default:
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool {
        guard isEnabled else { return false }
        onNudge?(1)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard isEnabled else { return false }
        onNudge?(-1)
        return true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    private static func formatTime(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(
            .time(pattern: .minuteSecond(padMinuteToLength: 2, fractionalSecondsLength: 1))
        )
    }
}
