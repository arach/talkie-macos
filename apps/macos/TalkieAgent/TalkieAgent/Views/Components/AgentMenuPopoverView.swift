//
//  AgentMenuPopoverView.swift
//  TalkieAgent
//

import AppKit
import ImageIO
import SwiftUI
import TalkieKit

struct AgentMenuModel: Sendable {
    var stateTitle: String
    var stateDetail: String
    var isReady: Bool
    var isRecording: Bool
    var permissionsGranted: Bool
    var recordingShortcut: String
    var inputDeviceName: String
    var inputDevicesReady: Bool
    var isSystemDefaultInput: Bool
    var inputDevices: [AgentMenuInputDevice]
    var captureTargetName: String?
    var captureTargetDetail: String?
    var captureTargetCount: Int
    var captureTargetCandidateName: String?
    var captureTargetLockShortcut: String
    var captureTargetJumpShortcut: String
    var failedQueueCount: Int
    var recentItems: [AgentMenuRecentItem]
    var isLoadingData: Bool
    var isMeetingRecording: Bool
    var meetingTitle: String
    var meetingDetail: String
}

struct AgentMenuInputDevice: Identifiable, Hashable, Sendable {
    var id: UInt32
    var uid: String
    var name: String
    var isDefault: Bool
}

struct AgentMenuRecentItem: Identifiable, Sendable {
    var id: UUID
    var preview: String
    var timestamp: String
    var createdAt: Date
    var text: String
}

struct AgentMenuActions {
    var toggleRecording: () -> Void
    var captureScreenshot: () -> Void
    var captureScreenRecording: () -> Void
    var lockCaptureTarget: () -> Void
    var jumpToCaptureTarget: () -> Void
    var clearCaptureTarget: () -> Void
    var openHome: () -> Void
    var talkToAgents: () -> Void
    var openTalkie: () -> Void
    var openSettings: () -> Void
    var openHistory: () -> Void
    var openAllGrabs: () -> Void
    var openGrab: (AgentLiveTrayItem) -> Void
    var openAudioSettings: () -> Void
    var openLogs: () -> Void
    var openPermissions: () -> Void
    var refreshAudioDevices: () -> Void
    var selectSystemDefaultInput: () -> Void
    var selectInputDevice: (AgentMenuInputDevice) -> Void
    var rebootAudio: () -> Void
    var copyRecent: (String) -> Void
    var restart: () -> Void
    var quit: () -> Void
    var startOrStopMeeting: () -> Void
}

// MARK: - Theme skin
//
// Match the popover to the appearance selected in Agent settings.

struct AgentTraySkin {
    let isDark: Bool
    // The tray's two chrome bands. They bookend the scrolling content and are
    // cut from the same material in every skin — where the theme has a metal
    // to render, the top is lit from above and the bottom catches light from
    // below, so they read as one instrument rather than two unrelated strips.
    let headerFill: AnyShapeStyle
    let footerFill: AnyShapeStyle
    let background: Color
    let panelStroke: Color

    let ink: Color
    let inkDim: Color
    let inkMuted: Color
    let inkFaint: Color
    let inkSubtle: Color

    let accent: Color
    let accentGlow: Color
    let rec: Color

    let edgeStrong: Color
    let edge: Color
    let edgeFaint: Color

    let cardFill: Color
    let cardStroke: Color
    let hoverFill: Color
    let tileFill: Color
    let tileFillHover: Color
    let tileStroke: Color
    let iconWellFill: Color
    let iconWellStroke: Color
    let composerFill: Color

    let headerTileFill: Color
    let headerTileGlyph: Color

    // The hot-mic red has no canonical DesignTokens token; shared by all skins.
    static let recRed = Color(red: 1.0, green: 0.325, blue: 0.275)

    // Carbon — cool dark, grounded on DarkPanel.*
    static let carbon = AgentTraySkin(
        isDark: true,
        headerFill: AnyShapeStyle(DarkPanel.stripTop),
        footerFill: AnyShapeStyle(DarkPanel.stripBottom),
        background: DarkPanel.bg,
        panelStroke: DarkPanel.Edge.strong,
        ink: DarkPanel.ink,
        inkDim: DarkPanel.inkDim,
        inkMuted: DarkPanel.inkMuted,
        inkFaint: DarkPanel.inkFaint,
        inkSubtle: DarkPanel.inkSubtle,
        accent: Color.accentColor,
        accentGlow: DarkPanel.traceGlow,
        rec: recRed,
        edgeStrong: DarkPanel.Edge.strong,
        edge: DarkPanel.Edge.normal,
        edgeFaint: DarkPanel.Edge.faint,
        cardFill: Color.white.opacity(0.03),
        cardStroke: DarkPanel.Edge.faint,
        hoverFill: Color.white.opacity(0.06),
        tileFill: Color.white.opacity(0.04),
        tileFillHover: Color.white.opacity(0.08),
        tileStroke: DarkPanel.Edge.faint,
        iconWellFill: Color.white.opacity(0.03),
        iconWellStroke: DarkPanel.Edge.subtle,
        composerFill: DarkPanel.trace.opacity(0.05),
        headerTileFill: Color.white.opacity(0.92),
        headerTileGlyph: Color.black.opacity(0.86)
    )

    // Frost — light, grounded on CommandPaletteColors + Ink + Stroke.
    static let frost = AgentTraySkin(
        isDark: false,
        headerFill: AnyShapeStyle(
            LinearGradient(
                stops: [
                    .init(color: Color.hex("FDFEFF"), location: 0.0),
                    .init(color: Color.hex("F6F9FB"), location: 0.60),
                    .init(color: Color.hex("EBEEF1"), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        ),
        footerFill: AnyShapeStyle(
            LinearGradient(
                stops: [
                    .init(color: Color.hex("F1F4F6"), location: 0.0),
                    .init(color: Color.hex("F9FBFC"), location: 0.55),
                    .init(color: Color.hex("FFFFFF"), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        ),
        background: CommandPaletteColors.bg,
        panelStroke: Stroke.strong,
        ink: Ink.primary,
        inkDim: Ink.dim,
        inkMuted: Ink.muted,
        inkFaint: Ink.faint,
        inkSubtle: Ink.subtle,
        accent: Color.accentColor,
        accentGlow: Accent.glow,
        rec: recRed,
        edgeStrong: Stroke.strong,
        edge: Stroke.normal,
        edgeFaint: Stroke.faint,
        cardFill: CommandPaletteColors.bgRaised,
        cardStroke: Stroke.faint,
        hoverFill: Stroke.subtle,
        tileFill: CommandPaletteColors.bgRaised,
        tileFillHover: Surface.canvas,
        tileStroke: Stroke.faint,
        iconWellFill: Stroke.subtle,
        iconWellStroke: Stroke.faint,
        composerFill: Accent.wash,
        headerTileFill: Ink.primary,
        headerTileGlyph: CommandPaletteColors.bgRaised
    )


}

private struct AgentTraySkinKey: EnvironmentKey {
    static let defaultValue: AgentTraySkin = .carbon
}

extension EnvironmentValues {
    var agentTraySkin: AgentTraySkin {
        get { self[AgentTraySkinKey.self] }
        set { self[AgentTraySkinKey.self] = newValue }
    }
}

struct AgentMenuPopoverView: View {
    static func preferredContentSize(for model: AgentMenuModel) -> NSSize {
        NSSize(width: popoverWidth, height: preferredHeight(for: model))
    }

    private static let popoverWidth: CGFloat = 320
    private static let headerHeight: CGFloat = 50
    private static let contentBottomPadding: CGFloat = 8
    private static let sectionSpacing: CGFloat = 8
    private static let sectionTitleHeight: CGFloat = 12
    private static let sectionTitleSpacing: CGFloat = 4
    private static let commandRowHeight: CGFloat = 40
    private static let captureToolsHeight: CGFloat = sectionTitleHeight + bareSectionTitleSpacing + 44 + 6 + 42 + 6 + commandRowHeight
    private static let recentListHeight: CGFloat = 128
    private static let quickLinksHeight: CGFloat = sectionTitleHeight + bareSectionTitleSpacing + 42 + 6 + 42
    // Machine footer rail: 8pt pad + 36pt caps + 8pt pad.
    private static let bottomBarHeight: CGFloat = 52
    private static let bareSectionTitleSpacing: CGFloat = 5
    // Caps unusually tall states while the normal popover sizes to its content.
    private static let maxPopoverHeight: CGFloat = 636

    let model: AgentMenuModel
    let actions: AgentMenuActions

    @Environment(\.colorScheme) private var colorScheme

    private var skin: AgentTraySkin {
        colorScheme == .dark ? .carbon : .frost
    }

    /// Dev-build version tag shown beside the popover title ("2.6.0·dev") so
    /// co-installed agents are distinguishable. Hidden on release builds.
    private static let versionLabel: String? = {
        guard TalkieEnvironment.current == .dev else { return nil }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let suffix = Bundle.main.bundleIdentifier?.split(separator: ".").last.map(String.init) ?? "dev"
        return "\(version)·\(suffix)"
    }()

    private static func preferredHeight(for model: AgentMenuModel) -> CGFloat {
        let captureTargetHeight = model.captureTargetName == nil ? 0 : 6 + commandRowHeight
        let permissionsHeight = model.permissionsGranted ? 0 : 6 + commandRowHeight
        let captureHeight = captureToolsHeight + captureTargetHeight + permissionsHeight
        let recentHeight = sectionTitleHeight + sectionTitleSpacing + recentListHeight

        let sectionHeights = [
            captureHeight,
            recentHeight,
            quickLinksHeight,
        ]

        let sectionSpacingHeight = CGFloat(max(0, sectionHeights.count - 1)) * sectionSpacing
        let height = headerHeight
            + sectionHeights.reduce(0, +)
            + sectionSpacingHeight
            + contentBottomPadding
            + bottomBarHeight

        return min(height, maxPopoverHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    captureSection
                    recentSection
                    quickLinksSection
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .frame(maxHeight: .infinity)

            AgentMenuBottomBar(
                openTalkie: actions.openTalkie,
                restart: actions.restart,
                quit: actions.quit
            )
        }
        .frame(width: Self.popoverWidth, height: Self.preferredHeight(for: model))
        .background {
            skin.background
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(skin.panelStroke, lineWidth: 0.5)
        }
        .clipShape(.rect(cornerRadius: 14))
        .environment(\.agentTraySkin, skin)

    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(skin.headerTileFill)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(skin.edge, lineWidth: 0.5)
                    }
                    .shadow(color: Color.black.opacity(skin.isDark ? 0.45 : 0.18), radius: 4, x: 0, y: 2)

                Image(nsImage: Self.menuBarIconImage)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(skin.headerTileGlyph)
                    .frame(width: 18, height: 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if model.isRecording {
                    Circle()
                        .fill(skin.rec)
                        .frame(width: 5, height: 5)
                        .offset(x: 7, y: -7)
                }
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Talkie Agent")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(skin.ink)
                        .lineLimit(1)

                    if let versionLabel = Self.versionLabel {
                        Text(versionLabel)
                            .font(.system(size: 9, weight: .medium).monospacedDigit())
                            .foregroundStyle(skin.inkSubtle)
                    }
                }

                Text(model.stateDetail)
                    .font(.system(size: 11))
                    .foregroundStyle(skin.inkSubtle)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            AgentMenuStatusPill(
                title: statusTitle,
                tint: statusTint,
                filled: model.isRecording || !model.permissionsGranted
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background { Rectangle().fill(skin.headerFill) }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(skin.edge)
                .frame(height: 0.5)
        }
    }

    private var captureSection: some View {
        AgentMenuBareSection(title: "Capture") {
            VStack(spacing: 6) {
                HStack(spacing: 0) {
                    AgentMenuRecordHalf(
                        title: model.isRecording ? "Stop" : "Dictate",
                        isRecording: model.isRecording,
                        isEnabled: model.isReady,
                        action: actions.toggleRecording
                    )

                    Rectangle()
                        .fill(skin.edgeStrong)
                        .frame(width: 0.5)

                    AgentMenuInputHalf(
                        selectedName: model.inputDeviceName,
                        devicesReady: model.inputDevicesReady,
                        isSystemDefault: model.isSystemDefaultInput,
                        devices: model.inputDevices,
                        isRecording: model.isRecording,
                        selectSystemDefault: actions.selectSystemDefaultInput,
                        selectDevice: actions.selectInputDevice,
                        refreshDevices: actions.refreshAudioDevices,
                        openAudioSettings: actions.openAudioSettings,
                        rebootAudio: actions.rebootAudio
                    )
                    .frame(width: 124)
                }
                .frame(height: 44)
                .background {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(skin.composerFill)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(skin.edgeStrong, lineWidth: 0.5)
                }
                .clipShape(.rect(cornerRadius: 9))

                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2),
                    spacing: 6
                ) {
                    AgentMenuToolTile(
                        title: "Screenshot",
                        systemImage: "camera.viewfinder",
                        tint: skin.accent,
                        action: actions.captureScreenshot
                    )
                    AgentMenuToolTile(
                        title: "Record Screen",
                        systemImage: "record.circle",
                        tint: skin.rec,
                        action: actions.captureScreenRecording
                    )
                }

                AgentMenuCommandRow(
                    title: "Capture Indicator: \(CursorMicrophoneIndicator.shared.captureTreatmentName)",
                    subtitle: "Click to cycle · ticks, film, angles, box",
                    systemImage: "arrow.triangle.2.circlepath",
                    tint: skin.accent,
                    action: { CursorMicrophoneIndicator.shared.cycleCaptureTreatment() }
                )

                AgentMenuCommandRow(
                    title: model.meetingTitle,
                    subtitle: model.meetingDetail,
                    systemImage: "person.2.wave.2",
                    tint: model.isMeetingRecording ? skin.rec : skin.accent,
                    action: actions.startOrStopMeeting
                )
                .background {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(skin.cardFill)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(
                            model.isMeetingRecording ? skin.rec.opacity(0.45) : skin.cardStroke,
                            lineWidth: 0.5
                        )
                }

                if model.captureTargetName != nil {
                    AgentMenuCaptureTargetRow(
                        targetName: model.captureTargetName,
                        targetDetail: captureTargetDetail,
                        candidateName: nil,
                        lockShortcut: model.captureTargetLockShortcut,
                        jumpShortcut: model.captureTargetJumpShortcut,
                        lockAction: actions.lockCaptureTarget,
                        jumpAction: actions.jumpToCaptureTarget,
                        clearAction: actions.clearCaptureTarget
                    )
                }

                if !model.permissionsGranted {
                    AgentMenuCommandRow(
                        title: "Permissions",
                        subtitle: "Microphone or accessibility",
                        systemImage: "exclamationmark.triangle.fill",
                        tint: skin.accent,
                        action: actions.openPermissions
                    )
                    .background {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(skin.cardFill)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(skin.cardStroke, lineWidth: 0.5)
                    }
                }
            }
        }
    }

    private var recentSection: some View {
        AgentMenuUnifiedRecentSection(
            dictations: model.recentItems,
            isLoadingDictations: model.isLoadingData,
            onOpenAll: actions.openTalkie,
            onCopyDictation: actions.copyRecent,
            onOpenGrab: actions.openGrab
        )
    }

    private var captureTargetDetail: String? {
        guard model.captureTargetName != nil else { return nil }
        let count = model.captureTargetCount
        let countLabel = count == 0 ? nil : "\(count) queued"
        return [model.captureTargetDetail, countLabel]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// Destinations, not app plumbing. These tiles name places this tray can
    /// take you in one word — "Home" is this app's home, not a separate "Agent
    /// Home" product — plus "Radio", which opens the mic to the agents rather
    /// than opening a window. Radio is named for the metaphor the voice panel
    /// already speaks downstream (arming → transmitting → over, RELEASE TO
    /// SEND); "Dispatch" was the other candidate but it is already the name of
    /// the routing stage inside every turn this tile starts. Restart and Quit
    /// are lifecycle, so they live in the footer with Talkie instead of
    /// competing here.
    private var quickLinksSection: some View {
        AgentMenuBareSection(title: "Shortcuts") {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2),
                spacing: 6
            ) {
                AgentMenuToolTile(title: "Home", systemImage: "rectangle.grid.2x2.fill", tint: skin.inkMuted, action: actions.openHome)
                AgentMenuToolTile(title: "Settings", systemImage: "gearshape.fill", tint: skin.inkMuted, action: actions.openSettings)
                AgentMenuToolTile(title: "Logs", systemImage: "doc.text.magnifyingglass", tint: model.failedQueueCount > 0 ? skin.rec : skin.inkMuted, action: actions.openLogs)
                AgentMenuToolTile(title: "Radio", systemImage: "dot.radiowaves.left.and.right", tint: skin.accent, action: actions.talkToAgents)
            }
        }
    }

    private var statusTitle: String {
        if model.isRecording { return "REC" }
        if !model.permissionsGranted { return "PERM" }
        if !model.isReady { return "START" }
        return "READY"
    }

    private var statusTint: Color {
        if model.isRecording { return skin.rec }
        if !model.permissionsGranted { return skin.accent }
        if !model.isReady { return skin.inkMuted }
        return skin.inkMuted
    }

    private static var menuBarIconImage: NSImage {
        if let asset = NSImage(named: "MenuBarIcon")?.copy() as? NSImage {
            asset.size = NSSize(width: 24, height: 24)
            asset.isTemplate = true
            return asset
        }

        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 16, weight: .bold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: paragraph
            ]
            NSString(string: "t").draw(in: rect.insetBy(dx: 0, dy: -1), withAttributes: attributes)
            return true
        }
        image.isTemplate = true
        return image
    }
}

private struct AgentMenuSection<Content: View>: View {
    @Environment(\.agentTraySkin) private var skin
    let title: String
    var trailingTitle: String? = nil
    var trailingAction: (() -> Void)? = nil
    var trailingHelp: String = "Show all"
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(skin.accent)
                    .frame(width: 5, height: 5)
                    .shadow(color: skin.accentGlow, radius: 3)

                Text(title)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(skin.inkFaint)

                Spacer(minLength: 8)

                if let trailingTitle, let trailingAction {
                    Button(action: trailingAction) {
                        HStack(spacing: 2) {
                            Text(trailingTitle)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 7, weight: .bold))
                        }
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(skin.accent)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help(trailingHelp)
                }
            }
            .padding(.horizontal, 6)

            VStack(spacing: 0) {
                content
            }
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(skin.cardFill)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(skin.cardStroke, lineWidth: 0.5)
            }
        }
    }
}

private struct AgentMenuBareSection<Content: View>: View {
    @Environment(\.agentTraySkin) private var skin
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(skin.accent)
                    .frame(width: 5, height: 5)
                    .shadow(color: skin.accentGlow, radius: 3)

                Text(title)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(skin.inkFaint)
            }
            .padding(.horizontal, 6)

            content
        }
    }
}

private struct AgentMenuCaptureTargetRow: View {
    @Environment(\.agentTraySkin) private var skin
    let targetName: String?
    let targetDetail: String?
    let candidateName: String?
    let lockShortcut: String
    let jumpShortcut: String
    let lockAction: () -> Void
    let jumpAction: () -> Void
    let clearAction: () -> Void

    @State private var isHovered = false

    private var isLocked: Bool { targetName != nil }
    private var isEnabled: Bool { isLocked || candidateName != nil }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: isLocked ? jumpAction : lockAction) {
                HStack(spacing: 8) {
                    AgentMenuIconWell(
                        systemImage: isLocked ? "scope" : "pin",
                        tint: isLocked ? skin.accent : skin.inkMuted
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(isLocked ? targetName ?? "Capture Target" : "Pin Capture Target")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isEnabled ? skin.ink : skin.inkMuted)
                            .lineLimit(1)

                        Text(subtitle)
                            .font(.system(size: 9.5))
                            .foregroundStyle(skin.inkMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 6)

                    Text(isLocked ? jumpShortcut : lockShortcut)
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(skin.inkMuted)
                }
                .padding(.leading, 6)
                .padding(.trailing, isLocked ? 6 : 9)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(.rect)
                .background {
                    Rectangle()
                        .fill(isHovered && isEnabled ? skin.hoverFill : Color.clear)
                }
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .focusable(false)
            .onHover { isHovered = $0 }

            if isLocked {
                Rectangle()
                    .fill(skin.edgeStrong)
                    .frame(width: 0.5)

                Button(action: clearAction) {
                    Image(systemName: "pin.slash")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(skin.inkMuted)
                        .frame(width: 31, height: 42)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Clear capture target")
            }
        }
        .frame(height: 42)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .fill(isLocked ? skin.composerFill : skin.cardFill)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .stroke(isLocked ? skin.accent.opacity(0.35) : skin.cardStroke, lineWidth: 0.5)
        }
        .clipShape(.rect(cornerRadius: 7))
    }

    private var subtitle: String {
        if isLocked {
            if let targetDetail, !targetDetail.isEmpty {
                return targetDetail
            }
            return "Screenshots queue here"
        }
        if let candidateName {
            return "Pin the focused input in \(candidateName)"
        }
        return "Focus an input, then press Hyper+P"
    }
}

private struct AgentMenuCommandRow: View {
    @Environment(\.agentTraySkin) private var skin
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    var shortcut: String?
    var isEnabled = true
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            rowContent
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var rowContent: some View {
        HStack(spacing: 8) {
            AgentMenuIconWell(systemImage: systemImage, tint: tint)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isEnabled ? skin.ink : skin.inkMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(skin.inkMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if let shortcut, !shortcut.isEmpty {
                Text(shortcut)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(skin.inkMuted)
                    .padding(.horizontal, 5)
                    .frame(height: 18)
                    .background {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(skin.iconWellFill)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(skin.iconWellStroke, lineWidth: 0.75)
                    }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 40)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovered && isEnabled ? skin.hoverFill : Color.clear)
        }
        .contentShape(.rect)
        .opacity(isEnabled ? 1 : 0.6)
        .focusable(false)
    }
}

private struct AgentMenuIconWell: View {
    @Environment(\.agentTraySkin) private var skin
    let systemImage: String
    let tint: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5)
                .fill(skin.iconWellFill)
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(skin.iconWellStroke, lineWidth: 0.5)
                }

            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .imageScale(.medium)
        }
        .frame(width: 24, height: 24)
    }
}

private struct AgentMenuRecentRow: View {
    @Environment(\.agentTraySkin) private var skin
    let preview: String
    let timestamp: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle()
                    .fill(skin.accent.opacity(0.7))
                    .frame(width: 3, height: 3)

                Text(preview)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(skin.inkFaint)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                Text(timestamp)
                    .font(.system(size: 9, weight: .regular, design: .monospaced))
                    .foregroundStyle(skin.inkSubtle)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(isHovered ? skin.hoverFill : Color.clear)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct AgentMenuUnifiedRecentSection: View {
    let dictations: [AgentMenuRecentItem]
    let isLoadingDictations: Bool
    let onOpenAll: () -> Void
    let onCopyDictation: (String) -> Void
    let onOpenGrab: (AgentLiveTrayItem) -> Void

    @State private var previews: [AgentMenuGrabPreview] = []
    @State private var isLoadingCaptures = true
    @State private var loadGeneration = 0

    private var items: [AgentMenuUnifiedRecentItem] {
        let dictationItems = dictations.map(AgentMenuUnifiedRecentItem.dictation)
        let captureItems = previews.map(AgentMenuUnifiedRecentItem.capture)
        return (dictationItems + captureItems)
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(4)
            .map { $0 }
    }

    var body: some View {
        AgentMenuSection(
            title: "Recent",
            trailingTitle: "Open Talkie",
            trailingAction: onOpenAll,
            trailingHelp: "Open the full library in Talkie"
        ) {
            if items.isEmpty && (isLoadingCaptures || isLoadingDictations) {
                AgentMenuEmptyRow(title: "Loading recent activity...")
            } else if items.isEmpty {
                AgentMenuEmptyRow(title: "No recent activity", systemImage: "clock")
            } else {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        switch item {
                        case let .dictation(dictation):
                            AgentMenuUnifiedRecentRow(
                                title: dictation.preview,
                                timestamp: dictation.timestamp,
                                systemImage: "waveform",
                                thumbnail: nil,
                                isCapture: false,
                                action: { onCopyDictation(dictation.text) }
                            )
                        case let .capture(preview):
                            AgentMenuUnifiedRecentRow(
                                title: preview.title,
                                timestamp: preview.item.capturedAt.timeAgoShort,
                                systemImage: preview.item.isClip ? "film.fill" : "camera.viewfinder",
                                thumbnail: preview.thumbnail,
                                isCapture: true,
                                action: { onOpenGrab(preview.item) }
                            )
                            .onDrag {
                                let provider = NSItemProvider(contentsOf: preview.item.fileURL) ?? NSItemProvider()
                                provider.suggestedName = preview.item.filename
                                return TalkieInternalDrag.mark(provider)
                            }
                        }
                    }
                }
            }
        }
        .task {
            await loadPreviews()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(LiveTrayNotifications.assetsDidChange)
        )) { _ in
            Task { await loadPreviews() }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(TalkieLibraryNotifications.recordsDidChange)
        )) { _ in
            Task { await loadPreviews() }
        }
        .frame(height: 148, alignment: .top)
        .animation(.easeInOut(duration: 0.16), value: items.map(\.id))
    }

    @MainActor
    private func loadPreviews() async {
        loadGeneration += 1
        let generation = loadGeneration

        if previews.isEmpty {
            isLoadingCaptures = true
        }

        let loadedPreviews = await AgentMenuGrabPreviewLoader.previews(limit: 6)
        guard generation == loadGeneration, !Task.isCancelled else { return }
        previews = loadedPreviews
        isLoadingCaptures = false
    }
}

private enum AgentMenuUnifiedRecentItem: Identifiable {
    case dictation(AgentMenuRecentItem)
    case capture(AgentMenuGrabPreview)

    var id: String {
        switch self {
        case let .dictation(item): "dictation-\(item.id.uuidString)"
        case let .capture(preview): "capture-\(preview.id.uuidString)"
        }
    }

    var createdAt: Date {
        switch self {
        case let .dictation(item): item.createdAt
        case let .capture(preview): preview.item.capturedAt
        }
    }
}

private struct AgentMenuUnifiedRecentRow: View {
    @Environment(\.agentTraySkin) private var skin
    let title: String
    let timestamp: String
    let systemImage: String
    let thumbnail: NSImage?
    let isCapture: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Group {
                    if let thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: systemImage)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isCapture ? skin.inkMuted : skin.accent)
                    }
                }
                .frame(width: 26, height: 26)
                .background(skin.iconWellFill)
                .clipShape(.rect(cornerRadius: 5))

                Text(title)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(skin.inkDim)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                Text(timestamp == "now" ? "now" : "\(timestamp) ago")
                    .font(.system(size: 9, weight: .regular, design: .monospaced))
                    .foregroundStyle(skin.inkSubtle)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .frame(height: 32)
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(isHovered ? skin.hoverFill : Color.clear)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovered = $0 }
        .help(isCapture ? "Open capture" : "Copy dictation")
    }
}

private struct AgentMenuGrabPreview: Identifiable {
    let item: AgentLiveTrayItem
    let thumbnail: NSImage?

    var id: UUID { item.id }

    var title: String {
        item.displayName ?? item.windowTitle ?? item.appName ?? (item.isClip ? "Screen recording" : "Screenshot")
    }
}

private struct AgentMenuGrabSkeletonStrip: View {
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(0..<6, id: \.self) { _ in
                    AgentMenuGrabSkeletonTile()
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
        }
        .frame(height: 78)
    }
}

private struct AgentMenuGrabSkeletonTile: View {
    @Environment(\.agentTraySkin) private var skin
    @State private var shimmer = false

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(skin.tileFill)
            .frame(width: 58, height: 54)
            .overlay {
                LinearGradient(
                    colors: [
                        Color.white.opacity(0),
                        Color.white.opacity(skin.isDark ? 0.14 : 0.34),
                        Color.white.opacity(0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(width: 22, height: 70)
                .rotationEffect(.degrees(12))
                .offset(x: shimmer ? 70 : -70)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(skin.tileStroke, lineWidth: 0.5)
            }
            .clipShape(.rect(cornerRadius: 6))
            .onAppear {
                shimmer = true
            }
            .animation(
                .easeInOut(duration: 1.05)
                    .repeatForever(autoreverses: false),
                value: shimmer
            )
    }
}

private struct AgentMenuGrabTile: View {
    @Environment(\.agentTraySkin) private var skin
    let preview: AgentMenuGrabPreview
    let action: () -> Void

    @State private var isHovered = false

    private var item: AgentLiveTrayItem { preview.item }

    var body: some View {
        Button(action: action) {
            tileContent
        }
        .buttonStyle(.plain)
        .focusable(false)
        .contentShape(.rect)
        .onHover { hovering in
            isHovered = hovering
        }
        .onDrag {
            let provider = NSItemProvider(contentsOf: item.fileURL) ?? NSItemProvider()
            provider.suggestedName = item.filename
            return TalkieInternalDrag.mark(provider)
        }
        .help(helpTitle)
    }

    private var tileContent: some View {
        ZStack(alignment: .bottomLeading) {
            if let thumbnail = preview.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 58, height: 54)
                    .clipped()
            } else {
                placeholder
            }

            LinearGradient(
                colors: [
                    Color.black.opacity(0),
                    Color.black.opacity(item.isClip ? 0.56 : 0.36),
                ],
                startPoint: .center,
                endPoint: .bottom
            )

            Image(systemName: item.isClip ? "play.fill" : "camera.viewfinder")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.92))
                .padding(4)
        }
        .frame(width: 58, height: 54)
        .background(skin.iconWellFill)
        .clipShape(.rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(isHovered ? skin.accent.opacity(0.75) : skin.tileStroke, lineWidth: 0.75)
        }
        .shadow(color: Color.black.opacity(skin.isDark ? 0.30 : 0.10), radius: isHovered ? 5 : 2, x: 0, y: 2)
        .scaleEffect(isHovered ? 1.03 : 1)
    }

    private var placeholder: some View {
        ZStack {
            Rectangle()
                .fill(skin.tileFill)

            Image(systemName: item.isClip ? "film.fill" : "photo.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(skin.inkSubtle)
        }
    }

    private var helpTitle: String {
        let title = item.displayName ?? item.windowTitle ?? item.appName ?? (item.isClip ? "Screen recording" : "Screenshot")
        return "\(title) • \(item.capturedAt.timeAgoShort)"
    }
}

private enum AgentMenuGrabPreviewLoader {
    static func previews(limit: Int) async -> [AgentMenuGrabPreview] {
        let records = UnifiedDatabase.recentCaptures(limit: max(limit * 3, limit))
        let items = records.compactMap { item(from: $0) }
        var previews: [AgentMenuGrabPreview] = []
        previews.reserveCapacity(min(limit, items.count))

        for item in items.prefix(max(0, limit)) {
            let thumbnail = await AgentMenuGrabThumbnailLoader.thumbnail(for: item)
            previews.append(AgentMenuGrabPreview(item: item, thumbnail: thumbnail))
        }

        return previews
    }

    private static func item(from record: LiveRecording) -> AgentLiveTrayItem? {
        guard let assets = TalkieObjectAssets.from(json: record.assetsJSON) else {
            return nil
        }

        if let screenshot = assets.screenshots?.first,
           let fileURL = CaptureMediaFileResolver.screenshotURL(filename: screenshot.filename) {
            return AgentLiveTrayItem(
                id: record.id,
                kind: .screenshot,
                capturedAt: record.createdAt,
                filename: screenshot.filename,
                width: screenshot.width ?? 0,
                height: screenshot.height ?? 0,
                captureMode: screenshot.captureMode,
                windowTitle: screenshot.windowTitle,
                appName: screenshot.appName,
                appBundleID: screenshot.appBundleID,
                displayName: screenshot.displayName,
                ocrText: ocrText(for: screenshot.filename, in: assets),
                fileURL: fileURL
            )
        }

        if let clip = assets.clips?.first,
           let fileURL = CaptureMediaFileResolver.clipURL(filename: clip.filename) {
            return AgentLiveTrayItem(
                id: record.id,
                kind: .clip,
                capturedAt: record.createdAt,
                durationMs: clip.durationMs,
                filename: clip.filename,
                width: clip.width ?? 0,
                height: clip.height ?? 0,
                captureMode: clip.captureMode ?? "clip",
                windowTitle: clip.windowTitle,
                appName: clip.appName,
                appBundleID: nil,
                displayName: clip.displayName,
                fileURL: fileURL
            )
        }

        if let context = assets.visualContexts?.first,
           let fileURL = CaptureMediaFileResolver.visualContextSourceURL(for: context) {
            return AgentLiveTrayItem(
                id: record.id,
                kind: .clip,
                capturedAt: record.createdAt,
                durationMs: context.durationMs,
                filename: fileURL.lastPathComponent,
                width: context.width ?? 0,
                height: context.height ?? 0,
                captureMode: context.captureMode,
                windowTitle: context.windowTitle,
                appName: context.appName,
                appBundleID: nil,
                displayName: context.displayName,
                fileURL: fileURL
            )
        }

        return nil
    }

    private static func ocrText(for filename: String, in assets: TalkieObjectAssets) -> String? {
        assets.textProvenance?.first {
            $0.source == .ocr && ($0.sourceAssetId == nil || $0.sourceAssetId == filename)
        }?.originalText
    }
}

private enum AgentMenuGrabThumbnailLoader {
    static func thumbnail(for item: AgentLiveTrayItem) async -> NSImage? {
        switch item.kind {
        case .screenshot:
            return await AgentMenuImageThumbnailer.thumbnailAsync(for: item.fileURL, maxPixelSize: 180)
        case .clip:
            return await VideoFrameThumbnailer.thumbnailAsync(for: item.fileURL, maxSize: 180)
                ?? NSWorkspace.shared.icon(forFile: item.fileURL.path)
        }
    }
}

private enum AgentMenuImageThumbnailer {
    static func thumbnailAsync(for url: URL, maxPixelSize: Int) async -> NSImage? {
        let box = await Task.detached(priority: .utility) {
            SendableCGImageBox(decodeThumbnail(for: url, maxPixelSize: maxPixelSize))
        }.value
        guard let cgImage = box.image else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private static func decodeThumbnail(for url: URL, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else {
            return nil
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }

    private final class SendableCGImageBox: @unchecked Sendable {
        let image: CGImage?

        init(_ image: CGImage?) {
            self.image = image
        }
    }
}

private struct AgentMenuRecordHalf: View {
    @Environment(\.agentTraySkin) private var skin
    let title: String
    let isRecording: Bool
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AgentMenuRecordDisc(isRecording: isRecording)

                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isRecording ? skin.rec : skin.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background {
                Rectangle()
                    .fill(isHovered && isEnabled ? skin.hoverFill : Color.clear)
            }
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.6)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .focusable(false)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(isRecording ? "Stop recording" : "Start talking")
    }
}

private struct AgentMenuRecordDisc: View {
    @Environment(\.agentTraySkin) private var skin
    let isRecording: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(isRecording ? skin.rec.opacity(0.18) : skin.accent.opacity(0.10))

            Circle()
                .stroke(isRecording ? skin.rec : skin.accent.opacity(0.45), lineWidth: 1)

            if isRecording {
                RoundedRectangle(cornerRadius: 2)
                    .fill(skin.rec)
                    .frame(width: 10, height: 10)
            } else {
                Circle()
                    .fill(skin.rec)
                    .frame(width: 11, height: 11)
                    .shadow(color: skin.rec.opacity(0.55), radius: 4)
            }
        }
        .frame(width: 32, height: 32)
        .shadow(color: isRecording ? skin.rec.opacity(0.4) : Color.clear, radius: 8)
    }
}

/// Decorative level meter shown while recording — animates to read as
/// "live". Not driven by real audio levels (none are exposed here).
private struct AgentMenuLiveMeter: View {
    let tint: Color

    @State private var animate = false
    private let bars: [CGFloat] = [0.4, 0.85, 0.55, 0.95, 0.5, 0.75, 0.45]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(bars.indices, id: \.self) { i in
                Capsule()
                    .fill(tint)
                    .frame(width: 2, height: animate ? 14 * bars[i] : 3)
                    .animation(
                        .easeInOut(duration: 0.45 + Double(i) * 0.06)
                            .repeatForever(autoreverses: true),
                        value: animate
                    )
            }
        }
        .frame(height: 14)
        .onAppear { animate = true }
    }
}

private struct AgentMenuInputHalf: View {
    @Environment(\.agentTraySkin) private var skin
    let selectedName: String
    let devicesReady: Bool
    let isSystemDefault: Bool
    let devices: [AgentMenuInputDevice]
    let isRecording: Bool
    let selectSystemDefault: () -> Void
    let selectDevice: (AgentMenuInputDevice) -> Void
    let refreshDevices: () -> Void
    let openAudioSettings: () -> Void
    let rebootAudio: () -> Void

    @State private var isHovered = false

    var body: some View {
        if isRecording {
            // Device is locked while recording — show a live level read instead.
            HStack(spacing: 8) {
                AgentMenuLiveMeter(tint: skin.rec)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            Menu {
                Button(action: selectSystemDefault) {
                    Label("System Default", systemImage: isSystemDefault ? "checkmark" : "")
                }

                if !devices.isEmpty {
                    Divider()
                }

                ForEach(devices) { device in
                    Button(action: { selectDevice(device) }) {
                        HStack {
                            Text(device.name)
                            if device.isDefault {
                                Text("(default)")
                            }
                        }
                    }
                }

                Divider()

                Button(action: refreshDevices) {
                    Label("Refresh Inputs", systemImage: "arrow.clockwise")
                }

                Button(action: openAudioSettings) {
                    Label("Audio Settings", systemImage: "slider.horizontal.3")
                }

                Button(action: rebootAudio) {
                    Label("Reboot Audio", systemImage: "powerplug")
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(skin.accent)
                        .frame(width: 15)

                    // Same size as the "Record" label; just show the first
                    // few letters — no need to fit the whole device name.
                    Text(devicesReady ? selectedName : "Loading inputs")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(devicesReady ? skin.inkDim : skin.inkSubtle)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(skin.inkSubtle)
                        .frame(width: 10)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
                .background {
                    Rectangle()
                        .fill(isHovered ? skin.hoverFill : Color.clear)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .contentShape(.rect)
            .focusable(false)
            .help(devicesReady ? "Audio input: \(selectedName)" : "Loading audio inputs")
            .onHover { hovering in
                isHovered = hovering
            }
        }
    }
}

private struct AgentMenuToolTile: View {
    @Environment(\.agentTraySkin) private var skin
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(height: 16)

                Text(title)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(skin.inkMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(isHovered ? skin.tileFillHover : skin.tileFill)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(skin.tileStroke, lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(skin.isDark ? 0.32 : 0.10), radius: 3, x: 0, y: 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(title)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

/// Machine footer rail: Open Talkie on the left, Restart + Quit on the right.
/// These sit on `footerFill` the same way the header sits on `headerFill`.
private struct AgentMenuBottomBar: View {
    @Environment(\.agentTraySkin) private var skin

    let openTalkie: () -> Void
    let restart: () -> Void
    let quit: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            AgentMenuMachineButton(
                title: "Talkie",
                systemImage: "arrow.up.forward.app",
                help: "Open the Talkie app",
                prominent: true,
                action: openTalkie
            )

            AgentMenuMachineButton(
                title: "Restart",
                systemImage: "arrow.clockwise",
                help: "Restart Talkie Agent",
                action: restart
            )

            AgentMenuMachineButton(
                title: "Quit",
                systemImage: "power",
                help: "Quit Talkie Agent",
                action: quit
            )
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background { Rectangle().fill(skin.footerFill) }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(skin.edgeStrong)
                .frame(height: 0.5)
        }
    }
}

private struct AgentMenuMachineButton: View {
    @Environment(\.agentTraySkin) private var skin

    let title: String
    let systemImage: String
    let help: String
    var prominent = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(prominent ? skin.accent : (isHovered ? skin.inkDim : skin.inkMuted))

                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isHovered || prominent ? skin.ink : skin.inkDim)
                    .lineLimit(1)
            }
            .padding(.horizontal, prominent ? 12 : 10)
            .frame(maxWidth: prominent ? .infinity : nil, alignment: .leading)
            .frame(height: 36)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(isHovered ? skin.tileFillHover : skin.tileFill)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(prominent ? skin.accent.opacity(0.35) : skin.tileStroke, lineWidth: 0.5)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
        .onHover { isHovered = $0 }
    }
}

private struct AgentMenuCompactSplitRow: View {
    @Environment(\.agentTraySkin) private var skin
    let title: String
    let value: String
    let systemImage: String
    let tint: Color
    let primaryAction: () -> Void
    let secondaryTitle: String
    let secondaryAction: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: primaryAction) {
                HStack(spacing: 7) {
                    Image(systemName: systemImage)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 16)

                    Text(title)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(skin.ink)

                    Text(value)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(skin.inkMuted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .focusable(false)

            Button(secondaryTitle, action: secondaryAction)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .buttonStyle(.plain)
                .focusable(false)
        }
        .padding(.horizontal, 7)
        .frame(height: 30)
    }
}

private struct AgentMenuStatusPill: View {
    let title: String
    let tint: Color
    let filled: Bool

    var body: some View {
        Text(title)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(filled ? Color.black.opacity(0.82) : tint)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background {
                Capsule()
                    .fill(filled ? tint : tint.opacity(0.12))
            }
            .overlay {
                Capsule()
                    .stroke(tint.opacity(filled ? 0 : 0.34), lineWidth: 0.5)
            }
    }
}

private struct AgentMenuEmptyRow: View {
    @Environment(\.agentTraySkin) private var skin
    let title: String
    var systemImage = "text.bubble"

    var body: some View {
        HStack(spacing: 8) {
            AgentMenuIconWell(systemImage: systemImage, tint: skin.inkSubtle)
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(skin.inkMuted)
            Spacer()
        }
        .padding(.horizontal, 7)
        .frame(height: 32)
    }
}

#Preview {
    AgentMenuPopoverView(
        model: AgentMenuModel(
            stateTitle: "Recording",
            stateDetail: "Listening for dictation",
            isReady: true,
            isRecording: true,
            permissionsGranted: true,
            recordingShortcut: "⌥⌘T",
            inputDeviceName: "System Default",
            inputDevicesReady: true,
            isSystemDefaultInput: true,
            inputDevices: [
                AgentMenuInputDevice(id: 1, uid: "default", name: "MacBook Pro Microphone", isDefault: true)
            ],
            captureTargetName: "Codex",
            captureTargetDetail: "Work with ChatGPT",
            captureTargetCount: 3,
            captureTargetCandidateName: "Codex",
            captureTargetLockShortcut: "⌃⌥⇧⌘P",
            captureTargetJumpShortcut: "⌃⌥⇧⌘J",
            failedQueueCount: 2,
            recentItems: [
                AgentMenuRecentItem(
                    id: UUID(),
                    preview: "Turn this recording into a tighter product note for the menu treatment.",
                    timestamp: "3m",
                    createdAt: Date().addingTimeInterval(-180),
                    text: "Turn this recording into a tighter product note for the menu treatment."
                )
            ],
            isLoadingData: false,
            isMeetingRecording: false,
            meetingTitle: "Start meeting",
            meetingDetail: "Mic + meeting-app audio"
        ),
        actions: AgentMenuActions(
            toggleRecording: {},
            captureScreenshot: {},
            captureScreenRecording: {},
            lockCaptureTarget: {},
            jumpToCaptureTarget: {},
            clearCaptureTarget: {},
            openHome: {},
            talkToAgents: {},
            openTalkie: {},
            openSettings: {},
            openHistory: {},
            openAllGrabs: {},
            openGrab: { _ in },
            openAudioSettings: {},
            openLogs: {},
            openPermissions: {},
            refreshAudioDevices: {},
            selectSystemDefaultInput: {},
            selectInputDevice: { _ in },
            rebootAudio: {},
            copyRecent: { _ in },
            restart: {},
            quit: {},
            startOrStopMeeting: {}
        )
    )
}
