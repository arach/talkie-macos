//
//  PermissionsSettingsSection.swift
//  TalkieAgent
//
//  Permission Center - shows all required permissions and their status
//

import SwiftUI
import AVFoundation
import AppKit
import ApplicationServices
import CoreGraphics
import TalkieKit

// MARK: - Permission Types

enum PermissionType: String, CaseIterable, Identifiable {
    case microphone
    case accessibility
    case screenRecording

    var id: String { rawValue }

    var title: String {
        switch self {
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
        }
    }

    var icon: String {
        switch self {
        case .microphone: return "mic.fill"
        case .accessibility: return "hand.point.up.left.fill"
        case .screenRecording: return "rectangle.dashed.badge.record"
        }
    }

    var description: String {
        switch self {
        case .microphone:
            return "Required to record audio for transcription"
        case .accessibility:
            return "Required to automatically paste transcribed text (simulates Cmd+V)"
        case .screenRecording:
            return "Used to capture screenshots and on-screen context for memos"
        }
    }

    var shortDescription: String {
        switch self {
        case .microphone:
            return "For recording audio"
        case .accessibility:
            return "For auto-paste"
        case .screenRecording:
            return "For screenshots and context"
        }
    }

    var isRequired: Bool {
        switch self {
        case .microphone, .accessibility:
            return true
        case .screenRecording:
            return false
        }
    }

    var settingsURL: URL? {
        switch self {
        case .microphone:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .accessibility:
            return nil
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }
    }
}

// MARK: - Permission Status

enum PermissionStatus {
    case granted
    case denied
    case notDetermined
    case restricted

    var color: Color {
        switch self {
        case .granted: return .green
        case .denied: return .red
        case .notDetermined: return .orange
        case .restricted: return .gray
        }
    }

    var label: String {
        switch self {
        case .granted: return "Granted"
        case .denied: return "Denied"
        case .notDetermined: return "Not Set"
        case .restricted: return "Restricted"
        }
    }

    var icon: String {
        switch self {
        case .granted: return "checkmark.circle.fill"
        case .denied: return "xmark.circle.fill"
        case .notDetermined: return "questionmark.circle.fill"
        case .restricted: return "lock.circle.fill"
        }
    }
}

// MARK: - Permission Manager

// MARK: - Thread-Safe Accessibility Cache

/// Thread-safe cache for accessibility permission.
/// This is separate from PermissionManager to allow nonisolated access from any context.
final class AccessibilityCache: @unchecked Sendable {
    static let shared = AccessibilityCache()

    private let lock = NSLock()
    private var cachedResult: Bool?
    private var cacheTime: Date?

    // Cache durations based on current permission state
    private let grantedCacheDuration: TimeInterval = 24 * 3600  // 24 hours when granted
    private let missingCacheDuration: TimeInterval = 10         // 10 seconds when missing (user may grant any moment)

    private init() {}

    /// Whether accessibility is available (uses cached value if fresh, thread-safe).
    var hasPermission: Bool {
        // Check cache while holding lock
        lock.lock()
        if let cached = cachedResult, let time = cacheTime {
            let cacheDuration = cached ? grantedCacheDuration : missingCacheDuration
            if Date().timeIntervalSince(time) < cacheDuration {
                lock.unlock()
                return cached
            }
        }
        lock.unlock()

        // Cache miss or expired - check outside lock to avoid blocking other threads
        let result = AXIsProcessTrusted()

        // Update cache
        lock.lock()
        cachedResult = result
        cacheTime = Date()
        lock.unlock()

        return result
    }

    /// Pre-flight check: call this on boot to warm the cache.
    @discardableResult
    func preflight() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let result = AXIsProcessTrusted()
        cachedResult = result
        cacheTime = Date()
        return result
    }

    /// Invalidate the cache (e.g., when paste fails).
    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        cachedResult = nil
        cacheTime = nil
    }

    /// Report a failure and immediately re-check.
    func reportFailure() {
        lock.lock()
        defer { lock.unlock() }
        let result = AXIsProcessTrusted()
        cachedResult = result
        cacheTime = Date()
    }
}

@MainActor
class PermissionManager: ObservableObject {
    static let shared = PermissionManager()

    @Published var microphoneStatus: PermissionStatus = .notDetermined
    @Published var accessibilityStatus: PermissionStatus = .notDetermined
    @Published var screenRecordingStatus: PermissionStatus = .notDetermined

    private var pollTimer: Timer?

    /// Thread-safe accessor for accessibility permission (delegates to AccessibilityCache).
    /// Can be safely called from any context.
    nonisolated var hasAccessibilityPermission: Bool {
        AccessibilityCache.shared.hasPermission
    }

    /// Pre-flight check: call this on boot to warm the accessibility cache.
    @discardableResult
    func preflightAccessibilityCheck() -> Bool {
        let result = AccessibilityCache.shared.preflight()
        accessibilityStatus = result ? .granted : .denied
        return result
    }

    /// Report an accessibility-related failure (e.g., paste didn't work).
    nonisolated func reportAccessibilityFailure() {
        AccessibilityCache.shared.reportFailure()
    }

    init() {
        refreshAll()
    }

    func refreshAll() {
        checkMicrophone()
        checkAccessibility()
        checkScreenRecording()
    }

    func checkMicrophone() {
        microphoneStatus = switch MicrophonePermission.status {
        case .granted: .granted
        case .denied: .denied
        case .notDetermined: .notDetermined
        }
    }

    func checkAccessibility() {
        // Use the shared cache and update our published status
        let result = AccessibilityCache.shared.preflight()
        accessibilityStatus = result ? .granted : .denied
    }

    func checkScreenRecording() {
        screenRecordingStatus = CGPreflightScreenCaptureAccess() ? .granted : .denied
    }

    /// Triggers the system Screen Recording prompt on first call; subsequent calls
    /// no-op (CGRequestScreenCaptureAccess only prompts once per app lifetime).
    /// After denial, the user must grant via System Settings.
    @discardableResult
    func requestScreenRecording() -> Bool {
        let granted = CGRequestScreenCaptureAccess()
        screenRecordingStatus = granted ? .granted : .denied
        return granted
    }

    @discardableResult
    func requestMicrophone() async -> Bool {
        let currentStatus = MicrophonePermission.status

        switch currentStatus {
        case .granted:
            microphoneStatus = .granted
            return true
        case .notDetermined:
            let granted = await MicrophonePermission.request()
            microphoneStatus = granted ? .granted : .denied
            return granted
        case .denied:
            microphoneStatus = .denied
            return false
        }
    }

    func requestAccessibility() {
        AccessibilityInstallAssistant.shared.present()
        startPolling()
    }

    func openSettings(for permission: PermissionType) {
        if permission == .accessibility {
            AccessibilityInstallAssistant.shared.present()
        } else if permission == .screenRecording {
            AccessibilityInstallAssistant.shared.present(permission: .screenRecording)
        } else if let url = permission.settingsURL {
            openSystemSettings(url)
        }

        // Start polling to detect when permission is granted
        startPolling()
    }

    /// Reliably open a System Settings URL.
    /// NSWorkspace.shared.open can silently fail from background MachService context,
    /// so we fall back to /usr/bin/open which always works.
    private func openSystemSettings(_ url: URL) {
        if !NSWorkspace.shared.open(url) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = [url.absoluteString]
            try? process.run()
        }
    }

    func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }

        // Stop polling after 60 seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            self?.stopPolling()
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func status(for permission: PermissionType) -> PermissionStatus {
        switch permission {
        case .microphone: return microphoneStatus
        case .accessibility: return accessibilityStatus
        case .screenRecording: return screenRecordingStatus
        }
    }

    var allRequiredGranted: Bool {
        PermissionType.allCases
            .filter(\.isRequired)
            .allSatisfy { status(for: $0) == .granted }
    }

    /// Dispatches the appropriate request flow for a permission and falls back
    /// to opening System Settings when the in-app prompt isn't available or was
    /// already denied. Shared by Settings → Permissions and About → Permissions.
    func handleRequest(for permission: PermissionType) {
        switch permission {
        case .microphone:
            switch microphoneStatus {
            case .notDetermined:
                Task { @MainActor in
                    let granted = await requestMicrophone()
                    if !granted {
                        openSettings(for: permission)
                    }
                }
            case .granted, .denied, .restricted:
                openSettings(for: permission)
            }
        case .accessibility:
            if accessibilityStatus == .granted {
                openSettings(for: permission)
            } else {
                requestAccessibility()
            }
        case .screenRecording:
            AccessibilityInstallAssistant.shared.present(permission: .screenRecording)
            startPolling()
        }
    }

    var grantedCount: Int {
        PermissionType.allCases.count { status(for: $0) == .granted }
    }

    var totalCount: Int { PermissionType.allCases.count }
}

// MARK: - Permissions Settings Section

struct PermissionsSettingsSection: View {
    @StateObject private var permissionManager = PermissionManager.shared
    @State private var showTroubleshooting = false

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "lock.shield",
                title: "Permissions",
                subtitle: "Allow Talkie Agent to record, capture, and paste on this Mac."
            )
        } content: {
            SettingsCard(title: "Access") {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    HStack(spacing: Spacing.md) {
                        Image(systemName: permissionManager.allRequiredGranted ? "checkmark.shield" : "exclamationmark.shield")
                            .font(SettingsType.sectionTitle)
                            .foregroundStyle(permissionManager.allRequiredGranted ? SemanticColor.success : SemanticColor.warning)

                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text(permissionManager.allRequiredGranted ? "All set" : "Action required")
                                .font(SettingsType.sectionTitle)
                                .foregroundStyle(AgentTheme.textPrimary)
                            Text("\(permissionManager.grantedCount) of \(permissionManager.totalCount) permissions granted")
                                .font(SettingsType.caption)
                                .foregroundStyle(AgentTheme.textSecondary)
                        }

                        Spacer()
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            permissionManager.refreshAll()
                        }
                        .settingsRoutineAction()
                    }

                    Divider()

                    ForEach(PermissionType.allCases) { permission in
                        PermissionSettingsRow(
                            permission: permission,
                            status: permissionManager.status(for: permission),
                            onRequest: { permissionManager.handleRequest(for: permission) }
                        )
                    }
                }
            }

            SettingsCard {
                DisclosureGroup("Troubleshooting", isExpanded: $showTroubleshooting) {
                    PermissionTroubleshootingDetails()
                        .padding(.top, Spacing.md)
                }
                .font(SettingsType.rowTitle)
                .tint(AgentTheme.textSecondary)
            }
        }
        .onAppear {
            permissionManager.refreshAll()
            showTroubleshooting = permissionManager.grantedCount < permissionManager.totalCount
        }
    }
}

private struct PermissionTroubleshootingDetails: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Label("Toggle permissions off and on if they seem stuck.", systemImage: "arrow.clockwise")
            Label("Remove and re-add the app in System Settings if issues persist.", systemImage: "trash")
            Label("Permissions can reset after app updates or rebuilds.", systemImage: "hammer")

            if let bundleID = Bundle.main.bundleIdentifier, bundleID.hasSuffix(".dev") {
                Divider()
                Text("Look for this app in System Settings:")
                Text(bundleID)
                    .font(SettingsType.technical)
                    .textSelection(.enabled)
            }
        }
        .font(SettingsType.body)
        .foregroundStyle(AgentTheme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Permission Row

struct PermissionSettingsRow: View {
    let permission: PermissionType
    let status: PermissionStatus
    let onRequest: () -> Void

    private var actionLabel: String {
        switch status {
        case .granted: return "Review"
        case .notDetermined:
            return permission == .microphone ? "Request" : "Enable"
        case .denied: return "Open Settings"
        case .restricted: return "Review"
        }
    }

    var body: some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: status == .granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(status == .granted ? SemanticColor.success : AgentTheme.textSecondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(permission.title)
                    .font(SettingsType.rowTitle)
                    .foregroundStyle(AgentTheme.textPrimary)
                Text(permission.shortDescription)
                    .font(SettingsType.caption)
                    .foregroundStyle(AgentTheme.textSecondary)
            }

            Spacer()
            Text(status.label)
                .font(SettingsType.caption)
                .foregroundStyle(status.color)
            Button(actionLabel, systemImage: "arrow.up.right.square", action: onRequest)
                .settingsRoutineAction()
        }
        .padding(.vertical, Spacing.sm)
    }
}

#Preview {
    PermissionsSettingsSection()
        .frame(width: 500, height: 600)
        .background(AgentTheme.background)
}
