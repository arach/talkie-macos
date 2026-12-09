//
//  AppearanceSettings.swift
//  Talkie macOS
//
//  Appearance customization: themes, colors, and typography.
//
//  Composition: one instrument sheet (720–780pt measure) carrying every
//  control, with the live chassis preview as a full-height right rail.
//  One label gutter runs the whole page — Theme, Typography, and Terminal
//  all hang their controls off the same column.
//

import AppKit
import SwiftUI
import TalkieKit

private enum AppearanceMetrics {
    /// The single label gutter for every row on the page, Terminal included.
    /// Sized to the longest row label ("Transparency") in 12pt mono.
    static let rowLabelWidth: CGFloat = 92
    /// Width of the sliders in the Sidebar and Window cards.
    static let sliderWidth: CGFloat = 180
    static let tintSwatch: CGFloat = 22
    /// Gap between the label gutter and the control it names.
    static let labelGap: CGFloat = Spacing.md
    /// Distance from a card's leading inset to the control column.
    static var controlInset: CGFloat { rowLabelWidth + labelGap }

    /// Instrument-sheet measure. Controls stay readable instead of sprawling.
    static let sheetMinWidth: CGFloat = 420
    static let sheetMaxWidth: CGFloat = 780

    /// Full-height preview rail beside the sheet.
    static let railMinWidth: CGFloat = 320
    static let railMaxWidth: CGFloat = 420
    /// Floor for the chassis so the bay reads as a bay, not a stripe.
    static let chassisMinHeight: CGFloat = 420
    static let bayWidth: CGFloat = 56

    static let accentSwatch: CGFloat = 18

    /// Panel ink — labels on a phosphor/accent fill (DESIGN.md).
    static let panelInk = Color(red: 243 / 255, green: 247 / 255, blue: 252 / 255)
    static let ink = Color(red: 22 / 255, green: 35 / 255, blue: 48 / 255)
    static let navyBay = Color(red: 20 / 255, green: 34 / 255, blue: 56 / 255)
}

/// Pinned type ramp for Appearance chrome.
///
/// The page is a typesetting instrument: chrome stays JetBrains Mono
/// (rows, eyebrows, tile names) plus light SF for controls. It does
/// *not* follow the UI-chrome picker — that would restyle the surface
/// you're using to choose a face. The preview pane is the one place
/// the picked font appears.
private enum AppearanceType {
    /// 13pt semibold — Theme / Typography / Terminal / Preview card titles.
    static var eyebrow: Font { .system(size: 13, weight: .semibold) }

    /// 12pt regular — Mode / Accent row labels; matches typeRowTitle.
    static var row: Font { .system(size: 12) }

    /// 10pt — Accent names.
    static var name: Font { .system(size: 10) }

    /// Light SF — pill contents, menus, captions. Thin on purpose.
    static let control = Font.system(size: 11, weight: .light)
    static let compact = Font.system(size: 10, weight: .light)
    static let caption = Font.system(size: 11, weight: .light)
    static let icon = Font.system(size: 10, weight: .light)
}

// MARK: - Card chrome

private extension View {
    /// Sheet card: porcelain face, 20pt inset, and a real lift.
    ///
    /// `settingsSectionCard` routes through `liquidGlassCard`, whose macOS 26
    /// `.glassEffect` branch carries no shadow — so DESIGN.md's primary depth
    /// cue is applied here at the call site rather than globally.
    func appearanceSheetCard() -> some View {
        settingsSectionCard(padding: Spacing.cardInset)
            .shadow(color: .black.opacity(Opacity.light), radius: Spacing.xs, y: Spacing.xxs)
    }
}

// MARK: - Appearance Settings View
struct AppearanceSettingsView: View {
    @Environment(SettingsManager.self) private var settingsManager: SettingsManager
    @State private var selectedTypographyContext: TypographyContext = .interface

    enum TypographyContext: String, CaseIterable {
        case interface = "UI Chrome"
        case content = "Reading"

        var icon: String {
            switch self {
            case .interface: return "sidebar.squares.left"
            case .content: return "text.alignleft"
            }
        }

        var scopeDescription: String {
            switch self {
            case .interface:
                return "Affects navigation, headers, labels, and controls."
            case .content:
                return "Affects transcript, notes, and long-form reading text."
            }
        }
    }

    var body: some View {
        SettingsPageContainer {
            // No eyebrow: it would repeat the title word for word.
            SettingsPageHeader(
                icon: "paintbrush",
                title: "Appearance",
                subtitle: "Customize appearance and typography."
            )
        } content: {
            appearanceSection
        }
    }

    // MARK: - Instrument sheet + preview rail

    private var appearanceSection: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Spacing.xl) {
                instrumentSheet
                    .frame(minWidth: AppearanceMetrics.sheetMinWidth, maxWidth: AppearanceMetrics.sheetMaxWidth, alignment: .topLeading)

                previewRail
                    .frame(minWidth: AppearanceMetrics.railMinWidth, maxWidth: AppearanceMetrics.railMaxWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            VStack(alignment: .leading, spacing: Spacing.lg) {
                instrumentSheet
                previewRail
                    .frame(minHeight: AppearanceMetrics.chassisMinHeight)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// The sheet: five stacked cards sharing one label gutter.
    private var instrumentSheet: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            themeCard
            sidebarCard
            windowCard
            typographyCard
            if EmbeddedTerminalCapability.isEnabled {
                terminalCard
            }
        }
    }

    private var sidebarCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            AppearanceEyebrow("Sidebar")
                .settingsSearchAnchor("appearance.sidebar")

            SidebarSurfaceControls(accent: settingsManager.resolvedAccentColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appearanceSheetCard()
    }

    private var windowCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            AppearanceEyebrow("Window")
                .settingsSearchAnchor("appearance.window")

            WindowSurfaceControls(accent: settingsManager.resolvedAccentColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appearanceSheetCard()
    }

    private var themeCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            AppearanceEyebrow("Theme")
                .settingsSearchAnchor("appearance.theme")

            AppearanceRow("Mode") {
                AppearanceSegmentedPill(
                    options: AppearanceMode.allCases,
                    selection: settingsManager.appearanceMode,
                    title: { $0.displayName },
                    icon: { $0.icon },
                    accent: settingsManager.resolvedAccentColor
                ) { mode in
                    settingsManager.appearanceMode = mode
                }
            }

            AppearanceRow(
                "Accent",
                alignment: .top,
                caption: "Applies to Talkie only — the system accent lives in System Settings."
            ) {
                WrappingHStack(spacing: Spacing.sm) {
                    ForEach(AccentColorOption.allCases, id: \.rawValue) { colorOption in
                        AccentColorTile(
                            colorOption: colorOption,
                            isSelected: settingsManager.accentColor == colorOption,
                            action: { settingsManager.accentColor = colorOption }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appearanceSheetCard()
    }

    private var typographyCard: some View {
        @Bindable var settings = settingsManager

        return VStack(alignment: .leading, spacing: Spacing.md) {
            AppearanceEyebrow("Typography")
                .settingsSearchAnchor("appearance.typography")

            AppearanceRow("Scope", caption: selectedTypographyContext.scopeDescription) {
                AppearanceSegmentedPill(
                    options: TypographyContext.allCases,
                    selection: selectedTypographyContext,
                    title: { $0.rawValue },
                    icon: { $0.icon },
                    compact: true,
                    accent: settingsManager.resolvedAccentColor
                ) { context in
                    selectedTypographyContext = context
                }
            }

            AppearanceRow("Font") {
                Picker("Font", selection: Binding(
                    get: {
                        selectedTypographyContext == .interface
                            ? settingsManager.uiFontStyle
                            : settingsManager.contentFontStyle
                    },
                    set: { style in
                        if selectedTypographyContext == .interface {
                            settingsManager.uiFontStyle = style
                        } else {
                            settingsManager.contentFontStyle = style
                        }
                    }
                )) {
                    ForEach(FontStyleOption.allCases, id: \.rawValue) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }

            AppearanceRow("Size") {
                AppearanceSegmentedPill(
                    options: FontSizeOption.allCases,
                    selection: selectedTypographyContext == .interface
                        ? settingsManager.uiFontSize
                        : settingsManager.contentFontSize,
                    title: { $0.displayName },
                    compact: true,
                    accent: settingsManager.resolvedAccentColor
                ) { size in
                    if selectedTypographyContext == .interface {
                        settingsManager.uiFontSize = size
                    } else {
                        settingsManager.contentFontSize = size
                    }
                }
            }

            if selectedTypographyContext == .interface {
                AppearanceRow("Caps") {
                    Toggle(isOn: $settings.uiAllCaps) {
                        Text("All caps")
                            .font(AppearanceType.name)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("All caps for UI chrome")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appearanceSheetCard()
    }

    /// Terminal keeps its own internals; it is inset to the page's one label
    /// gutter so its controls land on the same column as every row above.
    private var terminalCard: some View {
        ConsoleTerminalAppearanceControls(
            title: "Terminal",
            subtitle: "Controls the embedded Ghostty surfaces used in Talkie's console.",
            controlInset: AppearanceMetrics.controlInset
        )
        .settingsSearchAnchor("appearance.terminal")
        .frame(maxWidth: .infinity, alignment: .leading)
        .appearanceSheetCard()
    }

    private var previewRail: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            AppearanceEyebrow("Preview")

            AppearanceChassisPreview()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(minHeight: AppearanceMetrics.chassisMinHeight, maxHeight: .infinity, alignment: .top)
        .appearanceSheetCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance preview")
    }
}

// MARK: - Eyebrow / row

private struct AppearanceEyebrow: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(Theme.current.typeSectionTitle)
            .foregroundStyle(Theme.current.foreground)
    }
}

/// One row of the page grid: label in the shared gutter, control beside it,
/// and any explanatory caption 4pt beneath the control it belongs to —
/// never as an unlabelled row of its own.
private struct AppearanceRow<Content: View>: View {
    let label: String
    var alignment: VerticalAlignment = .firstTextBaseline
    var caption: String? = nil
    @ViewBuilder var content: () -> Content

    init(
        _ label: String,
        alignment: VerticalAlignment = .firstTextBaseline,
        caption: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.label = label
        self.alignment = alignment
        self.caption = caption
        self.content = content
    }

    var body: some View {
        HStack(alignment: alignment, spacing: AppearanceMetrics.labelGap) {
            Text(label)
                .font(AppearanceType.row)
                .foregroundStyle(Theme.current.foregroundSecondary)
                .frame(width: AppearanceMetrics.rowLabelWidth, alignment: .leading)
                .padding(.top, alignment == .top ? Spacing.xs : 0)

            VStack(alignment: .leading, spacing: Spacing.xs) {
                content()

                if let caption {
                    Text(caption)
                        .font(AppearanceType.caption)
                        .foregroundStyle(Theme.current.foregroundMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)
        }
    }
}

// MARK: - Surface controls (sidebar + window)

/// Sidebar transparency editor. Sliders preview through the overlay store
/// while dragging and commit to theme-overlay.json on release, so the
/// popover on the titlebar and the Appearance page share one behavior.
struct SidebarSurfaceControls: View {
    var accent: Color

    @State private var draft: ThemeOverlay.Sidebar
    @State private var saveError: String?

    private typealias Defaults = ThemeOverlay.Sidebar
    private var store: ThemeOverlayStore { ThemeOverlayStore.shared }

    init(accent: Color) {
        self.accent = accent
        _draft = State(initialValue: ThemeOverlayStore.shared.overlay?.sidebar ?? .init())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            AppearanceRow("Opacity", caption: "Fill only. Labels and icons keep their contrast.") {
                AppearanceSlider(
                    value: field(\.opacity, default: Defaults.defaults.surfaceOpacity),
                    accent: accent, onCommit: commit
                )
            }
            AppearanceRow("Transparency", caption: "How much of the desktop behind the window shows through.") {
                AppearanceSlider(
                    value: field(\.translucency, default: Defaults.defaults.translucency),
                    accent: accent, onCommit: commit
                )
            }
            AppearanceRow("Blur", caption: "Blurs the see-through area. 0% is clear glass.") {
                AppearanceSlider(
                    value: field(\.blur, default: Defaults.defaults.blur),
                    accent: accent, onCommit: commit
                )
            }
            AppearanceRow("Material") {
                AppearanceMaterialMenu(selection: materialBinding)
            }
            AppearanceRow("Tint", caption: "A color wash over the surface.") {
                AppearanceTintControl(
                    color: tintBinding,
                    opacity: field(\.tintOpacity, default: Defaults.defaults.tintOpacity),
                    accent: accent, onCommit: commit
                )
            }
            AppearanceRow("Edge") {
                AppearanceSlider(
                    value: field(\.borderOpacity, default: Defaults.defaults.borderOpacity),
                    accent: accent, onCommit: commit
                )
            }
            AppearanceRow("Edge width") {
                AppearanceSlider(
                    value: Binding(
                        get: { Double(draft.borderWidth ?? Defaults.defaults.borderWidth) },
                        set: { draft.borderWidth = CGFloat($0) }
                    ),
                    range: 0...2, format: .points,
                    accent: accent, onCommit: commit
                )
            }
            AppearanceResetRow(error: saveError, title: "Reset sidebar") {
                do {
                    try store.saveSidebar(nil)
                    draft = .init()
                    saveError = nil
                } catch { saveError = error.localizedDescription }
            }
        }
        .onChange(of: draft) { _, next in
            store.previewSidebar(next)
        }
        .onChange(of: store.overlay?.sidebar) { _, external in
            // Keep the draft honest when an agent edits the file behind us.
            let next = external ?? .init()
            if next != draft { draft = next }
        }
    }

    private func field(_ keyPath: WritableKeyPath<ThemeOverlay.Sidebar, Double?>, default fallback: Double) -> Binding<Double> {
        Binding(
            get: { draft[keyPath: keyPath] ?? fallback },
            set: { draft[keyPath: keyPath] = $0 }
        )
    }

    private var materialBinding: Binding<SurfaceMaterial> {
        Binding(
            get: { draft.resolvedMaterial },
            set: { draft.material = $0.rawValue; commit() }
        )
    }

    private var tintBinding: Binding<Color> {
        Binding(
            get: { draft.resolvedTint ?? AppearanceTintControl.defaultTint },
            set: { draft.tint = $0.overlayHexString; commit() }
        )
    }

    private func commit() {
        do {
            try store.saveSidebar(draft)
            saveError = nil
        } catch { saveError = error.localizedDescription }
    }
}

/// Window transparency editor. Blur, material, and tint preview live;
/// opacity re-derives the theme, so it applies when the slider is released.
struct WindowSurfaceControls: View {
    var accent: Color

    @State private var draft: ThemeOverlay.Window
    @State private var saveError: String?

    private typealias Defaults = ThemeOverlay.Window
    private var store: ThemeOverlayStore { ThemeOverlayStore.shared }

    init(accent: Color) {
        self.accent = accent
        _draft = State(initialValue: ThemeOverlayStore.shared.overlay?.window ?? .init())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            AppearanceRow(
                "Opacity",
                caption: "Below 100%, page backgrounds let the desktop through. Text, cards, and controls stay solid. Applies when you release the slider."
            ) {
                AppearanceSlider(
                    value: field(\.opacity, default: Defaults.defaultOpacity),
                    range: Defaults.opacityRange,
                    accent: accent, onCommit: commit
                )
            }
            AppearanceRow("Blur", caption: "Blurs the see-through area. 0% is clear glass.") {
                AppearanceSlider(
                    value: field(\.blur, default: Defaults.defaultBlur),
                    accent: accent, onCommit: commit
                )
            }
            AppearanceRow("Material") {
                AppearanceMaterialMenu(selection: materialBinding)
            }
            AppearanceRow("Tint", caption: "A color wash behind the page.") {
                AppearanceTintControl(
                    color: tintBinding,
                    opacity: field(\.tintOpacity, default: Defaults.defaultTintOpacity),
                    accent: accent, onCommit: commit
                )
            }
            AppearanceResetRow(error: saveError, title: "Reset window") {
                do {
                    try store.saveWindow(nil)
                    draft = .init()
                    saveError = nil
                } catch { saveError = error.localizedDescription }
            }
        }
        .onChange(of: draft) { _, next in
            store.previewWindow(next)
        }
        .onChange(of: store.overlay?.window) { _, external in
            let next = external ?? .init()
            if next != draft { draft = next }
        }
    }

    private func field(_ keyPath: WritableKeyPath<ThemeOverlay.Window, Double?>, default fallback: Double) -> Binding<Double> {
        Binding(
            get: { draft[keyPath: keyPath] ?? fallback },
            set: { draft[keyPath: keyPath] = $0 }
        )
    }

    private var materialBinding: Binding<SurfaceMaterial> {
        Binding(
            get: { draft.resolvedMaterial },
            set: { draft.material = $0.rawValue; commit() }
        )
    }

    private var tintBinding: Binding<Color> {
        Binding(
            get: { draft.resolvedTint ?? AppearanceTintControl.defaultTint },
            set: { draft.tint = $0.overlayHexString; commit() }
        )
    }

    private func commit() {
        do {
            try store.saveWindow(draft)
            saveError = nil
        } catch { saveError = error.localizedDescription }
    }
}

private struct AppearanceSlider: View {
    enum Format { case percent, points }

    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var format: Format = .percent
    let accent: Color
    let onCommit: () -> Void

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Slider(value: $value, in: range) { editing in
                if !editing { onCommit() }
            }
            .tint(accent)
            .controlSize(.small)
            .frame(width: AppearanceMetrics.sliderWidth)

            // Sans with tabular digits: values hold still while dragging.
            Text(readout)
                .font(TextRole.caption.font().monospacedDigit())
                .foregroundStyle(Theme.current.foregroundMuted)
                .frame(minWidth: 40, alignment: .trailing)
        }
    }

    private var readout: String {
        switch format {
        case .percent:
            return value.formatted(.percent.precision(.fractionLength(0)))
        case .points:
            return "\(value.formatted(.number.precision(.fractionLength(1)))) pt"
        }
    }
}

private struct AppearanceMaterialMenu: View {
    @Binding var selection: SurfaceMaterial

    var body: some View {
        Picker("Material", selection: $selection) {
            ForEach(SurfaceMaterial.allCases) { material in
                Text(material.label).tag(material)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel("Material, \(selection.label)")
    }
}

/// Swatch picker plus the wash's opacity. 0% opacity is "no tint".
private struct AppearanceTintControl: View {
    static let defaultTint = Color.white

    @Binding var color: Color
    @Binding var opacity: Double
    let accent: Color
    let onCommit: () -> Void

    var body: some View {
        // Slider first so it lines up with the other rows' sliders.
        HStack(spacing: Spacing.sm) {
            AppearanceSlider(value: $opacity, accent: accent, onCommit: onCommit)
            // A plain swatch: macOS 26 draws ColorPicker as a wide capsule
            // that overruns the slider's value label.
            Button(action: openColorPanel) {
                Circle()
                    .fill(color)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                    .frame(width: AppearanceMetrics.tintSwatch, height: AppearanceMetrics.tintSwatch)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Tint color")
            .accessibilityLabel("Tint color")
        }
    }

    @State private var panelTarget = TintColorPanelTarget()

    private func openColorPanel() {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = NSColor(color)
        panelTarget.onChange = { color = Color(nsColor: $0) }
        panel.setTarget(panelTarget)
        panel.setAction(#selector(TintColorPanelTarget.colorChanged(_:)))
        panel.orderFront(nil)
    }
}

private final class TintColorPanelTarget: NSObject {
    var onChange: ((NSColor) -> Void)?

    @objc func colorChanged(_ sender: NSColorPanel) {
        onChange?(sender.color)
    }
}

private struct AppearanceResetRow: View {
    let error: String?
    let title: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: Spacing.sm) {
            if let error {
                Text(error)
                    .font(AppearanceType.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
            Button(title, action: action)
                .controlSize(.small)
                .font(AppearanceType.control)
            Spacer(minLength: 0)
        }
        // Under the section, in the control column rather than the far edge.
        .padding(.leading, AppearanceMetrics.controlInset)
    }
}

// MARK: - Segmented pill

private struct AppearanceSegmentedPill<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    var title: (Option) -> String
    var icon: ((Option) -> String?)? = nil
    var compact: Bool = false
    let accent: Color
    let action: (Option) -> Void

    var body: some View {
        // The native segmented control, so Appearance matches Capture and
        // Dictation. Icons stay in the menu-free labels' accessibility only.
        Picker(
            "",
            selection: Binding(get: { selection }, set: { action($0) })
        ) {
            ForEach(options, id: \.self) { option in
                Text(title(option)).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(compact ? .small : .regular)
        .fixedSize()
    }
}

// MARK: - Accent Color Tile

private struct AccentColorTile: View {
    let colorOption: AccentColorOption
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var swatchColor: Color {
        colorOption.color ?? .accentColor
    }

    private var onSwatch: Color {
        colorOption == .yellow ? AppearanceMetrics.ink : AppearanceMetrics.panelInk
    }

    var body: some View {
        Button(action: action) {
            // The name lives in the tooltip; a row of labelled discs was the loudest thing on the page.
            swatch
                .padding(Spacing.xs)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous)
                    .fill(isHovered && !isSelected ? Theme.current.surfaceHover : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(colorOption == .system
              ? "Uses the macOS system accent."
              : colorOption.displayName)
        .accessibilityLabel(colorOption.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var swatch: some View {
        let shape = Circle()
        ZStack {
            if colorOption == .system {
                shape.fill(
                    AngularGradient(
                        colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .red],
                        center: .center
                    )
                )
                shape.fill(Theme.current.surface2)
                    .padding(5)
            } else {
                shape.fill(swatchColor)
            }

            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(colorOption == .system ? Theme.current.foreground : onSwatch)
            }
        }
        .frame(width: AppearanceMetrics.accentSwatch, height: AppearanceMetrics.accentSwatch)
        .overlay {
            Circle()
                .strokeBorder(
                    isSelected ? Theme.current.foreground.opacity(0.35) : Theme.current.divider,
                    lineWidth: BorderWidth.thin
                )
        }
    }
}

// MARK: - Live chassis preview

/// A navy bay set into a porcelain card. Runs the full height of the rail so
/// it reads as a recessed instrument bay rather than a decorative stripe.
private struct AppearanceChassisPreview: View {
    @Environment(SettingsManager.self) private var settingsManager

    var body: some View {
        HStack(spacing: 0) {
            bay
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: CornerRadius.md, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: CornerRadius.md, style: .continuous)
                .strokeBorder(Theme.current.divider, lineWidth: BorderWidth.thin)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var bay: some View {
        VStack(spacing: Spacing.sm) {
            Circle()
                .fill(settingsManager.resolvedAccentColor)
                .frame(width: 6, height: 6)
                .padding(.top, Spacing.lg)

            tick(opacity: 0.34)
            tick(opacity: 0.20)
            tick(opacity: 0.20)

            Spacer(minLength: Spacing.xl)

            tick(opacity: 0.12)
            tick(opacity: 0.12)

            Circle()
                .fill(AppearanceMetrics.panelInk.opacity(0.24))
                .frame(width: 4, height: 4)
                .padding(.bottom, Spacing.lg)
        }
        .frame(width: AppearanceMetrics.bayWidth)
        .frame(maxHeight: .infinity)
        .background(AppearanceMetrics.navyBay)
    }

    private func tick(opacity: Double) -> some View {
        Capsule()
            .fill(AppearanceMetrics.panelInk.opacity(opacity))
            .frame(width: 20, height: 3)
    }

    /// The chassis face. Anchored at both ends — type specimen at the head,
    /// controls and channel code at the foot — so the pane reads as a
    /// composed face rather than a top-loaded block with a void beneath it.
    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Text("Heading")
                    .font(settingsManager.themedFont(baseSize: 15, weight: .semibold))
                    .foregroundStyle(Theme.current.foreground)

                Text("Body text with secondary styling")
                    .font(settingsManager.contentFont(baseSize: 13))
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: Spacing.xl)

            VStack(alignment: .leading, spacing: Spacing.md) {
                Rectangle()
                    .fill(Theme.current.divider)
                    .frame(height: BorderWidth.thin)

                HStack(spacing: Spacing.sm) {
                    TalkieButton("Primary", variant: .primary, size: .small) { }
                    TalkieButton("Secondary", variant: .secondary, size: .small) { }
                }

                Text("Muted · caption · 12:34 pm")
                    .font(settingsManager.themedFont(baseSize: 10))
                    .foregroundStyle(Theme.current.foregroundMuted)
            }
        }
        .padding(Spacing.cardInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.current.surface2)
    }
}

// MARK: - Wrapping HStack

private struct WrappingHStack<Content: View>: View {
    let spacing: CGFloat
    let content: () -> Content

    init(spacing: CGFloat = 8, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        _WrappingHStackLayout(spacing: spacing) {
            content()
        }
    }
}

private struct _WrappingHStackLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangeSubviews(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrangeSubviews(proposal: proposal, subviews: subviews)

        for (index, subview) in subviews.enumerated() {
            let position = result.positions[index]
            subview.place(
                at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                proposal: ProposedViewSize(subview.sizeThatFits(.unspecified))
            )
        }
    }

    private func arrangeSubviews(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        let maxWidth = proposal.width ?? .infinity
        var positions: [CGPoint] = []
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)

            if currentX + size.width > maxWidth && currentX > 0 {
                currentX = 0
                currentY += lineHeight + spacing
                lineHeight = 0
            }

            positions.append(CGPoint(x: currentX, y: currentY))
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            totalWidth = max(totalWidth, currentX - spacing)
        }

        return (
            size: CGSize(width: totalWidth, height: currentY + lineHeight),
            positions: positions
        )
    }
}
