//
//  TalkieEnvironment.swift
//  TalkieKit
//
//  SINGLE SOURCE OF TRUTH for all environment-specific configuration.
//
//  ┌─────────────────────────────────────────────────────────────────────────────┐
//  │                        ENVIRONMENT ISOLATION PHILOSOPHY                      │
//  ├─────────────────────────────────────────────────────────────────────────────┤
//  │                                                                              │
//  │  The developer uses their Mac for BOTH production daily work AND development.│
//  │  This means prod and dev instances of Talkie apps run simultaneously.        │
//  │                                                                              │
//  │  To prevent conflicts, EVERYTHING environment-specific flows from here:      │
//  │                                                                              │
//  │    • Bundle IDs        → app-specific production/dev IDs                     │
//  │    • XPC Services      → app-specific production/dev service names           │
//  │    • Settings Storage  → app-specific production/dev suites                  │
//  │    • Database Paths    → ~/Library/Application Support/Talkie vs Talkie.dev │
//  │    • Hotkey Signatures → TLIV vs DLIV (OS-level hotkey routing)             │
//  │    • Default Hotkeys   → ⌥⌘T (prod) vs ⌃⌥⌘T (dev, intentionally awkward)   │
//  │    • URL Schemes       → talkie:// vs talkie-dev://                         │
//  │                                                                              │
//  │  RULE: Never hardcode environment-specific values elsewhere in the codebase. │
//  │        Always derive them from TalkieEnvironment.current.                    │
//  │                                                                              │
//  │  RULE: Prod settings are sacred. Dev can experiment freely without risk.     │
//  │                                                                              │
//  └─────────────────────────────────────────────────────────────────────────────┘
//

import Foundation
import Carbon.HIToolbox

/// Talkie deployment environment - the single source of truth for all environment-specific config
public enum TalkieEnvironment: String, CaseIterable, Sendable {
    case production = "production"
    case dev = "dev"

    /// Detect current environment from bundle identifier
    public static var current: TalkieEnvironment {
        resolve(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    /// Demo bundles use dev services and storage, but they must not share
    /// mutable shortcuts with the main dev apps. The explicit `.demo` suffix
    /// gives local demo builds a stable identity without adding a third
    /// backend environment.
    public static func isDemoBundleIdentifier(_ bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.hasSuffix(".demo") == true
    }

    /// Resolve an environment without consulting process-global state.
    ///
    /// Talkie-owned identifiers default to `.production` unless they carry an
    /// explicit non-production suffix (`.dev`, `.demo`, `.tests`, `.uitests`)
    /// or belong to a dev-only executable. Release bundle ids are stamped by CI
    /// (`vars.TALKIE_MAC_*_BUNDLE_ID`) and can differ from the ids hardcoded in
    /// this repo: v2.5.39/v2.5.40 shipped the agent as `to.talkie.app.agent`,
    /// which missed the old production allow-list, resolved `.dev`, listened on
    /// `to.talkie.agent.xpc.dev`, and never met the production app. A missed id
    /// must land on `.production` — the cosmetic direction — never on `.dev`,
    /// which silently detaches the process into its own namespace.
    ///
    /// Test runners are intentionally treated as dev even when Xcode gives them
    /// a bundle identifier without the normal `.dev` suffix. An unknown
    /// command-line process has no bundle identifier and is also kept away from
    /// production storage.
    public static func resolve(bundleIdentifier: String?) -> TalkieEnvironment {
        guard let bundleIdentifier else { return .dev }

        let devSuffixes = [".dev", ".demo", ".tests", ".uitests"]
        if devSuffixes.contains(where: bundleIdentifier.hasSuffix) { return .dev }

        // Dev-only executables that ship no production variant.
        let devOnlyBundleIdentifiers: Set<String> = [
            "to.talkie.app.headless",
        ]
        if devOnlyBundleIdentifiers.contains(bundleIdentifier) { return .dev }

        if bundleIdentifier == "to.talkie" || bundleIdentifier.hasPrefix("to.talkie.") {
            return .production
        }

        // Non-Talkie processes (xctest hosts, third-party embedders) stay dev.
        return .dev
    }

    // MARK: - Display Names

    public var displayName: String {
        switch self {
        case .production: return "Production"
        case .dev: return "Dev"
        }
    }

    public var badge: String {
        switch self {
        case .production: return "PROD"
        case .dev: return "DEV"
        }
    }

    // MARK: - Parameterized Helper Lookups

    /// Get bundle ID for any helper kind in this environment
    public func bundleId(for kind: TalkieHelper) -> String {
        kind.bundleId(for: self)
    }

    /// Get XPC service name for any helper kind in this environment
    public func xpcServiceName(for kind: TalkieHelper) -> String {
        kind.xpcServiceName(for: self)
    }

    /// Get launchd label for any helper kind in this environment
    public func launchdLabel(for kind: TalkieHelper) -> String {
        kind.launchdLabel(for: self)
    }

    /// Get URL scheme for any helper kind in this environment
    public func urlScheme(for kind: TalkieHelper) -> String {
        kind.urlScheme(for: self)
    }

    /// Resolve an app-owned Keychain service without changing its deployed
    /// production name. Non-production processes receive an isolated service.
    public func keychainServiceName(_ productionServiceName: String) -> String {
        environmentScopedIdentifier(productionServiceName)
    }

    // MARK: - Bundle Identifiers

    /// Talkie main app bundle ID
    public var talkieBundleId: String {
        switch self {
        case .production: return "to.talkie.app.mac"
        case .dev: return "to.talkie.app.mac" + VoxOperatorTestProfile.devSuffix
        }
    }

    /// TalkieAgent menu bar app bundle ID
    @available(*, deprecated, message: "Use TalkieHelper.agent.bundleId(for:) or env.bundleId(for: .agent)")
    public var liveBundleId: String { bundleId(for: .agent) }

    /// TalkieEngine background service bundle ID
    @available(*, deprecated, message: "Use TalkieHelper.engine.bundleId(for:) or env.bundleId(for: .engine)")
    public var engineBundleId: String { bundleId(for: .engine) }



    // MARK: - XPC Service Names

    /// TalkieEngine XPC service name
    @available(*, deprecated, message: "Use TalkieHelper.engine.xpcServiceName(for:)")
    public var engineXPCService: String { xpcServiceName(for: .engine) }

    /// TalkieAgent XPC service name
    @available(*, deprecated, message: "Use TalkieHelper.agent.xpcServiceName(for:)")
    public var liveXPCService: String { xpcServiceName(for: .agent) }



    // MARK: - Launchd Labels

    /// Launchd label for TalkieEngine (same as bundle ID)
    @available(*, deprecated, message: "Use TalkieHelper.engine.launchdLabel(for:)")
    public var engineLaunchdLabel: String { launchdLabel(for: .engine) }

    /// Launchd label for TalkieAgent (same as bundle ID)
    @available(*, deprecated, message: "Use TalkieHelper.agent.launchdLabel(for:)")
    public var liveLaunchdLabel: String { launchdLabel(for: .agent) }



    // MARK: - URL Schemes

    /// Talkie URL scheme (e.g., "talkie", "talkie-dev")
    public var talkieURLScheme: String {
        switch self {
        case .production: return "talkie"
        case .dev: return VoxOperatorTestProfile.isEnabled ? "talkie-vox-dev" : "talkie-dev"
        }
    }

    /// TalkieAgent URL scheme
    @available(*, deprecated, message: "Use TalkieHelper.agent.urlScheme(for:)")
    public var liveURLScheme: String { urlScheme(for: .agent) }

    /// TalkieEngine URL scheme
    @available(*, deprecated, message: "Use TalkieHelper.engine.urlScheme(for:)")
    public var engineURLScheme: String { urlScheme(for: .engine) }



    // MARK: - App Locations

    /// Typical installation location for this environment
    public var expectedInstallLocation: String {
        switch self {
        case .production:
            return "/Applications/Talkie.app"
        case .dev:
            return userInstalledAppURL(named: "Talkie.app").path
        }
    }

    // MARK: - Settings & Storage

    /// UserDefaults suite name for shared settings between Talkie and TalkieAgent
    public var sharedSettingsSuite: String {
        sharedSettingsSuite(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    /// Resolve the shared settings suite for a specific executable identity.
    /// Demo Talkie and TalkieAgent share one demo suite. They do not read or
    /// modify the main dev shortcut configuration.
    public func sharedSettingsSuite(bundleIdentifier: String?) -> String {
        let baseSuite = configuredIdentifier(
            environmentKey: "TALKIE_MAC_SHARED_SETTINGS_SUITE",
            infoDictionaryKey: "TalkieSharedSettingsSuite",
            fallback: "to.talkie.app.shared"
        )

        if Self.isDemoBundleIdentifier(bundleIdentifier) {
            return baseSuite.hasSuffix(".demo") ? baseSuite : "\(baseSuite).demo"
        }

        return environmentScopedIdentifier(baseSuite)
    }

    /// App Group identifier for macOS helpers and shared containers.
    public var macAppGroupIdentifier: String {
        configuredIdentifier(
            environmentKey: "TALKIE_MAC_APP_GROUP",
            infoDictionaryKey: "TalkieMacAppGroupIdentifier",
            fallback: defaultMacAppGroupIdentifier
        )
    }



    private var defaultMacAppGroupIdentifier: String {
        switch self {
        case .production: return "group.to.talkie.app.mac"
        case .dev: return "group.to.talkie.app.mac.dev"
        }
    }

    /// Application Support directory name for this environment
    public var appSupportDirectoryName: String {
        switch self {
        case .production: return "Talkie"
        case .dev: return VoxOperatorTestProfile.isEnabled ? "Talkie.vox.dev" : "Talkie.dev"
        }
    }

    /// Full path to Application Support directory for this environment
    public var appSupportDirectory: URL {
        appSupportDirectory(in: .applicationSupportDirectory)
    }

    /// Environment-specific root below a supplied Application Support directory.
    /// This overload keeps path resolution testable without touching the file system.
    public func appSupportDirectory(in applicationSupportDirectory: URL) -> URL {
        applicationSupportDirectory
            .appending(path: appSupportDirectoryName, directoryHint: .isDirectory)
    }

    /// Environment-specific root below a supplied Documents directory.
    /// User-configured export paths remain untouched; this is only for defaults
    /// and automatic app-owned shadows.
    public func documentsDirectory(in documentsDirectory: URL = .documentsDirectory) -> URL {
        documentsDirectory
            .appending(path: appSupportDirectoryName, directoryHint: .isDirectory)
    }

    /// Environment-specific root below a supplied Pictures directory.
    public func picturesDirectory(in picturesDirectory: URL) -> URL {
        picturesDirectory
            .appending(path: appSupportDirectoryName, directoryHint: .isDirectory)
    }

    /// Console definitions are mutable app configuration, so dev receives its
    /// own root while production keeps the deployed `~/.talkie` location.
    public func consoleConfigurationDirectory(in homeDirectory: URL) -> URL {
        let directoryName = self == .production ? ".talkie" : ".talkie" + VoxOperatorTestProfile.devSuffix
        return homeDirectory.appending(path: directoryName, directoryHint: .isDirectory)
    }

    /// Global console configuration URL for this environment.
    public func consoleGlobalConfigurationURL(in homeDirectory: URL) -> URL {
        let filename = self == .production ? ".talkierc" : ".talkierc" + VoxOperatorTestProfile.devSuffix
        return homeDirectory.appending(path: filename, directoryHint: .notDirectory)
    }

    /// Resolve a helper-owned store while preserving its deployed production path.
    /// Dev helper stores are nested under `Talkie.dev` so none can read or write
    /// the corresponding production helper directory.
    public func componentAppSupportDirectory(
        named componentName: String,
        in applicationSupportDirectory: URL = .applicationSupportDirectory
    ) -> URL {
        switch self {
        case .production:
            applicationSupportDirectory
                .appending(path: componentName, directoryHint: .isDirectory)
        case .dev:
            appSupportDirectory(in: applicationSupportDirectory)
                .appending(path: componentName, directoryHint: .isDirectory)
        }
    }

    /// Stable user-local app install directory for this environment.
    ///
    /// Dev builds use this as their runnable location so Accessibility, launchd,
    /// and runtime manifests all point at one path instead of whichever DerivedData
    /// build happened to be newest.
    public var userInstalledApplicationsDirectory: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser

        switch self {
        case .production:
            return home
                .appendingPathComponent("Applications", isDirectory: true)
                .appendingPathComponent(appSupportDirectoryName, isDirectory: true)
        case .dev:
            if VoxOperatorTestProfile.isEnabled { return VoxOperatorTestProfile.applicationsDirectory(in: home) }
            return home
                .appendingPathComponent("Applications", isDirectory: true)
                .appendingPathComponent("dev", isDirectory: true)
                .appendingPathComponent("Talkie", isDirectory: true)
        }
    }

    public func userInstalledAppURL(named appName: String) -> URL {
        userInstalledApplicationsDirectory
            .appendingPathComponent(appName, isDirectory: true)
    }

    /// Database directory for this environment
    public var databaseDirectory: URL {
        appSupportDirectory.appendingPathComponent("Database")
    }

    /// Logs directory for this environment
    public var logsDirectory: URL {
        appSupportDirectory.appendingPathComponent("Logs")
    }

    // MARK: - Hotkey Configuration

    /// Hotkey signature prefix (4-char OSType needs 2-char prefix + 2-char suffix)
    /// Ensures dev/prod hotkeys don't conflict at the OS level
    public var hotkeySignaturePrefix: String {
        if self == .dev && VoxOperatorTestProfile.isEnabled { return "VX" }
        if Self.isDemoBundleIdentifier(Bundle.main.bundleIdentifier) {
            return "DM"
        }

        switch self {
        case .production: return "TL"  // TLIV, TLPT, etc.
        case .dev: return "DL"         // DLIV, DLPT, etc.
        }
    }

    /// Default hotkey modifiers - dev adds an extra modifier to avoid muscle-memory conflicts
    public var defaultHotkeyModifiers: UInt32 {
        if self == .dev && VoxOperatorTestProfile.isEnabled { return UInt32(cmdKey | controlKey | shiftKey) }
        if Self.isDemoBundleIdentifier(Bundle.main.bundleIdentifier) {
            return UInt32(optionKey | controlKey | shiftKey)            // ⌃⌥⇧
        }

        switch self {
        case .production: return UInt32(cmdKey | optionKey)              // ⌥⌘
        case .dev: return UInt32(cmdKey | optionKey | controlKey)        // ⌃⌥⌘
        }
    }

    /// Capture shortcuts use Hyper in production and dev. Demo builds remove
    /// Command so both agents can register the same capture keys at once.
    public var captureHotkeyModifiers: UInt32 {
        if self == .dev && VoxOperatorTestProfile.isEnabled { return UInt32(cmdKey | controlKey | shiftKey) }
        if Self.isDemoBundleIdentifier(Bundle.main.bundleIdentifier) {
            return UInt32(optionKey | controlKey | shiftKey)             // ⌃⌥⇧
        }

        return UInt32(cmdKey | optionKey | controlKey | shiftKey)        // Hyper
    }

    // MARK: - Visual Indicators

    /// Whether to show environment badge in UI
    public var showEnvironmentBadge: Bool {
        self != .production
    }

    /// Color for environment indicator (matches engine badge colors)
    public var indicatorColor: String {
        switch self {
        case .production: return "blue"
        case .dev: return "red"
        }
    }

    // MARK: - Web Services

    /// API base URL (backend for auth, entitlements, data)
    public var apiBaseURL: String {
        switch self {
        case .production: return "https://api.talkie.to"
        case .dev: return "https://api.talkie.to"      // Use prod API in dev too
        }
    }

    /// Dedicated base URL for the new live-workflow/control-plane API.
    /// This intentionally moves independently from older API consumers.
    public var workflowAPIBaseURL: String {
        configuredServiceURL(
            environmentKey: "TALKIE_WORKFLOW_API_BASE_URL",
            infoDictionaryKey: "TalkieWorkflowAPIBaseURL",
            fallback: "https://api.talkie.to"
        )
    }

    /// Clerk auth domain (hosted sign-in UI - "Account Portal" in Clerk)
    public var authDomain: String {
        switch self {
        case .production: return "https://clerk.usetalkie.com"
        case .dev: return "https://supreme-stallion-9.clerk.accounts.dev"
        }
    }

    /// User portal domain (account, devices, usage dashboard)
    public var portalDomain: String {
        switch self {
        case .production: return "https://my.usetalkie.com"
        case .dev: return "https://my.usetalkie.com"  // No dev portal yet
        }
    }

    /// Cloud services gateway URL
    public var cloudBaseURL: String {
        switch self {
        case .production: return "https://cloud.usetalkie.com"
        case .dev: return "https://cloud.usetalkie.com"  // TBD
        }
    }

    private func configuredServiceURL(
        environmentKey: String,
        infoDictionaryKey: String,
        fallback: String
    ) -> String {
        if let override = ProcessInfo.processInfo.environment[environmentKey]?.trimmedForURLOverride {
            return override
        }

        if let override = Bundle.main.object(forInfoDictionaryKey: infoDictionaryKey) as? String,
           let trimmed = override.trimmedForURLOverride {
            return trimmed
        }

        return fallback
    }

    private func configuredIdentifier(
        environmentKey: String,
        infoDictionaryKey: String,
        fallback: String
    ) -> String {
        if let override = ProcessInfo.processInfo.environment[environmentKey]?.trimmedForIdentifierOverride {
            return override
        }

        if let override = Bundle.main.object(forInfoDictionaryKey: infoDictionaryKey) as? String,
           let trimmed = override.trimmedForIdentifierOverride {
            return trimmed
        }

        return fallback
    }

    private func environmentScopedIdentifier(_ identifier: String) -> String {
        switch self {
        case .production:
            return identifier
        case .dev:
            let suffix = VoxOperatorTestProfile.devSuffix
            return identifier.hasSuffix(suffix) ? identifier : identifier + suffix
        }
    }
}

private extension String {
    var trimmedForURLOverride: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var trimmedForIdentifierOverride: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Convenience Global

/// Current environment for this process
public let currentEnvironment = TalkieEnvironment.current
