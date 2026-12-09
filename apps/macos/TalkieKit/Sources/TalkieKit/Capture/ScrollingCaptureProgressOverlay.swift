#if os(macOS)
import AppKit
import QuartzCore

@MainActor
final class ScrollingCaptureProgressOverlay {
    private let panel: NSPanel
    private let progressView: ScrollingCaptureProgressView

    var excludedWindowIDs: [CGWindowID] {
        let windowNumber = panel.windowNumber
        return windowNumber > 0 ? [CGWindowID(windowNumber)] : []
    }

    init(screenRect: CGRect) {
        progressView = ScrollingCaptureProgressView(frame: NSRect(origin: .zero, size: screenRect.size))
        panel = NSPanel(
            contentRect: screenRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = false
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.contentView = progressView
    }

    func show() {
        panel.orderFrontRegardless()
        progressView.startAnimating()
    }

    func markViewportCaptured(
        _ viewport: Int,
        stitchedPixelHeight: Int,
        viewportPixelHeight: Int
    ) {
        progressView.setProgress(
            viewport: viewport,
            stitchedPixelHeight: stitchedPixelHeight,
            viewportPixelHeight: viewportPixelHeight
        )
    }

    func finish(reachedBottom: Bool) {
        progressView.finish(reachedBottom: reachedBottom)
    }

    func dismiss() {
        progressView.stopAnimating()
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

@MainActor
private final class ScrollingCaptureProgressView: NSView {
    private let accentColor = NSColor(calibratedRed: 0.96, green: 0.66, blue: 0.34, alpha: 1)
    private let borderLayer = CAShapeLayer()
    private let scanLineLayer = CAGradientLayer()
    private let statusBackdropLayer = CALayer()
    private let statusTextLayer = CATextLayer()
    private let documentLayer = CAShapeLayer()
    private let documentFoldLayer = CAShapeLayer()
    private let documentSegmentsLayer = CAShapeLayer()
    private var documentScale: CGFloat = 1
    private var viewportCount = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.strokeColor = accentColor.withAlphaComponent(0.9).cgColor
        borderLayer.lineWidth = 2
        borderLayer.shadowColor = accentColor.cgColor
        borderLayer.shadowOpacity = 0.38
        borderLayer.shadowRadius = 5
        borderLayer.shadowOffset = .zero
        layer?.addSublayer(borderLayer)

        scanLineLayer.colors = [
            accentColor.withAlphaComponent(0).cgColor,
            accentColor.withAlphaComponent(0.52).cgColor,
            NSColor.white.withAlphaComponent(0.95).cgColor,
            accentColor.withAlphaComponent(0.52).cgColor,
            accentColor.withAlphaComponent(0).cgColor,
        ]
        scanLineLayer.locations = [0, 0.18, 0.5, 0.82, 1]
        scanLineLayer.startPoint = CGPoint(x: 0, y: 0.5)
        scanLineLayer.endPoint = CGPoint(x: 1, y: 0.5)
        scanLineLayer.shadowColor = accentColor.cgColor
        scanLineLayer.shadowOpacity = 0.75
        scanLineLayer.shadowRadius = 8
        scanLineLayer.shadowOffset = .zero
        layer?.addSublayer(scanLineLayer)

        statusBackdropLayer.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.86).cgColor
        statusBackdropLayer.cornerRadius = 8
        statusBackdropLayer.borderColor = accentColor.withAlphaComponent(0.38).cgColor
        statusBackdropLayer.borderWidth = 1
        layer?.addSublayer(statusBackdropLayer)

        statusTextLayer.alignmentMode = .center
        statusTextLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        statusTextLayer.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
        statusTextLayer.fontSize = 10
        statusTextLayer.foregroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        statusTextLayer.string = "SCANNING · 1"
        layer?.addSublayer(statusTextLayer)

        documentLayer.fillColor = NSColor(calibratedWhite: 0.08, alpha: 0.82).cgColor
        documentLayer.strokeColor = accentColor.withAlphaComponent(0.82).cgColor
        documentLayer.lineWidth = 1.25
        documentLayer.shadowColor = accentColor.cgColor
        documentLayer.shadowOpacity = 0.25
        documentLayer.shadowRadius = 5
        documentLayer.shadowOffset = .zero
        layer?.addSublayer(documentLayer)

        documentFoldLayer.fillColor = accentColor.withAlphaComponent(0.18).cgColor
        documentFoldLayer.strokeColor = accentColor.withAlphaComponent(0.6).cgColor
        documentFoldLayer.lineWidth = 1
        layer?.addSublayer(documentFoldLayer)

        documentSegmentsLayer.fillColor = nil
        documentSegmentsLayer.strokeColor = accentColor.withAlphaComponent(0.28).cgColor
        documentSegmentsLayer.lineWidth = 1
        layer?.addSublayer(documentSegmentsLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let borderRect = bounds.insetBy(dx: 2, dy: 2)
        borderLayer.frame = bounds
        borderLayer.path = CGPath(roundedRect: borderRect, cornerWidth: 7, cornerHeight: 7, transform: nil)

        scanLineLayer.bounds = CGRect(x: 0, y: 0, width: max(bounds.width - 10, 1), height: 2)
        scanLineLayer.position.x = bounds.midX

        let statusWidth = min(max(bounds.width - 20, 104), 122)
        let statusFrame = CGRect(x: 10, y: max(bounds.height - 32, 8), width: statusWidth, height: 22)
        statusBackdropLayer.frame = statusFrame
        statusTextLayer.frame = statusFrame.insetBy(dx: 6, dy: 5)
        updateDocumentLayers(animated: false)
    }

    func startAnimating() {
        layoutSubtreeIfNeeded()
        scanLineLayer.removeAnimation(forKey: "scan")

        let scan = CABasicAnimation(keyPath: "position.y")
        scan.fromValue = max(bounds.height - 5, 5)
        scan.toValue = min(5, bounds.height / 2)
        scan.duration = 0.82
        scan.repeatCount = .infinity
        scan.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        scanLineLayer.add(scan, forKey: "scan")

        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.62
        pulse.toValue = 1
        pulse.duration = 0.48
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        borderLayer.add(pulse, forKey: "pulse")
    }

    func setProgress(
        viewport: Int,
        stitchedPixelHeight: Int,
        viewportPixelHeight: Int
    ) {
        viewportCount = viewport
        documentScale = viewportPixelHeight > 0
            ? CGFloat(stitchedPixelHeight) / CGFloat(viewportPixelHeight)
            : CGFloat(viewport)
        statusTextLayer.string = "SCANNING · \(viewport)"
        updateDocumentLayers(animated: true)

        let flash = CABasicAnimation(keyPath: "opacity")
        flash.fromValue = 1
        flash.toValue = 0.45
        flash.duration = 0.16
        flash.autoreverses = true
        scanLineLayer.add(flash, forKey: "capture-flash")
    }

    func finish(reachedBottom: Bool) {
        scanLineLayer.removeAnimation(forKey: "scan")
        borderLayer.removeAnimation(forKey: "pulse")
        statusTextLayer.string = reachedBottom ? "Complete · \(viewportCount)" : "Captured · \(viewportCount)"

        let resolvedColor = reachedBottom
            ? NSColor(calibratedRed: 0.45, green: 0.9, blue: 0.63, alpha: 1)
            : accentColor
        borderLayer.strokeColor = resolvedColor.withAlphaComponent(0.95).cgColor
        documentLayer.strokeColor = resolvedColor.withAlphaComponent(0.88).cgColor

        let resolve = CABasicAnimation(keyPath: "opacity")
        resolve.fromValue = 0.45
        resolve.toValue = 1
        resolve.duration = 0.18
        borderLayer.add(resolve, forKey: "resolve")
        documentLayer.add(resolve, forKey: "resolve")
    }

    private func updateDocumentLayers(animated: Bool) {
        let documentWidth: CGFloat = 26
        let baseHeight: CGFloat = 34
        let maximumHeight = max(baseHeight, bounds.height - 54)
        let documentHeight = ScrollingCaptureMotion.placeholderHeight(
            stitchedPixelHeight: Int((documentScale * 1_000).rounded()),
            viewportPixelHeight: 1_000,
            baseHeight: baseHeight,
            maximumHeight: maximumHeight
        )
        let top = bounds.height - 10
        let documentRect = CGRect(
            x: max(bounds.width - documentWidth - 10, 10),
            y: max(top - documentHeight, 10),
            width: documentWidth,
            height: documentHeight
        )
        let foldSize: CGFloat = 7
        let documentPath = CGMutablePath()
        documentPath.move(to: CGPoint(x: documentRect.minX + 5, y: documentRect.minY))
        documentPath.addLine(to: CGPoint(x: documentRect.maxX - 5, y: documentRect.minY))
        documentPath.addQuadCurve(
            to: CGPoint(x: documentRect.maxX, y: documentRect.minY + 5),
            control: CGPoint(x: documentRect.maxX, y: documentRect.minY)
        )
        documentPath.addLine(to: CGPoint(x: documentRect.maxX, y: documentRect.maxY - foldSize))
        documentPath.addLine(to: CGPoint(x: documentRect.maxX - foldSize, y: documentRect.maxY))
        documentPath.addLine(to: CGPoint(x: documentRect.minX + 5, y: documentRect.maxY))
        documentPath.addQuadCurve(
            to: CGPoint(x: documentRect.minX, y: documentRect.maxY - 5),
            control: CGPoint(x: documentRect.minX, y: documentRect.maxY)
        )
        documentPath.addLine(to: CGPoint(x: documentRect.minX, y: documentRect.minY + 5))
        documentPath.addQuadCurve(
            to: CGPoint(x: documentRect.minX + 5, y: documentRect.minY),
            control: CGPoint(x: documentRect.minX, y: documentRect.minY)
        )
        documentPath.closeSubpath()

        let foldPath = CGMutablePath()
        foldPath.move(to: CGPoint(x: documentRect.maxX - foldSize, y: documentRect.maxY))
        foldPath.addLine(to: CGPoint(x: documentRect.maxX - foldSize, y: documentRect.maxY - foldSize))
        foldPath.addLine(to: CGPoint(x: documentRect.maxX, y: documentRect.maxY - foldSize))
        foldPath.closeSubpath()

        let segmentsPath = CGMutablePath()
        if viewportCount > 1 {
            for segment in 1..<viewportCount {
                let progress = CGFloat(segment) / max(documentScale, 1)
                let y = documentRect.maxY - documentRect.height * min(progress, 0.94)
                segmentsPath.move(to: CGPoint(x: documentRect.minX + 5, y: y))
                segmentsPath.addLine(to: CGPoint(x: documentRect.maxX - 5, y: y))
            }
        }

        if animated, let previousPath = documentLayer.path {
            let growth = CABasicAnimation(keyPath: "path")
            growth.fromValue = previousPath
            growth.toValue = documentPath
            growth.duration = 0.22
            growth.timingFunction = CAMediaTimingFunction(name: .easeOut)
            documentLayer.add(growth, forKey: "grow")
        }

        documentLayer.path = documentPath
        documentFoldLayer.path = foldPath
        documentSegmentsLayer.path = segmentsPath
    }

    func stopAnimating() {
        layer?.removeAllAnimations()
        borderLayer.removeAllAnimations()
        scanLineLayer.removeAllAnimations()
    }
}
#endif
