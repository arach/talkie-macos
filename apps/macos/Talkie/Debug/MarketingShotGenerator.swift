//
//  MarketingShotGenerator.swift
//  Talkie macOS
//
//  Captures the core screens in light and dark, for the website.
//
//  This renders each screen into its own offscreen window rather than driving
//  the live app, so a run is deterministic: no clicking, no coordinates, no
//  dependence on which section the user happened to leave open. The same
//  primitive ConsoleScreenshotGenerator uses, widened to a matrix.
//
//  Usage: Talkie.app/Contents/MacOS/Talkie --debug=marketing-shots [outputDir]
//

import AppKit
import SwiftUI
import TalkieKit

/// One screen in the inventory. `slug` names the file; ordering is the order
/// a visitor would meet these screens on the site, not the sidebar's order.
struct MarketingShot {
    let slug: String
    let title: String
    let section: NavigationSection
    let settingsSection: SettingsSection
    /// Opens the Library on the newest object of this type, so the shot shows
    /// a detail view instead of the empty inspector.
    let selectLatest: TalkieObjectType?

    init(
        _ slug: String,
        _ title: String,
        _ section: NavigationSection,
        settingsSection: SettingsSection = .about,
        selectLatest: TalkieObjectType? = nil
    ) {
        self.slug = slug
        self.title = title
        self.section = section
        self.settingsSection = settingsSection
        self.selectLatest = selectLatest
    }
}

@MainActor
final class MarketingShotGenerator {
    static let shared = MarketingShotGenerator()

    private init() {}

    /// True for a `--debug=marketing-shots` process. Shots are published, so
    /// dev-only chrome (branch, commit, build time) stays out of them.
    nonisolated static let isCapturing = ProcessInfo.processInfo.arguments
        .contains { $0.hasPrefix("--debug=marketing-shots") }

    /// The core pages. Deliberately short — these are the screens that explain
    /// what Talkie is, not every surface it has.
    static let shots: [MarketingShot] = [
        MarketingShot("home", "Home", .home),
        MarketingShot("library", "Library", .recordings),
        MarketingShot("editor", "Editor", .markdownStudio),
        MarketingShot("markup", "Markup", .screenshots),
        MarketingShot("workflows", "Workflows", .workflows),
        MarketingShot("console", "Console", .systemConsole),
        MarketingShot("settings", "Settings", .settings, settingsSection: .appearance),
        MarketingShot("dictation", "Dictation", .recordings, selectLatest: .dictation),
        MarketingShot("memo", "Memo", .recordings, selectLatest: .memo),
    ]

    /// The rest of the app, for design review rather than the site: every
    /// sidebar screen and the settings pages people actually open. Only
    /// rendered when named in `TALKIE_SHOTS` (or `TALKIE_SHOTS=all`).
    static let auditShots: [MarketingShot] = [
        MarketingShot("compose", "Compose", .drafts),
        MarketingShot("personalization", "Dictionary", .dictionary),
        MarketingShot("dictionary", "Dictionary", .dictionary),
        MarketingShot("logs", "Logs", .activityLog),
        MarketingShot("learn", "Learn", .liveDashboard),
        MarketingShot("models", "Models", .models),
        MarketingShot("actions", "Actions", .aiResults),
        MarketingShot("workflow", "Workflow", .workflows),
        MarketingShot("settings-voice", "Settings · Voice", .settings, settingsSection: .voiceIO),
        MarketingShot("settings-models", "Settings · Models", .settings, settingsSection: .models),
        MarketingShot("settings-providers", "Settings · Providers", .settings, settingsSection: .aiProviders),
        MarketingShot("settings-context", "Settings · Context", .settings, settingsSection: .context),
        MarketingShot("settings-storage", "Settings · Storage", .settings, settingsSection: .storage),
        MarketingShot("settings-helpers", "Settings · Helpers", .settings, settingsSection: .helpers),
        MarketingShot("settings-about", "Settings · About", .settings, settingsSection: .about),
        MarketingShot("settings-account", "Settings · Account", .settings, settingsSection: .account),
        MarketingShot("settings-capture", "Settings · Capture", .settings, settingsSection: .camera),
        MarketingShot("settings-selection", "Settings · Selection", .settings, settingsSection: .selection),
        MarketingShot("settings-meetings", "Settings · Meetings", .settings, settingsSection: .meetings),
        MarketingShot("settings-terminal", "Settings · Terminal", .settings, settingsSection: .terminal),
        MarketingShot("settings-flags", "Settings · Feature flags", .settings, settingsSection: .featureFlags),
        MarketingShot("settings-feedback", "Settings · Feedback", .settings, settingsSection: .feedback),
        MarketingShot("settings-dev", "Settings · Dev control", .settings, settingsSection: .devControl),
    ]

    /// `TALKIE_SHOTS=library,dictation` narrows a run to those slugs, for
    /// iterating on one screen without waiting on the whole inventory.
    /// Audit slugs can be named too; `all` renders both lists.
    static var selectedShots: [MarketingShot] {
        guard let raw = ProcessInfo.processInfo.environment["TALKIE_SHOTS"], !raw.isEmpty else {
            return shots
        }
        let everything = shots + auditShots
        if raw == "all" { return everything }
        let wanted = Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        return everything.filter { wanted.contains($0.slug) }
    }

    /// `TALKIE_SHOT_APPEARANCES=light,dark` captures both appearances;
    /// otherwise the run renders in light.
    static var appearances: [AppearanceMode] {
        guard let raw = ProcessInfo.processInfo.environment["TALKIE_SHOT_APPEARANCES"], !raw.isEmpty else {
            return [.light]
        }
        let modes = raw.split(separator: ",").compactMap {
            AppearanceMode(rawValue: $0.trimmingCharacters(in: .whitespaces))
        }
        return modes.isEmpty ? [.light] : modes
    }

    nonisolated static let defaultSize = CGSize(width: 1440, height: 900)

    // MARK: - Run

    /// Captures shots × appearances into `outputDir`, then puts the user's own
    /// appearance settings back exactly as they were.
    @discardableResult
    func captureAll(
        to outputDir: URL,
        size: CGSize = MarketingShotGenerator.defaultSize
    ) async -> [URL] {
        let settings = SettingsManager.shared

        // Appearance changes write through to UserDefaults and the declarative
        // settings file, so snapshot what a run touches and hand it back.
        let restore = AppearanceSnapshot(
            appearanceMode: settings.appearanceMode,
            uiFontStyle: settings.uiFontStyle,
            contentFontStyle: settings.contentFontStyle,
            accentColor: settings.accentColor,
            fontSize: settings.fontSize
        )
        do {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
            try writeRecoveryFile(restore, in: outputDir)
        } catch {
            TalkieConsole.info("❌ Cannot prepare screenshot output: \(error)")
            return []
        }

        // A crash mid-run can't run the defer, so leave the complete original
        // appearance on disk. The wrapper launches the restore command if the
        // capture process exits before this defer removes the file.
        defer {
            restore.apply(to: settings)
            Theme.refresh()
            settings.applyDesignConfig()
            removeRecoveryFile(in: outputDir)
        }

        var written: [URL] = []
        var entries: [ManifestEntry] = []

        for appearance in Self.appearances {
            let styleSlug = appearance.rawValue
            let styleDir = outputDir.appending(path: styleSlug)
            try? FileManager.default.createDirectory(at: styleDir, withIntermediateDirectories: true)

            settings.appearanceMode = appearance
            Theme.refresh()
            // Let the appearance land before the first window of the run renders in
            // it; SwiftUI reads these tokens at body evaluation.
            try? await Task.sleep(for: .milliseconds(400))

            for (index, shot) in Self.selectedShots.enumerated() {
                let number = index + 1
                let ordinal = number < 10 ? "0\(number)" : "\(number)"
                let filename = "\(ordinal)-\(shot.slug).png"
                let url = styleDir.appending(path: filename)

                TalkieConsole.info("📸 \(styleSlug)/\(filename)")

                guard let saved = await capture(shot, appearance: appearance, to: url, size: size) else {
                    TalkieConsole.info("❌ failed: \(styleSlug)/\(filename)")
                    continue
                }

                written.append(saved)
                entries.append(
                    ManifestEntry(
                        style: styleSlug,
                        styleName: appearance.rawValue.capitalized,
                        appearance: appearance == .dark ? "dark" : "light",
                        page: shot.slug,
                        pageName: shot.title,
                        file: "\(styleSlug)/\(filename)",
                        width: Int(size.width),
                        height: Int(size.height)
                    )
                )
            }
        }

        writeManifest(entries, to: outputDir, size: size)
        return written
    }

    // MARK: - One shot

    /// Each shot window gets its own navigation state, made active so the
    /// `NavigationState.shared` proxy AppNavigation syncs from on appear points
    /// at it. Without that the proxy targets whichever window was active last,
    /// and every shot renders that window's section.
    private func navigationState(for shot: MarketingShot) async -> NavigationState {
        var params: [String: AnyHashable] = [:]
        if let type = shot.selectLatest,
           let latest = try? await TalkieObjectRepository().fetchByType(type, limit: 1).first {
            params["recordingId"] = latest.id
            params["typeFilter"] = type == .dictation ? "dictations" : "memos"
        }
        if shot.slug == "workflow",
           let workflow = WorkflowService.shared.workflows.first(where: { $0.definition.codeWorkspace != nil }) {
            params["workflowId"] = workflow.id.uuidString
        }
        let state = NavigationState()
        NavigationState.activate(state, reason: "marketing-shot")
        state.navigate(to: shot.section, params: params)
        if shot.section == .settings {
            state.settingsSection = shot.settingsSection
        }
        return state
    }

    private func capture(
        _ shot: MarketingShot,
        appearance: AppearanceMode,
        to url: URL,
        size: CGSize
    ) async -> URL? {
        let navigation = await navigationState(for: shot)
        let window = renderWindow(size: size)
        window.title = shot.title
        // The window's own appearance has to match the run, or the titlebar
        // and any AppKit-backed chrome render in the system appearance while
        // the SwiftUI content renders in the run's.
        window.appearance = NSAppearance(
            named: appearance == .dark ? .darkAqua : .aqua
        )
        window.contentView = NSHostingView(
            rootView: rootView(for: shot)
                .environment(\.navigationState, navigation)
                .frame(width: size.width, height: size.height)
                .clipped()
        )
        window.styleMask.remove(.resizable)

        // Capture resolution follows the backing scale of whichever display the
        // window is on, so on a 1x external monitor the whole inventory comes
        // out half-resolution and blurs on a retina browser. Prefer a 2x screen.
        if let retina = NSScreen.screens.first(where: { $0.backingScaleFactor >= 2 }) {
            let frame = retina.visibleFrame
            window.setFrameOrigin(NSPoint(
                x: frame.midX - window.frame.width / 2,
                y: frame.midY - window.frame.height / 2
            ))
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        try? await Task.sleep(for: settleDelay)
        defer { window.close() }

        // Every path hands back the content view alone, at exactly
        // size × scale pixels: no titlebar, no toolbar, no border.
        guard let image = await captureContent(of: window, size: size),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { return nil }

        do {
            try png.write(to: url)
            return url
        } catch {
            TalkieConsole.info("❌ Failed to write \(url.lastPathComponent): \(error)")
            return nil
        }
    }

    private func rootView(for shot: MarketingShot) -> some View {
        AppNavigation(
            initialSection: shot.section,
            initialSettingsSection: shot.settingsSection
        )
        .environment(SettingsManager.shared)
        .environment(EngineClient.shared)
        .environment(AgentSettings.shared)
        .environment(SystemEventManager.shared)
        .environment(RelativeTimeTicker.shared)
        .tint(SettingsManager.shared.accentColor.color)
    }

    private func renderWindow(size: CGSize) -> NSWindow {
        let window = ShotWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        // Set before the content view arrives, so text and layers are drawn
        // at the shot's scale from the start instead of stretched from 1x.
        if requestedScale > 1 { window.forcedScale = requestedScale }
        window.center()
        return window
    }

    private func captureContent(of window: NSWindow, size: CGSize) async -> CGImage? {
        try? await Task.sleep(for: .milliseconds(100))

        // With no 2x display attached the screen grab comes back at 1x.
        // `TALKIE_SHOT_SCALE=2` draws the content view into a bitmap at that
        // scale instead; `ShotWindow` makes the views render at that scale
        // too.
        let screenScale = window.screen?.backingScaleFactor ?? 1
        if requestedScale > screenScale {
            return drawContent(of: window, size: size, scale: requestedScale)
        }

        // The screen grab covers the whole window frame, titlebar and any
        // toolbar included. Cut the content view's rect out of it.
        if let cgImage = await ScreenshotCaptureService.shared
            .captureWindowImage(windowID: CGWindowID(window.windowNumber)),
           let contentView = window.contentView {
            let scale = CGFloat(cgImage.width) / window.frame.width
            let content = contentView.convert(contentView.bounds, to: nil)
            let rect = CGRect(
                x: content.minX * scale,
                y: (window.frame.height - content.maxY) * scale,
                width: size.width * scale,
                height: size.height * scale
            ).integral
            if let cropped = cgImage.cropping(to: rect) { return cropped }
        }

        return drawContent(of: window, size: size, scale: max(1, screenScale))
    }

    private var requestedScale: CGFloat {
        guard let raw = ProcessInfo.processInfo.environment["TALKIE_SHOT_SCALE"],
              let value = Double(raw), value >= 1 else { return 1 }
        return CGFloat(value)
    }

    private func drawContent(of window: NSWindow, size: CGSize, scale: CGFloat) -> CGImage? {
        guard let contentView = window.contentView else { return nil }
        // Draw exactly the shot's rect. The content view's bounds can run a
        // point past it, which came out as a 1 px border on each side.
        let bounds = CGRect(origin: .zero, size: size)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int((size.width * scale).rounded()),
            pixelsHigh: Int((size.height * scale).rounded()),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = size
        contentView.cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    /// Screens that load from the database need longer than a static view.
    /// Overridable so a slow machine can buy more time without a rebuild.
    private var settleDelay: Duration {
        if let raw = ProcessInfo.processInfo.environment["TALKIE_SHOT_DELAY_SECONDS"],
           let seconds = Double(raw), seconds > 0 {
            return .seconds(seconds)
        }
        return .seconds(1.8)
    }

    // MARK: - Manifest

    private struct ManifestEntry: Encodable {
        let style: String
        let styleName: String
        let appearance: String
        let page: String
        let pageName: String
        let file: String
        let width: Int
        let height: Int
    }

    private struct Manifest: Encodable {
        let generatedAt: String
        let appVersion: String
        let styles: Int
        let pages: Int
        let shots: [ManifestEntry]
    }

    private func writeManifest(_ entries: [ManifestEntry], to dir: URL, size: CGSize) {
        let manifest = Manifest(
            generatedAt: Date().iso8601,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            styles: Set(entries.map(\.style)).count,
            pages: Set(entries.map(\.page)).count,
            shots: entries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(manifest) else { return }
        try? data.write(to: dir.appending(path: "manifest.json"))
    }

    // MARK: - Appearance restore

    private struct AppearanceSnapshot: Codable {
        let appearanceMode: AppearanceMode
        let uiFontStyle: FontStyleOption
        let contentFontStyle: FontStyleOption
        let accentColor: AccentColorOption
        let fontSize: FontSizeOption

        @MainActor
        func apply(to settings: SettingsManager) {
            settings.appearanceMode = appearanceMode
            settings.uiFontStyle = uiFontStyle
            settings.contentFontStyle = contentFontStyle
            settings.accentColor = accentColor
            settings.fontSize = fontSize
        }
    }

    private func recoveryFileURL(in dir: URL) -> URL {
        dir.appending(path: ".talkie-appearance-restore.json")
    }

    private func writeRecoveryFile(_ snapshot: AppearanceSnapshot, in dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: recoveryFileURL(in: dir), options: .atomic)
    }

    private func removeRecoveryFile(in dir: URL) {
        try? FileManager.default.removeItem(at: recoveryFileURL(in: dir))
    }

    /// Restores a snapshot left by a capture process that terminated before it
    /// could run its normal cleanup. The file is removed only after the full
    /// appearance has been applied.
    func restoreAppearance(from recoveryURL: URL) -> Bool {
        do {
            let data = try Data(contentsOf: recoveryURL)
            let snapshot = try JSONDecoder().decode(AppearanceSnapshot.self, from: data)
            let settings = SettingsManager.shared
            snapshot.apply(to: settings)
            Theme.refresh()
            settings.applyDesignConfig()
            try FileManager.default.removeItem(at: recoveryURL)
            TalkieConsole.info("✅ Restored appearance after interrupted capture")
            return true
        } catch {
            TalkieConsole.info("❌ Failed to restore appearance: \(error)")
            return false
        }
    }
}

/// A render window that can claim a higher backing scale than its screen.
/// AppKit and SwiftUI read the window's scale when they size layer
/// contents and rasterise text, so an offscreen 2x draw on a 1x display
/// comes out sharp rather than upscaled.
private final class ShotWindow: NSWindow {
    var forcedScale: CGFloat?

    override var backingScaleFactor: CGFloat {
        forcedScale ?? super.backingScaleFactor
    }
}

// MARK: - Onboarding sheet shots

/// Renders each onboarding sheet layout in each state and appearance,
/// offscreen at `TALKIE_SHOT_SCALE`, for picking a layout.
@MainActor
enum OnboardingSheetShots {
    static let states: [(String, OnboardingSheetState)] = [
        ("fresh", .fresh), ("downloading", .downloading), ("ready", .ready),
    ]

    static func captureAll(to dir: URL) async -> Int {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let scale = CGFloat(Double(ProcessInfo.processInfo.environment["TALKIE_SHOT_SCALE"] ?? "") ?? 2)
        let size = OnboardingSheet.size
        var written = 0
        for layout in OnboardingSheetLayout.allCases {
            for (stateName, state) in states {
                for dark in [false, true] {
                    let window = ShotWindow(
                        contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless],
                        backing: .buffered,
                        defer: false
                    )
                    window.isReleasedWhenClosed = false
                    window.forcedScale = scale
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    window.contentView = NSHostingView(rootView: OnboardingSheet(layout: layout, state: state))
                    window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
                    window.orderFrontRegardless()
                    try? await Task.sleep(for: .milliseconds(250))

                    guard let view = window.contentView,
                          let rep = NSBitmapImageRep(
                              bitmapDataPlanes: nil,
                              pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                          )
                    else { window.close(); continue }
                    rep.size = size
                    view.cacheDisplay(in: view.bounds, to: rep)
                    window.close()

                    let url = dir.appendingPathComponent("\(layout.rawValue)-\(stateName)-\(dark ? "dark" : "light").png")
                    if let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: url)) != nil {
                        written += 1
                    }
                }
            }
        }
        return written
    }
}
