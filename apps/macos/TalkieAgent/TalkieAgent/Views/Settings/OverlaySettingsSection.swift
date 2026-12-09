//
//  OverlaySettingsSection.swift
//  TalkieAgent
//
//  Overlay settings: top bar and recording pill
//

import SwiftUI
import AppKit
import TalkieKit

struct OverlaySettingsSection: View {
    @ObservedObject private var settings = LiveSettings.shared
    @AppStorage(CaptureIslandDefaults.enabled) private var capturePreviewEnabled = true
    @AppStorage(CaptureIslandDefaults.dismissSeconds) private var capturePreviewDismissSeconds = 6.0
    @AppStorage(CaptureIslandDefaults.placement, store: TalkieSharedSettings)
    private var capturePreviewPlacementRaw = CaptureIslandPlacement.contextual.rawValue
    @AppStorage(CursorMicrophoneIndicator.enabledKey) private var cursorCompanionEnabled = true
    @State private var lastTopOverlayStyle: OverlayStyle = .particles
    @State private var notchInfo = NotchInfo.detect()

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "rectangle.inset.topright.filled",
                title: "Overlay",
                subtitle: "Live visual feedback and capture surfaces."
            )
        } content: {
            SettingsCard(title: "Recording feedback") {
                // The preview is the subject and the controls annotate it, so they share
                // one card: screen on the left, what it does on the right. ViewThatFits
                // falls back to the stacked arrangement when the pane is too narrow to
                // seat both — the settings window goes as low as 600pt wide.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: OpsSpacing.xl) {
                        overlayPreview(width: 320)
                        overlayControls
                    }

                    VStack(alignment: .leading, spacing: OpsSpacing.lg) {
                        overlayPreview(width: 420)
                            .frame(maxWidth: .infinity)
                        overlayControls
                    }
                }
            }

            if settings.overlayStyle == .island {
                SettingsCard(title: "Island") {
                    IslandOverlayControls(settings: settings)
                }
            }

            SettingsCard(title: "Capture feedback") {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: OpsSpacing.xl) {
                        captureFeedbackPreview
                        captureFeedbackControls
                    }
                    VStack(alignment: .leading, spacing: OpsSpacing.lg) {
                        captureFeedbackPreview.frame(maxWidth: .infinity)
                        captureFeedbackControls
                    }
                }
            }

            if notchInfo.hasNotch {
                SettingsCard(title: "MacBook notch") {
                    OverlaySettingRow(
                        title: "Use notch for recording feedback",
                        description: "Replaces the top bar with feedback around the built-in notch during recording. Capture previews use their own settings above."
                    ) {
                        OverlayToggle(isOn: $settings.notchOverlayEnabled)
                    }
                }
            }

            SettingsCard {
                DisclosureGroup("Current surface details") {
                    SurfaceReadout(
                        liveSurface: liveSurfaceReadout,
                        capturePreview: capturePreviewReadout,
                        macBookNotch: macBookNotchReadout
                    )
                    .padding(.top, 12)
                }
            }
        }
        .onAppear {
            notchInfo = NotchInfo.detect()
            OverlaySettingsPreviewController.shared.activate()
            rememberCurrentTopOverlayStyle()
            if settings.pillPosition == .topCenter {
                settings.pillPosition = .bottomCenter
            }
        }
        .onDisappear {
            OverlaySettingsPreviewController.shared.deactivate()
        }
        .onChange(of: cursorCompanionEnabled) { _, _ in
            CursorMicrophoneIndicator.shared.refreshVisibility()
        }
        .onChange(of: settings.overlayStyle) { _, _ in
            rememberCurrentTopOverlayStyle()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            notchInfo = NotchInfo.detect()
        }
    }

    private var captureFeedbackPreview: some View {
        CaptureFeedbackScreen(
            companionEnabled: cursorCompanionEnabled,
            previewEnabled: capturePreviewEnabled,
            placement: capturePreviewPlacement,
            dismissSeconds: capturePreviewDismissSeconds
        )
    }

    private var captureFeedbackControls: some View {
        VStack(alignment: .leading, spacing: OpsSpacing.md) {
            OverlaySettingRow(title: "Show cursor companion",
                              description: "Mic level, screenshot ticks, and completion feedback.") {
                OverlayToggle(isOn: $cursorCompanionEnabled)
                    .accessibilityLabel("Show cursor companion")
            }
            Divider()
            OverlaySettingRow(title: "Show capture preview",
                              description: "Expands the companion after a capture while recording.") {
                OverlayToggle(isOn: $capturePreviewEnabled)
                    .accessibilityLabel("Show capture preview")
            }
            VStack(alignment: .leading, spacing: OpsSpacing.sm) {
                OverlaySettingRow(title: "Standalone placement",
                                  description: "Outside recording, previews use this placement.") {
                    SettingsSegmentedPicker(
                        title: "Standalone placement",
                        selection: $capturePreviewPlacementRaw,
                        options: CaptureIslandPlacement.allCases.map(\.rawValue),
                        label: { CaptureIslandPlacement(rawValue: $0)?.displayName ?? $0 }
                    )
                    .frame(maxWidth: SettingsLayout.choiceWidth)
                }
                OverlayAutoDismissRow(seconds: $capturePreviewDismissSeconds)
            }
            .opacity(capturePreviewEnabled ? 1 : 0.45)
            .disabled(!capturePreviewEnabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func overlayPreview(width: CGFloat) -> some View {
        LivePreviewScreen(
            overlayStyle: $settings.overlayStyle,
            hudPlacement: $settings.overlayPlacement,
            pillEnabled: $settings.pillEnabled,
            pillPlacement: $settings.pillPlacement,
            islandSettings: settings.islandVisualizationSettings,
            accentTint: OpsTint.amber.color,
            width: width
        )
    }

    private var overlayControls: some View {
        VStack(alignment: .leading, spacing: OpsSpacing.md) {
            OverlaySettingRow(title: "Top bar") {
                OverlayToggle(isOn: topBarEnabled)
            }
            .help("Voice feedback at the top edge")

            VStack(alignment: .leading, spacing: OpsSpacing.md) {
                OverlaySettingRow(title: "Style") {
                    SettingsSegmentedPicker(
                        title: "Style",
                        selection: topStyleFamily,
                        options: [OverlayStyle.particles, .waveform, .island],
                        label: { $0.displayName }
                    )
                    .frame(maxWidth: SettingsLayout.choiceWidth)
                }

                OverlaySettingRow(title: "Position") {
                    OverlayPositionPicker(kind: .topBar, placement: $settings.overlayPlacement)
                }
            }
            .opacity(settings.overlayStyle.showsTopOverlay ? 1.0 : 0.45)
            .disabled(!settings.overlayStyle.showsTopOverlay)

            if !notchInfo.hasNotch {
                Text("No built-in notch detected. Island remains available on this display.")
                    .font(SettingsType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            OverlaySettingRow(title: "Recording pill") {
                OverlayToggle(isOn: $settings.pillEnabled)
            }
            .help("Persistent recording indicator")

            OverlaySettingRow(title: "Position") {
                OverlayPositionPicker(kind: .recordingPill, placement: $settings.pillPlacement)
            }
            .opacity(settings.pillEnabled ? 1.0 : 0.45)
            .disabled(!settings.pillEnabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var topStyleFamily: Binding<OverlayStyle> {
        Binding(
            get: {
                switch settings.overlayStyle {
                case .particlesCalm: .particles
                case .waveformSensitive: .waveform
                default: settings.overlayStyle
                }
            },
            set: { style in
                switch (style, settings.overlayStyle) {
                case (.particles, .particlesCalm), (.waveform, .waveformSensitive):
                    break
                default:
                    settings.overlayStyle = style
                }
            }
        )
    }

    private var topBarEnabled: Binding<Bool> {
        Binding(
            get: { settings.overlayStyle.showsTopOverlay },
            set: { show in
                if show {
                    settings.overlayStyle = lastTopOverlayStyle.showsTopOverlay ? lastTopOverlayStyle : .particles
                } else {
                    rememberCurrentTopOverlayStyle()
                    settings.overlayStyle = .pillOnly
                }
            }
        )
    }

    private func rememberCurrentTopOverlayStyle() {
        if settings.overlayStyle.showsTopOverlay {
            lastTopOverlayStyle = settings.overlayStyle
        }
    }

    private var liveSurfaceReadout: SurfaceReadout.Item {
        if notchInfo.hasNotch && settings.notchOverlayEnabled {
            return SurfaceReadout.Item(
                title: "Live surface",
                value: "MacBook notch",
                detail: "Replaces the top bar during recording",
                icon: "macbook",
                tint: OpsInk.statusOk
            )
        }

        if settings.effectiveOverlayStyle == .island {
            return SurfaceReadout.Item(
                title: "Live surface",
                value: "Island",
                detail: "\(Int(settings.islandOverlayWidth)) x \(Int(settings.islandOverlayHeight)) pt",
                icon: "capsule",
                tint: OpsTint.amber.color
            )
        }

        guard settings.effectiveOverlayStyle.showsTopOverlay else {
            return SurfaceReadout.Item(
                title: "Live surface",
                value: "Off",
                detail: "Recording pill only",
                icon: "rectangle.inset.topright.filled",
                tint: OpsInk.dim
            )
        }

        return SurfaceReadout.Item(
            title: "Live surface",
            value: settings.effectiveOverlayStyle.displayName,
            detail: settings.overlayPlacement.nearestIndicatorPosition.displayName,
            icon: "rectangle.inset.topright.filled",
            tint: OpsInk.statusInfo
        )
    }

    private var capturePreviewReadout: SurfaceReadout.Item {
        SurfaceReadout.Item(
            title: "Capture preview",
            value: capturePreviewEnabled ? "On" : "Off",
            detail: capturePreviewEnabled ? "\(capturePreviewPlacement.displayName) · \(Int(capturePreviewDismissSeconds))s" : "Hidden after capture",
            icon: "rectangle.topthird.inset.filled",
            tint: capturePreviewEnabled ? OpsInk.statusOk : OpsInk.dim
        )
    }

    private var capturePreviewPlacement: CaptureIslandPlacement {
        CaptureIslandPlacement(rawValue: capturePreviewPlacementRaw) ?? .contextual
    }

    private var macBookNotchReadout: SurfaceReadout.Item {
        guard notchInfo.hasNotch else {
            return SurfaceReadout.Item(
                title: "MacBook notch",
                value: "Not detected",
                detail: "Island remains available",
                icon: "macbook",
                tint: OpsInk.dim
            )
        }

        return SurfaceReadout.Item(
            title: "MacBook notch",
            value: settings.notchOverlayEnabled ? "Available" : "Disabled",
            detail: settings.notchOverlayEnabled ? "Uses hardware notch format" : "Falls back to top overlay",
            icon: "macbook",
            tint: settings.notchOverlayEnabled ? OpsInk.statusOk : OpsInk.statusWarn
        )
    }
}

private struct SurfaceReadout: View {
    struct Item: Identifiable {
        let id = UUID()
        let title: String
        let value: String
        let detail: String
        let icon: String
        let tint: Color
    }

    let liveSurface: Item
    let capturePreview: Item
    let macBookNotch: Item

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: OpsSpacing.md) {
            SurfaceReadoutCell(item: liveSurface)
            SurfaceReadoutCell(item: capturePreview)
            SurfaceReadoutCell(item: macBookNotch)
        }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 176), spacing: OpsSpacing.md)]
    }
}

private struct SurfaceReadoutCell: View {
    let item: SurfaceReadout.Item

    var body: some View {
        HStack(alignment: .top, spacing: OpsSpacing.md) {
            Image(systemName: item.icon)
                .font(SettingsType.rowTitle)
                .foregroundStyle(item.tint)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: OpsRadius.tight)
                        .fill(OpsSurface.tintFill(item.tint))
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(SettingsType.caption)
                    .tracking(0.9)
                    .foregroundStyle(OpsInk.dim)

                Text(item.value)
                    .font(SettingsType.rowTitle)
                    .foregroundStyle(OpsInk.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text(item.detail)
                    .font(SettingsType.caption)
                    .foregroundStyle(OpsInk.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(OpsSpacing.md)
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: OpsRadius.standard)
                .fill(OpsSurface.control)
                .overlay(
                    RoundedRectangle(cornerRadius: OpsRadius.standard)
                        .stroke(OpsHairline.standard, lineWidth: OpsStroke.thin)
                )
        )
    }
}

/// One setting on one line: what it is on the left, the control that changes it on the
/// right. Replaces the label-above-control stack, which spent three or four full-width
/// lines on a single choice and left the right half of every card empty.
private struct OverlaySettingRow<Control: View>: View {
    let title: String
    var description: String?
    @ViewBuilder let control: Control

    init(title: String, description: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.description = description
        self.control = control()
    }

    var body: some View {
        SettingsRow(title, description: description) {
            control
        }
    }
}

private struct OverlayToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle("", isOn: $isOn)
            .toggleStyle(.switch)
            .tint(.primary)
            .labelsHidden()
    }
}

private struct OverlayControlGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: OpsSpacing.sm) {
            Text(title)
                .font(SettingsType.caption)
                .foregroundStyle(OpsInk.dim)

            content
        }
    }
}

private struct IslandOverlayControls: View {
    @ObservedObject var settings: LiveSettings

    var body: some View {
        VStack(alignment: .leading, spacing: OpsSpacing.lg) {
            OverlayControlSlider(
                label: "Width",
                value: $settings.islandOverlayWidth,
                range: 112...260,
                step: 2,
                suffix: "pt"
            )

            OverlayControlSlider(
                label: "Height",
                value: $settings.islandOverlayHeight,
                range: 24...48,
                step: 1,
                suffix: "pt"
            )

            OverlayControlSlider(
                label: "Speed",
                value: $settings.islandOverlayMotion,
                leftLabel: "Slow",
                rightLabel: "Fast"
            )

            OverlayControlSlider(
                label: "Response",
                value: $settings.islandOverlayReactivity,
                leftLabel: "Soft",
                rightLabel: "Expressive"
            )

            OverlayControlSlider(
                label: "Density",
                value: $settings.islandOverlayShape,
                leftLabel: "Sparse",
                rightLabel: "Dense"
            )

            HStack {
                Spacer()

                Button {
                    let defaults = IslandVisualizationSettings.defaultValue
                    settings.islandOverlayMotion = defaults.motion
                    settings.islandOverlayReactivity = defaults.reactivity
                    settings.islandOverlayShape = defaults.shape
                    settings.islandOverlayWidth = LiveSettings.defaultIslandOverlayWidth
                    settings.islandOverlayHeight = LiveSettings.defaultIslandOverlayHeight
                } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(OpsInk.muted)
                        .padding(.horizontal, OpsSpacing.md)
                        .padding(.vertical, OpsSpacing.sm)
                        .background(
                            Capsule()
                                .fill(OpsSurface.control)
                                .overlay(
                                    Capsule()
                                        .stroke(OpsHairline.standard, lineWidth: OpsStroke.thin)
                                )
                        )
                }
                .buttonStyle(.plain)
                .help("Restore Island defaults")
            }
        }
    }
}

private struct OverlayControlSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let suffix: String?
    let leftLabel: String?
    let rightLabel: String?

    init(
        label: String,
        value: Binding<Double>,
        range: ClosedRange<Double> = 0...1,
        step: Double? = nil,
        suffix: String? = nil,
        leftLabel: String? = nil,
        rightLabel: String? = nil
    ) {
        self.label = label
        self._value = value
        self.range = range
        self.step = step
        self.suffix = suffix
        self.leftLabel = leftLabel
        self.rightLabel = rightLabel
    }

    var body: some View {
        HStack(spacing: OpsSpacing.md) {
            Text(label)
                .font(SettingsType.rowTitle)
                .foregroundStyle(OpsInk.ink)
                .frame(width: 72, alignment: .leading)

            if let leftLabel {
                Text(leftLabel)
                    .font(SettingsType.caption)
                    .foregroundStyle(OpsInk.dim)
                    .frame(width: 58, alignment: .trailing)
            }

            Slider(value: steppedValue, in: range)
                .controlSize(.small)
                .tint(.primary)

            if let suffix {
                Text("\(Int(value.rounded()))\(suffix)")
                    .font(SettingsType.technical)
                    .foregroundStyle(OpsInk.dim)
                    .frame(width: 54, alignment: .trailing)
            } else if let rightLabel {
                Text(rightLabel)
                    .font(SettingsType.caption)
                    .foregroundStyle(OpsInk.dim)
                    .frame(width: 72, alignment: .leading)
            }
        }
    }

    private var steppedValue: Binding<Double> {
        Binding(
            get: { value },
            set: { newValue in
                guard let step else {
                    value = min(range.upperBound, max(range.lowerBound, newValue))
                    return
                }
                let stepped = (newValue / step).rounded() * step
                value = min(range.upperBound, max(range.lowerBound, stepped))
            }
        )
    }
}

private enum OverlayPositionPickerKind {
    case topBar
    case recordingPill
}

private struct OverlayPositionPicker: View {
    let kind: OverlayPositionPickerKind
    @Binding var placement: NormalizedPlacement

    var body: some View {
        switch kind {
        case .topBar:
            SettingsSegmentedPicker(
                title: "Top bar position",
                selection: Binding(
                    get: { placement.nearestIndicatorPosition },
                    set: { placement = .init(indicatorPosition: $0) }
                ),
                options: [IndicatorPosition.topLeft, .topCenter, .topRight],
                label: { $0 == .topLeft ? "Left" : ($0 == .topRight ? "Right" : "Center") }
            )
            .frame(maxWidth: SettingsLayout.choiceWidth)
        case .recordingPill:
            SettingsSegmentedPicker(
                title: "Recording pill position",
                selection: Binding(
                    get: { placement.nearestPillPosition == .topCenter ? .bottomCenter : placement.nearestPillPosition },
                    set: { placement = .init(pillPosition: $0) }
                ),
                options: [PillPosition.bottomLeft, .bottomCenter, .bottomRight],
                label: { $0 == .bottomLeft ? "Left" : ($0 == .bottomRight ? "Right" : "Center") }
            )
            .frame(maxWidth: SettingsLayout.choiceWidth)
        }
    }
}

private struct OverlayAutoDismissRow: View {
    @Binding var seconds: Double

    var body: some View {
        HStack(spacing: OpsSpacing.md) {
            Text("Auto-dismiss")
                .font(SettingsType.rowTitle)
                .foregroundStyle(OpsInk.ink)
                .fixedSize()

            Spacer()

            OverlayDurationPicker(selection: $seconds)
        }
        .help("How long capture previews remain visible")
    }
}

private struct OverlayDurationPicker: View {
    @Binding var selection: Double

    var body: some View {
        SettingsSegmentedPicker(
            title: "Auto-dismiss",
            selection: $selection,
            options: Array(Set([4.0, 6.0, 10.0, selection])).sorted(),
            label: { "\($0.formatted(.number.precision(.fractionLength(0...1))))s" }
        )
        .frame(maxWidth: SettingsLayout.choiceWidth)
    }
}

private struct CaptureFeedbackScreen: View {
    let companionEnabled: Bool
    let previewEnabled: Bool
    let placement: CaptureIslandPlacement
    let dismissSeconds: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = 0
    @State private var replay = 0
    private var caption: String {
        switch phase {
        case 0: "READY"
        case 1: "START RECORDING"
        case 2: "RECORDING"
        case 3, 4: "SCREENSHOT"
        case 5: "CAPTURED"
        default: "RECORDING · 1 CAPTURE"
        }
    }

    var body: some View {
        VStack(spacing: OpsSpacing.sm) {
            RealCaptureFeedbackDemo(phase: $phase,
                restartKey: "\(replay)-\(dismissSeconds)-\(previewEnabled)-\(companionEnabled)-\(placement.rawValue)",
                reduceMotion: reduceMotion)
                .frame(width: 320, height: 180)
                .background(OpsSurface.control, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(OpsHairline.standard, lineWidth: 1))
                .overlay(alignment: .top) {
                    if phase == 1 || phase == 3 {
                        HStack(spacing: 3) {
                            ForEach(Array((phase == 1 ? LiveSettings.shared.hotkey.displayString :
                                AgentHotkeyCatalog.regionCapture.currentConfig.displayString)).map(String.init), id: \.self) { key in
                                Text(key).font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .frame(minWidth: 20, minHeight: 22)
                                    .background(OpsTint.amber.color.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(OpsTint.amber.color.opacity(0.5), lineWidth: 0.5))
                            }
                        }.padding(.top, 8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
            HStack {
                Text(caption).font(SettingsType.caption).foregroundStyle(OpsInk.dim)
                Spacer()
                Button("Replay", systemImage: "arrow.clockwise") { replay += 1 }
                    .buttonStyle(.plain).font(SettingsType.caption)
            }
        }
        .frame(width: 320)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Simulated capture feedback preview")
    }
}

/// Runs isolated instances of the production controllers inside the settings screen.
/// Only event timing, pointer input, and audio levels are synthetic.
private struct RealCaptureFeedbackDemo: NSViewRepresentable {
    @Binding var phase: Int
    let restartKey: String
    let reduceMotion: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        host.wantsLayer = true
        host.layer?.masksToBounds = true
        host.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let label = NSTextField(labelWithString: "Sample document\n\nA screenshot becomes part of your recording.")
        label.maximumNumberOfLines = 4
        label.lineBreakMode = .byWordWrapping
        label.font = .systemFont(ofSize: 10)
        label.textColor = .secondaryLabelColor
        label.frame = NSRect(x: 20, y: 65, width: 145, height: 65)
        host.addSubview(label)
        context.coordinator.prepare(host)
        return host
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.start(key: restartKey, reduceMotion: reduceMotion, phase: $phase)
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator {
        private weak var host: NSView?
        private var companion: CursorMicrophoneIndicator?
        private var capture: CaptureIslandController?
        private var task: Task<Void, Never>?
        private var key: String?
        private var sampleURL: URL?
        private let pointer = NSImageView()

        func prepare(_ host: NSView) {
            self.host = host
            let companion = CursorMicrophoneIndicator(previewHost: host)
            self.companion = companion
            capture = CaptureIslandController(companion: companion, previewHost: host)
            pointer.image = NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: "Simulated pointer")
            pointer.contentTintColor = .labelColor
            pointer.frame = NSRect(x: 50, y: 70, width: 14, height: 18)
            host.addSubview(pointer)
        }
        func stop() {
            task?.cancel()
            capture?.dismiss(animated: false)
            companion?.updateState(.idle)
            if let sampleURL { try? FileManager.default.removeItem(at: sampleURL) }
            sampleURL = nil
        }
        private func movePointer(to point: CGPoint) {
            guard let host, let window = host.window else { return }
            pointer.setFrameOrigin(point)
            companion?.simulatedPointer = window.convertPoint(toScreen: host.convert(point, to: nil))
        }
        func start(key: String, reduceMotion: Bool, phase: Binding<Int>) {
            guard self.key != key else { return }
            self.key = key
            stop()
            task = Task { @MainActor [weak self] in
                guard let self, let companion, let capture else { return }
                do {
                    phase.wrappedValue = 0
                    try await Task.sleep(for: .milliseconds(500))
                    movePointer(to: CGPoint(x: 45, y: 75))
                    phase.wrappedValue = 1
                    try await Task.sleep(for: .seconds(1.2))
                    companion.updateState(.listening)
                    phase.wrappedValue = 2
                    for end in [CGPoint(x: 125, y: 110), CGPoint(x: 225, y: 75), CGPoint(x: 85, y: 70)] {
                        let start = pointer.frame.origin
                        for frame in 1...60 {
                            let t = Double(frame) / 60
                            let eased = t * t * (3 - 2 * t)
                            movePointer(to: reduceMotion ? end : CGPoint(
                                x: start.x + (end.x - start.x) * eased,
                                y: start.y + (end.y - start.y) * eased))
                            try await Task.sleep(for: .milliseconds(16))
                        }
                    }
                    phase.wrappedValue = 3
                    try await Task.sleep(for: .seconds(1.2))
                    phase.wrappedValue = 4
                    try await Task.sleep(for: .milliseconds(700))
                    guard let host, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
                    let url = URL.temporaryDirectory.appending(path: "talkie-feedback-demo-\(UUID().uuidString).png")
                    try data.write(to: url)
                    sampleURL = url
                    companion.screenshotCaptured(count: 1)
                    let item = AgentLiveTrayItem(id: UUID(), kind: .screenshot, capturedAt: Date(),
                        filename: url.lastPathComponent, width: bitmap.pixelsWide, height: bitmap.pixelsHigh,
                        captureMode: "region", fileURL: url)
                    phase.wrappedValue = 5
                    capture.presentImmediate(item, near: companion.simulatedPointer)
                    let duration = UserDefaults.standard.object(forKey: CaptureIslandDefaults.dismissSeconds) as? Double ?? 6
                    try await Task.sleep(for: .seconds(max(2, duration)))
                    phase.wrappedValue = 6
                } catch { return }
            }
        }
    }
}
