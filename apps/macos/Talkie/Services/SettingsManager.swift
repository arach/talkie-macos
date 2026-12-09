//
//  SettingsManager.swift
//  Talkie macOS
//
//  Manages app settings stored in UserDefaults
//  API keys are stored securely in macOS Keychain
//

import Foundation
import Combine
import SwiftUI
import AppKit
import CoreData
import Observation
import TalkieKit

private let logger = Log(.system)

// MARK: - Cached Theme Tokens

/// All theme-derived values calculated once per theme change
/// Eliminates per-access computation for fonts, colors, etc.
struct CachedThemeTokens {
    // MARK: - Font Tokens (UI Chrome)
    var fontXS: Font
    var fontXSMedium: Font
    var fontXSBold: Font
    var fontSM: Font
    var fontSMMedium: Font
    var fontSMBold: Font
    var fontBody: Font
    var fontBodyMedium: Font
    var fontBodyBold: Font
    var fontTitle: Font
    var fontTitleMedium: Font
    var fontTitleBold: Font
    var fontHeadline: Font
    var fontHeadlineMedium: Font
    var fontHeadlineBold: Font
    var fontPageTitle: Font        // 24pt - Main page headers (Home, Stats, etc.)
    var fontDisplay: Font
    var fontDisplayMedium: Font
    var fontStat: Font             // New York serif for stats numbers
    var fontStatLarge: Font        // New York large for hero stats

    // MARK: - Defaults
    static let `default` = CachedThemeTokens(
        fontXS: .system(size: 10),
        fontXSMedium: .system(size: 10, weight: .medium),
        fontXSBold: .system(size: 10, weight: .medium),
        fontSM: .system(size: 11),
        fontSMMedium: .system(size: 11, weight: .medium),
        fontSMBold: .system(size: 11, weight: .medium),
        fontBody: .system(size: 13),
        fontBodyMedium: .system(size: 13, weight: .medium),
        fontBodyBold: .system(size: 13, weight: .semibold),
        fontTitle: .system(size: 15),
        fontTitleMedium: .system(size: 15, weight: .medium),
        fontTitleBold: .system(size: 15, weight: .bold),
        fontHeadline: .system(size: 18),
        fontHeadlineMedium: .system(size: 18, weight: .medium),
        fontHeadlineBold: .system(size: 18, weight: .bold),
        fontPageTitle: .system(size: 24, weight: .medium),
        fontDisplay: .system(size: 32, weight: .regular),
        fontDisplayMedium: .system(size: 32),
        fontStat: .system(size: 20, weight: .regular),
        fontStatLarge: .system(size: 26, weight: .regular)
    )
}

// MARK: - Appearance Mode
enum AppearanceMode: String, CaseIterable, CustomStringConvertible, Codable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var description: String {
        displayName
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

// MARK: - Onboarding & First Run Settings
extension SettingsManager {
    private static let firstLaunchDateKey = "firstLaunchDate"
    private static let onboardingDismissedKey = "onboardingCardsDismissed"

    /// Date when the app was first launched (set automatically on first run)
    var firstLaunchDate: Date? {
        get {
            _ = settingsConfigurationRevision
            return TalkieSettingsConfigurationStore.shared.configuration.onboarding.firstLaunchDate
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.firstLaunchDateKey)
            persistDeclarativeSettings { $0.onboarding.firstLaunchDate = newValue }
        }
    }

    /// Record first launch if not already set
    func recordFirstLaunchIfNeeded() {
        if firstLaunchDate == nil {
            firstLaunchDate = Date()
        }
    }

    /// Number of days since first launch
    var daysSinceFirstLaunch: Int {
        guard let firstLaunch = firstLaunchDate else { return 0 }
        return Calendar.current.dateComponents([.day], from: firstLaunch, to: Date()).day ?? 0
    }

    /// Whether user has dismissed the onboarding cards
    var onboardingCardsDismissed: Bool {
        get {
            _ = settingsConfigurationRevision
            return TalkieSettingsConfigurationStore.shared.configuration.onboarding.onboardingCardsDismissed
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.onboardingDismissedKey)
            persistDeclarativeSettings { $0.onboarding.onboardingCardsDismissed = newValue }
        }
    }

    /// Whether to show onboarding cards on Home screen
    /// Shows for first 3 days unless user dismisses them
    /// In sandbox mode, always shows onboarding (simulates fresh user)
    var shouldShowOnboardingCards: Bool {
        #if DEBUG
        if Self.isSandboxMode {
            return true  // Always show in sandbox mode
        }
        #endif
        return !onboardingCardsDismissed && daysSinceFirstLaunch < 3
    }
}

extension Notification.Name {
    static let helperLifecycleModeChanged = Notification.Name("helperLifecycleModeChanged")
    static let dismissCaptureMarkupHost = Notification.Name("dismissCaptureMarkupHost")
}

// MARK: - Helper Lifecycle Settings
extension SettingsManager {
    private static let agentLifecycleKey = "helperLifecycle.agent"

    /// Lifecycle mode governing TalkieAgent. Default: .alwaysOn.
    var agentLifecycle: HelperLifecycleMode {
        get {
            _ = settingsConfigurationRevision
            let raw = TalkieSettingsConfigurationStore.shared.configuration.helpers.agentLifecycle
            return HelperLifecycleMode(rawValue: raw) ?? TalkieHelper.agent.defaultLifecycleMode
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.agentLifecycleKey)
            persistDeclarativeSettings { $0.helpers.agentLifecycle = newValue.rawValue }
            NotificationCenter.default.post(
                name: .helperLifecycleModeChanged,
                object: nil,
                userInfo: ["helper": TalkieHelper.agent.rawValue, "mode": newValue.rawValue]
            )
        }
    }

    /// Lookup the current lifecycle mode for a given helper.
    /// Helpers without a user-facing setting fall back to their default mode.
    func lifecycleMode(for helper: TalkieHelper) -> HelperLifecycleMode {
        switch helper {
        case .agent: return agentLifecycle
        case .engine: return helper.defaultLifecycleMode
        }
    }
}

// MARK: - Remote Engine Settings
extension SettingsManager {
    /// Whether to use a remote TalkieAgent embedded engine instead of local XPC
    var remoteEngineEnabled: Bool {
        get {
            _ = settingsConfigurationRevision
            return TalkieSettingsConfigurationStore.shared.configuration.remoteEngine.enabled
        }
        set {
            TalkieSharedSettings.set(newValue, forKey: AgentSettingsKey.remoteEngineEnabled)
            persistDeclarativeSettings { $0.remoteEngine.enabled = newValue }
        }
    }

    /// Remote engine hostname (e.g. mac-mini.tail1234.ts.net)
    var remoteEngineHost: String {
        get {
            _ = settingsConfigurationRevision
            return TalkieSettingsConfigurationStore.shared.configuration.remoteEngine.host
        }
        set {
            TalkieSharedSettings.set(newValue, forKey: AgentSettingsKey.remoteEngineHost)
            persistDeclarativeSettings { $0.remoteEngine.host = newValue }
        }
    }

    /// Remote engine port (default: 19821)
    var remoteEnginePort: Int {
        get {
            _ = settingsConfigurationRevision
            return TalkieSettingsConfigurationStore.shared.configuration.remoteEngine.port
        }
        set {
            TalkieSharedSettings.set(newValue, forKey: AgentSettingsKey.remoteEnginePort)
            persistDeclarativeSettings { $0.remoteEngine.port = newValue }
        }
    }
}

// MARK: - Workflow Control Plane Settings
extension SettingsManager {
    /// Whether the built-in Talkie live workflow executor is enabled on this Mac.
    /// Backed by workflows/config.json so it can be managed without the settings UI.
    var workflowControlPlaneEnabled: Bool {
        get {
            _ = workflowControlPlaneConfigRevision
            return WorkflowConfigurationStore.shared.configuration.controlPlane.enabled
        }
        set {
            WorkflowConfigurationStore.shared.updateControlPlane { $0.enabled = newValue }
            workflowControlPlaneConfigRevision += 1
        }
    }

    /// Idle poll interval in seconds when the executor service is armed but not executing work.
    /// Backed by workflows/config.json and clamped to a low-cost minimum.
    var workflowControlPlaneIdlePollInterval: TimeInterval {
        get {
            _ = workflowControlPlaneConfigRevision
            return WorkflowConfigurationStore.shared.configuration.controlPlane.idlePollInterval
        }
        set {
            WorkflowConfigurationStore.shared.updateControlPlane {
                $0.idlePollInterval = max(60, newValue)
            }
            workflowControlPlaneConfigRevision += 1
        }
    }

    /// Stable executor device identifier for the local Mac.
    var workflowControlPlaneDeviceId: String {
        get {
            _ = workflowControlPlaneConfigRevision
            return WorkflowConfigurationStore.shared.configuration.controlPlane.deviceId
        }
        set {
            WorkflowConfigurationStore.shared.updateControlPlane { $0.deviceId = newValue }
            workflowControlPlaneConfigRevision += 1
        }
    }

    var workflowControlPlaneConfigPath: String {
        _ = workflowControlPlaneConfigRevision
        return WorkflowConfigurationStore.shared.displayPath
    }

    func reloadWorkflowControlPlaneConfiguration() {
        WorkflowConfigurationStore.shared.reloadFromDisk()
        workflowControlPlaneConfigRevision += 1
    }

    var hasWorkflowControlPlaneConfiguration: Bool {
        workflowControlPlaneEnabled
    }
}

// MARK: - Sandbox Mode (Debug)
#if DEBUG
extension SettingsManager {
    nonisolated private static let sandboxModeKey = "debugSandboxMode"

    /// Whether sandbox mode is enabled (uses empty database for testing onboarding)
    /// Requires app restart to take effect
    var sandboxMode: Bool {
        get { UserDefaults.standard.bool(forKey: Self.sandboxModeKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.sandboxModeKey) }
    }

    /// Check sandbox mode directly from UserDefaults (for use before SettingsManager init)
    nonisolated static var isSandboxMode: Bool {
        UserDefaults.standard.bool(forKey: sandboxModeKey)
    }
}
#endif

private extension Double {
    func orDefault(_ defaultValue: Double) -> Double {
        self == 0 ? defaultValue : self
    }
}

// MARK: - Accent Color Options
enum AccentColorOption: String, CaseIterable, Codable {
    case system = "system"
    case blue = "blue"
    case purple = "purple"
    case pink = "pink"
    case red = "red"
    case orange = "orange"
    case yellow = "yellow"
    case green = "green"
    case gray = "gray"

    var displayName: String {
        self == .orange ? "Amber" : rawValue.capitalized
    }

    var color: Color? {
        switch self {
        case .system: return nil
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        case .red: return .red
        case .orange: return Accent.solid
        case .yellow: return .yellow
        case .green: return .green
        case .gray: return .gray
        }
    }
}

// MARK: - Font Style Options
enum FontStyleOption: String, CaseIterable, Codable {
    case system = "system"
    case monospace = "monospace"
    case rounded = "rounded"
    case serif = "serif"
    case jetbrainsMono = "jetbrainsMono"
    case geistMono = "geistMono"

    var displayName: String {
        switch self {
        case .system: return "System"
        case .monospace: return "Monospace"
        case .rounded: return "Rounded"
        case .serif: return "Serif"
        case .jetbrainsMono: return "JetBrains Mono"
        case .geistMono: return "Geist Mono"
        }
    }

    var icon: String {
        switch self {
        case .system: return "textformat"
        case .monospace: return "chevron.left.forwardslash.chevron.right"
        case .rounded: return "a.circle"
        case .serif: return "text.book.closed"
        case .jetbrainsMono: return "terminal"
        case .geistMono: return "chevron.left.forwardslash.chevron.right"
        }
    }

    func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        switch self {
        case .system:
            return .system(size: size, weight: weight)
        case .monospace:
            return .system(size: size, weight: weight, design: .monospaced)
        case .rounded:
            return .system(size: size, weight: weight, design: .rounded)
        case .serif:
            return .system(size: size, weight: weight, design: .serif)
        case .jetbrainsMono:
            // JetBrains Mono - falls back to system monospace if not installed
            let fontName: String
            switch weight {
            case .ultraLight, .thin, .light:
                fontName = "JetBrainsMono-Light"
            case .regular:
                fontName = "JetBrainsMono-Regular"
            case .medium:
                fontName = "JetBrainsMono-Medium"
            case .semibold:
                fontName = "JetBrainsMono-SemiBold"
            case .bold, .heavy, .black:
                fontName = "JetBrainsMono-Bold"
            default:
                fontName = "JetBrainsMono-Regular"
            }
            if let _ = NSFont(name: fontName, size: size) {
                return .custom(fontName, size: size)
            }
            // Fallback to system monospace
            return .system(size: size, weight: weight, design: .monospaced)
        case .geistMono:
            // Geist Mono by Vercel - clean, technical aesthetic
            let fontName: String
            switch weight {
            case .ultraLight, .thin, .light, .regular:
                fontName = "GeistMono-Regular"
            case .medium, .semibold, .bold, .heavy, .black:
                fontName = "GeistMono-Medium"
            default:
                fontName = "GeistMono-Regular"
            }
            if let _ = NSFont(name: fontName, size: size) {
                return .custom(fontName, size: size)
            }
            // Fallback to system monospace
            return .system(size: size, weight: weight, design: .monospaced)
        }
    }
}

// MARK: - Font Size Options
/// Design system font sizes - canonical integer sizes, no fractional scaling
/// Each size tier defines proper integer point sizes for crisp rendering
enum FontSizeOption: String, CaseIterable, Codable {
    case small = "small"
    case medium = "medium"
    case large = "large"

    var displayName: String {
        rawValue.capitalized
    }

    var icon: String {
        switch self {
        case .small: return "textformat.size.smaller"
        case .medium: return "textformat.size"
        case .large: return "textformat.size.larger"
        }
    }

    // MARK: - Design System Sizes (integers only, no fractional scaling)

    /// Extra-small: metadata, timestamps, badges
    var xs: CGFloat {
        switch self {
        case .small: return 9
        case .medium: return 10
        case .large: return 11
        }
    }

    /// Small: secondary text, captions, labels
    var sm: CGFloat {
        switch self {
        case .small: return 10
        case .medium: return 11
        case .large: return 12
        }
    }

    /// Body: primary content text
    var body: CGFloat {
        switch self {
        case .small: return 12
        case .medium: return 13
        case .large: return 15
        }
    }

    /// Detail: expanded view text
    var detail: CGFloat {
        switch self {
        case .small: return 13
        case .medium: return 14
        case .large: return 16
        }
    }

    /// Title: headings
    var title: CGFloat {
        switch self {
        case .small: return 14
        case .medium: return 15
        case .large: return 17
        }
    }

    /// Preview font size for the settings label itself
    var previewFontSize: CGFloat { body }

    // Legacy compatibility - maps to a rough scale for existing code
    // that uses `baseSize * scale`. Will produce integer results for common base sizes.
    var scale: CGFloat {
        switch self {
        case .small: return 0.9
        case .medium: return 1.0
        case .large: return 1.15
        }
    }
}

// MARK: - Console Terminal Appearance
enum ConsoleTerminalThemeOption: String, CaseIterable, Codable {
    case graphite = "graphite"
    case tokyoNight = "tokyoNight"
    case nord = "nord"
    case catppuccin = "catppuccin"
    case solarizedLight = "solarizedLight"

    var displayName: String {
        switch self {
        case .graphite: return "Graphite"
        case .tokyoNight: return "Tokyo Night"
        case .nord: return "Nord"
        case .catppuccin: return "Catppuccin"
        case .solarizedLight: return "Solarized Light"
        }
    }

    var description: String {
        switch self {
        case .graphite: return "Quiet charcoal with soft contrast"
        case .tokyoNight: return "Crisp indigo dark with bright syntax"
        case .nord: return "Cool slate blues with restrained accents"
        case .catppuccin: return "Soft mocha palette with warm contrast"
        case .solarizedLight: return "Classic light theme with low glare"
        }
    }

    var previewColors: (bg: Color, fg: Color, accent: Color) {
        switch self {
        case .graphite:
            return (
                Color(red: 0.043, green: 0.067, blue: 0.090),
                Color(red: 0.902, green: 0.929, blue: 0.961),
                Color(red: 0.490, green: 0.769, blue: 1.000)
            )
        case .tokyoNight:
            return (
                Color(red: 0.15, green: 0.17, blue: 0.27),
                Color(red: 0.78, green: 0.84, blue: 0.96),
                Color(red: 0.49, green: 0.66, blue: 0.98)
            )
        case .nord:
            return (
                Color(red: 0.18, green: 0.20, blue: 0.25),
                Color(red: 0.85, green: 0.88, blue: 0.91),
                Color(red: 0.53, green: 0.75, blue: 0.82)
            )
        case .catppuccin:
            return (
                Color(red: 0.14, green: 0.14, blue: 0.21),
                Color(red: 0.80, green: 0.84, blue: 0.96),
                Color(red: 0.54, green: 0.67, blue: 0.94)
            )
        case .solarizedLight:
            return (
                Color(red: 0.99, green: 0.96, blue: 0.89),
                Color(red: 0.35, green: 0.43, blue: 0.46),
                Color(red: 0.15, green: 0.55, blue: 0.82)
            )
        }
    }

    var backgroundColor: Color { previewColors.bg }
    var foregroundColor: Color { previewColors.fg }

}

/// Light/dark behavior for the embedded terminal palette. Auto follows
/// the app's effective appearance — the selected theme in dark, the
/// light palette in light — the same pairing Ghostty models with
/// `theme = light:…,dark:…`.
enum ConsoleTerminalModeOption: String, CaseIterable, Codable {
    case light = "light"
    case dark = "dark"
    case auto = "auto"

    var displayName: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .auto: return "Auto"
        }
    }

    var description: String {
        switch self {
        case .light: return "Always"
        case .dark: return "Always"
        case .auto: return "Follow app"
        }
    }
}

/// Login shells offered for Talkie's embedded terminal sessions. Only
/// options actually installed on this Mac are surfaced in Settings.
enum TerminalShellOption: String, CaseIterable, Codable {
    case zsh = "zsh"
    case bash = "bash"
    case fish = "fish"
    case nushell = "nushell"

    var displayName: String {
        switch self {
        case .zsh: return "zsh"
        case .bash: return "bash"
        case .fish: return "fish"
        case .nushell: return "nushell"
        }
    }

    var description: String {
        switch self {
        case .zsh: return "macOS default"
        case .bash: return "The classic"
        case .fish: return "Friendly interactive shell"
        case .nushell: return "Structured pipelines"
        }
    }

    private var candidatePaths: [String] {
        switch self {
        case .zsh: return ["/bin/zsh"]
        case .bash: return ["/opt/homebrew/bin/bash", "/bin/bash"]
        case .fish: return ["/opt/homebrew/bin/fish", "/usr/local/bin/fish"]
        case .nushell: return ["/opt/homebrew/bin/nu", "/usr/local/bin/nu"]
        }
    }

    var resolvedPath: String? {
        candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var isAvailable: Bool { resolvedPath != nil }

    /// The Talkie shell init script both uses zsh syntax and ends in
    /// `exec /bin/zsh -i` — any other shell that sources it becomes zsh.
    /// Only zsh gets it; every other choice launches clean.
    var supportsTalkieInitScript: Bool {
        self == .zsh
    }

    static var availableOptions: [TerminalShellOption] {
        let installed = allCases.filter(\.isAvailable)
        return installed.isEmpty ? [.zsh] : installed
    }
}

enum ConsoleTerminalFontOption: String, CaseIterable, Codable {
    case monaspaceNeon = "monaspaceNeon"
    case jetbrainsMono = "jetbrainsMono"
    case geistMono = "geistMono"
    case sfMono = "sfMono"
    case menlo = "menlo"

    var displayName: String {
        switch self {
        case .monaspaceNeon: return "Monaspace Neon"
        case .jetbrainsMono: return "JetBrains Mono"
        case .geistMono: return "Geist Mono"
        case .sfMono: return "SF Mono"
        case .menlo: return "Menlo"
        }
    }

    var description: String {
        switch self {
        case .monaspaceNeon: return "Textured and elegant"
        case .jetbrainsMono: return "Sharp and familiar"
        case .geistMono: return "Clean and compact"
        case .sfMono: return "Native macOS mono"
        case .menlo: return "Reliable system fallback"
        }
    }

    var isAvailable: Bool {
        NSFont(name: fontFamilyName, size: 13) != nil
    }

    static var availableOptions: [ConsoleTerminalFontOption] {
        let installed = allCases.filter { $0.isAvailable }
        return installed.isEmpty ? [.menlo] : installed
    }

    static var recommendedDefault: ConsoleTerminalFontOption {
        let preferredOrder: [ConsoleTerminalFontOption] = [
            .monaspaceNeon,
            .jetbrainsMono,
            .geistMono,
            .sfMono,
            .menlo
        ]

        return preferredOrder.first(where: \.isAvailable) ?? .menlo
    }

    var fontFamilyName: String {
        switch self {
        case .monaspaceNeon: return "Monaspace Neon"
        case .jetbrainsMono: return "JetBrains Mono"
        case .geistMono: return "Geist Mono"
        case .sfMono: return "SF Mono"
        case .menlo: return "Menlo"
        }
    }

    /// Family Ghostty should load — the chosen face, or the first installed fallback.
    var ghosttyFontFamilyName: String {
        isAvailable ? fontFamilyName : Self.recommendedDefault.fontFamilyName
    }

}

enum ConsoleTerminalFontSizeOption: String, CaseIterable, Codable {
    case dense = "dense"
    case compact = "compact"
    case regular = "regular"
    case comfortable = "comfortable"

    var displayName: String {
        switch self {
        case .dense: return "Dense"
        case .compact: return "Compact"
        case .regular: return "Regular"
        case .comfortable: return "Comfortable"
        }
    }

    var description: String {
        "\(Int(pointSize)) pt"
    }

    var pointSize: Double {
        switch self {
        case .dense: return 10
        case .compact: return 11
        case .regular: return 12
        case .comfortable: return 13
        }
    }
}

@MainActor @Observable
final class SettingsManager {
    static let shared = SettingsManager()
    @ObservationIgnored private var coreSettingsChanges: AnyCancellable?

    // MARK: - Batch Update Flag (prevents cascade Theme.refresh() calls)

    /// When true, skip Theme.refresh() in property didSets (call once at end of batch)
    @ObservationIgnored private var isBatchingUpdates = false

    // MARK: - Cached Theme Tokens (calculated once per theme change)

    /// All computed font/color values - recalculated only when theme changes
    @ObservationIgnored private(set) var cachedTokens: CachedThemeTokens = .default

    /// Revision counter so @Observable tracks the file-backed declarative settings.
    private(set) var settingsConfigurationRevision: Int = 0

    /// Bumped when ThemeOverlayStore hot-reloads an external appearance edit
    /// (config.json or theme-overlay.json changed on disk). The app root keys
    /// its identity on this so every Theme.current reader repaints.
    private(set) var externalThemeReloadRevision: Int = 0

    func noteExternalThemeReload() {
        externalThemeReloadRevision += 1
    }

    /// Revision counter so @Observable tracks the file-backed workflow control plane settings.
    private(set) var workflowControlPlaneConfigRevision: Int = 0

    // MARK: - Appearance Settings (UserDefaults - device-specific)

    private let appearanceModeKey = "appearanceMode"
    private let accentColorKey = "accentColor"
    private let uiFontStyleKey = "uiFontStyle"
    private let contentFontStyleKey = "contentFontStyle"
    private let fontSizeKey = "fontSize"  // Legacy, maps to uiFontSize
    private let uiFontSizeKey = "uiFontSize"
    private let contentFontSizeKey = "contentFontSize"
    private let consoleTerminalThemeKey = "consoleTerminalTheme"
    private let consoleTerminalFontKey = "consoleTerminalFont"
    private let consoleTerminalFontSizeKey = "consoleTerminalFontSize"
    private let terminalDefaultShellKey = "terminalDefaultShell"
    private let terminalStartDirectoryKey = "terminalStartDirectory"
    private let consoleTerminalModeKey = "consoleTerminalMode"
    private let uiAllCapsKey = "uiAllCaps"
    private let enableGlassEffectsKey = "enableGlassEffects"
    private let homeLayoutConfigKey = "homeLayoutConfig"
    private let composeLLMProviderIdKey = "composeLLMProviderId"
    private let composeLLMModelIdKey = "composeLLMModelId"
    private let composeAssistantPromptKey = "composeAssistantPrompt"

    nonisolated static let defaultComposeAssistantPrompt = """
        You are helping edit transcribed speech. Apply the user's instruction to transform the text.
        Return only the transformed text, nothing else. Preserve the original meaning unless asked otherwise.
        """

    var settingsConfigurationPath: String {
        _ = settingsConfigurationRevision
        return TalkieSettingsConfigurationStore.shared.displayPath
    }

    func reloadDeclarativeSettingsFromDisk() {
        TalkieSettingsConfigurationStore.shared.reloadFromDisk()
        applyDeclarativeSettingsConfiguration(TalkieSettingsConfigurationStore.shared.configuration)
        settingsConfigurationRevision += 1
    }

    private func persistDeclarativeSettings(_ update: (inout TalkieSettingsConfiguration) -> Void) {
        TalkieSettingsConfigurationStore.shared.update(update)
        settingsConfigurationRevision += 1
    }

    private func applyDeclarativeSettingsConfiguration(_ declarativeSettings: TalkieSettingsConfiguration) {
        isBatchingUpdates = true

        firstLaunchDate = declarativeSettings.onboarding.firstLaunchDate
        onboardingCardsDismissed = declarativeSettings.onboarding.onboardingCardsDismissed
        remoteEngineEnabled = declarativeSettings.remoteEngine.enabled
        remoteEngineHost = declarativeSettings.remoteEngine.host
        remoteEnginePort = declarativeSettings.remoteEngine.port

        appearanceMode = declarativeSettings.appearance.mode
        accentColor = declarativeSettings.appearance.accentColor
        enableGlassEffects = declarativeSettings.appearance.enableGlassEffects
        uiFontStyle = declarativeSettings.appearance.uiFontStyle
        contentFontStyle = declarativeSettings.appearance.contentFontStyle
        uiFontSize = declarativeSettings.appearance.uiFontSize
        contentFontSize = declarativeSettings.appearance.contentFontSize
        consoleTerminalTheme = declarativeSettings.appearance.consoleTerminalTheme
        consoleTerminalFont = declarativeSettings.appearance.consoleTerminalFont
        consoleTerminalFontSize = declarativeSettings.appearance.consoleTerminalFontSize
        // UserDefaults-only (the declarative Appearance struct decodes
        // strictly — new fields there would invalidate existing files).
        terminalDefaultShell = UserDefaults.standard.string(forKey: "terminalDefaultShell")
            .flatMap(TerminalShellOption.init(rawValue:)) ?? .zsh
        let storedTerminalDirectory = UserDefaults.standard.string(forKey: "terminalStartDirectory") ?? ""
        terminalStartDirectory = storedTerminalDirectory.isEmpty ? "~/dev/talkie" : storedTerminalDirectory
        consoleTerminalMode = UserDefaults.standard.string(forKey: "consoleTerminalMode")
            .flatMap(ConsoleTerminalModeOption.init(rawValue:)) ?? .auto
        uiAllCaps = declarativeSettings.appearance.uiAllCaps

        var loadedLayout = declarativeSettings.home.layout
        loadedLayout.migrateForNewFeatures()
        homeLayoutConfig = loadedLayout
        composeLLMProviderId = declarativeSettings.compose.providerId
        composeLLMModelId = declarativeSettings.compose.modelId
        _composeAssistantPrompt = declarativeSettings.compose.assistantPrompt

        saveTranscriptsLocally = declarativeSettings.localFiles.saveTranscriptsLocally
        transcriptsFolderPath = declarativeSettings.localFiles.transcriptsFolderPath
        saveAudioLocally = declarativeSettings.localFiles.saveAudioLocally
        audioFolderPath = declarativeSettings.localFiles.audioFolderPath

        autoRunWorkflowsEnabled = declarativeSettings.workflow.autoRunEnabled
        extensionsFrameworkEnabled = declarativeSettings.bridge.extensionsFrameworkEnabled
        autoStartBridge = declarativeSettings.bridge.autoStartBridge
        talkieServerEnabled = declarativeSettings.bridge.talkieServerEnabled
        talkieGatewayEnabled = declarativeSettings.bridge.talkieGatewayEnabled
        talkieClaudeSessionsEnabled = declarativeSettings.bridge.talkieClaudeSessionsEnabled
        companionShortcutModeEnabled = declarativeSettings.bridge.shortcutBoardEnabled
        companionShortcutSlots = Self.normalizedCompanionShortcutSlots(declarativeSettings.resolvedShortcutSlots())
        askOnInterstitialDismiss = declarativeSettings.interstitial.askOnDismiss
        llmCostTier = declarativeSettings.models.llmCostTier
        jsonExportSchedule = declarativeSettings.audio.jsonExportSchedule
        playbackVolume = declarativeSettings.audio.playbackVolume
        selectedTTSVoiceId = declarativeSettings.audio.selectedTTSVoiceId
        selectedModel = declarativeSettings.models.selectedModel
        liveTranscriptionModelId = declarativeSettings.models.liveTranscriptionModelId
        captureHUDPosition = declarativeSettings.capture.hudPosition
        preferredScreenshotLauncher = declarativeSettings.capture.screenshotLauncher
        screenshotCapturePreset = declarativeSettings.capture.screenshotCapturePreset
        screenRecordingQualityPreset = declarativeSettings.capture.screenRecordingQuality
        screenRecordingMaxDurationSeconds = declarativeSettings.capture.screenRecordingMaxDurationSeconds
        cameraBubbleSize = declarativeSettings.camera.bubbleSize
        cameraQuality = declarativeSettings.camera.quality
        cameraVideoCodec = declarativeSettings.camera.videoCodec
        cameraDeviceID = declarativeSettings.camera.deviceID
        cameraMaxClipDuration = declarativeSettings.camera.maxClipDuration
        settingsSidebarIconsOnly = declarativeSettings.ui.settingsSidebarIconsOnly
        useCalendarWidget = declarativeSettings.developer.useCalendarWidget
        voiceCommandConfidenceThreshold = declarativeSettings.developer.voiceCommandConfidenceThreshold

        isBatchingUpdates = false
        Theme.refresh()
        applyDesignConfig()
    }

    /// Whether to use light/thin font weights (for sharp aesthetics)
    var useLightFonts: Bool {
        false
    }

    /// Current glass depth based on theme
    var currentGlassDepth: GlassDepth {
        .subtle
    }

    /// Current corner radius multiplier based on theme
    var currentCornerRadiusMultiplier: CGFloat {
        0.5
    }

    /// Current border width based on theme
    var currentBorderWidth: CGFloat {
        1.0
    }

    /// Whether currently in dark mode (respects manual override)
    var isDarkMode: Bool {
        switch appearanceMode {
        case .dark: return true
        case .light: return false
        case .system: return isSystemDarkMode
        }
    }

    /// Check if system is in dark mode
    var isSystemDarkMode: Bool {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    var appearanceMode: AppearanceMode {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: appearanceModeKey)
            TalkieSharedSettings.set(appearanceMode.rawValue, forKey: AgentSettingsKey.appearanceMode)
            persistDeclarativeSettings { $0.appearance.mode = appearanceMode }
            if !isBatchingUpdates { Theme.refresh() }
            applyAppearanceMode()
        }
    }

    var accentColor: AccentColorOption {
        didSet {
            UserDefaults.standard.set(accentColor.rawValue, forKey: accentColorKey)
            persistDeclarativeSettings { $0.appearance.accentColor = accentColor }
        }
    }

    /// Resolved accent color for UI elements (toggles, buttons, etc.)
    var resolvedAccentColor: Color {
        accentColor.color ?? .accentColor
    }

    /// Whether glass effects are enabled (requires restart to take effect)
    var enableGlassEffects: Bool {
        didSet {
            UserDefaults.standard.set(enableGlassEffects, forKey: enableGlassEffectsKey)
            persistDeclarativeSettings { $0.appearance.enableGlassEffects = enableGlassEffects }
        }
    }

    /// Check if glass setting differs from current runtime (needs restart)
    var glassEffectsNeedsRestart: Bool {
        enableGlassEffects != GlassConfig.enableGlassEffects
    }

    /// Font style for UI chrome: labels, headers, buttons, badges, navigation
    var uiFontStyle: FontStyleOption {
        didSet {
            UserDefaults.standard.set(uiFontStyle.rawValue, forKey: uiFontStyleKey)
            persistDeclarativeSettings { $0.appearance.uiFontStyle = uiFontStyle }
            if !isBatchingUpdates { Theme.refresh() }
        }
    }

    /// Font style for content: transcripts, notes, markdown, user-generated text
    var contentFontStyle: FontStyleOption {
        didSet {
            UserDefaults.standard.set(contentFontStyle.rawValue, forKey: contentFontStyleKey)
            persistDeclarativeSettings { $0.appearance.contentFontStyle = contentFontStyle }
            if !isBatchingUpdates { Theme.refresh() }
        }
    }

    /// Legacy accessor - maps to uiFontStyle for backwards compatibility
    var fontStyle: FontStyleOption {
        get { uiFontStyle }
        set { uiFontStyle = newValue }
    }

    /// UI chrome font size (labels, headers, buttons, badges)
    var uiFontSize: FontSizeOption {
        didSet {
            UserDefaults.standard.set(uiFontSize.rawValue, forKey: uiFontSizeKey)
            persistDeclarativeSettings { $0.appearance.uiFontSize = uiFontSize }
            if !isBatchingUpdates { Theme.refresh() }
        }
    }

    /// Content font size (transcripts, notes, markdown)
    var contentFontSize: FontSizeOption {
        didSet {
            UserDefaults.standard.set(contentFontSize.rawValue, forKey: contentFontSizeKey)
            persistDeclarativeSettings { $0.appearance.contentFontSize = contentFontSize }
            if !isBatchingUpdates { Theme.refresh() }
        }
    }

    /// Global terminal theme for Talkie's embedded Ghostty surfaces.
    var consoleTerminalTheme: ConsoleTerminalThemeOption {
        didSet {
            UserDefaults.standard.set(consoleTerminalTheme.rawValue, forKey: consoleTerminalThemeKey)
            persistDeclarativeSettings { $0.appearance.consoleTerminalTheme = consoleTerminalTheme }
        }
    }

    /// Global terminal font family for Talkie's embedded Ghostty surfaces.
    var consoleTerminalFont: ConsoleTerminalFontOption {
        didSet {
            UserDefaults.standard.set(consoleTerminalFont.rawValue, forKey: consoleTerminalFontKey)
            persistDeclarativeSettings { $0.appearance.consoleTerminalFont = consoleTerminalFont }
        }
    }

    var effectiveConsoleTerminalFont: ConsoleTerminalFontOption {
        consoleTerminalFont.isAvailable ? consoleTerminalFont : ConsoleTerminalFontOption.recommendedDefault
    }

    /// Global terminal font size for Talkie's embedded Ghostty surfaces.
    var consoleTerminalFontSize: ConsoleTerminalFontSizeOption {
        didSet {
            UserDefaults.standard.set(consoleTerminalFontSize.rawValue, forKey: consoleTerminalFontSizeKey)
            persistDeclarativeSettings { $0.appearance.consoleTerminalFontSize = consoleTerminalFontSize }
        }
    }

    var consoleTerminalAppearance: ManagedAgentTerminalAppearance {
        .init(
            theme: consoleTerminalTheme,
            fontSize: consoleTerminalFontSize.pointSize,
            fontFamilyName: effectiveConsoleTerminalFont.ghosttyFontFamilyName
        )
    }

    /// Light/dark behavior for the embedded terminal palette.
    var consoleTerminalMode: ConsoleTerminalModeOption {
        didSet { UserDefaults.standard.set(consoleTerminalMode.rawValue, forKey: consoleTerminalModeKey) }
    }

    /// The palette to render given the surface's effective color scheme.
    /// The theme cards are the dark pick; Solarized Light is the light
    /// palette (the only light one in the set today). A selected light
    /// theme falls back to Graphite when a dark palette is required.
    func resolvedConsoleTerminalTheme(isDark: Bool) -> ConsoleTerminalThemeOption {
        let darkPick: ConsoleTerminalThemeOption =
            consoleTerminalTheme == .solarizedLight ? .graphite : consoleTerminalTheme
        switch consoleTerminalMode {
        case .light: return .solarizedLight
        case .dark: return darkPick
        case .auto: return isDark ? darkPick : .solarizedLight
        }
    }

    func consoleTerminalAppearance(isDark: Bool) -> ManagedAgentTerminalAppearance {
        .init(
            theme: resolvedConsoleTerminalTheme(isDark: isDark),
            fontSize: consoleTerminalFontSize.pointSize
        )
    }

    /// Default shell for new embedded terminal sessions (the ⌃` drawer).
    /// Applied the next time a session boots.
    var terminalDefaultShell: TerminalShellOption {
        didSet { UserDefaults.standard.set(terminalDefaultShell.rawValue, forKey: terminalDefaultShellKey) }
    }

    var effectiveTerminalShell: TerminalShellOption {
        terminalDefaultShell.isAvailable ? terminalDefaultShell : .zsh
    }

    /// Starting directory for new embedded terminal sessions. Stored with
    /// the tilde unexpanded; the launch path expands it.
    var terminalStartDirectory: String {
        didSet { UserDefaults.standard.set(terminalStartDirectory, forKey: terminalStartDirectoryKey) }
    }

    /// Whether UI chrome labels should be ALL CAPS (tactical style)
    var uiAllCaps: Bool {
        didSet {
            UserDefaults.standard.set(uiAllCaps, forKey: uiAllCapsKey)
            persistDeclarativeSettings { $0.appearance.uiAllCaps = uiAllCaps }
        }
    }

    /// Home screen layout configuration
    var homeLayoutConfig: HomeLayoutConfig {
        didSet {
            if let data = try? JSONEncoder().encode(homeLayoutConfig) {
                UserDefaults.standard.set(data, forKey: homeLayoutConfigKey)
            }
            persistDeclarativeSettings { $0.home.layout = homeLayoutConfig }
        }
    }

    /// Preferred LLM provider for Compose/Interstitial rewrite actions.
    var composeLLMProviderId: String? {
        didSet {
            if let value = composeLLMProviderId, !value.isEmpty {
                UserDefaults.standard.set(value, forKey: composeLLMProviderIdKey)
            } else {
                UserDefaults.standard.removeObject(forKey: composeLLMProviderIdKey)
            }
            persistDeclarativeSettings { $0.compose.providerId = composeLLMProviderId }
        }
    }

    /// Preferred LLM model for Compose/Interstitial rewrite actions.
    var composeLLMModelId: String? {
        didSet {
            if let value = composeLLMModelId, !value.isEmpty {
                UserDefaults.standard.set(value, forKey: composeLLMModelIdKey)
            } else {
                UserDefaults.standard.removeObject(forKey: composeLLMModelIdKey)
            }
            persistDeclarativeSettings { $0.compose.modelId = composeLLMModelId }
        }
    }

    /// Personality/system prompt used by Compose/Interstitial rewrite actions.
    var composeAssistantPrompt: String {
        get {
            let raw = _composeAssistantPrompt
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? SettingsManager.defaultComposeAssistantPrompt : raw
        }
        set {
            _composeAssistantPrompt = newValue
            UserDefaults.standard.set(newValue, forKey: composeAssistantPromptKey)
            persistDeclarativeSettings { $0.compose.assistantPrompt = newValue }
        }
    }
    private var _composeAssistantPrompt: String = SettingsManager.defaultComposeAssistantPrompt

    /// Text case for UI labels - nil unless all caps is enabled
    var uiTextCase: Text.Case? {
        // User override takes precedence
        if uiAllCaps { return .uppercase }
        return nil
    }

    /// Legacy accessor - maps to uiFontSize for backwards compatibility
    var fontSize: FontSizeOption {
        get { uiFontSize }
        set { uiFontSize = newValue }
    }

    /// Get a UI font with the current style and size settings applied
    func themedFont(baseSize: CGFloat, weight: Font.Weight = .regular) -> Font {
        let scaledSize = baseSize * uiFontSize.scale
        return uiFontStyle.font(size: scaledSize, weight: weight)
    }

    /// Get a content font with the current style and size settings applied
    func contentFont(baseSize: CGFloat, weight: Font.Weight = .regular) -> Font {
        let scaledSize = baseSize * contentFontSize.scale
        return contentFontStyle.font(size: scaledSize, weight: weight)
    }

    // MARK: - UI Font Tokens (Cached - calculated once per theme change)
    // For UI chrome: labels, headers, buttons, badges, navigation
    // Uses uiFontStyle (themed/branded)

    /// Extra small UI text - labels, badges (10pt base)
    var fontXS: Font { cachedTokens.fontXS }
    var fontXSMedium: Font { cachedTokens.fontXSMedium }
    var fontXSBold: Font { cachedTokens.fontXSBold }

    /// Small UI text - secondary info, metadata (11pt base)
    var fontSM: Font { cachedTokens.fontSM }
    var fontSMMedium: Font { cachedTokens.fontSMMedium }
    var fontSMBold: Font { cachedTokens.fontSMBold }

    /// Body UI text - primary UI elements (13pt base)
    var fontBody: Font { cachedTokens.fontBody }
    var fontBodyMedium: Font { cachedTokens.fontBodyMedium }
    var fontBodyBold: Font { cachedTokens.fontBodyBold }

    /// Title UI text - section headers (15pt base)
    var fontTitle: Font { cachedTokens.fontTitle }
    var fontTitleMedium: Font { cachedTokens.fontTitleMedium }
    var fontTitleBold: Font { cachedTokens.fontTitleBold }

    /// Headline UI text - large headers (18pt base)
    var fontHeadline: Font { cachedTokens.fontHeadline }
    var fontHeadlineMedium: Font { cachedTokens.fontHeadlineMedium }
    var fontHeadlineBold: Font { cachedTokens.fontHeadlineBold }

    /// Page title - main page headers (24pt base, light for glass themes)
    var fontPageTitle: Font { cachedTokens.fontPageTitle }

    /// Display UI text - hero elements (32pt base)
    var fontDisplay: Font { cachedTokens.fontDisplay }
    var fontDisplayMedium: Font { cachedTokens.fontDisplayMedium }

    /// Stats - New York serif for numbers
    var fontStat: Font { cachedTokens.fontStat }
    var fontStatLarge: Font { cachedTokens.fontStatLarge }

    // MARK: - Theme Color Tokens
    // Returns themed colors based on active theme, falls back to system colors

    /// Primary background
    var tacticalBackground: Color {
        Surface.canvas
    }

    /// Secondary background (slightly lighter/darker)
    var tacticalBackgroundSecondary: Color {
        Surface.canvasAlt
    }

    /// Tertiary background for cards/panels
    var tacticalBackgroundTertiary: Color {
        Surface.surface
    }

    /// Primary text
    var tacticalForeground: Color {
        Ink.primary
    }

    /// Secondary text
    var tacticalForegroundSecondary: Color {
        Ink.muted
    }

    /// Muted text for timestamps, metadata
    var tacticalForegroundMuted: Color {
        Ink.faint
    }

    /// Divider/border color
    var tacticalDivider: Color {
        Stroke.faint
    }

    // MARK: - Content Font Tokens
    // For user content: transcripts, notes, markdown, AI results
    // Uses contentFontStyle (optimized for readability)

    /// Small content text - footnotes, captions (10pt base)
    var contentFontSM: Font { contentFont(baseSize: 10, weight: .regular) }
    var contentFontSMMedium: Font { contentFont(baseSize: 10, weight: .medium) }

    /// Body content text - main transcripts, notes (13pt base)
    var contentFontBody: Font { contentFont(baseSize: 13, weight: .regular) }
    var contentFontBodyMedium: Font { contentFont(baseSize: 13, weight: .medium) }
    var contentFontBodyBold: Font { contentFont(baseSize: 13, weight: .bold) }

    /// Large content text - summaries, key points (15pt base)
    var contentFontLarge: Font { contentFont(baseSize: 15, weight: .regular) }
    var contentFontLargeMedium: Font { contentFont(baseSize: 15, weight: .medium) }
    var contentFontLargeBold: Font { contentFont(baseSize: 15, weight: .bold) }

    // MARK: - Surface System (Appearance-Aware)
    // Layered background surfaces from deepest to topmost
    // Adapts to light/dark appearance mode

    /// Surface Level 0: Window/App background (deepest layer)
    var surfaceBase: Color {
        Surface.canvas
    }

    /// Surface Level 1: Primary content areas (slightly elevated)
    var surface1: Color {
        Surface.canvasAlt
    }

    /// Surface Level 2: Cards, panels, modals (more elevated)
    var surface2: Color {
        Surface.surface
    }

    /// Surface Level 3: Elevated elements (popovers, tooltips, menus)
    var surface3: Color {
        Surface.surface
    }

    /// Surface Overlay: Tint for depth effect
    var surfaceOverlay: Color {
        isDarkMode ? Color.black.opacity(0.12) : Color.black.opacity(0.04)
    }

    /// Surface Gradient: Subtle top highlight
    var surfaceGradientTop: Color {
        isDarkMode ? Color.white.opacity(0.02) : Color.white.opacity(0.5)
    }

    /// Modal backdrop color - darkens content behind modals/overlays
    /// Use with .opacity(0.4-0.7) depending on desired dimming
    var modalBackdrop: Color {
        // Both modes use black for dimming, but light mode needs slightly more opacity
        // to achieve the same visual effect against light backgrounds
        Color.black
    }

    /// Standard modal backdrop with appropriate opacity for current mode
    var modalBackdropStandard: Color {
        isDarkMode ? Color.black.opacity(0.4) : Color.black.opacity(0.5)
    }

    /// Heavy modal backdrop for drop zones, loading states
    var modalBackdropHeavy: Color {
        isDarkMode ? Color.black.opacity(0.7) : Color.black.opacity(0.75)
    }

    /// Text/Input background (slightly elevated from base)
    var surfaceInput: Color {
        Surface.surface
    }

    // MARK: - Interactive Surface States (Appearance-Aware Solid Colors)
    // These are used as overlays on known backgrounds, so we pre-compute the blend result

    /// Hover state overlay - dark: 0.05+0.05=0.10, light: 0.95-0.05=0.90
    var surfaceHover: Color {
        Surface.canvasAlt
    }

    /// Active/pressed state overlay
    var surfaceActive: Color {
        Surface.surface
    }

    /// Selected state overlay
    var surfaceSelected: Color {
        Accent.wash
    }

    /// Alternating row background (for lists)
    var surfaceAlternate: Color {
        Surface.canvasAlt
    }

    // MARK: - Semantic Surface Colors

    /// Success background tint
    var surfaceSuccess: Color {
        Color.green.opacity(0.08)
    }

    /// Warning background tint
    var surfaceWarning: Color {
        Color.orange.opacity(0.1)
    }

    /// Error background tint
    var surfaceError: Color {
        Color.red.opacity(0.1)
    }

    /// Info background tint
    var surfaceInfo: Color {
        Color.blue.opacity(0.1)
    }

    // MARK: - Border & Divider Colors (Appearance-Aware Solid Colors)

    /// Default border (subtle) - dark: ~0.13 (8% of white on 0.05), light: ~0.87 (8% of black on 0.95)
    var borderDefault: Color {
        Stroke.normal
    }

    /// Strong border (more visible) - dark: ~0.20 (15% of white on 0.05), light: ~0.80
    var borderStrong: Color {
        Stroke.strong
    }

    /// Divider for separating content - dark: ~0.11 (6% of white on 0.05), light: ~0.89
    var divider: Color {
        Stroke.faint
    }

    /// Success border
    var borderSuccess: Color {
        Color.green.opacity(0.25)
    }

    /// Ready/info border
    var borderInfo: Color {
        Color.blue.opacity(0.3)
    }

    // MARK: - Status Colors (Solid Pre-computed)

    var statusActive: Color { Color.green }
    // blue*0.7 ≈ (0, 0, 0.7)
    var statusReady: Color { Color(red: 0, green: 0.35, blue: 0.7) }
    // secondary*0.4 ≈ dark: 0.24, light: 0.60
    var statusOffline: Color {
        isDarkMode ? Color(white: 0.24) : Color(white: 0.60)
    }
    var statusWarning: Color { Color.orange }
    // red*0.7 ≈ (0.7, 0, 0)
    var statusError: Color { Color(red: 0.7, green: 0, blue: 0) }

    // MARK: - Shadow Intensities (Solid Pre-computed)
    // These are semi-transparent by nature (shadows need to blend), but we can optimize
    // by using appearance-aware solid colors when the background is known

    var shadowLight: Color { Color(white: 0, opacity: 0.04) }
    var shadowMedium: Color { Color(white: 0, opacity: 0.08) }
    var shadowStrong: Color { Color(white: 0, opacity: 0.15) }

    // MARK: - Typography Tokens

    /// Monospaced fonts for technical data
    var monoXS: Font { .system(size: 7, weight: .semibold, design: .monospaced) }
    var monoSM: Font { .system(size: 9, weight: .medium, design: .monospaced) }
    var monoBody: Font { .system(size: 12, weight: .medium, design: .monospaced) }
    var monoLarge: Font { .system(size: 14, weight: .medium, design: .monospaced) }

    /// Tracking values
    var trackingTight: CGFloat { 0.3 }
    var trackingNormal: CGFloat { 0.5 }
    var trackingWide: CGFloat { 0.8 }
    var trackingExtraWide: CGFloat { 1.5 }

    // MARK: - Spec/Label Colors (Appearance-Aware Solid Colors for data displays)

    // secondary*0.5 ≈ dark: 0.30, light: 0.70
    var specLabelColor: Color {
        isDarkMode ? Color(white: 0.30) : Color(white: 0.70)
    }
    // primary*0.85 ≈ dark: 0.85, light: 0.15
    var specValueColor: Color {
        isDarkMode ? Color(white: 0.85) : Color(white: 0.15)
    }
    // secondary*0.6 ≈ dark: 0.36, light: 0.64
    var specUnitColor: Color {
        isDarkMode ? Color(white: 0.36) : Color(white: 0.64)
    }

    // MARK: - Midnight Theme Colors (Appearance-Aware, Solid Colors)
    // Uses pre-computed solid colors instead of opacity blending for performance
    // Used for Models page and premium UI sections

    /// Midnight base: Background
    var midnightBase: Color {
        isDarkMode ? Color(white: 0.04) : Color(white: 0.98)
    }

    /// Midnight surface: Slightly elevated cards (dark: 0.04+0.02=0.06, light: 0.98-0.02=0.96)
    var midnightSurface: Color { Theme.current.surfaceBase }

    /// Midnight surface hover: Mouse hover state
    var midnightSurfaceHover: Color {
        isDarkMode ? Color(white: 0.09) : Color(white: 0.93)
    }

    /// Midnight surface elevated: Expanded states
    var midnightSurfaceElevated: Color { Theme.current.surface1 }

    /// Midnight border: Subtle card outlines
    var midnightBorder: Color { Theme.current.borderSubtle }

    /// Midnight border active: Expanded/focused states
    var midnightBorderActive: Color { Theme.current.divider }

    /// Midnight text primary: High contrast
    var midnightTextPrimary: Color { Theme.current.foreground }

    /// Midnight text secondary: Muted labels
    var midnightTextSecondary: Color { Theme.current.foregroundSecondary }

    /// Midnight text tertiary: Very subtle hints
    var midnightTextTertiary: Color { Theme.current.foregroundSecondary }

    /// Midnight accent bar: Section header vertical accent (default)
    var midnightAccentBar: Color { Theme.current.foregroundSecondary }

    /// Section accent: Local Models - Purple/violet
    var midnightAccentLocalModels: Color { Theme.current.foregroundSecondary }

    /// Section accent: Speech-to-Text - Green
    var midnightAccentSTT: Color { Theme.current.foregroundSecondary }

    /// Section accent: Cloud Providers - Blue
    var midnightAccentCloud: Color { Theme.current.foregroundSecondary }

    /// Midnight recommended badge background
    var midnightBadgeRecommended: Color { Theme.current.surface1 }
    /// Midnight recommended badge border
    var midnightBadgeRecommendedBorder: Color { Theme.current.borderSubtle }
    var midnightBadgeRecommendedText: Color { Theme.current.foregroundSecondary }

    /// Midnight active status
    var midnightStatusActive: Color { Theme.current.accent }

    /// Midnight ready status
    var midnightStatusReady: Color { Theme.current.foregroundSecondary }

    /// Midnight download button
    var midnightButtonPrimary: Color { Theme.current.surface1 }

    /// Midnight download button hover
    var midnightButtonHover: Color { Theme.current.surface2 }

    // MARK: - Legacy Aliases (for backwards compatibility)
    // TODO: Migrate views to use new surface tokens, then remove these

    var cardBackground: Color { surface2 }
    var cardBackgroundHover: Color { surface3 }
    var cardBackgroundDark: Color { surfaceOverlay }
    var cardBorderDefault: Color { borderDefault }
    var cardBorderActive: Color { borderSuccess }
    var cardBorderReady: Color { borderInfo }
    var specDividerOpacity: Double { 0.08 }

    /// Apply theme configuration to TalkieKit's global ThemeConfig
    /// This updates corner radii, fonts, and other design tokens
    func applyDesignConfig() {
        let overlay = ThemeOverlayStore.shared.overlay
        ThemeConfig.configure(
            cornerRadiusMultiplier: overlay?.cornerRadiusMultiplier ?? 0.5,
            useLightFonts: false,
            borderWidth: overlay?.borderWidthMultiplier ?? 1.0,
            customFontName: uiFontStyle == .jetbrainsMono ? "JetBrainsMono" : nil
        )

        // Scope uses flat surfaces in both light and dark appearance.
        GlassConfig.themeFlatOverride = true

        // Recalculate all cached font tokens
        recalculateCachedTokens()
    }

    /// Recalculate all cached theme tokens (called once per theme change)
    private func recalculateCachedTokens() {
        let lightFonts = useLightFonts
        let scale = uiFontSize.scale
        let style = uiFontStyle

        let regularWeight: Font.Weight = lightFonts ? .light : .regular
        let mediumWeight: Font.Weight = lightFonts ? .regular : .medium
        let boldWeight: Font.Weight = lightFonts ? .medium : .semibold
        // Small labels read as weight long before they read as size; keep
        // the 10 and 11 pt "bold" cuts at medium.
        let smallBoldWeight: Font.Weight = .medium
        let displayWeight: Font.Weight = lightFonts ? .light : .regular

        // Helper to create themed font
        func font(_ baseSize: CGFloat, _ weight: Font.Weight) -> Font {
            style.font(size: baseSize * scale, weight: weight)
        }

        // Use lighter cuts only for explicitly light-weight themes.
        cachedTokens = CachedThemeTokens(
            fontXS: font(10, regularWeight),
            fontXSMedium: font(10, mediumWeight),
            fontXSBold: font(10, smallBoldWeight),
            fontSM: font(11, regularWeight),
            fontSMMedium: font(11, mediumWeight),
            fontSMBold: font(11, smallBoldWeight),
            fontBody: font(13, regularWeight),
            fontBodyMedium: font(13, mediumWeight),
            fontBodyBold: font(13, boldWeight),
            fontTitle: font(15, regularWeight),
            fontTitleMedium: font(15, mediumWeight),
            fontTitleBold: font(15, boldWeight),
            fontHeadline: font(18, regularWeight),
            fontHeadlineMedium: font(18, mediumWeight),
            fontHeadlineBold: font(18, boldWeight),
            fontPageTitle: font(24, regularWeight),
            fontDisplay: font(32, displayWeight),
            fontDisplayMedium: font(32, mediumWeight),
            fontStat: .system(size: 20 * scale, weight: .regular),
            fontStatLarge: .system(size: 26 * scale, weight: .regular)
        )
    }

    func applyAppearanceMode() {
        DispatchQueue.main.async {
            switch self.appearanceMode {
            case .system:
                NSApp.appearance = nil
            case .light:
                NSApp.appearance = NSAppearance(named: .aqua)
            case .dark:
                NSApp.appearance = NSAppearance(named: .darkAqua)
            }
        }
    }

    // MARK: - Capture HUD Position (UserDefaults - device-specific)

    private let captureHUDPositionKey = "captureHUDPosition"
    private let screenshotCapturePresetKey = "screenshotCapturePreset"
    private let screenRecordingQualityKey = "screenRecordingQuality"
    private let screenRecordingCountdownSecondsKey = AgentSettingsKey.screenRecordingCountdownSeconds
    private let screenRecordingMaxDurationSecondsKey = AgentSettingsKey.screenRecordingMaxDurationSeconds

    var captureHUDPosition: CaptureHUDPosition {
        get {
            _ = settingsConfigurationRevision
            guard let raw = UserDefaults.standard.string(forKey: captureHUDPositionKey),
                  let position = CaptureHUDPosition(rawValue: raw) else {
                return TalkieSettingsConfigurationStore.shared.configuration.capture.hudPosition
            }
            return position
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: captureHUDPositionKey)
            persistDeclarativeSettings { $0.capture.hudPosition = newValue }
            captureHUDPositionRevision += 1
        }
    }

    /// Revision counter so @Observable tracks the UserDefaults-backed property above.
    private(set) var captureHUDPositionRevision: Int = 0

    var screenshotCapturePreset: ScreenshotCapturePreset {
        get {
            _ = settingsConfigurationRevision
            guard let raw = UserDefaults.standard.string(forKey: screenshotCapturePresetKey),
                  let preset = ScreenshotCapturePreset(rawValue: raw) else {
                return TalkieSettingsConfigurationStore.shared.configuration.capture.screenshotCapturePreset
            }
            return preset
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: screenshotCapturePresetKey)
            persistDeclarativeSettings { $0.capture.screenshotCapturePreset = newValue }
            captureHUDPositionRevision += 1
        }
    }

    var screenRecordingQualityPreset: ScreenRecordingQualityPreset {
        get {
            _ = settingsConfigurationRevision
            guard let raw = UserDefaults.standard.string(forKey: screenRecordingQualityKey),
                  let preset = ScreenRecordingQualityPreset(rawValue: raw) else {
                return TalkieSettingsConfigurationStore.shared.configuration.capture.screenRecordingQuality
            }
            return preset
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: screenRecordingQualityKey)
            persistDeclarativeSettings { $0.capture.screenRecordingQuality = newValue }
            captureHUDPositionRevision += 1
        }
    }

    var screenRecordingCountdownSeconds: Int {
        get {
            _ = settingsConfigurationRevision
            let sharedValue = TalkieSharedSettings.object(forKey: screenRecordingCountdownSecondsKey) as? Int
            let localValue = UserDefaults.standard.object(forKey: screenRecordingCountdownSecondsKey) as? Int
            let value = sharedValue ?? localValue ?? 0
            return [0, 1, 3, 5].contains(value) ? value : 0
        }
        set {
            let value = [0, 1, 3, 5].contains(newValue) ? newValue : 0
            TalkieSharedSettings.set(value, forKey: screenRecordingCountdownSecondsKey)
            UserDefaults.standard.set(value, forKey: screenRecordingCountdownSecondsKey)
            captureHUDPositionRevision += 1
        }
    }

    /// Optional safety limit for screen recordings. Zero means record until the user stops.
    var screenRecordingMaxDurationSeconds: Int {
        get {
            _ = settingsConfigurationRevision
            let sharedValue = TalkieSharedSettings.object(forKey: screenRecordingMaxDurationSecondsKey) as? Int
            let localValue = UserDefaults.standard.object(forKey: screenRecordingMaxDurationSecondsKey) as? Int
            return max(0, sharedValue ?? localValue
                ?? TalkieSettingsConfigurationStore.shared.configuration.capture.screenRecordingMaxDurationSeconds)
        }
        set {
            let value = max(0, newValue)
            TalkieSharedSettings.set(value, forKey: screenRecordingMaxDurationSecondsKey)
            UserDefaults.standard.set(value, forKey: screenRecordingMaxDurationSecondsKey)
            persistDeclarativeSettings { $0.capture.screenRecordingMaxDurationSeconds = value }
            captureHUDPositionRevision += 1
        }
    }

    // MARK: - Preferred Screenshot Launcher (UserDefaults - device-specific)

    private let screenshotLauncherKey = "preferredScreenshotLauncher"

    var preferredScreenshotLauncher: ScreenshotLauncher {
        get {
            _ = settingsConfigurationRevision
            guard let raw = UserDefaults.standard.string(forKey: screenshotLauncherKey),
                  let launcher = ScreenshotLauncher(rawValue: raw) else {
                return TalkieSettingsConfigurationStore.shared.configuration.capture.screenshotLauncher
            }
            return launcher
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: screenshotLauncherKey)
            persistDeclarativeSettings { $0.capture.screenshotLauncher = newValue }
            screenshotLauncherRevision += 1
        }
    }

    private(set) var screenshotLauncherRevision: Int = 0

    // MARK: - Camera Capture Settings (file-backed, mirrored to UserDefaults)

    private let cameraQualityKey = "cameraQuality"
    private let cameraVideoCodecKey = "cameraVideoCodec"
    private let cameraMaxClipDurationKey = "cameraMaxClipDuration"

    var cameraBubbleSize: CameraBubbleSize {
        get {
            _ = settingsConfigurationRevision
            let sharedRaw = TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraBubbleSize)
            let localRaw = UserDefaults.standard.string(forKey: AgentSettingsKey.cameraBubbleSize)
            if sharedRaw == nil, let localRaw {
                TalkieSharedSettings.set(localRaw, forKey: AgentSettingsKey.cameraBubbleSize)
            }
            let raw = sharedRaw ?? localRaw
            guard let raw,
                  let bubbleSize = CameraBubbleSize(rawValue: raw) else {
                return TalkieSettingsConfigurationStore.shared.configuration.camera.bubbleSize
            }
            return bubbleSize
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: AgentSettingsKey.cameraBubbleSize)
            TalkieSharedSettings.set(newValue.rawValue, forKey: AgentSettingsKey.cameraBubbleSize)
            persistDeclarativeSettings { $0.camera.bubbleSize = newValue }
            cameraSettingsRevision += 1
            CameraBubbleSettingsBridge.notifyChanged()
        }
    }

    var cameraBubbleShape: CameraBubbleShape {
        get {
            _ = cameraSettingsRevision
            guard let raw = TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraBubbleShape),
                  let shape = CameraBubbleShape(rawValue: raw) else {
                return .circle
            }
            return shape
        }
        set {
            TalkieSharedSettings.set(newValue.rawValue, forKey: AgentSettingsKey.cameraBubbleShape)
            cameraSettingsRevision += 1
            CameraBubbleSettingsBridge.notifyChanged()
        }
    }

    var cameraBubblePlacement: CameraBubblePlacement {
        get {
            _ = cameraSettingsRevision
            guard let raw = TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraBubblePlacement),
                  let placement = CameraBubblePlacement(rawValue: raw) else {
                return .bottomTrailing
            }
            return placement
        }
        set {
            TalkieSharedSettings.set(newValue.rawValue, forKey: AgentSettingsKey.cameraBubblePlacement)
            cameraSettingsRevision += 1
            CameraBubbleSettingsBridge.notifyChanged()
        }
    }

    var cameraQuality: CameraQuality {
        get {
            _ = settingsConfigurationRevision
            let sharedRaw = TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraCaptureQuality)
            let localRaw = UserDefaults.standard.string(forKey: cameraQualityKey)
            if sharedRaw == nil, let localRaw {
                TalkieSharedSettings.set(localRaw, forKey: AgentSettingsKey.cameraCaptureQuality)
            }
            guard let raw = sharedRaw ?? localRaw,
                  let quality = CameraQuality(rawValue: raw) else {
                return TalkieSettingsConfigurationStore.shared.configuration.camera.quality
            }
            return quality
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: cameraQualityKey)
            TalkieSharedSettings.set(newValue.rawValue, forKey: AgentSettingsKey.cameraCaptureQuality)
            persistDeclarativeSettings { $0.camera.quality = newValue }
            cameraSettingsRevision += 1
        }
    }

    var cameraVideoCodec: CameraVideoCodec {
        get {
            _ = settingsConfigurationRevision
            let sharedRaw = TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraCaptureCodec)
            let localRaw = UserDefaults.standard.string(forKey: cameraVideoCodecKey)
            if sharedRaw == nil, let localRaw {
                TalkieSharedSettings.set(localRaw, forKey: AgentSettingsKey.cameraCaptureCodec)
            }
            guard let raw = sharedRaw ?? localRaw,
                  let codec = CameraVideoCodec(rawValue: raw) else {
                return TalkieSettingsConfigurationStore.shared.configuration.camera.videoCodec
            }
            return codec
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: cameraVideoCodecKey)
            TalkieSharedSettings.set(newValue.rawValue, forKey: AgentSettingsKey.cameraCaptureCodec)
            persistDeclarativeSettings { $0.camera.videoCodec = newValue }
            cameraSettingsRevision += 1
        }
    }

    var cameraDeviceID: String {
        get {
            _ = settingsConfigurationRevision
            let sharedDeviceID = TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraDeviceID)
            let localDeviceID = UserDefaults.standard.string(forKey: AgentSettingsKey.cameraDeviceID)
            if sharedDeviceID == nil, let localDeviceID {
                TalkieSharedSettings.set(localDeviceID, forKey: AgentSettingsKey.cameraDeviceID)
            }
            if let deviceID = sharedDeviceID ?? localDeviceID {
                return deviceID
            }
            return TalkieSettingsConfigurationStore.shared.configuration.camera.deviceID
        }
        set {
            UserDefaults.standard.set(newValue, forKey: AgentSettingsKey.cameraDeviceID)
            TalkieSharedSettings.set(newValue, forKey: AgentSettingsKey.cameraDeviceID)
            persistDeclarativeSettings { $0.camera.deviceID = newValue }
            cameraSettingsRevision += 1
        }
    }

    var cameraMaxClipDuration: Double {
        get {
            _ = settingsConfigurationRevision
            return max(
                0,
                TalkieSettingsConfigurationStore.shared.configuration.camera.maxClipDuration
            )
        }
        set {
            let clampedDuration = newValue <= 0 ? 0 : max(15, newValue)
            UserDefaults.standard.set(clampedDuration, forKey: cameraMaxClipDurationKey)
            persistDeclarativeSettings { $0.camera.maxClipDuration = clampedDuration }
            cameraSettingsRevision += 1
        }
    }

    private(set) var cameraSettingsRevision: Int = 0

    // MARK: - Settings UI Layout

    private let settingsSidebarIconsOnlyKey = "settings.sidebar.iconsOnly"

    var settingsSidebarIconsOnly: Bool {
        get {
            _ = settingsConfigurationRevision
            if UserDefaults.standard.object(forKey: settingsSidebarIconsOnlyKey) != nil {
                return UserDefaults.standard.bool(forKey: settingsSidebarIconsOnlyKey)
            }
            return TalkieSettingsConfigurationStore.shared.configuration.ui.settingsSidebarIconsOnly
        }
        set {
            UserDefaults.standard.set(newValue, forKey: settingsSidebarIconsOnlyKey)
            persistDeclarativeSettings { $0.ui.settingsSidebarIconsOnly = newValue }
            settingsSidebarRevision += 1
        }
    }

    private(set) var settingsSidebarRevision: Int = 0

    // MARK: - Local File Storage Settings (UserDefaults - device-specific)
    // Where transcript and audio files live on disk - your data, your files
    // These are independent opt-in features for users who want local file ownership

    private let saveTranscriptsLocallyKey = "saveTranscriptsLocally"
    private let transcriptsFolderPathKey = "transcriptsFolderPath"
    private let saveAudioLocallyKey = "saveAudioLocally"
    private let audioFolderPathKey = "audioFolderPath"

    /// Default transcripts folder in the current environment's Documents root.
    nonisolated static var defaultTranscriptsFolderPath: String {
        TalkieEnvironment.current.documentsDirectory()
            .appending(path: "Transcripts", directoryHint: .isDirectory)
            .path
    }

    /// Default audio folder in the current environment's Documents root.
    nonisolated static var defaultAudioFolderPath: String {
        TalkieEnvironment.current.documentsDirectory()
            .appending(path: "Audio", directoryHint: .isDirectory)
            .path
    }

    /// Whether to save transcripts as Markdown files locally (default: false)
    var saveTranscriptsLocally: Bool {
        didSet {
            let value = saveTranscriptsLocally
            DispatchQueue.main.async {
                UserDefaults.standard.set(value, forKey: self.saveTranscriptsLocallyKey)
            }
            persistDeclarativeSettings { $0.localFiles.saveTranscriptsLocally = value }
        }
    }

    /// Where transcript files are saved
    var transcriptsFolderPath: String {
        didSet {
            let path = transcriptsFolderPath
            DispatchQueue.main.async {
                UserDefaults.standard.set(path, forKey: self.transcriptsFolderPathKey)
            }
            persistDeclarativeSettings { $0.localFiles.transcriptsFolderPath = path }
        }
    }

    /// Whether to save M4A audio files locally (default: false)
    var saveAudioLocally: Bool {
        didSet {
            let value = saveAudioLocally
            DispatchQueue.main.async {
                UserDefaults.standard.set(value, forKey: self.saveAudioLocallyKey)
            }
            persistDeclarativeSettings { $0.localFiles.saveAudioLocally = value }
        }
    }

    /// Where audio files are saved
    var audioFolderPath: String {
        didSet {
            let path = audioFolderPath
            DispatchQueue.main.async {
                UserDefaults.standard.set(path, forKey: self.audioFolderPathKey)
            }
            persistDeclarativeSettings { $0.localFiles.audioFolderPath = path }
        }
    }

    // Convenience accessors
    var localFilesEnabled: Bool { saveTranscriptsLocally || saveAudioLocally }
    var transcriptFilesEnabled: Bool { saveTranscriptsLocally }
    var localFilesIncludeAudio: Bool { saveAudioLocally }

    // MARK: - Auto-Run Workflow Settings (UserDefaults - device-specific)
    // Control whether auto-run workflows execute on synced memos

    private let autoRunWorkflowsEnabledKey = "autoRunWorkflowsEnabled"

    /// Whether auto-run workflows are enabled (default: false)
    /// When enabled, workflows marked as autoRun will execute automatically when memos sync
    /// Note: Only memos created in the last 5 minutes are processed (forward-only behavior)
    var autoRunWorkflowsEnabled: Bool {
        didSet {
            let value = autoRunWorkflowsEnabled
            DispatchQueue.main.async {
                UserDefaults.standard.set(value, forKey: self.autoRunWorkflowsEnabledKey)
            }
            persistDeclarativeSettings { $0.workflow.autoRunEnabled = value }
        }
    }

    // MARK: - Extensions Framework Settings (UserDefaults - device-specific)
    // Global kill switch for all extension framework runtime work (JS apps + extension events)

    private let extensionsFrameworkEnabledKey = "extensionsFrameworkEnabled"

    /// Whether the extensions framework is enabled (default: false for fast startup)
    var extensionsFrameworkEnabled: Bool {
        didSet {
            let value = extensionsFrameworkEnabled
            DispatchQueue.main.async {
                UserDefaults.standard.set(value, forKey: self.extensionsFrameworkEnabledKey)
            }
            persistDeclarativeSettings { $0.bridge.extensionsFrameworkEnabled = value }
            NotificationCenter.default.post(
                name: .extensionsFrameworkSettingDidChange,
                object: nil,
                userInfo: ["enabled": value]
            )
        }
    }

    // MARK: - Bridge/Gateway Settings (UserDefaults - device-specific)
    // Controls whether the iOS bridge auto-starts on launch

    private let autoStartBridgeKey = "autoStartBridge"
    private let talkieServerEnabledKey = "talkieServerEnabled"
    private let talkieGatewayEnabledKey = "talkieGatewayEnabled"
    private let talkieClaudeSessionsEnabledKey = "talkieClaudeSessionsEnabled"
    private let companionShortcutModeEnabledKey = "companionShortcutModeEnabled"

    /// Whether to auto-start the iOS bridge on app launch (default: false)
    /// When disabled, the bridge can still be started manually from Settings > iOS
    var autoStartBridge: Bool {
        didSet {
            let value = autoStartBridge
            DispatchQueue.main.async {
                UserDefaults.standard.set(value, forKey: self.autoStartBridgeKey)
            }
            persistDeclarativeSettings { $0.bridge.autoStartBridge = value }
        }
    }

    /// Whether TalkieServer is allowed to run at all (default: false)
    /// This is an explicit opt-in gate for the Bridge/Gateway server.
    var talkieServerEnabled: Bool {
        didSet {
            let value = talkieServerEnabled
            DispatchQueue.main.async {
                UserDefaults.standard.set(value, forKey: self.talkieServerEnabledKey)
            }
            persistDeclarativeSettings { $0.bridge.talkieServerEnabled = value }
        }
    }

    /// Whether the Gateway module is enabled when TalkieServer starts (default: false)
    /// Requires a server restart to take effect.
    var talkieGatewayEnabled: Bool {
        didSet {
            let value = talkieGatewayEnabled
            DispatchQueue.main.async {
                UserDefaults.standard.set(value, forKey: self.talkieGatewayEnabledKey)
            }
            persistDeclarativeSettings { $0.bridge.talkieGatewayEnabled = value }
        }
    }

    /// Whether Claude Code session discovery is enabled (default: false)
    /// Requires server restart to apply.
    var talkieClaudeSessionsEnabled: Bool {
        didSet {
            let value = talkieClaudeSessionsEnabled
            DispatchQueue.main.async {
                UserDefaults.standard.set(value, forKey: self.talkieClaudeSessionsEnabledKey)
            }
            persistDeclarativeSettings { $0.bridge.talkieClaudeSessionsEnabled = value }
        }
    }

    /// Whether the Mac is currently requesting companion shortcut mode from connected mobile devices.
    var companionShortcutModeEnabled: Bool {
        didSet {
            let value = companionShortcutModeEnabled
            DispatchQueue.main.async {
                UserDefaults.standard.set(value, forKey: self.companionShortcutModeEnabledKey)
            }
            persistDeclarativeSettings {
                $0.bridge.shortcutBoardEnabled = value
                $0.bridge.companionShortcutModeEnabled = value
            }
        }
    }

    /// Ordered 16-slot device shortcut board layout sent to paired mobile devices.
    var companionShortcutSlots: [String] {
        didSet {
            let normalized = Self.normalizedCompanionShortcutSlots(companionShortcutSlots)
            if normalized != companionShortcutSlots {
                companionShortcutSlots = normalized
                return
            }
            persistDeclarativeSettings { $0.bridge.companionShortcutSlots = normalized }
        }
    }

    static func normalizedCompanionShortcutSlots(_ slots: [String]) -> [String] {
        let trimmed = Array(slots.prefix(16))
        if trimmed.count == 16 {
            return trimmed
        }
        return trimmed + Array(repeating: "", count: 16 - trimmed.count)
    }

    var defaultDeviceShortcutBoard: TalkieSettingsConfiguration.ShortcutBoard {
        _ = settingsConfigurationRevision
        return TalkieSettingsConfigurationStore.shared.configuration.devices.defaults.shortcutBoard
            ?? TalkieSettingsConfiguration.defaultDeviceShortcutBoard()
    }

    var defaultDeviceShortcutBoardSlots: [String] {
        _ = settingsConfigurationRevision
        return Self.normalizedCompanionShortcutSlots(
            TalkieSettingsConfigurationStore.shared.configuration.resolvedShortcutSlots()
        )
    }

    var defaultDeviceAppearanceProfile: TalkieSettingsConfiguration.Devices.AppearanceProfile {
        _ = settingsConfigurationRevision
        return TalkieSettingsConfigurationStore.shared.configuration.devices.defaults.appearance
    }

    var deviceSettingsPublishRevision: Int {
        _ = settingsConfigurationRevision
        return TalkieSettingsConfigurationStore.shared.configuration.devices.publishRevision
    }

    var lastDeviceSettingsPublishedAt: Date? {
        _ = settingsConfigurationRevision
        guard let isoString = TalkieSettingsConfigurationStore.shared.configuration.devices.lastPublishedAt else {
            return nil
        }
        return TalkieDate.fromISO8601(isoString)
    }

    func publishDeviceSettingsNow() {
        let publishedAt = ISO8601DateFormatter().string(from: Date())
        persistDeclarativeSettings { configuration in
            configuration.devices.publishRevision += 1
            configuration.devices.lastPublishedAt = publishedAt
        }
    }

    func setDefaultDeviceAppearanceProfile(
        _ profile: TalkieSettingsConfiguration.Devices.AppearanceProfile
    ) {
        persistDeclarativeSettings { configuration in
            configuration.devices.defaults.appearance = profile
        }
    }

    func applyDefaultDeviceAppearanceProfile() {
        let requestedAt = ISO8601DateFormatter().string(from: Date())
        persistDeclarativeSettings { configuration in
            configuration.devices.defaults.appearance.applyRevision += 1
            configuration.devices.defaults.appearance.applyRequestedAt = requestedAt
            configuration.devices.publishRevision += 1
            configuration.devices.lastPublishedAt = requestedAt
        }
    }

    func removeDeviceSettingsOverride(for deviceID: String) {
        let trimmedDeviceID = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDeviceID.isEmpty else { return }
        guard TalkieSettingsConfigurationStore.shared.configuration.devices.overrides[trimmedDeviceID] != nil else {
            return
        }

        let publishedAt = ISO8601DateFormatter().string(from: Date())
        persistDeclarativeSettings { configuration in
            configuration.devices.overrides.removeValue(forKey: trimmedDeviceID)
            configuration.devices.publishRevision += 1
            configuration.devices.lastPublishedAt = publishedAt
        }
    }

    func resetDefaultDeviceShortcutBoardToStarterKit() {
        setDefaultDeviceShortcutBoardSlots(TalkieSettingsConfiguration.defaultLegacyShortcutSlots)
    }

    func setDefaultDeviceShortcutBoard(_ board: TalkieSettingsConfiguration.ShortcutBoard) {
        let normalized = Self.normalizedCompanionShortcutSlots(Self.legacyShortcutSlots(from: board))

        persistDeclarativeSettings { configuration in
            configuration.devices.defaults.shortcutBoard = board
            configuration.bridge.companionShortcutSlots = normalized
        }

        companionShortcutSlots = normalized
    }

    func setDefaultDeviceShortcutBoardSlots(_ slots: [String]) {
        let normalized = Self.normalizedCompanionShortcutSlots(slots)
        persistDeclarativeSettings { configuration in
            if configuration.devices.defaults.shortcutBoard == nil {
                configuration.devices.defaults.shortcutBoard = TalkieSettingsConfiguration.defaultDeviceShortcutBoard()
            }

            if var talkieSpace = configuration.devices.defaults.shortcutBoard?.spaces.first(where: { $0.id == "talkie" }) {
                talkieSpace.tiles = normalized.enumerated().map { index, slotID in
                    TalkieSettingsConfiguration.shortcutBoardTile(for: slotID, fallbackIndex: index, spaceID: "talkie")
                }

                if let talkieIndex = configuration.devices.defaults.shortcutBoard?.spaces.firstIndex(where: { $0.id == "talkie" }) {
                    configuration.devices.defaults.shortcutBoard?.spaces[talkieIndex] = talkieSpace
                }
            }

            configuration.bridge.companionShortcutSlots = normalized
        }

        companionShortcutSlots = normalized
    }

    private static func legacyShortcutSlots(
        from board: TalkieSettingsConfiguration.ShortcutBoard
    ) -> [String] {
        let talkieSpace = board.spaces.first { $0.id == "talkie" } ?? board.spaces.first
        let derived = talkieSpace?.tiles.prefix(16).map { tile in
            tile.legacySlotID ?? ""
        } ?? []
        let trimmed = Array(derived.prefix(16))
        if trimmed.count == 16 {
            return trimmed
        }
        return trimmed + Array(repeating: "", count: 16 - trimmed.count)
    }

    // MARK: - LLM Quality Tier Settings (UserDefaults - device-specific)
    // Controls the default quality/cost tier for LLM calls in workflows

    private let llmQualityTierKey = "llmQualityTier"

    /// Global default cost tier for LLM calls (default: .budget for cost-consciousness)
    /// Individual workflow steps can override this with their own tier setting
    var llmCostTier: LLMCostTier {
        didSet {
            let tier = llmCostTier
            DispatchQueue.main.async {
                UserDefaults.standard.set(tier.rawValue, forKey: self.llmQualityTierKey)
            }
            persistDeclarativeSettings { $0.models.llmCostTier = tier }
        }
    }

    // MARK: - Interstitial Settings (UserDefaults - device-specific)
    // Controls behavior of the floating interstitial editor

    private let askOnInterstitialDismissKey = "askOnInterstitialDismiss"

    /// Whether to show the "Save as Memo?" dialog when dismissing interstitial (default: true)
    /// Power users can disable this to dismiss without being asked
    var askOnInterstitialDismiss: Bool {
        didSet {
            let value = askOnInterstitialDismiss
            DispatchQueue.main.async {
                UserDefaults.standard.set(value, forKey: self.askOnInterstitialDismissKey)
            }
            persistDeclarativeSettings { $0.interstitial.askOnDismiss = value }
        }
    }

    // MARK: - Dev Toggles (UserDefaults - device-specific)
    // Debug and development settings for testing alternative UI/features

    private let useCalendarWidgetKey = "dev.useCalendarWidget"

    /// Use calendar widget instead of activity heatmap on home page (default: false)
    /// Dev toggle for testing the calendar JS widget
    var useCalendarWidget: Bool = UserDefaults.standard.bool(forKey: "dev.useCalendarWidget") {
        didSet {
            UserDefaults.standard.set(useCalendarWidget, forKey: useCalendarWidgetKey)
            persistDeclarativeSettings { $0.developer.useCalendarWidget = useCalendarWidget }
        }
    }

    // MARK: - Voice Command Settings

    private let voiceCommandConfidenceThresholdKey = "voiceCommand.confidenceThreshold"

    /// Confidence threshold for auto-executing voice commands (default: 0.75 = 75%)
    /// Higher values require more confidence before auto-executing (safer but needs more confirmation)
    /// Lower values auto-execute more readily (faster but may misfire)
    /// Range: 0.5 to 1.0
    var voiceCommandConfidenceThreshold: Double {
        get {
            let value = UserDefaults.standard.double(forKey: voiceCommandConfidenceThresholdKey)
            if value > 0 { return value }
            _ = settingsConfigurationRevision
            return TalkieSettingsConfigurationStore.shared.configuration.developer.voiceCommandConfidenceThreshold
        }
        set {
            let clamped = min(1.0, max(0.5, newValue))  // Clamp to 0.5-1.0
            UserDefaults.standard.set(clamped, forKey: voiceCommandConfidenceThresholdKey)
            persistDeclarativeSettings { $0.developer.voiceCommandConfidenceThreshold = clamped }
        }
    }

    private let jsonExportScheduleKey = "jsonExportSchedule"
    private let memoOriginalRetentionDaysKey = "memoOriginalRetentionDays"
    private let keepProblemMemoOriginalsUntilReviewedKey = "keepProblemMemoOriginalsUntilReviewed"

    // MARK: - Audio Playback

    private let playbackVolumeKey = "playbackVolume"
    /// Audio playback volume (0.0 to 1.0, default 1.0)
    var playbackVolume: Float = 1.0 {
        didSet {
            let volume = playbackVolume
            DispatchQueue.main.async {
                UserDefaults.standard.set(volume, forKey: self.playbackVolumeKey)
            }
            persistDeclarativeSettings { $0.audio.playbackVolume = volume }
            NotificationCenter.default.post(name: .playbackVolumeDidChange, object: nil)
        }
    }

    /// JSON export schedule (default: daily shallow, weekly deep)
    var jsonExportSchedule: JSONExportSchedule {
        didSet {
            let schedule = jsonExportSchedule
            DispatchQueue.main.async {
                UserDefaults.standard.set(schedule.rawValue, forKey: self.jsonExportScheduleKey)
            }
            persistDeclarativeSettings { $0.audio.jsonExportSchedule = schedule }
            // Notify JSONExportService to update its timer
            NotificationCenter.default.post(name: .jsonExportScheduleDidChange, object: nil)
        }
    }

    /// How long successful memo originals are retained after canonical audio is validated.
    var memoOriginalRetentionDays: Int {
        didSet {
            let days = max(1, memoOriginalRetentionDays)
            if memoOriginalRetentionDays != days {
                memoOriginalRetentionDays = days
                return
            }
            DispatchQueue.main.async {
                UserDefaults.standard.set(days, forKey: self.memoOriginalRetentionDaysKey)
            }
            persistDeclarativeSettings { $0.audio.memoOriginalRetentionDays = days }
        }
    }

    /// Problem originals are retained until explicit review unless the user disables this safety override.
    var keepProblemMemoOriginalsUntilReviewed: Bool {
        didSet {
            let keep = keepProblemMemoOriginalsUntilReviewed
            DispatchQueue.main.async {
                UserDefaults.standard.set(keep, forKey: self.keepProblemMemoOriginalsUntilReviewedKey)
            }
            persistDeclarativeSettings { $0.audio.keepProblemMemoOriginalsUntilReviewed = keep }
        }
    }

    // Internal storage - API keys now use Keychain (secure)
    private var _geminiApiKey: String = ""
    private var _openaiApiKey: String?
    private var _anthropicApiKey: String?
    private var _groqApiKey: String?
    private(set) var apiKeyRevision: Int = 0
    // Model settings - stored in UserDefaults (no Core Data dependency)
    private static let selectedModelKey = "selectedModel"
    private static let liveTranscriptionModelIdKey = "liveTranscriptionModelId"

    private var _selectedModel: String = ""
    private var _liveTranscriptionModelId: String = TalkieDefaults.dictationModelId

    // TTS voice settings
    // Plain constant: the real value is resolved in init from declarative
    // settings. The previous default enumerated every system voice through
    // AVSpeechSynthesis on the main thread (~650ms) before init even ran.
    private var _selectedTTSVoiceId: String = TTSVoiceCatalog.defaultSettingsVoiceId

    private let apiKeys = APIKeyStore.shared

    // Public accessors - API keys loaded from Keychain in init()
    //
    // TLK-039 B9: these setters used to mirror the key value into the plaintext
    // `TalkieSharedSettings` suite for TalkieAgent. They no longer do. Storage
    // is `APIKeyStore.set`, which writes through to the shared Keychain and then
    // retires the old mirror entry once that Keychain item is confirmed
    // readable by the Agent's query. TalkieAgent reads via
    // `TalkieProviderCredentials`.
    var geminiApiKey: String {
        get { _geminiApiKey }
        set {
            _geminiApiKey = newValue
            apiKeys.set(newValue.isEmpty ? nil : newValue, for: .gemini)
            apiKeyRevision += 1
        }
    }

    var openaiApiKey: String? {
        get { _openaiApiKey }
        set {
            _openaiApiKey = newValue
            apiKeys.set(newValue, for: .openai)
            apiKeyRevision += 1
        }
    }

    var anthropicApiKey: String? {
        get { _anthropicApiKey }
        set {
            _anthropicApiKey = newValue
            apiKeys.set(newValue, for: .anthropic)
            apiKeyRevision += 1
        }
    }

    var groqApiKey: String? {
        get { _groqApiKey }
        set {
            _groqApiKey = newValue
            apiKeys.set(newValue, for: .groq)
            apiKeyRevision += 1
        }
    }

    var elevenLabsApiKey: String? {
        get { apiKeys.get(.elevenLabs) }
        set {
            apiKeys.set(newValue, for: .elevenLabs)
            apiKeyRevision += 1
        }
    }

    // MARK: - API Key Checks

    func hasOpenAIKey() -> Bool {
        apiKeys.hasKey(for: .openai)
    }

    func hasAnthropicKey() -> Bool {
        apiKeys.hasKey(for: .anthropic)
    }

    func hasGroqKey() -> Bool {
        apiKeys.hasKey(for: .groq)
    }

    func hasElevenLabsKey() -> Bool {
        apiKeys.hasKey(for: .elevenLabs)
    }

    func hasAPIKey(forProviderId providerId: String) -> Bool {
        apiKeys.hasKey(forProviderId: providerId)
    }

    /// Fetch API key (now instant, no keychain prompt)
    func fetchOpenAIKey() -> String? {
        apiKeys.get(.openai)
    }

    func fetchAnthropicKey() -> String? {
        apiKeys.get(.anthropic)
    }

    func fetchGroqKey() -> String? {
        apiKeys.get(.groq)
    }

    func fetchElevenLabsKey() -> String? {
        apiKeys.get(.elevenLabs)
    }

    func fetchAPIKey(forProviderId providerId: String) -> String? {
        apiKeys.get(providerId: providerId)
    }

    func setAPIKey(_ value: String?, forProviderId providerId: String) {
        let normalizedProviderId = APIKeyStore.normalizeProviderId(providerId)
        let cleanedValue = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedValue = cleanedValue?.isEmpty == false ? cleanedValue : nil

        apiKeys.set(storedValue, forProviderId: normalizedProviderId)

        switch normalizedProviderId {
        case APIKeyStore.Provider.gemini.rawValue:
            _geminiApiKey = storedValue ?? ""
        case APIKeyStore.Provider.openai.rawValue:
            _openaiApiKey = storedValue
        case APIKeyStore.Provider.anthropic.rawValue:
            _anthropicApiKey = storedValue
        case APIKeyStore.Provider.groq.rawValue:
            _groqApiKey = storedValue
        default:
            break
        }

        apiKeyRevision += 1
    }

    func apiKeySlots(additionalProviderIDs: [String] = []) -> [APIKeyStore.ProviderSlot] {
        _ = apiKeyRevision
        return apiKeys.providerSlots(additionalProviderIDs: additionalProviderIDs)
    }

    /// TLK-039 B9: this used to push every provider key into the plaintext
    /// `TalkieSharedSettings` suite on launch. That mirror is prohibited by the
    /// spec exclusion, so the launch pass now *retires* it instead.
    ///
    /// Ordering (also enforced in `APIKeyStore.init`): the Keychain write-through
    /// happens first — `APIKeyStore` publishes every cached key on construction,
    /// and `apiKeys` is already resolved by the time this runs — then each
    /// mirror entry is removed only if the shared Keychain item for that
    /// provider reads back identical through the ungrouped query TalkieAgent
    /// uses. A provider whose Keychain item is missing or unreadable keeps its
    /// plaintext entry so the Agent's transitional fallback still resolves.
    /// Called from StartupCoordinator's deferred phase, after
    /// `APIKeyStore.publishAndPruneKeychainMirrors()`.
    func retireAPIKeyMirrorInSharedSettings() {
        TalkieProviderCredentials.pruneAllLegacyMirrors(
            additionalProviderIDs: apiKeys.configuredProviderIDs
        )
    }

    var selectedModel: String {
        get { _selectedModel }
        set {
            _selectedModel = newValue
            UserDefaults.standard.set(newValue, forKey: Self.selectedModelKey)
            persistDeclarativeSettings { $0.models.selectedModel = newValue }
        }
    }

    // Transcription model for Live Mode (real-time transcription)
    var liveTranscriptionModelId: String {
        get { _liveTranscriptionModelId }
        set {
            let resolved = VoxSpeechModelPolicy.resolve(newValue)
            _liveTranscriptionModelId = resolved
            UserDefaults.standard.set(resolved, forKey: Self.liveTranscriptionModelIdKey)
            TalkieSharedSettings.set(resolved, forKey: AgentSettingsKey.selectedModelId)
            persistDeclarativeSettings { $0.models.liveTranscriptionModelId = resolved }
            AgentCoreSettingsChange.post()
        }
    }

    // TTS voice for text-to-speech synthesis
    var selectedTTSVoiceId: String {
        get { _selectedTTSVoiceId }
        set {
            let normalizedVoiceId = Self.normalizeSelectedTTSVoiceId(newValue, hasOpenAIKey: hasOpenAIKey())
            _selectedTTSVoiceId = normalizedVoiceId
            UserDefaults.standard.set(normalizedVoiceId, forKey: "selectedTTSVoiceId")
            TalkieSharedSettings.set(normalizedVoiceId, forKey: AgentSettingsKey.selectedTTSVoiceId)
            persistDeclarativeSettings { $0.audio.selectedTTSVoiceId = normalizedVoiceId }
        }
    }

    private static func normalizeSelectedTTSVoiceId(_ voiceId: String, hasOpenAIKey: Bool) -> String {
        guard !voiceId.hasPrefix("kokoro:") else {
            return TTSVoiceCatalog.recommendedSettingsVoiceId(hasOpenAIKey: hasOpenAIKey)
        }

        return voiceId
    }

    private init() {
        StartupProfiler.shared.mark("singleton.SettingsManager.start")
        // Suppress Theme.refresh() during init to avoid recursive dispatch_once
        // (Theme.refresh() accesses SettingsManager.shared which is still being initialized)
        isBatchingUpdates = true
        let declarativeSettings = TalkieSettingsConfigurationStore.shared.configuration
        _ = ContextRuleStore.shared

        self.appearanceMode = declarativeSettings.appearance.mode
        self.accentColor = declarativeSettings.appearance.accentColor
        self.enableGlassEffects = declarativeSettings.appearance.enableGlassEffects
        self.uiFontStyle = declarativeSettings.appearance.uiFontStyle
        self.contentFontStyle = declarativeSettings.appearance.contentFontStyle
        self.uiFontSize = declarativeSettings.appearance.uiFontSize
        self.contentFontSize = declarativeSettings.appearance.contentFontSize
        self.consoleTerminalTheme = declarativeSettings.appearance.consoleTerminalTheme
        self.consoleTerminalFont = declarativeSettings.appearance.consoleTerminalFont
        self.consoleTerminalFontSize = declarativeSettings.appearance.consoleTerminalFontSize
        // UserDefaults-only (the declarative Appearance struct decodes
        // strictly — new fields there would invalidate existing files).
        self.terminalDefaultShell = UserDefaults.standard.string(forKey: "terminalDefaultShell")
            .flatMap(TerminalShellOption.init(rawValue:)) ?? .zsh
        let storedTerminalDirectory = UserDefaults.standard.string(forKey: "terminalStartDirectory") ?? ""
        self.terminalStartDirectory = storedTerminalDirectory.isEmpty ? "~/dev/talkie" : storedTerminalDirectory
        self.consoleTerminalMode = UserDefaults.standard.string(forKey: "consoleTerminalMode")
            .flatMap(ConsoleTerminalModeOption.init(rawValue:)) ?? .auto
        self.uiAllCaps = declarativeSettings.appearance.uiAllCaps

        self.saveTranscriptsLocally = declarativeSettings.localFiles.saveTranscriptsLocally
        self.transcriptsFolderPath = declarativeSettings.localFiles.transcriptsFolderPath
        self.saveAudioLocally = declarativeSettings.localFiles.saveAudioLocally
        self.audioFolderPath = declarativeSettings.localFiles.audioFolderPath

        self.autoRunWorkflowsEnabled = declarativeSettings.workflow.autoRunEnabled
        self.extensionsFrameworkEnabled = declarativeSettings.bridge.extensionsFrameworkEnabled
        self.autoStartBridge = declarativeSettings.bridge.autoStartBridge
        self.talkieServerEnabled = declarativeSettings.bridge.talkieServerEnabled
        self.talkieGatewayEnabled = declarativeSettings.bridge.talkieGatewayEnabled
        self.talkieClaudeSessionsEnabled = declarativeSettings.bridge.talkieClaudeSessionsEnabled
        self.companionShortcutModeEnabled = declarativeSettings.bridge.shortcutBoardEnabled
        self.companionShortcutSlots = Self.normalizedCompanionShortcutSlots(declarativeSettings.resolvedShortcutSlots())
        self.askOnInterstitialDismiss = declarativeSettings.interstitial.askOnDismiss
        self.llmCostTier = declarativeSettings.models.llmCostTier
        self.jsonExportSchedule = declarativeSettings.audio.jsonExportSchedule
        self.memoOriginalRetentionDays = max(1, declarativeSettings.audio.memoOriginalRetentionDays)
        self.keepProblemMemoOriginalsUntilReviewed = declarativeSettings.audio.keepProblemMemoOriginalsUntilReviewed
        self.playbackVolume = declarativeSettings.audio.playbackVolume
        self._selectedTTSVoiceId = Self.normalizeSelectedTTSVoiceId(
            declarativeSettings.audio.selectedTTSVoiceId,
            hasOpenAIKey: apiKeys.hasKey(for: .openai)
        )
        self._selectedModel = declarativeSettings.models.selectedModel
        // The shared selection may have changed in Agent while Talkie was closed.
        self._liveTranscriptionModelId = VoxSpeechModelPolicy.resolve(
            TalkieSharedSettings.string(forKey: AgentSettingsKey.selectedModelId)
                ?? declarativeSettings.models.liveTranscriptionModelId)

        // Load API keys from encrypted Keychain store (NO Core Data dependency)
        self._geminiApiKey = apiKeys.get(.gemini) ?? ""
        self._openaiApiKey = apiKeys.get(.openai)
        self._anthropicApiKey = apiKeys.get(.anthropic)
        self._groqApiKey = apiKeys.get(.groq)

        var initialLayout = declarativeSettings.home.layout
        initialLayout.migrateForNewFeatures()
        self.homeLayoutConfig = initialLayout
        self.composeLLMProviderId = declarativeSettings.compose.providerId
        self.composeLLMModelId = declarativeSettings.compose.modelId
        self._composeAssistantPrompt = declarativeSettings.compose.assistantPrompt
        TalkieSharedSettings.set(self._selectedTTSVoiceId, forKey: AgentSettingsKey.selectedTTSVoiceId)

        // TLK-039 B9: the plaintext API key mirror is retired in
        // StartupCoordinator.initializeDeferred (Keychain publish first, then
        // prune) so no securityd round-trips sit on the launch path.

        // Apply appearance mode on launch
        applyAppearanceMode()

        // Apply theme config to TalkieKit design tokens
        applyDesignConfig()

        // Keep helper apps aligned with the selected transcription model.
        TalkieSharedSettings.set(_liveTranscriptionModelId, forKey: AgentSettingsKey.selectedModelId)

        // Sync appearance mode so TalkieAgent matches on next launch
        TalkieSharedSettings.set(appearanceMode.rawValue, forKey: AgentSettingsKey.appearanceMode)

        // Configure theme with current values (use explicit values to avoid recursive access to .shared)
        Theme.configure(
            cornerMultiplier: currentCornerRadiusMultiplier,
            borderMultiplier: currentBorderWidth
        )

        // Re-enable per-property Theme.refresh() now that init is complete
        isBatchingUpdates = false

        if declarativeSettings.models.liveTranscriptionModelId != _liveTranscriptionModelId {
            persistDeclarativeSettings { $0.models.liveTranscriptionModelId = _liveTranscriptionModelId }
        }
        coreSettingsChanges = DistributedNotificationCenter.default()
            .publisher(for: AgentCoreSettingsChange.notification)
            .sink { [weak self] notification in
                guard notification.object as? String != AgentCoreSettingsChange.sender else { return }
                Task { @MainActor [weak self] in
                    TalkieSharedSettings.synchronize()
                    guard let self,
                          let modelID = TalkieSharedSettings.string(forKey: AgentSettingsKey.selectedModelId),
                          modelID != self._liveTranscriptionModelId else { return }
                    self.liveTranscriptionModelId = modelID
                }
            }

        StartupProfiler.shared.mark("singleton.SettingsManager.done")
    }

    // MARK: - Validation
    var hasValidApiKey: Bool {
        !geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - JSON Export
    /// Export current settings as JSON (excluding sensitive data like API keys)
    func exportSettingsAsJSON() -> String {

        var settings: [String: Any] = [:]

        // Appearance
        settings["appearance"] = [
            "mode": appearanceMode.rawValue,
            "accentColor": accentColor.rawValue,
            "fontStyle": fontStyle.rawValue,
            "fontSize": fontSize.rawValue
        ]

        // Dictation
        settings["dictation"] = [
            "liveTranscriptionModelId": liveTranscriptionModelId
        ]

        // Local Files
        settings["localStorage"] = [
            "saveTranscriptsLocally": saveTranscriptsLocally,
            "transcriptsFolderPath": transcriptsFolderPath,
            "saveAudioLocally": saveAudioLocally,
            "audioFolderPath": audioFolderPath,
            "memoOriginalRetentionDays": memoOriginalRetentionDays,
            "keepProblemMemoOriginalsUntilReviewed": keepProblemMemoOriginalsUntilReviewed
        ]

        // Automations
        settings["automations"] = [
            "autoRunWorkflowsEnabled": autoRunWorkflowsEnabled
        ]

        // Compose / Interstitial
        settings["composeAssistant"] = [
            "providerId": composeLLMProviderId as Any,
            "modelId": composeLLMModelId as Any,
            "prompt": composeAssistantPrompt
        ]

        // AI Models (masked keys)
        settings["aiModels"] = [
            "selectedModel": selectedModel,
            "openaiApiKey": maskApiKey(openaiApiKey),
            "anthropicApiKey": maskApiKey(anthropicApiKey),
            "groqApiKey": maskApiKey(groqApiKey),
            "geminiApiKey": maskApiKey(geminiApiKey)
        ]

        // Convert to JSON
        do {
            let jsonData = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
            return String(data: jsonData, encoding: .utf8) ?? "{}"
        } catch {
            logger.error("Failed to serialize settings to JSON: \(error.localizedDescription)")
            return "{\"error\": \"Failed to serialize settings\"}"
        }
    }

    /// Mask API key for display (show last 4 characters)
    private func maskApiKey(_ key: String?) -> String {
        guard let key = key, !key.isEmpty else {
            return "[not set]"
        }

        // Show prefix + last 4 chars for OpenAI/Anthropic style keys
        if key.count > 8 {
            let prefix = key.prefix(3) // "sk-" or "ant"
            let suffix = key.suffix(4)
            return "\(prefix)...\(suffix)"
        }

        return "[hidden]"
    }
}

// MARK: - Notification Names
extension Notification.Name {
    static let jsonExportScheduleDidChange = Notification.Name("jsonExportScheduleDidChange")
    static let playbackVolumeDidChange = Notification.Name("playbackVolumeDidChange")
    static let extensionsFrameworkSettingDidChange = Notification.Name("extensionsFrameworkSettingDidChange")
}

// MARK: - JSON Export Schedule
enum JSONExportSchedule: String, Codable, CaseIterable {
    case manual = "manual"
    case dailyShallow = "dailyShallow"
    case dailyShallowWeeklyDeep = "dailyShallowWeeklyDeep"
    case weeklyDeep = "weeklyDeep"

    var displayName: String {
        switch self {
        case .manual: return "Manual only"
        case .dailyShallow: return "Daily (recent)"
        case .dailyShallowWeeklyDeep: return "Daily + Weekly"
        case .weeklyDeep: return "Weekly (all)"
        }
    }

    var description: String {
        switch self {
        case .manual: return "Export manually when needed"
        case .dailyShallow: return "Daily export of recent recordings"
        case .dailyShallowWeeklyDeep: return "Daily recent + weekly full export"
        case .weeklyDeep: return "Weekly full export of all recordings"
        }
    }
}
