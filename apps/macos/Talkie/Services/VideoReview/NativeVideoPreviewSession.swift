//
//  NativeVideoPreviewSession.swift
//  Talkie
//
//  Talkie-owned macOS video preview with AVKit.
//

import AppKit
import AVFoundation
import AVKit
import Foundation

@MainActor
final class NativeVideoPreviewSession: NSObject {
    private static var activeSessions: [String: NativeVideoPreviewSession] = [:]

    private let mediaURL: URL
    private let sessionKey: String
    private let player: AVPlayer
    private let playerView = AVPlayerView()
    private let window: NSWindow

    static func open(mediaURL: URL) {
        let resolvedURL = mediaURL.standardizedFileURL.resolvingSymlinksInPath()
        let key = resolvedURL.path

        if let existing = activeSessions[key] {
            existing.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Video unavailable")
            alert.informativeText = String(localized: "Talkie can’t find this video on disk.")
            alert.addButton(withTitle: String(localized: "OK"))
            alert.runModal()
            return
        }

        let session = NativeVideoPreviewSession(mediaURL: resolvedURL, sessionKey: key)
        activeSessions[key] = session
        session.show()
    }

    private init(mediaURL: URL, sessionKey: String) {
        self.mediaURL = mediaURL
        self.sessionKey = sessionKey
        self.player = AVPlayer(url: mediaURL)
        self.window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        super.init()

        window.delegate = self
        window.title = String(localized: "Preview video")
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.center()
    }

    deinit {
        player.pause()
    }

    private func show() {
        playerView.player = player
        playerView.controlsStyle = .floating
        playerView.videoGravity = .resizeAspect
        playerView.showsFrameSteppingButtons = true
        playerView.showsFullScreenToggleButton = true

        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor

        let header = makeHeader()
        container.addSubview(header)
        container.addSubview(playerView)

        header.translatesAutoresizingMaskIntoConstraints = false
        playerView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.topAnchor),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 68),

            playerView.topAnchor.constraint(equalTo: header.bottomAnchor),
            playerView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func makeHeader() -> NSView {
        let effectView = NSVisualEffectView()
        effectView.material = .headerView
        effectView.blendingMode = .withinWindow
        effectView.state = .active

        let titleLabel = NSTextField(labelWithString: String(localized: "Preview"))
        titleLabel.font = .systemFont(ofSize: 19, weight: .semibold)
        titleLabel.textColor = .labelColor

        let fileLabel = NSTextField(labelWithString: mediaURL.lastPathComponent)
        fileLabel.font = .systemFont(ofSize: 11)
        fileLabel.textColor = .secondaryLabelColor
        fileLabel.lineBreakMode = .byTruncatingMiddle
        fileLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [titleLabel, fileLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let editButton = NSButton(
            title: String(localized: "Edit video"),
            target: self,
            action: #selector(editVideo)
        )
        editButton.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        editButton.imagePosition = .imageLeading
        editButton.bezelStyle = .rounded
        editButton.controlSize = .large
        editButton.setAccessibilityHelp(String(localized: "Open the video timeline and save an edited copy."))

        let row = NSStackView(views: [textStack, editButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 16
        row.edgeInsets = NSEdgeInsets(top: 12, left: 18, bottom: 11, right: 18)
        row.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: effectView.topAnchor),
            row.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
        ])
        return effectView
    }

    @objc private func editVideo() {
        let url = mediaURL
        window.close()
        NativeVideoTrimmerSession.open(mediaURL: url)
    }
}

extension NativeVideoPreviewSession: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        player.pause()
        Self.activeSessions.removeValue(forKey: sessionKey)
    }
}
