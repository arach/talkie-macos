//
//  VideoReviewChrome.swift
//  Talkie
//
//  AppKit tokens for the video editor. The trim window is hand-drawn AppKit, so
//  it can't read Theme.current the way the SwiftUI surfaces do. Bridging here
//  keeps one place to fix when the theme changes.
//

import AppKit
import SwiftUI

@MainActor
enum VideoReviewChrome {

    // MARK: - Chrome (follows the app theme)

    static var accent: NSColor { NSColor(Theme.current.accent) }
    static var textPrimary: NSColor { NSColor(Theme.current.foreground) }
    static var textSecondary: NSColor { NSColor(Theme.current.foregroundSecondary) }
    static var textMuted: NSColor { NSColor(Theme.current.foregroundMuted) }
    static var border: NSColor { NSColor(Theme.current.border) }
    static var surface: NSColor { NSColor(Theme.current.surfaceBase) }
    static var surfaceElevated: NSColor { NSColor(Theme.current.surface1) }
    static var surfaceCard: NSColor { NSColor(Theme.current.surface2) }

    // MARK: - Media bed (deliberately theme-independent)
    //
    // The filmstrip and the letterbox behind the player are media surfaces, not
    // chrome. Video frames only read correctly against a near-black bed at any
    // theme, so these stay fixed the way the preview bezel in
    // ScreenshotPreviewPanel does.

    static let mediaWell = NSColor(white: 0.04, alpha: 1)
    /// Excluded footage. Dense enough that the frames read as one calm field
    /// instead of ghosting through as blotchy noise.
    static let mediaMask = NSColor(white: 0.02, alpha: 0.82)
    static let mediaHairline = NSColor(white: 1, alpha: 0.09)
    /// Inner top shading, so the strip reads as a recessed well rather than a
    /// flat rectangle.
    static let mediaWellShading = NSColor(white: 0, alpha: 0.45)
    static let playhead = NSColor(white: 0.97, alpha: 1)
    static let onMediaText = NSColor(white: 0.96, alpha: 1)
    static let onMediaChip = NSColor(white: 0.05, alpha: 0.88)
    static let onMediaChipStroke = NSColor(white: 1, alpha: 0.14)

    // MARK: - Type
    //
    // Timecode uses monospaced *digits* so the readout doesn't jitter as it
    // counts; eyebrows use full monospace + kern for the small-caps metadata
    // labels. Matches the meta strip in ScreenshotPreviewPanel.

    static func timecode(_ size: CGFloat, weight: NSFont.Weight = .medium) -> NSFont {
        .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    static func eyebrow(_ size: CGFloat = 9) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: .semibold)
    }

    static let eyebrowKern: CGFloat = 1.2
}
