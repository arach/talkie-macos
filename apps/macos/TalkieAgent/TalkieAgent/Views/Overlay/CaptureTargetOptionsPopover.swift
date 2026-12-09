import AppKit
import ImageIO
import SwiftUI
import TalkieKit

/// The panel behind the tiny armed indicator. It answers two questions:
/// where the linked capture context came from, and what happens next.
///
/// Chrome stays on the always-dark `DarkPanel` token family so the panel
/// reads the same over a bright app as it does over a dark one — the system
/// popover material washed the copy out at both ends.
struct CaptureTargetOptionsPopover: View {
    /// Everything the panel draws, so it can be rendered for a fixed state
    /// (tests, screenshots) instead of only from the live controller.
    struct Snapshot {
        var isLocked: Bool
        var appName: String?
        var windowTitle: String?
        var inputRole: String?
        var captureCount: Int
        var appIcon: NSImage?
        var latestCaptureURL: URL?

        @MainActor
        init(controller: CaptureTargetController) {
            isLocked = controller.isLocked
            appName = controller.appName
            windowTitle = controller.windowTitle
            inputRole = controller.inputRole
            captureCount = controller.captureCount
            appIcon = controller.appIcon
            latestCaptureURL = controller.pendingCaptures.last?.fileURL
        }

        init(
            isLocked: Bool,
            appName: String?,
            windowTitle: String? = nil,
            inputRole: String? = nil,
            captureCount: Int = 0,
            appIcon: NSImage? = nil,
            latestCaptureURL: URL? = nil
        ) {
            self.isLocked = isLocked
            self.appName = appName
            self.windowTitle = windowTitle
            self.inputRole = inputRole
            self.captureCount = captureCount
            self.appIcon = appIcon
            self.latestCaptureURL = latestCaptureURL
        }
    }

    /// Fixed state for rendering. Nil means "follow the live controller".
    var fixedState: Snapshot?

    @State private var target = CaptureTargetController.shared
    @State private var captureTreatmentName = CursorMicrophoneIndicator.shared.captureTreatmentName
    @State private var thumbnail: NSImage?
    @Environment(\.dismiss) private var dismiss

    private var state: Snapshot { fixedState ?? Snapshot(controller: target) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            linkedTarget
            divider
            queue
            divider
            indicatorRow
            primaryAction
            footer
        }
        .frame(width: 300)
        .background(
            LinearGradient(
                colors: [DarkPanel.bgAlt, DarkPanel.bgDeep],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .presentationBackground(DarkPanel.bgAlt)
        .foregroundStyle(DarkPanel.ink)
        // The panel is always dark, so every adaptive token has to resolve on
        // its dark side even when the host is in light appearance.
        .environment(\.colorScheme, .dark)
        .task(id: thumbnailSourceKey) { await loadThumbnail() }
    }

    private var divider: some View {
        Rectangle()
            .fill(DarkPanel.Edge.normal)
            .frame(height: 0.5)
            .padding(.horizontal, 14)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("AppShot").font(TypeScale.title).foregroundStyle(DarkPanel.ink)

            HStack(spacing: 5) {
                Circle()
                    .fill(state.isLocked ? Signal.solid : DarkPanel.inkSubtle)
                    .frame(width: 6, height: 6)
                    .shadow(color: state.isLocked ? Signal.glow : .clear, radius: 3)
                Text(state.isLocked ? "Armed" : "Idle")
                    .font(TypeScale.chrome)
                    .foregroundStyle(state.isLocked ? Signal.text : DarkPanel.inkSubtle)
            }

            Spacer(minLength: 8)

            // Explicit close. Deliberately does nothing but hide the panel —
            // disarming lives in the footer and the indicator's context menu.
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(DarkPanel.inkMuted)
                    .frame(width: 18, height: 18)
                    .background(DarkPanel.ink.opacity(0.06), in: Circle())
                    .overlay(Circle().stroke(DarkPanel.Edge.faint, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Close this panel. AppShot stays armed and keeps any queued screenshots.")
            .accessibilityLabel("Close panel")
        }
        .padding(.horizontal, 14)
        .padding(.top, 13)
        .padding(.bottom, 4)
    }

    // MARK: - Linked target

    private var linkedTarget: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state.isLocked
                 ? "Screenshots are linked to this field."
                 : "No field is linked yet.")
                .font(TypeScale.caption)
                .foregroundStyle(DarkPanel.inkMuted)

            HStack(alignment: .top, spacing: 10) {
                appIcon

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.appName ?? "No linked app")
                        .font(TypeScale.rowTitle)
                        .foregroundStyle(DarkPanel.ink)
                    if let title = state.windowTitle, !title.isEmpty {
                        Text(title)
                            .font(TypeScale.caption)
                            .foregroundStyle(DarkPanel.inkFaint)
                            .lineLimit(2)
                            .help(title)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Image(systemName: Self.fieldIcon(for: state.inputRole))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DarkPanel.inkFaint)
                    .frame(width: 28)
                Text(Self.fieldDescription(for: state.inputRole))
                    .font(TypeScale.caption)
                    .foregroundStyle(DarkPanel.inkMuted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var appIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(DarkPanel.ink.opacity(0.05))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(DarkPanel.Edge.faint, lineWidth: 0.5))
            if let icon = state.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .padding(4)
            } else {
                Image(systemName: "scope")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DarkPanel.inkFaint)
            }
        }
        .frame(width: 28, height: 28)
    }

    // MARK: - Queue

    private var queue: some View {
        HStack(alignment: .center, spacing: 10) {
            queueThumbnail

            VStack(alignment: .leading, spacing: 2) {
                Text(Self.queueTitle(for: state.captureCount))
                    .font(TypeScale.body.weight(.medium))
                    .foregroundStyle(state.captureCount > 0 ? DarkPanel.ink : DarkPanel.inkMuted)
                    .contentTransition(.numericText())
                Text(Self.queueDetail(for: state.captureCount, isLocked: state.isLocked))
                    .font(TypeScale.caption)
                    .foregroundStyle(DarkPanel.inkFaint)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private var queueThumbnail: some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(DarkPanel.ink.opacity(0.05))
            .overlay {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: state.captureCount > 0 ? "photo" : "photo.badge.plus")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(DarkPanel.inkSubtle)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(DarkPanel.Edge.faint, lineWidth: 0.5))
            .frame(width: 62, height: 40)
    }

    // MARK: - Capture indicator

    private var indicatorRow: some View {
        HStack(spacing: 8) {
            Text("Capture indicator")
                .font(TypeScale.caption)
                .foregroundStyle(DarkPanel.inkMuted)
            Spacer(minLength: 8)
            Menu {
                ForEach(CursorMicrophoneIndicator.shared.captureTreatmentOptions, id: \.self) { name in
                    Button {
                        CursorMicrophoneIndicator.shared.selectCaptureTreatment(named: name)
                        captureTreatmentName = CursorMicrophoneIndicator.shared.captureTreatmentName
                    } label: {
                        if name == captureTreatmentName {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(captureTreatmentName)
                        .font(TypeScale.value)
                        .foregroundStyle(DarkPanel.inkDim)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(DarkPanel.inkFaint)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(DarkPanel.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(DarkPanel.Edge.faint, lineWidth: 0.5))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Style of the on-screen cue drawn while a screenshot is taken")
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 10)
    }

    // MARK: - Actions

    private var primaryAction: some View {
        Button {
            dismiss()
            NotificationCenter.default.post(name: .captureTargetJumpRequested, object: nil)
        } label: {
            Text(state.captureCount > 0 ? "Deliver & go to field" : "Go to linked field")
                .font(TypeScale.body.weight(.semibold))
                .foregroundStyle(DarkPanel.bgDeep)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(state.isLocked ? DarkPanel.trace : DarkPanel.inkSubtle)
                )
        }
        .buttonStyle(.plain)
        .disabled(!state.isLocked)
        .opacity(state.isLocked ? 1 : 0.5)
        .padding(.horizontal, 14)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("Esc to close")
                .font(TypeScale.chrome)
                .foregroundStyle(DarkPanel.inkSubtle)
                .fixedSize()

            Spacer(minLength: 8)

            if state.isLocked {
                // Separate from closing on purpose: this is the real
                // lifecycle action, and it names what it throws away.
                Button {
                    CaptureTargetController.shared.clear()
                    dismiss()
                } label: {
                    Text(Self.disarmTitle(for: state.captureCount))
                        .font(TypeScale.chrome)
                        .foregroundStyle(Danger.text)
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .help(Self.disarmHelp(for: state.captureCount))
                .accessibilityLabel(Self.disarmTitle(for: state.captureCount))
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    // MARK: - Thumbnail

    private var thumbnailSourceKey: String {
        state.latestCaptureURL?.path ?? ""
    }

    private func loadThumbnail() async {
        guard let url = state.latestCaptureURL else {
            thumbnail = nil
            return
        }
        let image = await Task.detached(priority: .userInitiated) {
            CaptureTargetOptionsPopover.thumbnail(at: url, maxPixel: 200)
        }.value
        thumbnail = image
    }

    nonisolated static func thumbnail(at url: URL, maxPixel: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: .zero)
    }

    // MARK: - Copy

    static func fieldDescription(for role: String?) -> String {
        switch role {
        case "AXTextField": "Text field"
        case "AXTextArea": "Text area"
        case "AXComboBox": "Combo box"
        case nil: "Field details unavailable"
        default: "Linked input"
        }
    }

    static func fieldIcon(for role: String?) -> String {
        switch role {
        case "AXTextField": "character.cursor.ibeam"
        case "AXTextArea": "text.bubble"
        case "AXComboBox": "chevron.up.chevron.down.square"
        case nil: "questionmark.circle"
        default: "cursorarrow.rays"
        }
    }

    static func queueTitle(for count: Int) -> String {
        switch count {
        case 0: "No screenshots queued"
        case 1: "1 screenshot queued"
        default: "\(count) screenshots queued"
        }
    }

    static func queueDetail(for count: Int, isLocked: Bool) -> String {
        if count > 0 { return "Ready to deliver to this field." }
        return isLocked
            ? "Take a screenshot and it lands here."
            : "Focus a field and arm AppShot to start."
    }

    static func disarmTitle(for count: Int) -> String {
        count > 0 ? "Disarm & discard \(count)" : "Disarm"
    }

    static func disarmHelp(for count: Int) -> String {
        count > 0
            ? "Unlink the field and discard \(count) queued screenshot\(count == 1 ? "" : "s")"
            : "Unlink the field. Nothing is queued, so nothing is discarded."
    }
}

// MARK: - Indicator context menu

/// Right-click affordance on the tiny armed indicator: closing the panel and
/// disarming AppShot are separate, explicitly named actions.
struct CaptureTargetIndicatorMenu: View {
    @Binding var isPanelPresented: Bool
    @State private var target = CaptureTargetController.shared

    var body: some View {
        Button(isPanelPresented ? "Close AppShot Panel" : "AppShot Options…") {
            isPanelPresented.toggle()
        }

        if target.isLocked {
            Divider()

            Button(target.captureCount > 0 ? "Deliver & Go to Field" : "Go to Linked Field") {
                isPanelPresented = false
                NotificationCenter.default.post(name: .captureTargetJumpRequested, object: nil)
            }

            Divider()

            Button(CaptureTargetOptionsPopover.disarmTitle(for: target.captureCount).capitalizedMenuTitle) {
                isPanelPresented = false
                CaptureTargetController.shared.clear()
            }
            .help(CaptureTargetOptionsPopover.disarmHelp(for: target.captureCount))
        }
    }
}

extension View {
    /// Attaches the shared right-click menu to a capture-target indicator.
    func captureTargetIndicatorMenu(isPanelPresented: Binding<Bool>) -> some View {
        contextMenu { CaptureTargetIndicatorMenu(isPanelPresented: isPanelPresented) }
    }
}

private extension String {
    /// "DISARM & DISCARD 2" → "Disarm & Discard 2" for menu title case.
    var capitalizedMenuTitle: String {
        split(separator: " ")
            .map { $0.allSatisfy(\.isUppercase) ? $0.capitalized : String($0) }
            .joined(separator: " ")
    }
}
