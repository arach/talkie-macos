//
//  CameraSettingsView.swift
//  Talkie
//
//  Settings page for camera bubble and clip capture configuration.
//

import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import TalkieKit

// MARK: - Video Codec

enum CameraVideoCodec: String, CaseIterable, Codable {
    case h264
    case hevc

    var avCodec: AVVideoCodecType {
        switch self {
        case .h264: return .h264
        case .hevc: return .hevc
        }
    }

    var label: String {
        switch self {
        case .h264: return "H.264"
        case .hevc: return "HEVC (H.265)"
        }
    }

    var detail: String {
        switch self {
        case .h264: return "Maximum compatibility"
        case .hevc: return "Smaller files, same quality"
        }
    }
}

// MARK: - Capture Section Tabs

enum CaptureSection: String, CaseIterable {
    case screenshots = "SCREENSHOTS"
    case camera = "CAMERA"

    var icon: String {
        switch self {
        case .screenshots: return "camera.shutter.button"
        case .camera: return "video.circle"
        }
    }

    @MainActor var color: Color { Theme.current.accent }
}

// MARK: - Camera Settings View

struct CameraSettingsView: View {
    @Environment(SettingsManager.self) private var settingsManager
    private let captureService = CameraCaptureService.shared
    private let controller = CameraBubbleController.shared

    @State private var availableDevices: [AVCaptureDevice] = []
    @State private var recordingAction: HotkeyAction? = nil
    @State private var selectedTab = CaptureSection(rawValue: SettingsSearchNavigation.shared.tab(for: .camera)) ?? .screenshots
    @AppStorage(AgentSettingsKey.captureIslandPlacement, store: TalkieSharedSettings)
    private var capturePreviewPlacementRaw = CaptureIslandPlacement.contextual.rawValue

    private let flags = FeatureFlags.shared
    private let screenCapturePermissions = ScreenCapturePermissionManager.shared

    private var capturePreviewPlacement: CaptureIslandPlacement {
        CaptureIslandPlacement(rawValue: capturePreviewPlacementRaw) ?? .contextual
    }

    var body: some View {
        SettingsPageContainer(contentMaxWidth: 860) {
            SettingsPageHeader(
                icon: "camera.aperture",
                title: "Capture",
                subtitle: "Screenshots, screen clips, and camera."
            )
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                featureToggleSection
                    .padding(.bottom, Spacing.lg)

                if flags.enableCapture {
                    DisclosureGroup("Keyboard shortcuts") {
                        hotkeysSection.padding(.top, Spacing.sm)
                    }
                    .padding(.bottom, Spacing.lg)

                    overlayControlsSection
                        .padding(.bottom, Spacing.lg)

                    if flags.enableCameraBubble {
                        // Both enabled — show tab bar
                        SettingsCategoryPicker(
                            label: "Capture section",
                            selection: $selectedTab,
                            options: CaptureSection.allCases
                        ) { section in
                            section.rawValue.sentenceCased
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Group {
                            switch selectedTab {
                            case .screenshots:
                                screenshotsTabContent
                            case .camera:
                                cameraTabContent
                            }
                        }
                        .padding(.top, Spacing.lg)
                    } else {
                        // Only screenshots — no tabs needed
                        screenshotsTabContent
                    }
                }
            }
        }
        .onAppear {
            loadDevices()
            normalizeCapturePreviewPlacement()
            Task { await screenCapturePermissions.refresh() }
        }
    }

    // MARK: - Tab Content

    private var screenshotsTabContent: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            screenshotStoragePresetSection
            screenRecordingStorageSection
            screenshotLauncherSection
        }
    }

    private var cameraTabContent: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            cameraDeviceSection
            bubbleLayoutSection
            recordingQualitySection
        }
    }

    // MARK: - Feature Toggle

    private var featureToggleSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {
                SettingsSectionHeading(title: "Features")
                Spacer()
            }

            #if DEBUG
            debugFeatureOverrideControls
            #else
            productionFeatureStatus
            #endif
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private var productionFeatureStatus: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            readOnlyFeatureRow(title: "Capture", key: "enableCapture", value: flags.enableCapture)

            if flags.enableCapture {
                HStack(spacing: Spacing.xs) {
                    Circle()
                        .fill(screenCapturePermissions.isReadyForCapture ? Theme.current.foregroundMuted : SemanticColor.warning)
                        .frame(width: 6, height: 6)

                    Text(screenCapturePermissions.isReadyForCapture ? "Screen capture access ready" : "Screen capture access needed for screenshots and screen recording.")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundMuted)

                    Spacer()

                    if !screenCapturePermissions.isReadyForCapture {
                        Button(screenCapturePermissions.isRequesting ? "Requesting..." : "Grant access") {
                            Task { @MainActor in
                                _ = await screenCapturePermissions.requestForCaptureEnablement()
                            }
                        }
                        .font(Theme.current.typeCaption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                readOnlyFeatureRow(title: "Screenshots", key: "enableScreenshots", value: flags.enableScreenshots)
                    .padding(.leading, Spacing.sm)
                readOnlyFeatureRow(title: "Camera bubble", key: "enableCameraBubble", value: flags.enableCameraBubble)
                    .padding(.leading, Spacing.sm)
            }
        }
    }

    private var debugFeatureOverrideControls: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Toggle(isOn: Binding(
                get: { flags.enableCapture },
                set: { enabled in
                    FeatureFlags.shared.setLocalOverride("enableCapture", value: enabled)
                    guard enabled else { return }
                    Task { @MainActor in
                        _ = await screenCapturePermissions.requestForCaptureEnablement()
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Enable capture")
                        .settingsSearchAnchor("capture.enable")
                        .font(Theme.current.typeBody)
                        .foregroundColor(Theme.current.foreground)

                    Text("Capture tray, tray-to-memo attachments, and global shortcuts.")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)

            if flags.enableCapture {
                HStack(spacing: Spacing.xs) {
                    Circle()
                        .fill(screenCapturePermissions.isReadyForCapture ? Theme.current.foregroundMuted : SemanticColor.warning)
                        .frame(width: 6, height: 6)

                    Text(screenCapturePermissions.isReadyForCapture ? "Screen capture access ready" : "Screen capture access needed for screenshots and screen recording.")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundMuted)

                    Spacer()

                    if !screenCapturePermissions.isReadyForCapture {
                        Button(screenCapturePermissions.isRequesting ? "Requesting..." : "Grant access") {
                            Task { @MainActor in
                                _ = await screenCapturePermissions.requestForCaptureEnablement()
                            }
                        }
                        .font(Theme.current.typeCaption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Toggle(isOn: Binding(
                    get: { flags.enableScreenshots },
                    set: { enabled in
                        FeatureFlags.shared.setLocalOverride("enableScreenshots", value: enabled)
                    }
                )) {
                    HStack(spacing: Spacing.sm) {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Theme.current.divider)
                            .frame(width: 2, height: 14)
                        Text("Screenshots")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foreground)
                    }
                    .padding(.leading, Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)

                Toggle(isOn: Binding(
                    get: { flags.enableCameraBubble },
                    set: { enabled in
                        FeatureFlags.shared.setLocalOverride("enableCameraBubble", value: enabled)
                    }
                )) {
                    HStack(spacing: Spacing.sm) {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Theme.current.divider)
                            .frame(width: 2, height: 14)
                        Text("Camera bubble")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foreground)
                    }
                    .padding(.leading, Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
            } else {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Text("Enables capture tray, tray-to-memo attachments, and global shortcuts. Screen Recording is only requested when you turn this on. Restart required for shortcut changes.")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundMuted)
                }
            }
        }
    }

    private func readOnlyFeatureRow(title: String, key: String, value: Bool) -> some View {
        HStack(spacing: Spacing.sm) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Theme.current.divider)
                .frame(width: 2, height: 14)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foreground)
                Text(key)
                    .font(Theme.current.typeTechnicalValue)
                    .foregroundColor(Theme.current.foregroundMuted)
            }

            Spacer()

            Text(FeatureFlags.shared.flagSource(key))
                .font(Theme.current.typeTechnicalLabel)
                .foregroundColor(Theme.current.foregroundMuted)
                .padding(.horizontal, Spacing.xs)
                .padding(.vertical, 2)
                .background(Theme.current.foregroundMuted.opacity(0.14))
                .cornerRadius(CornerRadius.xs)

            Text(value ? "On" : "Off")
                .font(Theme.current.typeTechnicalLabel)
                .foregroundColor(value ? Theme.current.foreground : Theme.current.foregroundMuted)
                .frame(width: 30, alignment: .trailing)
        }
    }

    // MARK: - Camera Device

    private var cameraDeviceSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {
                SettingsSectionHeading(title: "Camera")
                    .settingsSearchAnchor("capture.camera")
                Spacer()
            }

            if availableDevices.isEmpty {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11))
                        .foregroundStyle(SemanticColor.warning)
                    Text("No cameras detected")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundSecondary)
                }
            } else {
                VStack(spacing: 2) {
                    ForEach(availableDevices, id: \.uniqueID) { device in
                        deviceRow(device)
                    }
                }
            }

            // Only show permission prompt when access is missing
            if !captureService.isAuthorized {
                HStack(spacing: Spacing.xs) {
                    Circle()
                        .fill(SemanticColor.warning)
                        .frame(width: 6, height: 6)
                    Text("Camera access required")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundMuted)

                    Button("Request") {
                        Task { await captureService.requestPermission() }
                    }
                    .font(Theme.current.typeCaption)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.top, Spacing.xxs)
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private func deviceRow(_ device: AVCaptureDevice) -> some View {
        let isSelected = captureService.selectedDeviceID == device.uniqueID

        return Button(action: {
            captureService.selectedDeviceID = device.uniqueID
        }) {
            HStack(spacing: Spacing.sm) {
                Image(systemName: device.position == .front ? "person.crop.circle" : "camera")
                    .font(.system(size: 11))
                    .foregroundColor(isSelected ? Theme.current.foreground : Theme.current.foregroundSecondary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text(device.localizedName)
                        .font(Theme.current.typeCaption)
                        .foregroundColor(isSelected ? Theme.current.foreground : Theme.current.foregroundSecondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(Accent.solid)
                }
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xs + 2)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.sm)
                    .fill(isSelected ? Accent.wash : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bubble Layout

    private var bubbleLayoutSection: some View {
        let customAvailable = TalkieSharedSettings.dictionary(forKey: AgentSettingsKey.cameraBubbleCustomPosition) != nil
        let placements = CameraBubblePlacement.allCases.filter { $0 != .custom || customAvailable || captureService.bubblePlacement == .custom }

        return VStack(alignment: .leading, spacing: Spacing.md) {
            SettingsSectionHeading(title: "Camera view")

            choiceRow(title: "Size", caption: "\(Int(captureService.bubbleSize.points)) pt across.") {
                Picker("Size", selection: Binding(
                    get: { captureService.bubbleSize },
                    set: { size in withAnimation(.easeOut(duration: 0.15)) { captureService.bubbleSize = size } }
                )) {
                    ForEach(CameraBubbleSize.allCases, id: \.self) { size in
                        Text(size.label).tag(size)
                    }
                }
            }

            choiceRow(title: "Shape", caption: "The camera's outline on screen.") {
                Picker("Shape", selection: Binding(
                    get: { captureService.bubbleShape },
                    set: { shape in withAnimation(.easeOut(duration: 0.15)) { captureService.bubbleShape = shape } }
                )) {
                    ForEach(CameraBubbleShape.allCases) { shape in
                        Text(shape.label).tag(shape)
                    }
                }
            }
            .settingsSearchAnchor("capture.shape")

            choiceRow(title: "Placement", caption: "Drag the camera anywhere for a free position; Talkie keeps it on screen.") {
                Picker("Placement", selection: Binding(
                    get: { captureService.bubblePlacement },
                    set: { placement in withAnimation(.easeOut(duration: 0.15)) { captureService.bubblePlacement = placement } }
                )) {
                    ForEach(placements) { placement in
                        Image(systemName: placement.symbolName)
                            .help(placement == .custom ? "Free" : placement.label)
                            .tag(placement)
                    }
                }
            }
            .settingsSearchAnchor("capture.placement")
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    // MARK: - Recording Quality

    private var recordingQualitySection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SettingsSectionHeading(title: "Recording")
                .settingsSearchAnchor("capture.quality")

            choiceRow(title: "Quality", caption: "\(captureService.quality.bitrate / 1_000_000) Mbps.") {
                Picker("Quality", selection: Binding(
                    get: { captureService.quality },
                    set: { captureService.quality = $0 }
                )) {
                    ForEach(CameraQuality.allCases, id: \.self) { quality in
                        Text(quality.label).tag(quality)
                    }
                }
            }

            videoFormatSection
            maxDurationSection
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    // MARK: - Video Format

    private var videoFormatSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            choiceRow(title: "Format", caption: captureService.videoCodec.detail) {
                Picker("Format", selection: Binding(
                    get: { captureService.videoCodec },
                    set: { captureService.videoCodec = $0 }
                )) {
                    ForEach(CameraVideoCodec.allCases, id: \.self) { codec in
                        Text(codec.label).tag(codec)
                    }
                }
            }
            .settingsSearchAnchor("capture.format")
        }
    }

    // MARK: - Max Clip Duration

    private var maxDurationSection: some View {
        choiceRow(title: "Duration limit", caption: "Off records until you stop.") {
            Picker("Duration limit", selection: Binding(
                get: { Int(captureService.maxClipDurationSeconds) },
                set: { captureService.maxClipDurationSeconds = Double($0) }
            )) {
                ForEach([0, 600, 1_800, 3_600], id: \.self) { seconds in
                    Text(durationLabel(seconds)).tag(seconds)
                }
            }
        }
        .settingsSearchAnchor("capture.duration")
    }

    // MARK: - Screenshot Shortcuts

    // MARK: - Screenshot Launcher

    private var screenshotLauncherSection: some View {
        let _ = settingsManager.screenshotLauncherRevision
        let selected = settingsManager.preferredScreenshotLauncher

        return VStack(alignment: .leading, spacing: Spacing.md) {
            SettingsSectionHeading(title: "Edit tool")
                .settingsSearchAnchor("capture.editor")

            Text("Preferred app for editing tray screenshots — annotate, markup, and share.")
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundMuted)

            HStack(spacing: Spacing.sm) {
                if let url = selected.resolvedAppURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .frame(width: 28, height: 28)
                } else {
                    Image(systemName: selected.icon)
                        .frame(width: 28, height: 28)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(selected.label)
                        .font(Theme.current.typeCaption.weight(.medium))
                    Text(selected.detail ?? "")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundMuted)
                }
                Spacer()
                Menu("Choose app…") {
                    Button(ScreenshotLauncher.builtin.label) {
                        settingsManager.preferredScreenshotLauncher = .builtin
                    }
                    Divider()
                    ForEach([ScreenshotLauncher.cleanshotX, .screenshotX].filter { $0.isInstalled }, id: \.self) { launcher in
                        Button(launcher.label) {
                            settingsManager.preferredScreenshotLauncher = launcher
                        }
                    }
                    Button("Other app…", action: chooseScreenshotEditor)
                }
                .fixedSize()
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private func chooseScreenshotEditor() {
        let panel = NSOpenPanel()
        panel.title = "Choose Screenshot Editor"
        panel.prompt = "Choose App"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        panel.begin { response in
            guard response == .OK, let url = panel.url, let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
            UserDefaults.standard.set(bundleID, forKey: "screenshotEditorBundleID")
            UserDefaults.standard.set(url.absoluteString, forKey: "screenshotEditorURL")
            settingsManager.preferredScreenshotLauncher = .custom
        }
    }

    private var screenshotStoragePresetSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SettingsSectionHeading(title: "Screenshot storage")
                .settingsSearchAnchor("capture.screenshots")

            choiceRow(
                title: "Image quality",
                caption: "\(settingsManager.screenshotCapturePreset.sizeSummary). Higher quality sends larger images to AI."
            ) {
                Picker("Image quality", selection: Binding(
                    get: { settingsManager.screenshotCapturePreset },
                    set: { settingsManager.screenshotCapturePreset = $0 }
                )) {
                    ForEach(ScreenshotCapturePreset.allCases, id: \.self) { preset in
                        Text(preset.label).tag(preset).help(preset.detail)
                    }
                }
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private var screenRecordingStorageSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SettingsSectionHeading(title: "Screen clips")
                .settingsSearchAnchor("capture.clips")

            choiceRow(
                title: "Quality",
                caption: "\(settingsManager.screenRecordingQualityPreset.bitrateSummary) · \(settingsManager.screenRecordingQualityPreset.fpsSummary). Higher quality uses more storage."
            ) {
                Picker("Quality", selection: Binding(
                    get: { settingsManager.screenRecordingQualityPreset },
                    set: { settingsManager.screenRecordingQualityPreset = $0 }
                )) {
                    ForEach(ScreenRecordingQualityPreset.allCases, id: \.self) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
            }

            choiceRow(title: "Countdown", caption: "Seconds before a clip starts recording.") {
                Picker("Countdown", selection: Binding(
                    get: { settingsManager.screenRecordingCountdownSeconds },
                    set: { settingsManager.screenRecordingCountdownSeconds = $0 }
                )) {
                    ForEach([0, 1, 3, 5], id: \.self) { seconds in
                        Text(seconds == 0 ? "Off" : "\(seconds)s").tag(seconds)
                    }
                }
            }

            choiceRow(title: "Duration limit", caption: "Stops a clip after this long.") {
                Picker("Duration limit", selection: Binding(
                    get: { settingsManager.screenRecordingMaxDurationSeconds },
                    set: { settingsManager.screenRecordingMaxDurationSeconds = $0 }
                )) {
                    ForEach([0, 600, 1_800, 3_600], id: \.self) { seconds in
                        Text(durationLabel(seconds)).tag(seconds)
                    }
                }
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    /// A setting as one row: name and caption on the left, a segmented
    /// control sized to its labels on the right.
    private func choiceRow<Control: View>(
        title: String,
        caption: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Theme.current.typeBody)
                    .foregroundColor(Theme.current.foreground)
                Text(caption)
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Spacing.md)
            control()
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
        }
    }

    private func durationLabel(_ seconds: Int) -> String {
        switch seconds {
        case 0: "Off"
        case 600: "10m"
        case 1_800: "30m"
        case 3_600: "1h"
        default: "\(seconds)s"
        }
    }

    // Screenshot shortcuts section removed — all shortcuts are now in the unified HOTKEYS section above.

    // MARK: - Hotkeys (Unified via HotkeyRegistry)

    private var hotkeysSection: some View {
        let registry = HotkeyRegistry.shared
        let captureActions: [HotkeyAction] = [
            .captureChord, .screenRecordChord,
            .captureFullscreen, .captureRegion, .openTrayViewer, .openTrayShelf,
            .pasteLastScreenshot
        ]

        return VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {
                SettingsSectionHeading(title: "Hotkeys")
                    .settingsSearchAnchor("capture.shortcuts")
                Spacer()
            }

            VStack(alignment: .leading, spacing: Spacing.xs) {
                ForEach(captureActions) { action in
                    hotkeyRow(action: action, registry: registry)
                }
            }

            Text("Click a shortcut to customize it.")
                .font(Theme.current.typeCaption)
                .foregroundColor(Theme.current.foregroundMuted)
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private func hotkeyRow(action: HotkeyAction, registry: HotkeyRegistry) -> some View {
        HStack {
            Text(action.label)
                .font(Theme.current.typeCaption)
                .foregroundColor(Theme.current.foregroundSecondary)
                .frame(width: 140, alignment: .leading)
            HotkeyRecorderButton(
                hotkey: Binding(
                    get: { registry.config(for: action) },
                    set: { registry.setConfig(action, $0) }
                ),
                isRecording: Binding(
                    get: { recordingAction == action },
                    set: { $0 ? (recordingAction = action) : (recordingAction = nil) }
                ),
                showReset: !registry.isDefault(action),
                resetValue: action.defaultConfig
            )
        }
    }

    // MARK: - Overlay Controls

    private var overlayControlsSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SettingsSectionHeading(title: "Overlay")

            choiceRow(title: "Capture tray", caption: "Where the tray opens after a capture.") {
                Picker("Capture tray", selection: Binding(
                    get: { settingsManager.captureHUDPosition },
                    set: { settingsManager.captureHUDPosition = $0 }
                )) {
                    ForEach(CaptureHUDPosition.allCases, id: \.self) { position in
                        Text(position.label).tag(position)
                    }
                }
            }

            choiceRow(title: "Preview placement", caption: capturePreviewPlacement.description) {
                Picker("Preview placement", selection: $capturePreviewPlacementRaw) {
                    ForEach(CaptureIslandPlacement.allCases) { placement in
                        Text(placement.displayName).tag(placement.rawValue)
                    }
                }
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    // MARK: - Data

    private func loadDevices() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external],
            mediaType: .video,
            position: .unspecified
        )
        availableDevices = discovery.devices

        // Set default selection if none set
        if captureService.selectedDeviceID.isEmpty, let first = availableDevices.first {
            captureService.selectedDeviceID = first.uniqueID
        }
    }

    private func normalizeCapturePreviewPlacement() {
        guard CaptureIslandPlacement(rawValue: capturePreviewPlacementRaw) == nil else { return }
        capturePreviewPlacementRaw = CaptureIslandPlacement.contextual.rawValue
    }
}
