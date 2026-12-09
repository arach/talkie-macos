//
//  CaptureHUDPanel.swift
//  Talkie
//
//  Top-center floating chord menu for Hyper+S / Hyper+R. Built against
//  the SchemeTokens trio (PEARL · SLATE · AMBER) so the chrome adapts to
//  the wallpaper behind the panel — the previous one-tone slab was
//  always near-black, which sank into light desktops.
//
//  Anatomy (one rounded surface, hardware feel):
//    ┌─ TOP STRIP (stripTop gradient) ─────────────────────────────┐
//    │  ● Screenshot      ● Video                  ← → Mode          │
//    ├─ GRATICULE FIELD (3 primary cells) ─────────────────────────┤
//    │   [crop]        [display]      [window]                     │
//    │    A              S              D                          │
//    │  Region        Screen         Window                        │
//    ├─ RECORDING OPTIONS (video mode only) ───────────────────────┤
//    │  Audio on/off   Mic on/off     Bubble on/off                │
//    ├─ BOTTOM STRIP (stripBottom gradient) ───────────────────────┤
//    │  Optional contextual actions: note, paste latest, tray       │
//    └─────────────────────────────────────────────────────────────┘
//

import AppKit
import SwiftUI
import TalkieKit

// MARK: - Panel

@MainActor
final class CaptureHUDPanel {

    static let panelWidth: CGFloat = 384
    static let screenshotPanelHeight: CGFloat = 156
    static let videoPanelHeight: CGFloat = 194

    private var panel: NSPanel?
    let state = CaptureBarState()
    private var palette: Palette = .amber

    var frame: NSRect? { panel?.frame }

    /// Whether an NSPanel is currently alive. The readout flow reuses one panel
    /// across every step, so callers need to know whether to open one or step
    /// the existing one forward.
    var isPresented: Bool { panel != nil }

    /// Where the HUD will land for a given cursor position + position
    /// preference. Pulled out so `WallpaperLuminanceSampler` can sample
    /// the same rect we're about to draw into, with no chance of drift.
    static func expectedFrame(
        for mouseLocation: NSPoint,
        position: CaptureHUDPosition,
        mode: CaptureBarMode = .video,
        candidateCount: Int = 0
    ) -> NSRect {
        let panelHeight = Self.panelHeight(for: mode, candidateCount: candidateCount)
        let cursorScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
        let screen: NSScreen? = {
            switch position {
            case .cursor: return cursorScreen ?? NSScreen.main ?? NSScreen.screens.first
            case .fixed:  return cursorScreen ?? NSScreen.main ?? NSScreen.screens.first
            }
        }()
        guard let screen else {
            return NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
        }
        let margin: CGFloat = 8
        let visibleFrame = screen.visibleFrame

        switch position {
        case .fixed:
            // Top-center, fixed slot. The screenshot preview lives in
            // the same lane; they're allowed to overlap. Avoidance/
            // stacking was tried (offset, push-below) and dropped —
            // visual clutter wasn't worth the layout complexity.
            let x = clamp(
                visibleFrame.midX - panelWidth / 2,
                min: visibleFrame.minX + margin,
                max: visibleFrame.maxX - panelWidth - margin
            )
            let y = visibleFrame.maxY - panelHeight - 8
            return NSRect(x: x, y: y, width: panelWidth, height: panelHeight)

        case .cursor:
            // Anchor centered on the cursor's X. Y: prefer below the cursor;
            // flip above if the cursor is near the bottom of the screen.
            // Clamp both axes inside visibleFrame.
            let gap: CGFloat = 24
            let x = clamp(
                mouseLocation.x - panelWidth / 2,
                min: visibleFrame.minX + margin,
                max: visibleFrame.maxX - panelWidth - margin
            )
            // In macOS coords (Y grows up), "below the cursor" means a smaller Y.
            let below = mouseLocation.y - gap - panelHeight
            let above = mouseLocation.y + gap
            let preferBelow = mouseLocation.y > visibleFrame.midY
            var y = preferBelow ? below : above
            if y < visibleFrame.minY + margin {
                y = above
            }
            if y + panelHeight > visibleFrame.maxY - margin {
                y = below
            }
            y = clamp(
                y,
                min: visibleFrame.minY + margin,
                max: visibleFrame.maxY - panelHeight - margin
            )
            return NSRect(x: x, y: y, width: panelWidth, height: panelHeight)
        }
    }

    /// Readout rows are data-driven, so its height depends on how many
    /// sources are on offer. Callers in the screenshot/video path can ignore
    /// `candidateCount` entirely.
    static let readoutRowHeight: CGFloat = 46
    static let readoutChromeHeight: CGFloat = 26 + 30

    /// Height of the confirm page: preview block + the mode/voice strip.
    static let readoutPreviewHeight: CGFloat = 92
    static let readoutOptionsHeight: CGFloat = 62
    static let readoutResolvingHeight: CGFloat = 74
    /// Transport row on the speaking page.
    static let readoutTransportHeight: CGFloat = 52
    /// Source-text block on the speaking page, when the setting is on.
    static let readoutSourceTextHeight: CGFloat = 88

    static func panelHeight(
        for mode: CaptureBarMode,
        candidateCount: Int = 0,
        readoutStage: CaptureBarState.ReadoutStage = .sources,
        showsSourceText: Bool = false
    ) -> CGFloat {
        switch mode {
        case .video: videoPanelHeight
        case .screenshot: screenshotPanelHeight
        case .read:
            switch readoutStage {
            case .sources:
                readoutChromeHeight + CGFloat(max(candidateCount, 1)) * readoutRowHeight + 10
            case .resolving, .preparing, .failed:
                readoutChromeHeight + readoutResolvingHeight
            case .confirm:
                readoutChromeHeight + readoutPreviewHeight + readoutOptionsHeight
            case .speaking:
                readoutChromeHeight + readoutTransportHeight + readoutOptionsHeight
                    + (showsSourceText ? readoutSourceTextHeight : 0)
            }
        }
    }

    private static func clamp(_ v: CGFloat, min lo: CGFloat, max hi: CGFloat) -> CGFloat {
        Swift.max(lo, Swift.min(v, hi))
    }

    func show(
        mode: CaptureBarMode,
        showCameraOption: Bool,
        showTrayOption: Bool,
        showSelectionOption: Bool,
        showMarkupOption: Bool,
        trayCount: Int,
        palette: Palette,
        readoutCandidates: [ReadoutCandidate] = [],
        selectedReadoutIndex: Int = 0
    ) {
        dismiss()

        state.mode = mode
        state.readoutCandidates = readoutCandidates
        state.selectedReadoutIndex = selectedReadoutIndex
        state.showCameraOption = showCameraOption
        state.showTrayOption = showTrayOption
        state.showSelectionOption = showSelectionOption
        state.showMarkupOption = showMarkupOption
        if showMarkupOption {
            state.reloadMarkupDestination()
        }
        state.reloadScreenRecordingQuality()
        state.trayCount = trayCount
        state.onModeChanged = nil
        self.palette = palette

        let hostingView = NSHostingView(rootView: CaptureHUDView(state: state, palette: palette))
        hostingView.wantsLayer = true
        hostingView.layer?.isOpaque = false
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        let origin = Self.expectedFrame(
            for: NSEvent.mouseLocation,
            position: Self.position(for: mode),
            mode: mode,
            candidateCount: readoutCandidates.count
        )

        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: origin.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.contentView = hostingView
        p.isFloatingPanel = true
        p.level = .screenSaver + 1
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovableByWindowBackground = false
        p.sharingType = .readOnly  // show the HUD in recordings and demos
        p.hidesOnDeactivate = false
        p.canHide = false

        p.setFrameOrigin(origin.origin)

        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 1
        }

        self.panel = p
        state.onModeChanged = { [weak self] mode in
            self?.resize(for: mode)
        }
    }

    /// Order the panel out without tearing it down, so a source that puts up its
    /// own full-screen UI (region OCR) is not covered by a HUD sitting at
    /// `.screenSaver + 1`, and the same panel can come back for the next step.
    func setPanelHidden(_ hidden: Bool) {
        guard let panel else { return }
        if hidden {
            panel.orderOut(nil)
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    func dismiss() {
        state.onAction = nil
        state.onStart = nil
        state.onCancel = nil
        state.onModeChanged = nil

        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            p.animator().alphaValue = 0
        }, completionHandler: {
            p.orderOut(nil)
            p.contentView = nil
        })
    }

    func updatePalette(_ palette: Palette) {
        guard let p = panel, palette != self.palette else { return }
        self.palette = palette

        let hostingView = NSHostingView(rootView: CaptureHUDView(state: state, palette: palette))
        hostingView.wantsLayer = true
        hostingView.layer?.isOpaque = false
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        p.contentView = hostingView
    }

    func toggleMode() {
        switch state.mode {
        case .screenshot: state.mode = .video
        case .video: state.mode = .screenshot
        case .read: break  // readout has no sibling mode to toggle into
        }
    }

    /// Move the readout HUD to another step, growing or shrinking the panel to fit.
    /// The panel is reused rather than replaced so the surface reads as one thing
    /// stepping forward instead of two windows swapping.
    func setReadoutStage(
        _ stage: CaptureBarState.ReadoutStage,
        sourceLabel: String? = nil,
        preview: String? = nil,
        length: Int? = nil
    ) {
        if let sourceLabel { state.readoutSourceLabel = sourceLabel }
        if let preview { state.readoutResolvedPreview = preview }
        if let length { state.readoutResolvedLength = length }
        state.readoutStage = stage
        resize(for: state.mode)
    }

    /// Re-fit the panel to whatever the state now says it should be. For callers
    /// that changed something other than the stage — turning the source-text
    /// block on, say — and need the frame to follow.
    func refreshLayout() {
        resize(for: state.mode)
    }

    private func resize(for mode: CaptureBarMode) {
        guard let panel else { return }
        let height = Self.panelHeight(
            for: mode,
            candidateCount: state.readoutCandidates.count,
            readoutStage: state.readoutStage,
            showsSourceText: state.readoutShowsSourceText
        )
        guard abs(panel.frame.height - height) > 0.5 else { return }

        var frame = panel.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height

        if let screen = NSScreen.screens.first(where: { NSIntersectsRect($0.frame, panel.frame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first {
            let margin: CGFloat = 8
            let visible = screen.visibleFrame
            if frame.minY < visible.minY + margin {
                frame.origin.y = visible.minY + margin
            }
            if frame.maxY > visible.maxY - margin {
                frame.origin.y = visible.maxY - margin - height
            }
        }

        panel.setFrame(frame, display: true, animate: true)
    }

    private static var captureHUDPosition: CaptureHUDPosition {
        guard let raw = UserDefaults.standard.string(forKey: "captureHUDPosition"),
              let position = CaptureHUDPosition(rawValue: raw) else {
            return .fixed
        }
        return position
    }

    /// Readout defaults to the cursor rather than the fixed top-center slot.
    /// The capture chord is a deliberate "I am going to capture something"
    /// gesture, so a consistent location helps; readout appears in response
    /// to a failure, where the user's attention is already on the text they
    /// were trying to read.
    static func position(for mode: CaptureBarMode) -> CaptureHUDPosition {
        guard mode == .read else { return captureHUDPosition }
        guard let raw = UserDefaults.standard.string(forKey: "readoutHUDPosition"),
              let position = CaptureHUDPosition(rawValue: raw) else {
            return .cursor
        }
        return position
    }
}

// MARK: - HUD SwiftUI View

private struct CaptureHUDView: View {
    @Bindable var state: CaptureBarState
    let palette: Palette

    @State private var appeared = false
    @State private var hoveredKey: String?
    @State private var pulseOn = false

    private var tokens: SchemeTokens { palette.tokens }
    private var isVideo: Bool { state.mode == .video }
    private var isRead: Bool { state.mode == .read }

    /// Accent color: cobalt trace for readout, scheme-warm for screenshot,
    /// scheme-red for video.
    private var accent: Color {
        if isRead { return DarkPanel.trace }
        return isVideo ? Color.captureHex(tokens.recHex) : Color.captureHex(tokens.accentHex)
    }

    // MARK: - Surface tokens
    //
    // The capture chord adapts to the wallpaper behind it — that is the point of
    // `SchemeTokens`, and a capture HUD is about the desktop. Readout is not: it
    // is Talkie speaking, so it runs on `DarkPanel`, the app's own deep-navy
    // instrument bay with a cobalt trace. That also puts it under the live theme
    // overlay, so retinting the app retints this panel with it.

    private var hudBg: Color {
        isRead ? DarkPanel.bg : Color.captureHex(tokens.bgHex)
    }
    private var hudInk: Color {
        isRead ? DarkPanel.ink : Color.captureHex(tokens.inkHex)
    }
    private var hudInkFaint: Color {
        isRead ? DarkPanel.inkFaint : Color.captureHex(tokens.inkFaintHex)
    }
    private var hudInkSubtle: Color {
        isRead ? DarkPanel.inkSubtle : Color.captureHex(tokens.inkSubtleHex)
    }
    private var hudEdge: Color {
        isRead ? DarkPanel.Edge.normal : tokens.edge.color
    }
    private var hudEdgeStrong: Color {
        isRead ? DarkPanel.Edge.strong : tokens.edgeStrong.color
    }
    private var hudAccentGlow: Color {
        isRead ? DarkPanel.traceGlow : tokens.accentGlow.color
    }
    @ViewBuilder private var hudStripTop: some View {
        if isRead { DarkPanel.stripTop } else { gradient(from: tokens.stripTop) }
    }
    @ViewBuilder private var hudStripBottom: some View {
        if isRead { DarkPanel.stripBottom } else { gradient(from: tokens.stripBottom) }
    }

    var body: some View {
        VStack(spacing: 0) {
            topStrip
            if isRead {
                switch state.readoutStage {
                case .sources:
                    readoutRows
                case .resolving, .preparing:
                    readoutResolvingBlock
                case .confirm:
                    readoutPreviewBlock
                    readoutOptionsStrip
                case .speaking:
                    if state.readoutShowsSourceText {
                        readoutSourceTextBlock
                    }
                    readoutTransportStrip
                    readoutOptionsStrip
                case .failed:
                    readoutFailureBlock
                }
            } else {
                primaryCells
            }
            if isVideo {
                recordingOptionsStrip
            }
            bottomStrip
        }
        .frame(
            width: CaptureHUDPanel.panelWidth,
            height: CaptureHUDPanel.panelHeight(
                for: state.mode,
                candidateCount: state.readoutCandidates.count,
                readoutStage: state.readoutStage,
                showsSourceText: state.readoutShowsSourceText
            )
        )
        .background(hudBg)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(hudEdgeStrong, lineWidth: 0.5)
        )
        .scaleEffect(appeared ? 1 : 0.94)
        .opacity(appeared ? 1 : 0)
        .animation(.easeInOut(duration: 0.18), value: state.mode)
        .animation(.spring(response: 0.22, dampingFraction: 0.78), value: hoveredKey)
        .onAppear {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) { appeared = true }
            pulseOn = true
        }
    }

    // MARK: - Top strip

    /// Top strip now hosts BOTH mode tabs (Screenshot · Video) side by
    /// side. Each is clickable and toggles `state.mode`. The active tab
    /// carries the accent dot + lit text + tinted background; the
    /// inactive tab is a hollow dot + faint text. Replaces the older
    /// single-mode badge so the user can see — and switch — what mode
    /// the HUD is in at a glance.
    private var topStrip: some View {
        HStack(spacing: 4) {
            if isRead {
                readoutBadge
                Spacer(minLength: 8)
                readoutDismissHint
            } else {
                modeTab(kind: .screenshot)
                modeTab(kind: .video)

                Spacer(minLength: 8)

                modeSwitchHint
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background { hudStripTop }
        .overlay(
            Rectangle()
                .fill(hudEdge)
                .frame(height: 0.5)
                .frame(maxHeight: .infinity, alignment: .bottom)
        )
    }

    private func modeTab(kind: CaptureBarMode) -> some View {
        let isActive = state.mode == kind
        let isVideoTab = kind == .video
        let tabAccent: Color = isVideoTab
            ? Color.captureHex(tokens.recHex)
            : Color.captureHex(tokens.accentHex)
        let tabAccentGlow: Color = isVideoTab
            ? tokens.recGlow.color
            : hudAccentGlow
        let label = isVideoTab ? "Video" : "Screenshot"

        return Button {
            // Set mode directly rather than toggling — clicking a tab
            // should land you on it, not flip away if you double-tap.
            state.mode = kind
            state.onAction?(nil)
        } label: {
            HStack(spacing: 5) {
                if isActive {
                    Circle()
                        .fill(tabAccent)
                        .frame(width: 6, height: 6)
                        .shadow(color: tabAccentGlow, radius: 3)
                        .opacity(isVideoTab && pulseOn ? 0.35 : 1)
                        .animation(
                            isVideoTab
                                ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true)
                                : .default,
                            value: pulseOn
                        )
                } else {
                    Circle()
                        .stroke(hudInkFaint, lineWidth: 0.5)
                        .frame(width: 6, height: 6)
                }

                Text(label)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(isActive ? tabAccent : hudInkFaint)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isActive ? tabAccent.opacity(0.14) : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        isActive ? tabAccent.opacity(0.45) : .clear,
                        lineWidth: 0.5
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isVideoTab ? "Video mode (Right Arrow)" : "Screenshot mode (Left Arrow)")
    }

    private var modeSwitchHint: some View {
        HStack(spacing: 4) {
            smallKeyCap("←")
            smallKeyCap("→")
            Text("Mode")
                .font(.system(size: 8, weight: .semibold))
                .foregroundColor(hudInkFaint)
        }
        .help("Left and Right Arrow switch between Screenshot and Video")
    }

    // MARK: - Readout mode

    /// Readout replaces the mode tabs with a static badge. There is no
    /// sibling mode to switch to, so offering ← → would be a dead control.
    private var readoutBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(accent)
                .frame(width: 6, height: 6)
                .shadow(color: hudAccentGlow, radius: 3)
            Text(state.readoutStage == .sources || state.readoutSourceLabel.isEmpty
                 ? "Readout"
                 : "Readout · \(state.readoutSourceLabel)")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(accent)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(accent.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(accent.opacity(0.45), lineWidth: 0.5)
        )
    }

    /// The picker steps own the keyboard, so they can promise `esc`. Once the
    /// readout is running there is no tap (see `ReadoutHUD`), so the same corner
    /// becomes a button that says what it does.
    private var readoutDismissHint: some View {
        Group {
            if state.readoutStage == .speaking || state.readoutStage == .preparing {
                Button(action: { state.onReadoutStop?() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark")
                            .font(.system(size: 7, weight: .bold))
                        Text("Stop")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundColor(hudInkFaint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.white.opacity(hoveredKey == "readout-stop" ? 0.10 : 0.05))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    hoveredKey = inside ? "readout-stop" : (hoveredKey == "readout-stop" ? nil : hoveredKey)
                }
                .help("Stop reading")
            } else {
                HStack(spacing: 4) {
                    smallKeyCap("esc")
                    Text("Cancel")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundColor(hudInkFaint)
                }
            }
        }
    }

    /// What the pulsing block says. `.resolving` narrates the source step,
    /// `.preparing` narrates whatever the pipeline is doing to the text.
    private var resolvingStatus: String {
        if state.readoutStage == .preparing {
            return state.readoutStatusText.isEmpty ? "Working…" : "\(state.readoutStatusText)…"
        }
        return state.readoutSourceLabel == "REGION" ? "Drag around the text…" : "Reading source…"
    }

    /// Step 2 while the source is being resolved — the region picker is up, or
    /// Vision is running. Same block shape as the preview it becomes, so the panel
    /// does not jump when the text lands.
    private var readoutResolvingBlock: some View {
        HStack(spacing: 9) {
            Circle()
                .fill(accent)
                .frame(width: 6, height: 6)
                .shadow(color: hudAccentGlow, radius: 3)
                .opacity(pulseOn ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulseOn)

            Text(resolvingStatus)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(hudInk)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: CaptureHUDPanel.readoutResolvingHeight)
        .background(hudBg.opacity(0.58))
    }

    /// Resolution produced nothing usable. Says which step failed instead of
    /// vanishing, which is what a silent `resume(nil)` used to look like.
    private var readoutFailureBlock: some View {
        HStack(spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundColor(hudInkFaint)

            Text(state.readoutFailureMessage)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(hudInk)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: CaptureHUDPanel.readoutResolvingHeight)
        .background(hudBg.opacity(0.58))
    }

    /// Step 3 — what was actually resolved. An excerpt, not an editor: this panel
    /// cannot take key focus (see the CGEvent tap in `ReadoutHUDPicker`), so it
    /// shows you what it got and lets you steer how it is read.
    private var readoutPreviewBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(state.readoutResolvedPreview)
                .font(.system(size: 11))
                .foregroundColor(hudInk)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)

            Text("\(state.readoutResolvedLength) chars")
                .font(.system(size: 8, weight: .semibold))
                .foregroundColor(hudInkFaint)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: CaptureHUDPanel.readoutPreviewHeight)
        .background(hudBg.opacity(0.58))
    }

    /// Mode and voice. Both default to Auto — the rules already made a good
    /// choice, so these are overrides rather than questions.
    private var readoutOptionsStrip: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                optionLabel("Mode")
                ForEach(ReadoutModeChoice.allCases, id: \.self) { choice in
                    readoutModeTab(choice)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                optionLabel("Voice")
                chipButton(
                    label: state.readoutVoiceId.map(ReadoutVoiceLabel.shortName) ?? "Auto",
                    action: { state.onReadoutCycleVoice?() }
                )

                Spacer(minLength: 0)

                // Rate belongs to playback, so it only appears once there is
                // playback to speed up.
                if state.readoutStage == .speaking {
                    optionLabel("Rate")
                    chipButton(label: rateLabel, action: { state.onReadoutCycleRate?() })
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .frame(height: CaptureHUDPanel.readoutOptionsHeight)
        .background(hudBg.opacity(0.58))
    }

    private func optionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 8, weight: .semibold))
            .foregroundColor(hudInkFaint)
            .frame(width: 38, alignment: .leading)
    }

    /// Speed, in the compact form the transport uses: 1×, 1.25×, 1.5×, 2×.
    private var rateLabel: String {
        let rate = state.readoutRate
        if rate == rate.rounded() { return "\(Int(rate))×" }
        return String(format: "%g×", rate)
    }

    /// A tap-to-cycle pill. Same shape as the mode tabs so the option strip
    /// reads as one row of controls rather than a mix of idioms.
    private func chipButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(hudInk)
                Text("▸")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(hudInkFaint)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// What is being read, kept on screen while it is read. Off by default is
    /// wrong here — the point of showing it is that you can follow along — but it
    /// is a setting because it is also the thing most likely to be over a shoulder.
    private var readoutSourceTextBlock: some View {
        ScrollView(.vertical, showsIndicators: false) {
            Text(state.readoutSourceText)
                .font(.system(size: 11))
                .foregroundColor(hudInk.opacity(0.86))
                .lineSpacing(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: CaptureHUDPanel.readoutSourceTextHeight)
        .background(hudBg.opacity(0.58))
    }

    /// Transport for the take that is playing. Skip is disabled rather than
    /// hidden when the player cannot seek, so the row does not reflow mid-readout.
    private var readoutTransportStrip: some View {
        HStack(spacing: 14) {
            Spacer(minLength: 0)

            transportButton("gobackward.15", size: 15, enabled: state.readoutCanSeek) {
                state.onReadoutSkip?(-15)
            }

            transportButton(
                state.readoutIsPlaying ? "pause.fill" : "play.fill",
                size: 17,
                enabled: true,
                accented: true
            ) {
                state.onReadoutTogglePlayPause?()
            }

            transportButton("goforward.15", size: 15, enabled: state.readoutCanSeek) {
                state.onReadoutSkip?(15)
            }

            Spacer(minLength: 0)
        }
        .overlay(alignment: .trailing) {
            Button(action: { state.onReadoutStop?() }) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11))
                    .foregroundColor(hudInkFaint)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 12)
            .help("Stop reading")
        }
        .frame(maxWidth: .infinity)
        .frame(height: CaptureHUDPanel.readoutTransportHeight)
        .background(hudBg.opacity(0.58))
    }

    private func transportButton(
        _ systemName: String,
        size: CGFloat,
        enabled: Bool,
        accented: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .medium))
                .foregroundColor(
                    accented ? accent : hudInk
                )
                .opacity(enabled ? 1 : 0.3)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func readoutModeTab(_ choice: ReadoutModeChoice) -> some View {
        let isActive = state.readoutModeChoice == choice
        return Button(action: {
            if let handler = state.onReadoutSelectMode {
                handler(choice)
            } else {
                state.readoutModeChoice = choice
            }
        }) {
            Text(choice.label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(isActive ? accent : hudInkFaint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isActive ? accent.opacity(0.14) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(isActive ? accent.opacity(0.45) : .clear, lineWidth: 0.5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Rows render straight off `state.readoutCandidates`. A new readout
    /// source in a later phase shows up here with no view changes.
    private var readoutRows: some View {
        VStack(spacing: 3) {
            ForEach(Array(state.readoutCandidates.enumerated()), id: \.element.id) { index, candidate in
                readoutRow(candidate: candidate, index: index)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(hudBg.opacity(0.58))
    }

    private func readoutRow(candidate: ReadoutCandidate, index: Int) -> some View {
        let key = String(candidate.chordKey).uppercased()
        let isArmed = index == state.selectedReadoutIndex
        let isHovered = hoveredKey == key
        let titleColor: Color = (isArmed || isHovered)
            ? accent
            : hudInk

        return Button(action: { state.onReadoutPick?(candidate) }) {
            HStack(spacing: 9) {
                keyChip(key, isActive: isArmed)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(candidate.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(titleColor)
                        Spacer(minLength: 4)
                        // The age line only earns the title row when there is
                        // a preview under it; otherwise it becomes the
                        // subtitle so short rows aren't lopsided.
                        if candidate.preview != nil, let detail = candidate.detail {
                            Text(detail)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundColor(hudInkFaint)
                                .lineLimit(1)
                        }
                    }
                    if let secondary = candidate.preview ?? candidate.detail {
                        Text(secondary)
                            .font(.system(size: 9.5))
                            .foregroundColor(hudInkFaint)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isArmed ? accent.opacity(0.14) : (isHovered ? Color.white.opacity(0.05) : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isArmed ? accent.opacity(0.45) : .clear, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredKey = hovering ? key : (hoveredKey == key ? nil : hoveredKey)
        }
    }

    // MARK: - Primary cells

    private var primaryCells: some View {
        HStack(spacing: 8) {
            primaryCell(key: "A", icon: .crop,    label: "Region")
            primaryCell(key: "S", icon: .display, label: "Screen")
            primaryCell(key: "D", icon: .window,  label: "Window", hint: "⌥ stage")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(hudBg.opacity(0.58))
    }

    private func primaryCell(key: String, icon: HUDIcon, label: String, hint: String? = nil) -> some View {
        let isHovered = hoveredKey == key
        let isActive = captureMode(forKey: key) == state.selectedCaptureMode
        // Active beats hover for icon color; hover still adds the
        // glass-lift treatment so the user feels "I can switch here too".
        let iconColor: Color = (isActive || isHovered) ? accent : hudInk

        return Button(action: { tapAction(key: key) }) {
            VStack(spacing: 6) {
                icon.view(color: iconColor, size: 18)
                keyChip(key, isActive: isActive)
                Text(label)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(isActive ? accent : hudInkFaint)
                if let hint {
                    Text(hint)
                        .font(.system(size: 8, weight: .medium))
                        .foregroundColor(hudInkFaint.opacity(0.75))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isActive
                            ? accent.opacity(0.14)
                            : (isHovered ? tokens.detailsBg.color : hudBg.opacity(0.5))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isActive
                            ? accent.opacity(0.55)
                            : (isHovered ? hudEdgeStrong : hudEdge),
                        lineWidth: 0.5
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredKey = inside ? key : (hoveredKey == key ? nil : hoveredKey)
            inside ? NSCursor.pointingHand.set() : NSCursor.arrow.set()
        }
    }

    /// Maps the cell key letter back to its `CaptureMode` so the
    /// primaryCell rendering can compare against `state.selectedCaptureMode`.
    private func captureMode(forKey key: String) -> CaptureMode? {
        switch key {
        case "A": return .region
        case "S": return .fullscreen
        case "D": return .window
        default:  return nil
        }
    }

    private func keyChip(_ key: String, isActive: Bool = false) -> some View {
        Text(key)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(isActive ? accent : hudInk)
            .frame(minWidth: 18, minHeight: 16)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isActive ? accent.opacity(0.22) : tokens.detailsBg.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        isActive ? accent.opacity(0.7) : hudEdgeStrong,
                        lineWidth: 0.5
                    )
            )
    }

    // MARK: - Recording options

    private var recordingOptionsStrip: some View {
        HStack(spacing: 6) {
            recordingQualityFlip
            recordingOptionToggle(
                title: "Audio",
                systemImage: "speaker.wave.2",
                isOn: $state.screenRecordingIncludesSystemAudio
            )
            recordingOptionToggle(
                title: "Mic",
                systemImage: "mic",
                isOn: $state.screenRecordingIncludesMicrophone
            )
            recordingOptionToggle(
                title: "Bubble",
                systemImage: "video.circle",
                isOn: $state.screenRecordingShowsCameraBubble
            )
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
        .background(tokens.detailsBg.color.opacity(0.46))
    }

    private var recordingQualityFlip: some View {
        let id = "recording_quality"
        let isHovered = hoveredKey == id
        let isPublish = state.usesPublishRecordingQuality
        let qualityAccent = isPublish ? accent : Color.captureHex(tokens.accentHex)

        return Button {
            state.usesPublishRecordingQuality.toggle()
            state.onAction?(nil)
        } label: {
            HStack(spacing: 4) {
                Text(isPublish ? "Publish" : "Agent")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(hudInk)
                    .lineLimit(1)

                Spacer(minLength: 0)

                Text(isPublish ? "60" : "12")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(qualityAccent)

                Text("FPS")
                    .font(.system(size: 7, weight: .bold, design: .monospaced))
                    .foregroundColor(hudInkFaint)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isPublish
                            ? qualityAccent.opacity(0.12)
                            : (isHovered ? tokens.detailsBg.color : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isPublish
                            ? qualityAccent.opacity(0.5)
                            : (isHovered ? hudEdgeStrong : hudEdge),
                        lineWidth: 0.5
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(minWidth: 88, maxWidth: .infinity)
        .help(
            isPublish
                ? "Publish recording at 60 fps. Click for compact Agent context."
                : "Agent context at 12 fps. Click for Publish recording at 60 fps."
        )
        .onHover { inside in
            hoveredKey = inside ? id : (hoveredKey == id ? nil : hoveredKey)
            inside ? NSCursor.pointingHand.set() : NSCursor.arrow.set()
        }
    }

    private func recordingOptionToggle(
        title: String,
        systemImage: String,
        isOn: Binding<Bool>
    ) -> some View {
        let id = "recording_\(title)"
        let isHovered = hoveredKey == id
        let enabled = isOn.wrappedValue

        return Button {
            isOn.wrappedValue.toggle()
            state.onAction?(nil)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(enabled ? accent : hudInkFaint)
                    .frame(width: 12)

                Text(title)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(hudInk)
                    .lineLimit(1)

                Spacer(minLength: 0)

                Text(enabled ? "On" : "Off")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(enabled ? accent : hudInkFaint)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(enabled ? accent.opacity(0.16) : tokens.detailsBg.color)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                enabled ? accent.opacity(0.55) : hudEdgeStrong,
                                lineWidth: 0.5
                            )
                    )
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        enabled
                            ? accent.opacity(0.10)
                            : (isHovered ? tokens.detailsBg.color : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        enabled
                            ? accent.opacity(0.45)
                            : (isHovered ? hudEdgeStrong : hudEdge),
                        lineWidth: 0.5
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .help("\(title) \(enabled ? "on" : "off") for screen recording")
        .onHover { inside in
            hoveredKey = inside ? id : (hoveredKey == id ? nil : hoveredKey)
            inside ? NSCursor.pointingHand.set() : NSCursor.arrow.set()
        }
    }

    // MARK: - Bottom strip (extras)

    private var bottomStrip: some View {
        HStack(spacing: 4) {
            if state.showMarkupOption && !isVideo {
                extraCell(
                    key: "M",
                    label: "Markup",
                    systemImage: "pencil.tip.crop.circle",
                    tone: .accent,
                    isActive: state.markupDestinationEnabled
                ) {
                    state.markupDestinationEnabled.toggle()
                    state.onAction?(nil)
                }
                .help("Open the capture directly in Agent quick markup after A, S, D, or Return")
            }
            if state.showCameraOption {
                extraCell(key: "C", label: "Camera", systemImage: "video.fill", tone: .accent) {
                    state.onAction?(.toggleCamera)
                }
            }
            if state.showSelectionOption {
                extraCell(key: "N", label: "Selection Note", systemImage: "note.text", tone: .ink) {
                    state.onAction?(.saveSelection)
                }
            }
            if state.showTrayOption {
                extraCell(key: "V", label: "Paste Last", systemImage: "clipboard", tone: .ink) {
                    state.onAction?(.pasteLastTray)
                }
                extraCell(
                    key: "T",
                    label: "Tray",
                    systemImage: "tray.full",
                    badge: trayBadge,
                    tone: .ink
                ) {
                    state.onAction?(.viewTray)
                }
            }
            if isRead, state.readoutStage == .confirm {
                readoutConfirmLegend
            } else if isRead, state.readoutStage == .speaking {
                readoutSpeakingLegend
            } else if !hasContextualActions {
                keyboardLegend
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background { hudStripBottom }
        .overlay(
            Rectangle()
                .fill(hudEdge)
                .frame(height: 0.5)
                .frame(maxHeight: .infinity, alignment: .top)
        )
    }

    private enum ExtraTone { case ink, accent }

    private var hasContextualActions: Bool {
        state.showCameraOption || state.showSelectionOption || state.showTrayOption
    }

    private var trayBadge: String {
        state.trayCount > 99 ? "99+" : "\(state.trayCount)"
    }

    /// Confirm-step legend. Mirrors the keys the CGEvent tap actually consumes.
    /// The commit sits at the trailing edge, where the primary action of a
    /// confirmation belongs — the modifiers that qualify it read first.
    private var readoutConfirmLegend: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                smallKeyCap("←→")
                Text("Mode")
            }

            HStack(spacing: 4) {
                smallKeyCap("V")
                Text("Voice")
            }

            Spacer(minLength: 12)

            Button(action: { state.onReadoutConfirm?() }) {
                HStack(spacing: 4) {
                    Text("Read it")
                    smallKeyCap("↵", color: accent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in
                hoveredKey = inside ? "readout-commit" : (hoveredKey == "readout-commit" ? nil : hoveredKey)
            }
        }
        .font(.system(size: 8, weight: .semibold))
        .foregroundColor(hudInkFaint)
        .frame(maxWidth: .infinity)
    }

    /// Playback legend. There is no key tap during playback — every control on
    /// this step is a click target — so this reports rather than instructs.
    private var readoutSpeakingLegend: some View {
        HStack(spacing: 8) {
            Text(state.readoutIsPlaying ? "Reading" : (state.readoutIsPaused ? "Paused" : "Ready"))
            if state.readoutResolvedLength > 0 {
                Text("·")
                Text("\(state.readoutResolvedLength) chars")
            }
            Spacer(minLength: 12)
            Text(state.readoutSourceLabel.isEmpty ? "" : state.readoutSourceLabel)
        }
        .font(.system(size: 8, weight: .semibold))
        .foregroundColor(hudInkFaint)
        .frame(maxWidth: .infinity)
    }

    private var keyboardLegend: some View {
        HStack(spacing: 8) {
            Button(action: cancelChord) {
                HStack(spacing: 4) {
                    smallKeyCap("Esc")
                    Text("Cancel")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cancel capture")
            .accessibilityLabel("Cancel capture")
            .onHover { inside in
                hoveredKey = inside ? "legend-cancel" : (hoveredKey == "legend-cancel" ? nil : hoveredKey)
                inside ? NSCursor.pointingHand.set() : NSCursor.arrow.set()
            }

            Spacer(minLength: 12)

            Button(action: commitStart) {
                HStack(spacing: 4) {
                    smallKeyCap("↵", color: accent)
                    Text("Start")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isVideo ? "Start screen recording" : "Capture selected mode")
            .accessibilityLabel(isVideo ? "Start screen recording" : "Capture selected mode")
            .onHover { inside in
                hoveredKey = inside ? "legend-start" : (hoveredKey == "legend-start" ? nil : hoveredKey)
                inside ? NSCursor.pointingHand.set() : NSCursor.arrow.set()
            }
        }
        .font(.system(size: 9, weight: .medium))
        .foregroundColor(hudInkFaint)
        .frame(maxWidth: .infinity)
    }

    private func extraCell(
        key: String,
        label: String,
        systemImage: String,
        badge: String? = nil,
        tone: ExtraTone,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let id = "extra_\(key)"
        let isHovered = hoveredKey == id
        let keyColor: Color = tone == .accent ? accent : hudInk
        let foregroundColor: Color = isActive ? accent : hudInkFaint
        let fillColor: Color = isActive
            ? accent.opacity(0.14)
            : (isHovered ? tokens.detailsBg.color : Color.clear)
        let strokeColor: Color = isActive
            ? accent.opacity(0.52)
            : (isHovered ? hudEdgeStrong : Color.clear)

        return Button(action: action) {
            HStack(spacing: 4) {
                smallKeyCap(key, color: keyColor)

                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(keyColor.opacity(0.9))

                Text(label)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundColor(foregroundColor)
                    .lineLimit(1)

                if let badge {
                    Text(badge)
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundColor(hudInkFaint)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tokens.detailsBg.color)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(hudEdge, lineWidth: 0.5)
                        )
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(fillColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(strokeColor, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredKey = inside ? id : (hoveredKey == id ? nil : hoveredKey)
            inside ? NSCursor.pointingHand.set() : NSCursor.arrow.set()
        }
    }

    private func smallKeyCap(_ key: String, color: Color? = nil) -> some View {
        Text(key)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundColor(color ?? hudInk)
            .frame(minWidth: key.count > 1 ? 24 : 14, minHeight: 14)
            .padding(.horizontal, key.count > 1 ? 3 : 0)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(tokens.detailsBg.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(hudEdgeStrong, lineWidth: 0.5)
            )
    }

    // MARK: - Helpers

    private func gradient(from stops: [GradientStop]) -> LinearGradient {
        LinearGradient(
            stops: stops.map { Gradient.Stop(color: Color.captureHex($0.hex), location: $0.location) },
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func tapAction(key: String) {
        let mode: CaptureMode
        switch key {
        case "A": mode = .region
        case "S": mode = .fullscreen
        case "D": mode = .window
        default: return
        }
        if isVideo {
            state.onAction?(.screenRecord(mode))
        } else if mode == .window, NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.option] {
            // ⌥-click on Window stages it, matching ⌥D.
            state.onAction?(state.markupDestinationEnabled ? .screenshotMarkupStagedWindow : .screenshotStagedWindow)
        } else {
            state.onAction?(state.markupDestinationEnabled ? .screenshotMarkup(mode) : .screenshot(mode))
        }
    }

    private func commitStart() {
        state.onStart?()
    }

    private func cancelChord() {
        state.onCancel?()
    }
}

// MARK: - Icons

private enum HUDIcon {
    case crop, display, window

    @ViewBuilder
    func view(color: Color, size: CGFloat) -> some View {
        switch self {
        case .crop:    CropIcon(color: color).frame(width: size, height: size)
        case .display: DisplayIcon(color: color).frame(width: size, height: size)
        case .window:  WindowIcon(color: color).frame(width: size, height: size)
        }
    }
}

private struct CropIcon: View {
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            // Outer L (top-left → bottom-right)
            let s = size.width
            let stroke = GraphicsContext.Shading.color(color)
            let strokeFaint = GraphicsContext.Shading.color(color.opacity(0.5))

            var p1 = Path()
            p1.move(to: CGPoint(x: s * 0.28, y: 0.08 * s))
            p1.addLine(to: CGPoint(x: s * 0.28, y: s * 0.72))
            p1.addLine(to: CGPoint(x: s * 0.92, y: s * 0.72))
            ctx.stroke(p1, with: stroke, lineWidth: 1.2)

            var p2 = Path()
            p2.move(to: CGPoint(x: s * 0.08, y: s * 0.28))
            p2.addLine(to: CGPoint(x: s * 0.72, y: s * 0.28))
            p2.addLine(to: CGPoint(x: s * 0.72, y: s * 0.92))
            ctx.stroke(p2, with: strokeFaint, lineWidth: 1.2)
        }
    }
}

private struct DisplayIcon: View {
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            let s = size.width
            let stroke = GraphicsContext.Shading.color(color)
            let rect = CGRect(x: 0.08 * s, y: 0.16 * s, width: 0.84 * s, height: 0.56 * s)
            let body = Path(roundedRect: rect, cornerRadius: 1.4)
            ctx.stroke(body, with: stroke, lineWidth: 1.2)

            var stand = Path()
            stand.move(to: CGPoint(x: 0.5 * s, y: 0.72 * s))
            stand.addLine(to: CGPoint(x: 0.5 * s, y: 0.88 * s))
            stand.move(to: CGPoint(x: 0.33 * s, y: 0.88 * s))
            stand.addLine(to: CGPoint(x: 0.67 * s, y: 0.88 * s))
            ctx.stroke(stand, with: stroke, lineWidth: 1.2)
        }
    }
}

private struct WindowIcon: View {
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            let s = size.width
            let stroke = GraphicsContext.Shading.color(color)
            let rect = CGRect(x: 0.10 * s, y: 0.16 * s, width: 0.80 * s, height: 0.68 * s)
            let body = Path(roundedRect: rect, cornerRadius: 1.6)
            ctx.stroke(body, with: stroke, lineWidth: 1.2)

            var titlebar = Path()
            titlebar.move(to: CGPoint(x: 0.10 * s, y: 0.34 * s))
            titlebar.addLine(to: CGPoint(x: 0.90 * s, y: 0.34 * s))
            ctx.stroke(titlebar, with: stroke, lineWidth: 1.2)

            let dotR: CGFloat = 0.04 * s
            for (i, opacity) in [(0, 1.0), (1, 0.55), (2, 0.35)] {
                let cx = 0.18 * s + CGFloat(i) * 0.10 * s
                let dot = Path(ellipseIn: CGRect(
                    x: cx - dotR, y: 0.25 * s - dotR,
                    width: dotR * 2, height: dotR * 2
                ))
                ctx.fill(dot, with: GraphicsContext.Shading.color(color.opacity(opacity)))
            }
        }
    }
}
