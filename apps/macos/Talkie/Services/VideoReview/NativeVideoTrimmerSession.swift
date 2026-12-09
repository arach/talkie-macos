//
//  NativeVideoTrimmerSession.swift
//  Talkie
//
//  Talkie-owned macOS video editing with AVKit and AVFoundation.
//

import AppKit
import AVFoundation
import AVKit
import Foundation
import TalkieKit
import UniformTypeIdentifiers

@MainActor
final class NativeVideoTrimmerSession: NSObject {
    private static var activeSessions: [String: NativeVideoTrimmerSession] = [:]

    private let mediaURL: URL
    private let sessionKey: String
    private let asset: AVURLAsset
    private let player: AVPlayer
    private let playerView = AVPlayerView()
    private let window: NSWindow

    private let metaDurationValue = NSTextField(labelWithString: "—")
    private let metaSizeValue = NSTextField(labelWithString: "—")
    private let metaFrameRateValue = NSTextField(labelWithString: "—")
    private let playbackTimeLabel = NSTextField(labelWithString: "00:00.0")
    private let playbackDurationLabel = NSTextField(labelWithString: "/ 00:00.0")
    private let selectionSummaryLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let newCopyBadge = NSStackView()
    private let progressIndicator = NSProgressIndicator()
    private let skipBackwardButton = NSButton()
    private let playPauseButton = NSButton()
    private let skipForwardButton = NSButton()
    private let overlayPlayButton = NSButton()
    private let resetRangeButton = NSButton()
    private let createClipButton = NSButton()
    private let cancelExportButton = NSButton()
    private let timelineView = VideoClipTimelineView()

    private var assetDuration: CMTime?
    private var rangeStartSeconds: Double = 0
    private var rangeEndSeconds: Double = 0
    private var selectionRange: CMTimeRange?
    private var preparationTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var keyMonitor: Any?

    /// Nudge distance for the transport buttons. Screen clips are short — a
    /// five second jump overshoots the whole edit.
    private let nudgeSeconds: Double = 1

    static func open(mediaURL: URL) {
        let resolvedURL = mediaURL.standardizedFileURL.resolvingSymlinksInPath()
        let key = resolvedURL.path

        if let existing = activeSessions[key] {
            existing.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
            presentAlert(
                message: String(localized: "Video unavailable"),
                detail: String(localized: "Talkie can’t find this video on disk.")
            )
            return
        }

        let session = NativeVideoTrimmerSession(mediaURL: resolvedURL, sessionKey: key)
        activeSessions[key] = session
        session.show()
    }

    private init(mediaURL: URL, sessionKey: String) {
        self.mediaURL = mediaURL
        self.sessionKey = sessionKey

        let asset = AVURLAsset(url: mediaURL)
        self.asset = asset
        self.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        self.window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        super.init()

        window.delegate = self
        window.title = String(localized: "Edit video")
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 760, height: 640)
        window.isReleasedWhenClosed = false
        window.backgroundColor = VideoReviewChrome.surface
        window.center()
    }

    deinit {
        preparationTask?.cancel()
        exportTask?.cancel()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        player.pause()
    }

    private static func presentAlert(message: String, detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    private func show() {
        configurePlayer()
        configureEditorControls()

        let header = makeHeader()
        let metaStrip = makeMetaStrip()
        let stage = makeStage()
        let editor = makeEditor()
        let container = EditorSurfaceView()
        container.fillColor = VideoReviewChrome.surface
        container.addSubview(header)
        container.addSubview(metaStrip)
        container.addSubview(stage)
        container.addSubview(editor)

        header.translatesAutoresizingMaskIntoConstraints = false
        metaStrip.translatesAutoresizingMaskIntoConstraints = false
        stage.translatesAutoresizingMaskIntoConstraints = false
        editor.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.topAnchor),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 56),

            metaStrip.topAnchor.constraint(equalTo: header.bottomAnchor),
            metaStrip.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            metaStrip.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            metaStrip.heightAnchor.constraint(equalToConstant: 46),

            stage.topAnchor.constraint(equalTo: metaStrip.bottomAnchor),
            stage.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stage.bottomAnchor.constraint(equalTo: editor.topAnchor),

            editor.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            editor.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            editor.heightAnchor.constraint(equalToConstant: 206),
        ])

        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(timelineView)
        installKeyMonitor()
        NSApp.activate(ignoringOtherApps: true)

        preparationTask = Task { [weak self] in
            await self?.prepareVideo()
        }
    }

    private func configurePlayer() {
        playerView.player = player
        playerView.controlsStyle = .none
        playerView.videoGravity = .resizeAspect
        player.actionAtItemEnd = .pause

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1 / 30, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                self?.playbackPositionDidChange(time)
            }
        }
    }

    private func configureEditorControls() {
        playbackTimeLabel.font = VideoReviewChrome.timecode(16, weight: .semibold)
        playbackTimeLabel.textColor = VideoReviewChrome.textPrimary
        playbackTimeLabel.alignment = .left

        playbackDurationLabel.font = VideoReviewChrome.timecode(11.5)
        playbackDurationLabel.textColor = VideoReviewChrome.textMuted
        playbackDurationLabel.alignment = .left

        selectionSummaryLabel.font = VideoReviewChrome.timecode(12)
        selectionSummaryLabel.textColor = VideoReviewChrome.textSecondary
        selectionSummaryLabel.alignment = .right

        configureNudgeButton(
            skipBackwardButton,
            symbol: "gobackward",
            title: String(localized: "1s"),
            accessibilityLabel: String(localized: "Back 1 second"),
            action: #selector(skipBackward),
            imageLeading: true
        )
        configureNudgeButton(
            skipForwardButton,
            symbol: "goforward",
            title: String(localized: "1s"),
            accessibilityLabel: String(localized: "Forward 1 second"),
            action: #selector(skipForward),
            imageLeading: false
        )
        configurePlayPauseButton()
        configureOverlayPlayButton()
        for button in [skipBackwardButton, playPauseButton, skipForwardButton, overlayPlayButton] {
            button.isEnabled = false
        }

        statusLabel.stringValue = String(localized: "Preparing your video…")
        statusLabel.font = .systemFont(ofSize: 11.5)
        statusLabel.textColor = VideoReviewChrome.textMuted
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.startAnimation(nil)

        configureNewCopyBadge()

        resetRangeButton.title = String(localized: "Reset to full clip")
        resetRangeButton.target = self
        resetRangeButton.action = #selector(resetRange)
        resetRangeButton.isBordered = false
        resetRangeButton.contentTintColor = VideoReviewChrome.textSecondary
        resetRangeButton.font = .systemFont(ofSize: 12.5)
        resetRangeButton.isEnabled = false
        resetRangeButton.setAccessibilityLabel(String(localized: "Use the full video"))

        createClipButton.title = String(localized: "Export Copy")
        createClipButton.target = self
        createClipButton.action = #selector(saveClip)
        createClipButton.bezelStyle = .rounded
        createClipButton.controlSize = .large
        createClipButton.keyEquivalent = "\r"
        createClipButton.isEnabled = false
        createClipButton.setAccessibilityLabel(String(localized: "Export a copy of the selected video range"))

        cancelExportButton.title = String(localized: "Cancel")
        cancelExportButton.target = self
        cancelExportButton.action = #selector(cancelExport)
        cancelExportButton.bezelStyle = .rounded
        cancelExportButton.isHidden = true

        timelineView.onRangeChanged = { [weak self] start, end, handle in
            self?.rangeDidChange(start: start, end: end, handle: handle)
        }
        timelineView.onSeek = { [weak self] seconds in
            self?.seek(to: seconds)
        }
        timelineView.onTogglePlayback = { [weak self] in
            self?.togglePlayback()
        }
        timelineView.setAccessibilityHelp(
            String(localized: "Drag the handles to set the range, or press I and O to set the in and out points at the playhead. Click or drag the filmstrip to seek. Arrow keys step one frame, Space plays the selection.")
        )
    }

    // MARK: - Keyboard
    //
    // Transport keys belong to the editor, not to whichever subview happens to
    // hold focus. Hanging them off the filmstrip's keyDown meant that clicking
    // the player or a button silently stopped I/O and Space from working, with
    // nothing on screen to explain why.

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleEditorKey(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    private func handleEditorKey(_ event: NSEvent) -> Bool {
        // Only this window, never while a sheet is up or a field editor is
        // taking text, and never for shortcuts the app or system owns.
        guard event.window === window, window.attachedSheet == nil else { return false }
        guard timelineView.isEditorEnabled else { return false }
        guard event.modifierFlags
            .intersection([.command, .control, .option, .function])
            .isEmpty else { return false }
        if window.firstResponder is NSText { return false }

        switch event.keyCode {
        case 49: // Space
            togglePlayback()
        case 34: // I
            timelineView.markInAtPlayhead()
        case 31: // O
            timelineView.markOutAtPlayhead()
        case 123: // Left arrow
            guard !timelineView.isHandleFirstResponder else { return false }
            seek(to: max(0, timelineView.playhead - timelineView.frameStep))
        case 124: // Right arrow
            guard !timelineView.isHandleFirstResponder else { return false }
            seek(to: min(timelineView.clipDuration, timelineView.playhead + timelineView.frameStep))
        default:
            return false
        }
        return true
    }

    // MARK: - Chrome

    private func makeHeader() -> NSView {
        let surface = EditorSurfaceView()
        surface.fillColor = VideoReviewChrome.surfaceElevated
        surface.bottomBorder = true

        let titleLabel = NSTextField(labelWithString: String(localized: "Edit video"))
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = VideoReviewChrome.textPrimary

        let fileLabel = NSTextField(labelWithString: mediaURL.lastPathComponent)
        fileLabel.font = VideoReviewChrome.timecode(11, weight: .regular)
        fileLabel.textColor = VideoReviewChrome.textMuted
        fileLabel.lineBreakMode = .byTruncatingMiddle
        fileLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [titleLabel, fileLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let row = NSStackView(views: [textStack])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 16
        row.edgeInsets = NSEdgeInsets(top: 9, left: 20, bottom: 9, right: 20)
        row.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: surface.topAnchor),
            row.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
        ])
        return surface
    }

    /// Source facts about the file, stated once so they never have to be
    /// guessed from the picture. Mirrors the meta strip on the screenshot
    /// preview panel.
    private func makeMetaStrip() -> NSView {
        let surface = EditorSurfaceView()
        surface.fillColor = VideoReviewChrome.surfaceElevated
        surface.bottomBorder = true

        let cells = [
            makeMetaCell(title: String(localized: "Original"), value: metaDurationValue),
            makeMetaCell(title: String(localized: "Size"), value: metaSizeValue),
            makeMetaCell(title: String(localized: "Frame rate"), value: metaFrameRateValue),
        ]

        let row = NSStackView(views: cells)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fillEqually
        row.spacing = 0
        row.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 20)
        row.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: surface.topAnchor),
            row.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
        ])
        return surface
    }

    private func makeMetaCell(title: String, value: NSTextField) -> NSView {
        let eyebrow = NSTextField(labelWithAttributedString: NSAttributedString(
            string: title,
            attributes: [
                .font: VideoReviewChrome.eyebrow(),
                .foregroundColor: VideoReviewChrome.textMuted,
                .kern: VideoReviewChrome.eyebrowKern,
            ]
        ))

        value.font = VideoReviewChrome.timecode(12.5)
        value.textColor = VideoReviewChrome.textSecondary

        let stack = NSStackView(views: [eyebrow, value])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        return stack
    }

    /// The player sits on a near-black bed so letterboxing reads as intentional
    /// rather than as an empty window region.
    private func makeStage() -> NSView {
        let stage = EditorSurfaceView()
        stage.fillColor = VideoReviewChrome.mediaWell

        playerView.translatesAutoresizingMaskIntoConstraints = false
        overlayPlayButton.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(playerView)
        stage.addSubview(overlayPlayButton)

        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: stage.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: stage.bottomAnchor),

            overlayPlayButton.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            overlayPlayButton.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            overlayPlayButton.widthAnchor.constraint(equalToConstant: 64),
            overlayPlayButton.heightAnchor.constraint(equalToConstant: 64),
        ])
        return stage
    }

    private func makeEditor() -> NSView {
        let surface = EditorSurfaceView()
        surface.fillColor = VideoReviewChrome.surfaceElevated
        surface.topBorder = true

        let readout = NSStackView(views: [playbackTimeLabel, playbackDurationLabel])
        readout.orientation = .horizontal
        readout.alignment = .lastBaseline
        readout.spacing = 6

        let transportControls = NSStackView(views: [
            skipBackwardButton,
            playPauseButton,
            skipForwardButton,
        ])
        transportControls.orientation = .horizontal
        transportControls.alignment = .centerY
        transportControls.spacing = 8

        let transport = NSView()
        transport.addSubview(readout)
        transport.addSubview(transportControls)
        transport.addSubview(selectionSummaryLabel)
        readout.translatesAutoresizingMaskIntoConstraints = false
        transportControls.translatesAutoresizingMaskIntoConstraints = false
        selectionSummaryLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            transport.heightAnchor.constraint(equalToConstant: 34),
            readout.leadingAnchor.constraint(equalTo: transport.leadingAnchor),
            readout.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            readout.widthAnchor.constraint(greaterThanOrEqualToConstant: 130),
            transportControls.centerXAnchor.constraint(equalTo: transport.centerXAnchor),
            transportControls.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            selectionSummaryLabel.trailingAnchor.constraint(equalTo: transport.trailingAnchor),
            selectionSummaryLabel.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            selectionSummaryLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 130),
        ])

        timelineView.translatesAutoresizingMaskIntoConstraints = false
        timelineView.heightAnchor.constraint(equalToConstant: 76).isActive = true

        let actionSpacer = NSView()
        actionSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        actionSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let actionRow = NSStackView(views: [
            resetRangeButton,
            progressIndicator,
            statusLabel,
            actionSpacer,
            newCopyBadge,
            cancelExportButton,
            createClipButton,
        ])
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 10

        let stack = NSStackView(views: [transport, timelineView, actionRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 14, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: surface.topAnchor),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            // Rows span the stack's content box, not its frame — measuring
            // against stack.widthAnchor double-counts the edge insets and
            // pushes the trailing controls off the window.
            transport.widthAnchor.constraint(equalTo: surface.widthAnchor, constant: -40),
            timelineView.widthAnchor.constraint(equalTo: surface.widthAnchor, constant: -40),
            actionRow.widthAnchor.constraint(equalTo: surface.widthAnchor, constant: -40),
        ])
        return surface
    }

    private func configureNewCopyBadge() {
        let check = NSImageView()
        check.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        check.contentTintColor = .systemGreen

        let label = NSTextField(labelWithString: String(localized: "Saves a new copy"))
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = VideoReviewChrome.textSecondary

        newCopyBadge.setViews([check, label], in: .leading)
        newCopyBadge.orientation = .horizontal
        newCopyBadge.alignment = .centerY
        newCopyBadge.spacing = 5
        newCopyBadge.setAccessibilityLabel(
            String(localized: "Exporting writes a new file and leaves the original unchanged")
        )
    }

    private func configureNudgeButton(
        _ button: NSButton,
        symbol: String,
        title: String,
        accessibilityLabel: String,
        action: Selector,
        imageLeading: Bool
    ) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        button.title = title
        button.font = VideoReviewChrome.timecode(11)
        button.imagePosition = imageLeading ? .imageLeading : .imageTrailing
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.target = self
        button.action = action
        button.setAccessibilityLabel(accessibilityLabel)
        button.toolTip = accessibilityLabel
    }

    private func configurePlayPauseButton() {
        playPauseButton.bezelStyle = .rounded
        playPauseButton.controlSize = .large
        playPauseButton.font = .systemFont(ofSize: 12, weight: .semibold)
        playPauseButton.imagePosition = .imageLeading
        playPauseButton.target = self
        playPauseButton.action = #selector(togglePlayback)
        updatePlayPauseButton()
    }

    private func configureOverlayPlayButton() {
        overlayPlayButton.isBordered = false
        overlayPlayButton.wantsLayer = true
        overlayPlayButton.layer?.cornerRadius = 32
        overlayPlayButton.layer?.backgroundColor = NSColor(white: 0.03, alpha: 0.62).cgColor
        overlayPlayButton.layer?.borderWidth = 1
        overlayPlayButton.layer?.borderColor = NSColor(white: 1, alpha: 0.22).cgColor
        overlayPlayButton.contentTintColor = VideoReviewChrome.onMediaText
        overlayPlayButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 22, weight: .medium))
        overlayPlayButton.imagePosition = .imageOnly
        overlayPlayButton.target = self
        overlayPlayButton.action = #selector(togglePlayback)
        overlayPlayButton.setAccessibilityLabel(String(localized: "Play selection"))
        overlayPlayButton.toolTip = String(localized: "Play selection")
    }

    // MARK: - Preparation

    private func prepareVideo() async {
        do {
            let isPlayable = try await asset.load(.isPlayable)
            let duration = try await asset.load(.duration)
            guard isPlayable, duration.isNumeric, duration > .zero else {
                throw VideoClipEditorError.unreadableVideo
            }
            let source = try await loadSourceInfo()
            try Task.checkCancellation()

            assetDuration = duration
            let seconds = duration.seconds
            timelineView.configure(duration: seconds, frameDuration: source.frameDuration)
            updateRangeUI(start: 0, end: seconds, isUserSelection: false)
            updatePlaybackTime(current: .zero, duration: duration)
            for button in [skipBackwardButton, playPauseButton, skipForwardButton, overlayPlayButton] {
                button.isEnabled = true
            }

            metaDurationValue.stringValue = Self.formatTime(duration)
            metaSizeValue.stringValue = "\(Int(source.pixelSize.width.rounded()))×\(Int(source.pixelSize.height.rounded()))"
            metaFrameRateValue.stringValue = Self.formatFrameRate(1 / source.frameDuration)

            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true

            await generateTimelineThumbnails(duration: duration)
        } catch is CancellationError {
            return
        } catch {
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
            statusLabel.stringValue = String(localized: "Video unavailable")
            presentAlert(
                message: String(localized: "Video unavailable"),
                detail: error.localizedDescription
            )
        }
    }

    private struct SourceInfo {
        let frameDuration: Double
        let pixelSize: CGSize
    }

    private func loadSourceInfo() async throws -> SourceInfo {
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoClipEditorError.unreadableVideo
        }

        let (naturalSize, transform) = try await videoTrack.load(.naturalSize, .preferredTransform)
        // A rotated recording reports its pre-transform size, so report what the
        // viewer actually sees.
        let displaySize = naturalSize.applying(transform)
        let pixelSize = CGSize(width: abs(displaySize.width), height: abs(displaySize.height))

        let minimumFrameDuration = try await videoTrack.load(.minFrameDuration)
        if minimumFrameDuration.isNumeric, minimumFrameDuration > .zero {
            return SourceInfo(frameDuration: minimumFrameDuration.seconds, pixelSize: pixelSize)
        }

        let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
        guard nominalFrameRate > 0 else {
            return SourceInfo(frameDuration: 1 / 30, pixelSize: pixelSize)
        }
        return SourceInfo(frameDuration: 1 / Double(nominalFrameRate), pixelSize: pixelSize)
    }

    private func generateTimelineThumbnails(duration: CMTime) async {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // Each cell crops a near-square slice out of a widescreen frame, so the
        // source has to be generously larger than the drawn size or the strip
        // renders upscaled and mushy.
        generator.maximumSize = CGSize(width: 480, height: 480)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        var images: [NSImage] = []
        let count = 16
        for index in 0..<count {
            do {
                try Task.checkCancellation()
                let fraction = (Double(index) + 0.5) / Double(count)
                let requestedTime = CMTime(seconds: duration.seconds * fraction, preferredTimescale: 600)
                let (image, _) = try await generator.image(at: requestedTime)
                images.append(NSImage(cgImage: image, size: .zero))
            } catch is CancellationError {
                return
            } catch {
                continue
            }
        }

        if !images.isEmpty {
            timelineView.setThumbnails(images)
        }
    }

    // MARK: - Range and playback

    private func rangeDidChange(start: Double, end: Double, handle: VideoClipTimelineView.Handle) {
        player.pause()
        updatePlayPauseButton()
        updateRangeUI(start: start, end: end, isUserSelection: true)
        seek(to: handle == .start ? start : end)
    }

    private func updateRangeUI(start: Double, end: Double, isUserSelection: Bool) {
        let startTime = CMTime(seconds: start, preferredTimescale: 600)
        let endTime = CMTime(seconds: end, preferredTimescale: 600)
        let range = CMTimeRange(start: startTime, end: endTime)

        rangeStartSeconds = start
        rangeEndSeconds = end

        let fullDuration = assetDuration?.seconds ?? end
        let isFullRange = start <= 0.001 && abs(end - fullDuration) <= 0.001
        selectionRange = isUserSelection && !isFullRange ? range : nil
        resetRangeButton.isEnabled = !isFullRange
        resetRangeButton.isHidden = isFullRange
        createClipButton.isEnabled = selectionRange != nil
        newCopyBadge.isHidden = selectionRange == nil
        createClipButton.title = selectionRange == nil
            ? String(localized: "Export Copy")
            : String(localized: "Export Copy · \(Self.formatDurationShort(range.duration))")
        selectionSummaryLabel.stringValue = isFullRange
            ? String(localized: "Full video")
            : String(localized: "Selected  \(Self.formatTime(range.duration))")
        statusLabel.stringValue = isFullRange
            ? String(localized: "Drag a handle, or press I and O to mark in and out.")
            : String(localized: "Space plays the selection. Arrow keys step a frame.")
    }

    private func seek(to seconds: Double) {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        timelineView.setPlayhead(seconds)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        if let assetDuration {
            updatePlaybackTime(current: time, duration: assetDuration)
        }
    }

    private func playbackPositionDidChange(_ time: CMTime) {
        // Playback is bounded by the selection — otherwise you can never preview
        // the edit you just made, only the whole recording.
        if player.timeControlStatus == .playing,
           rangeEndSeconds > rangeStartSeconds,
           time.seconds >= rangeEndSeconds - 0.001 {
            player.pause()
            seek(to: rangeStartSeconds)
            updatePlayPauseButton()
            return
        }

        timelineView.setPlayhead(time.seconds)
        if let assetDuration {
            updatePlaybackTime(current: time, duration: assetDuration)
        }
        updatePlayPauseButton()
    }

    private func updatePlaybackTime(current: CMTime, duration: CMTime) {
        playbackTimeLabel.stringValue = Self.formatTime(current)
        playbackDurationLabel.stringValue = String(localized: "/ \(Self.formatTime(duration))")
    }

    private func updatePlayPauseButton() {
        let isPlaying = player.timeControlStatus == .playing
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        let label = isPlaying ? String(localized: "Pause") : String(localized: "Play")
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        playPauseButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        playPauseButton.title = label
        playPauseButton.setAccessibilityLabel(label)
        playPauseButton.toolTip = label

        overlayPlayButton.isHidden = isPlaying
    }

    @objc private func togglePlayback() {
        if player.timeControlStatus == .playing {
            player.pause()
            updatePlayPauseButton()
            return
        }

        // Drop the playhead back to the in point whenever it sits outside the
        // selection, so Space always previews the edit.
        let position = player.currentTime().seconds
        if rangeEndSeconds > rangeStartSeconds,
           position < rangeStartSeconds || position >= rangeEndSeconds - 0.001 {
            seek(to: rangeStartSeconds)
        }
        player.play()
        updatePlayPauseButton()
    }

    @objc private func skipBackward() {
        seek(to: max(0, player.currentTime().seconds - nudgeSeconds))
    }

    @objc private func skipForward() {
        let duration = assetDuration?.seconds ?? player.currentTime().seconds + nudgeSeconds
        seek(to: min(duration, player.currentTime().seconds + nudgeSeconds))
    }

    @objc private func resetRange() {
        guard let assetDuration else { return }
        player.pause()
        timelineView.setRange(start: 0, end: assetDuration.seconds)
        timelineView.setPlayhead(0)
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        updateRangeUI(start: 0, end: assetDuration.seconds, isUserSelection: false)
        updatePlaybackTime(current: .zero, duration: assetDuration)
        updatePlayPauseButton()
    }

    // MARK: - Export

    @objc private func saveClip() {
        guard let selectionRange else { return }

        let panel = NSSavePanel()
        panel.title = String(localized: "Save Edited Video")
        panel.prompt = String(localized: "Save Copy")
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.directoryURL = mediaURL.deletingLastPathComponent()
        let stem = mediaURL.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = stem + String(localized: " – edited") + ".mp4"

        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destinationURL = panel.url else { return }
            Task { @MainActor [weak self] in
                self?.startExport(range: selectionRange, destinationURL: destinationURL)
            }
        }
    }

    private func startExport(range: CMTimeRange, destinationURL: URL) {
        let resolvedDestination = destinationURL.standardizedFileURL.resolvingSymlinksInPath()
        guard resolvedDestination != mediaURL else {
            presentAlert(
                message: String(localized: "Choose a different file name"),
                detail: String(localized: "Export Copy keeps the original video unchanged.")
            )
            return
        }

        setExporting(true)
        exportTask = Task { [weak self] in
            await self?.export(range: range, destinationURL: destinationURL)
        }
    }

    private func export(range: CMTimeRange, destinationURL: URL) async {
        let temporaryURL = FileManager.default.temporaryDirectory
            .appending(path: "Talkie-Edit-\(UUID().uuidString).mp4")

        defer {
            if FileManager.default.fileExists(atPath: temporaryURL.path) {
                try? FileManager.default.removeItem(at: temporaryURL)
            }
        }

        do {
            guard let exportSession = AVAssetExportSession(
                asset: asset,
                presetName: AVAssetExportPresetHighestQuality
            ) else {
                throw VideoClipEditorError.exportUnavailable
            }

            exportSession.timeRange = range
            exportSession.shouldOptimizeForNetworkUse = true
            exportSession.allowsParallelizedExport = true

            try await exportSession.export(to: temporaryURL, as: .mp4)
            try Task.checkCancellation()
            try installExportedCopy(from: temporaryURL, at: destinationURL)

            statusLabel.stringValue = String(localized: "Saved \(destinationURL.lastPathComponent)")
            Log(.ui).info("Saved edited video copy", detail: destinationURL.lastPathComponent)
        } catch is CancellationError {
            statusLabel.stringValue = String(localized: "Save canceled")
        } catch {
            statusLabel.stringValue = String(localized: "Couldn’t save the edited video")
            Log(.ui).error("Couldn’t save edited video copy", detail: error.localizedDescription)
            presentAlert(
                message: String(localized: "Couldn’t save the edited video"),
                detail: error.localizedDescription
            )
        }

        exportTask = nil
        setExporting(false)
    }

    private func installExportedCopy(from temporaryURL: URL, at destinationURL: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destinationURL.path) {
            _ = try fileManager.replaceItemAt(destinationURL, withItemAt: temporaryURL)
        } else {
            try fileManager.moveItem(at: temporaryURL, to: destinationURL)
        }
    }

    @objc private func cancelExport() {
        exportTask?.cancel()
    }

    private func setExporting(_ exporting: Bool) {
        resetRangeButton.isEnabled = !exporting && selectionRange != nil
        createClipButton.isEnabled = !exporting && selectionRange != nil
        cancelExportButton.isHidden = !exporting
        timelineView.isEditorEnabled = !exporting
        skipBackwardButton.isEnabled = !exporting
        playPauseButton.isEnabled = !exporting
        skipForwardButton.isEnabled = !exporting
        overlayPlayButton.isEnabled = !exporting

        if exporting {
            statusLabel.stringValue = String(localized: "Saving edited copy…")
            progressIndicator.isHidden = false
            progressIndicator.startAnimation(nil)
        } else {
            progressIndicator.stopAnimation(nil)
            progressIndicator.isHidden = true
        }
    }

    private func presentAlert(message: String, detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "OK"))
        alert.beginSheetModal(for: window)
    }

    private static func formatTime(_ time: CMTime) -> String {
        let seconds = time.seconds.isFinite ? max(0, time.seconds) : 0
        return Duration.seconds(seconds).formatted(
            .time(pattern: .minuteSecond(padMinuteToLength: 2, fractionalSecondsLength: 1))
        )
    }

    /// Compact form for the export button, where "19.3s" reads faster than a
    /// full timecode.
    private static func formatDurationShort(_ time: CMTime) -> String {
        let seconds = time.seconds.isFinite ? max(0, time.seconds) : 0
        return seconds.formatted(.number.precision(.fractionLength(1))) + "s"
    }

    private static func formatFrameRate(_ rate: Double) -> String {
        guard rate.isFinite, rate > 0 else { return "—" }
        let rounded = (rate * 100).rounded() / 100
        let whole = rounded.rounded()
        let text = abs(rounded - whole) < 0.01
            ? whole.formatted(.number.precision(.fractionLength(0)))
            : rounded.formatted(.number.precision(.fractionLength(2)))
        return "\(text) fps"
    }

    private func closeSession() {
        preparationTask?.cancel()
        exportTask?.cancel()
        removeKeyMonitor()
        player.pause()
        Self.activeSessions.removeValue(forKey: sessionKey)
    }
}

extension NativeVideoTrimmerSession: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        closeSession()
    }
}

/// Flat themed surface with optional hairline edges. Replaces the vibrancy
/// materials so the editor matches Talkie's matte surfaces rather than the
/// system sidebar blur.
private final class EditorSurfaceView: NSView {
    var fillColor: NSColor = .clear
    var topBorder = false
    var bottomBorder = false

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        fillColor.setFill()
        bounds.fill()

        guard topBorder || bottomBorder else { return }
        VideoReviewChrome.border.withAlphaComponent(0.55).setFill()
        if topBorder {
            NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        }
        if bottomBorder {
            NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        }
    }
}

private enum VideoClipEditorError: LocalizedError {
    case unreadableVideo
    case exportUnavailable

    var errorDescription: String? {
        switch self {
        case .unreadableVideo:
            String(localized: "The selected file is not a playable video.")
        case .exportUnavailable:
            String(localized: "macOS could not create a high-quality video export for this file.")
        }
    }
}
