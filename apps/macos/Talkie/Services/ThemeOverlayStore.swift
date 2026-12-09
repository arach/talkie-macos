//
//  ThemeOverlayStore.swift
//  Talkie macOS
//
//  Agent-editable appearance overrides, hot-reloaded from disk.
//
//  Two files under Application Support/Talkie/settings/ apply live while
//  the app runs:
//    - config.json        — the declarative settings file. External edits to
//                           appearance (theme, mode, fonts, accent, …) are
//                           picked up via reloadDeclarativeSettingsFromDisk().
//    - theme-overlay.json — per-token overrides layered on top of the active
//                           theme: any Theme color slot, accent, corner radius
//                           and border width multipliers, and a card shadow.
//
//  Full schema + agent guide: docs/agents/theme-overlay.md
//

import AppKit
import Foundation
import SwiftUI
import TalkieKit

private let log = Log(.system)

// MARK: - Overlay Model

/// A color slot in theme-overlay.json: either a single hex string
/// ("#RRGGBB" / "#RRGGBBAA") applied in both modes, or {"light": …, "dark": …}.
struct ThemeOverlayColor: Codable, Equatable {
    let light: String
    let dark: String

    private enum CodingKeys: String, CodingKey {
        case light, dark
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer().decode(String.self) {
            light = single
            dark = single
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let lightValue = try container.decodeIfPresent(String.self, forKey: .light)
        let darkValue = try container.decodeIfPresent(String.self, forKey: .dark)
        guard lightValue != nil || darkValue != nil else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Color needs a hex string or a light/dark object"
            ))
        }
        light = lightValue ?? darkValue!
        dark = darkValue ?? lightValue!
    }

    func encode(to encoder: Encoder) throws {
        if light == dark {
            var container = encoder.singleValueContainer()
            try container.encode(light)
        } else {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(light, forKey: .light)
            try container.encode(dark, forKey: .dark)
        }
    }

    func resolved(darkMode: Bool) -> Color? {
        Color(overlayHex: darkMode ? dark : light)
    }
}

/// The decoded theme-overlay.json payload.
struct ThemeOverlay: Codable, Equatable {
    var version: Int?
    /// Keys match the Theme color slots — see themeColorKeys below.
    var colors: [String: ThemeOverlayColor]?
    /// Scope palette overrides keyed by dotted token name (`ink.primary`,
    /// `edge.normal`, `trace.solid`, …). Accepted keys are
    /// `TokenOverrides.knownKeys`. These retint the static `Scope*`
    /// tokens that `colors` cannot reach.
    var scope: [String: ThemeOverlayColor]?
    var cornerRadiusMultiplier: CGFloat?
    var borderWidthMultiplier: CGFloat?
    var shadow: Shadow?
    var sidebar: Sidebar?
    var window: Window?

    /// App sidebar surface. Every field optional; see `SidebarStyle` for the
    /// defaults each one falls back to.
    struct Sidebar: Codable, Equatable {
        /// Surface fill opacity, 0–1.
        var opacity: Double?
        /// How much the surface gives way to the desktop behind the window, 0–1.
        var translucency: Double?
        /// How much of the see-through area is blurred, 0–1 (1 = material only).
        var blur: Double?
        /// `SurfaceMaterial` raw value the blur samples through.
        var material: String?
        /// Hex color wash (`#RRGGBB`) laid over the surface at `tintOpacity`.
        var tint: String?
        var tintOpacity: Double?
        var borderOpacity: Double?
        var borderWidth: CGFloat?

        static let defaults = SidebarStyle.default

        var resolvedMaterial: SurfaceMaterial {
            material.flatMap(SurfaceMaterial.init(rawValue:)) ?? Self.defaults.material
        }

        var resolvedTint: Color? {
            tint.flatMap { Color(overlayHex: $0) }
        }
    }

    /// Main window transparency. Below 1, the Theme's page planes
    /// (`background`, `backgroundSecondary`, `surfaceBase`, `surface1`) and
    /// the Scope canvases carry this alpha so the desktop shows through;
    /// text, cards, and controls stay solid.
    struct Window: Codable, Equatable {
        /// Page-plane opacity, `opacityRange`. 1 = solid window.
        var opacity: Double?
        /// How much of the see-through area is blurred, 0–1.
        var blur: Double?
        /// `SurfaceMaterial` raw value the blur samples through.
        var material: String?
        /// Hex color wash (`#RRGGBB`) behind the page planes at `tintOpacity`.
        var tint: String?
        var tintOpacity: Double?

        static let defaultOpacity: Double = 1
        static let defaultBlur: Double = 1
        static let defaultMaterial: SurfaceMaterial = .underWindow
        static let defaultTintOpacity: Double = 0
        /// Floor keeps the window findable; a fully clear window is a bug, not a look.
        static let opacityRange: ClosedRange<Double> = 0.2...1

        var resolvedOpacity: Double {
            let range = Self.opacityRange
            return min(range.upperBound, max(range.lowerBound, opacity ?? Self.defaultOpacity))
        }

        var resolvedBlur: Double { min(1, max(0, blur ?? Self.defaultBlur)) }

        var resolvedMaterial: SurfaceMaterial {
            material.flatMap(SurfaceMaterial.init(rawValue:)) ?? Self.defaultMaterial
        }

        var resolvedTint: Color? {
            tint.flatMap { Color(overlayHex: $0) }
        }

        var resolvedTintOpacity: Double { min(1, max(0, tintOpacity ?? Self.defaultTintOpacity)) }
    }

    struct Shadow: Codable, Equatable {
        var color: String?
        var opacity: Double?
        var radius: CGFloat?
        var x: CGFloat?
        var y: CGFloat?
    }

    /// Every key the colors dictionary accepts. Anything else logs a warning.
    static let themeColorKeys: Set<String> = [
        "background", "backgroundSecondary", "backgroundTertiary",
        "foreground", "foregroundSecondary", "foregroundMuted",
        "divider", "accent",
        "surfaceBase", "surface1", "surface2", "surface3",
        "surfaceInput", "surfaceHover", "surfaceSelected", "surfaceAlternate",
        "surfaceWarning", "surfaceInfo", "activityHeatmap",
    ]

    func color(_ key: String, darkMode: Bool) -> Color? {
        colors?[key]?.resolved(darkMode: darkMode)
    }

    /// Page-plane alpha the window block asks for. 1 when absent.
    var resolvedWindowOpacity: Double {
        window?.resolvedOpacity ?? Window.defaultOpacity
    }

    var resolvedShadowColor: Color {
        guard let shadow else { return .clear }
        let base = shadow.color.flatMap { Color(overlayHex: $0) } ?? .black
        return base.opacity(shadow.opacity ?? 0.15)
    }

    var resolvedShadowRadius: CGFloat {
        guard let shadow else { return 0 }
        return shadow.radius ?? 8
    }
}

// MARK: - Store

/// Loads theme-overlay.json, watches the settings directory, and hot-applies
/// external edits to both the overlay and config.json.
@MainActor
@Observable
final class ThemeOverlayStore {
    static let shared = ThemeOverlayStore()

    /// The active overlay, consulted by Theme.compute()/refresh() and
    /// SettingsManager.applyDesignConfig(). Nil when no overlay file exists.
    private(set) var overlay: ThemeOverlay?

    private let settingsDirectory: URL
    let overlayFileURL: URL
    private let configFileURL: URL

    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSources: [DispatchSourceFileSystemObject] = []
    private var debounceTask: Task<Void, Never>?
    private var reduceTransparencyObserver: NSObjectProtocol?

    // Last bytes we applied, so our own normalizing writes don't loop the watcher.
    private var lastOverlayData: Data?
    private nonisolated(unsafe) let configDataLock = NSLock()
    @ObservationIgnored private nonisolated(unsafe) var _lastConfigData: Data?

    private var lastConfigData: Data? {
        get {
            configDataLock.lock()
            defer { configDataLock.unlock() }
            return _lastConfigData
        }
        set {
            configDataLock.lock()
            defer { configDataLock.unlock() }
            _lastConfigData = newValue
        }
    }

    /// Records the bytes written internally by TalkieSettingsConfigurationStore
    /// so the file watcher does not treat internal setting saves as external edits.
    nonisolated func recordKnownConfigData(_ data: Data) {
        configDataLock.lock()
        _lastConfigData = data
        configDataLock.unlock()
    }

    private init() {
        settingsDirectory = TalkieEnvironment.current.appSupportDirectory
            .appendingPathComponent("settings", isDirectory: true)
        overlayFileURL = settingsDirectory.appendingPathComponent("theme-overlay.json")
        configFileURL = settingsDirectory.appendingPathComponent("config.json")
    }

    /// Call once at startup, after SettingsManager is initialized.
    func start() {
        try? FileManager.default.createDirectory(at: settingsDirectory, withIntermediateDirectories: true)
        lastConfigData = try? Data(contentsOf: configFileURL)

        if let data = try? Data(contentsOf: overlayFileURL) {
            lastOverlayData = data
            if let decoded = decodeOverlay(data) {
                overlay = decoded
                pushScopeOverrides()
                SettingsManager.shared.applyDesignConfig()
                Theme.refresh()
                log.info("ThemeOverlay: loaded \(overlayFileURL.lastPathComponent) at startup")
            }
        }

        armWatchers()
        log.info("ThemeOverlay: watching \(settingsDirectory.path) for live appearance edits")

        // Reduce Transparency flips window opacity back to solid (and
        // restores it when switched off) without touching the file.
        reduceTransparencyObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyWindowOpacityIfChanged() }
        }
    }

    /// Update only the sidebar block. Preserve other overlay fields, including
    /// future fields unknown to this build, and reject an invalid existing file.
    func saveSidebar(_ sidebar: ThemeOverlay.Sidebar?) throws {
        try saveBlock("sidebar", sidebar)
        // Observation repaints the sidebar without replacing the workspace.
        log.info("ThemeOverlay: saved sidebar appearance")
    }

    /// Show a sidebar block in memory without writing it, so a slider can
    /// preview while dragging. `saveSidebar` commits the same value.
    func previewSidebar(_ sidebar: ThemeOverlay.Sidebar?) {
        var next = overlay ?? ThemeOverlay()
        next.sidebar = sidebar
        overlay = next
    }

    /// Update only the window block. Opacity is baked into `Theme.current`,
    /// so a change there re-derives the theme and rebuilds the workspace;
    /// blur, material, and tint repaint live through observation.
    func saveWindow(_ window: ThemeOverlay.Window?) throws {
        try saveBlock("window", window)
        applyWindowOpacityIfChanged()
        log.info("ThemeOverlay: saved window appearance")
    }

    /// In-memory window preview for blur, material, and tint. Opacity is not
    /// previewed live (it needs a theme rebuild); commit it with `saveWindow`.
    func previewWindow(_ window: ThemeOverlay.Window?) {
        var next = overlay ?? ThemeOverlay()
        next.window = window
        overlay = next
    }

    /// Page-plane alpha currently painted. Compared against the overlay so
    /// an in-memory preview never counts as applied.
    private var appliedWindowOpacity: Double = ThemeOverlay.Window.defaultOpacity

    private func applyWindowOpacityIfChanged() {
        guard ThemeOverlay.effectiveWindowOpacity(overlay) != appliedWindowOpacity else { return }
        pushPlaneAlpha()
        Theme.refresh()
        SettingsManager.shared.noteExternalThemeReload()
    }

    private func saveBlock<Block: Encodable>(_ key: String, _ block: Block?) throws {
        var document: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: overlayFileURL.path) {
            let existing = try Data(contentsOf: overlayFileURL)
            _ = try JSONDecoder().decode(ThemeOverlay.self, from: existing)
            guard let object = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            document = object
        }
        if let block {
            let encoded = try JSONEncoder().encode(block)
            document[key] = try JSONSerialization.jsonObject(with: encoded)
        } else {
            document.removeValue(forKey: key)
        }
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
        let decoded = try JSONDecoder().decode(ThemeOverlay.self, from: data)
        try FileManager.default.createDirectory(at: settingsDirectory, withIntermediateDirectories: true)
        try data.write(to: overlayFileURL, options: .atomic)
        lastOverlayData = data
        overlay = decoded
    }

    // MARK: - Watching

    private func armWatchers() {
        directorySource?.cancel()
        directorySource = nil
        fileSources.forEach { $0.cancel() }
        fileSources = []

        // Directory watch catches atomic replaces and file creation;
        // per-file watches catch in-place writes.
        if let source = makeSource(path: settingsDirectory.path, mask: [.write]) {
            directorySource = source
        }
        for url in [configFileURL, overlayFileURL] {
            if let source = makeSource(path: url.path, mask: [.write, .extend, .delete, .rename, .attrib]) {
                fileSources.append(source)
            }
        }
    }

    private func makeSource(path: String, mask: DispatchSource.FileSystemEvent) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: .main)
        source.setEventHandler { [weak self] in
            self?.scheduleSync()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private func scheduleSync() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            // Debounce — editors and agents often write in bursts, and a file
            // may still be mid-write when the first event fires.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.syncFromDisk()
            // Atomic replaces swap the inode out from under a file source.
            self?.armWatchers()
        }
    }

    // MARK: - Applying changes

    private func syncFromDisk() {
        var changed = false

        let configData = try? Data(contentsOf: configFileURL)
        if configData != lastConfigData {
            if let data = configData, decodeConfigIsValid(data) {
                SettingsManager.shared.reloadDeclarativeSettingsFromDisk()
                // The reload normalizes and re-saves; remember the normalized
                // bytes so that write doesn't retrigger us.
                lastConfigData = (try? Data(contentsOf: configFileURL)) ?? data
                changed = true
                log.info("ThemeOverlay: reloaded config.json from external edit")
            } else {
                // Keep running on the last good config, but remember the bytes
                // so a broken file doesn't log on every event.
                lastConfigData = configData
                if configData != nil {
                    log.error("ThemeOverlay: config.json is not valid — keeping previous settings")
                }
            }
        }

        let overlayData = try? Data(contentsOf: overlayFileURL)
        if overlayData != lastOverlayData {
            lastOverlayData = overlayData
            if let data = overlayData {
                if let decoded = decodeOverlay(data) {
                    overlay = decoded
                    changed = true
                    log.info("ThemeOverlay: applied \(overlayFileURL.lastPathComponent)")
                }
            } else if overlay != nil {
                overlay = nil
                changed = true
                log.info("ThemeOverlay: overlay file removed — reverted to stock theme")
            }
            if changed {
                pushScopeOverrides()
                SettingsManager.shared.applyDesignConfig()
                Theme.refresh()
            }
        }

        if changed {
            SettingsManager.shared.noteExternalThemeReload()
        }
    }

    private func decodeOverlay(_ data: Data) -> ThemeOverlay? {
        do {
            let decoded = try JSONDecoder().decode(ThemeOverlay.self, from: data)
            let unknown = Set(decoded.colors?.keys.map { $0 } ?? []).subtracting(ThemeOverlay.themeColorKeys)
            if !unknown.isEmpty {
                log.warning("ThemeOverlay: unknown color keys ignored: \(unknown.sorted().joined(separator: ", "))")
            }
            let unknownScope = Set(decoded.scope?.keys.map { $0 } ?? []).subtracting(TokenOverrides.knownKeys)
            if !unknownScope.isEmpty {
                log.warning("ThemeOverlay: unknown scope keys ignored: \(unknownScope.sorted().joined(separator: ", "))")
            }
            return decoded
        } catch {
            log.error("ThemeOverlay: failed to decode \(overlayFileURL.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    /// Pushes the overlay's `scope` block into the TalkieKit token table so
    /// every `Scope*` color re-resolves against it on the next repaint. An
    /// absent block (or a removed file) clears the table back to stock.
    private func pushScopeOverrides() {
        var values: [String: TokenOverrides.Value] = [:]
        for (key, color) in overlay?.scope ?? [:] {
            values[key] = .init(light: color.light, dark: color.dark)
        }
        TokenOverrides.set(values)
        pushPlaneAlpha()
    }

    /// Window opacity reaches the Scope canvases through the TalkieKit token
    /// table; Theme.compute() applies the same alpha to its own page planes.
    private func pushPlaneAlpha() {
        let alpha = ThemeOverlay.effectiveWindowOpacity(overlay)
        appliedWindowOpacity = alpha
        TokenOverrides.setPlaneAlpha(alpha)
    }

    private func decodeConfigIsValid(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(TalkieSettingsConfiguration.self, from: data)) != nil
    }
}

// MARK: - Root reload host

/// Wraps the app's root content and rebuilds the whole subtree when an
/// external appearance edit is hot-reloaded. Views read Theme.current
/// statically, so a full identity bump is what guarantees repaint.
struct ExternalThemeReloadHost<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .id("external-theme-\(SettingsManager.shared.externalThemeReloadRevision)")
    }
}

// MARK: - Card shadow modifier

/// Applies the overlay-defined card shadow. No-op (clear, zero radius)
/// unless theme-overlay.json declares a "shadow" block.
struct ThemeCardShadow: ViewModifier {
    func body(content: Content) -> some View {
        let theme = Theme.current
        content.shadow(
            color: theme.cardShadowRadius > 0 ? theme.cardShadowColor : .clear,
            radius: theme.cardShadowRadius,
            x: theme.cardShadowX,
            y: theme.cardShadowY
        )
    }
}

extension View {
    func themeCardShadow() -> some View {
        modifier(ThemeCardShadow())
    }
}

// MARK: - Window opacity

extension ThemeOverlay {
    /// The page-plane alpha the app should actually paint: the overlay's
    /// window opacity, unless the user asked macOS to reduce transparency.
    static func effectiveWindowOpacity(_ overlay: ThemeOverlay?) -> Double {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            return Window.defaultOpacity
        }
        return overlay?.resolvedWindowOpacity ?? Window.defaultOpacity
    }
}

// MARK: - Hex parsing

extension Color {
    /// Parses "#RGB", "#RRGGBB", or "#RRGGBBAA" (leading # optional).
    init?(overlayHex: String) {
        var hex = overlayHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.count == 3 {
            hex = hex.map { "\($0)\($0)" }.joined()
        }
        guard hex.count == 6 || hex.count == 8,
              let value = UInt64(hex, radix: 16) else { return nil }

        let r, g, b, a: Double
        if hex.count == 8 {
            r = Double((value >> 24) & 0xFF) / 255
            g = Double((value >> 16) & 0xFF) / 255
            b = Double((value >> 8) & 0xFF) / 255
            a = Double(value & 0xFF) / 255
        } else {
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
            a = 1
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    /// Encodes the color as "#RRGGBB" in sRGB, for theme-overlay.json.
    var overlayHexString: String? {
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let r = Int((rgb.redComponent * 255).rounded())
        let g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
