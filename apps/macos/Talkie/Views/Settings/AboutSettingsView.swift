//
//  AboutSettingsView.swift
//  Talkie macOS
//
//  Combined app info, version, and permissions view
//  Consolidates: Debug Info + Permissions
//

import SwiftUI
import TalkieKit

private let log = Log(.ui)

struct AboutSettingsView: View {
    private let permissionsManager = PermissionsManager.shared
    private let settings = SettingsManager.shared
    private var memosVM: MemosViewModel { MemosViewModel.shared }

    @State private var showCopiedToast = false

    private var environment: String {
        #if DEBUG
        return "Development"
        #else
        return "Production"
        #endif
    }

    private var bundleID: String {
        Bundle.main.bundleIdentifier ?? "Unknown"
    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }

    private var systemInfo: String {
        let processInfo = ProcessInfo.processInfo
        return "macOS \(processInfo.operatingSystemVersionString)"
    }

    private var chipInfo: String {
        #if arch(arm64)
        return "Apple Silicon"
        #else
        return "Intel"
        #endif
    }

    private var grantedPermissionsCount: Int {
        return [
            permissionsManager.microphoneStatus == .granted,
            permissionsManager.accessibilityStatus == .granted
        ].filter { $0 }.count
    }

    private var totalPermissionsCount: Int {
        2
    }

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "info.circle",
                title: "About",
                subtitle: "App information, system details, and permissions."
            )
        } content: {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                // App Info Section
                appInfoSection

                // Update Section
                updateSection

                // System Section
                systemSection

                // Permissions Section
                permissionsSection

                // Agent Permissions Section (queried via XPC)
                agentPermissionsSection

                // Support Section
                supportSection
            }
        }
        .overlay(alignment: .bottom) {
            if showCopiedToast {
                copiedToast
            }
        }
        .onAppear {
            log.debug("AboutSettingsView appeared")
            permissionsManager.refreshAllPermissions()
        }
    }

    // MARK: - App Info Section

    private var appInfoSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {


                SettingsSectionHeading(title: "App information")

                Spacer()

                StatusBadge(.neutral, environment)
            }

            VStack(spacing: Spacing.sm) {
                infoRow(label: "Version", value: "\(version) (\(build))", icon: "number", isData: true)
                infoRow(label: "Bundle ID", value: bundleID, icon: "app.badge", isData: true)
                infoRow(label: "Settings config", value: settings.settingsConfigurationPath, icon: "slider.horizontal.3", isData: true)
                infoRow(label: "Workflow config", value: settings.workflowControlPlaneConfigPath, icon: "wand.and.stars", isData: true)
                infoRow(label: "Context rules config", value: ContextRuleStore.shared.displayPath, icon: "app.badge.checkmark", isData: true)
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    // MARK: - Update Section

    private var updateChecker = UpdateChecker.shared
    @AppStorage("updateChecker.autoCheck") private var autoCheckUpdates = true

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {
                SettingsSectionHeading(title: "Updates")

                Spacer()

                if updateChecker.isChecking {
                    BrailleSpinner(size: 10)
                } else if let update = updateChecker.availableUpdate {
                    StatusBadge(.accent, "v\(update.version) available", icon: "arrow.down.circle")
                }

                Toggle("Check automatically", isOn: $autoCheckUpdates)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(Theme.current.typeCaption)
            }

            if let update = updateChecker.availableUpdate {
                // Update available
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    if !update.releaseNotes.isEmpty {
                        Text(String(update.releaseNotes.prefix(200)) + (update.releaseNotes.count > 200 ? "..." : ""))
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundSecondary)
                            .lineLimit(3)
                    }

                    HStack(spacing: Spacing.sm) {
                        Button("Download Update") {
                            updateChecker.downloadUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("View Release") {
                            updateChecker.viewReleasePage()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        Button("Skip") {
                            updateChecker.skipCurrentUpdate()
                        }
                        .buttonStyle(.plain)
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundMuted)
                    }
                }
            } else {
                // Up to date or checking
                HStack(spacing: Spacing.sm) {
                    if !updateChecker.isChecking {
                        Image(systemName: "checkmark.circle.fill")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                        Text("You're up to date")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundSecondary)
                    }

                    Spacer()

                    Button {
                        Task { await updateChecker.check() }
                    } label: {
                        HStack(spacing: Spacing.xxs) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 9))
                            Text("Check now")
                                .font(Theme.current.typeCaption)
                        }
                        .foregroundColor(Theme.current.foregroundSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(updateChecker.isChecking)
                }
            }

            if let error = updateChecker.lastError {
                HStack(spacing: Spacing.xxs) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(SemanticColor.warning)
                    Text(error)
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundSecondary)
                }
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private var systemSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {


                SettingsSectionHeading(title: "System")

                Spacer()
            }

            VStack(spacing: Spacing.sm) {
                infoRow(label: "Operating system", value: systemInfo, icon: "desktopcomputer")
                infoRow(label: "Processor", value: chipInfo, icon: "cpu")
                infoRow(label: "Voice memos", value: memosVM.totalCount.formatted(), icon: "doc.text")
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    // MARK: - Permissions Section

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {


                SettingsSectionHeading(title: "Permissions")

                Spacer()

                StatusBadge(
                    grantedPermissionsCount == totalPermissionsCount ? .success : .warning,
                    "\(grantedPermissionsCount)/\(totalPermissionsCount) required"
                )
                .help("Required permissions granted. Screen Recording is optional.")
            }

            VStack(spacing: Spacing.sm) {
                SettingsPermissionRow(
                    icon: "mic.fill",
                    name: "Microphone",
                    description: "Voice memos and recordings",
                    status: permissionsManager.microphoneStatus,
                    onRequest: {
                        if permissionsManager.microphoneStatus == .notDetermined {
                            permissionsManager.requestMicrophonePermission()
                        } else {
                            permissionsManager.openMicrophoneSettings()
                        }
                    }
                )

                SettingsPermissionRow(
                    icon: "accessibility",
                    name: "Accessibility",
                    description: "Auto-paste after dictation",
                    status: permissionsManager.accessibilityStatus,
                    onRequest: {
                        permissionsManager.requestAccessibilityPermission()
                    }
                )

                SettingsPermissionRow(
                    icon: "rectangle.dashed.badge.record",
                    name: "Screen Recording",
                    description: "Optional — enables screen context capture",
                    status: permissionsManager.screenRecordingStatus,
                    onRequest: {
                        if permissionsManager.screenRecordingStatus == .granted {
                            permissionsManager.openScreenRecordingSettings()
                        } else {
                            permissionsManager.requestScreenRecordingPermission()
                        }
                    }
                )
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    // MARK: - Agent Permissions Section

    private var agentState: AgentServiceState { ServiceManager.shared.live }

    private var agentHasPermissionSnapshot: Bool {
        agentState.hasMicrophonePermission != nil || agentState.hasAccessibilityPermission != nil
    }

    private var agentPermissionStatus: (mic: PermissionStatus, ax: PermissionStatus) {
        let mic: PermissionStatus = agentState.hasMicrophonePermission.map { $0 ? .granted : .denied } ?? .unknown
        let ax: PermissionStatus = agentState.hasAccessibilityPermission.map { $0 ? .granted : .denied } ?? .unknown
        return (mic, ax)
    }

    private var agentGrantedCount: Int {
        let s = agentPermissionStatus
        return (s.mic == .granted ? 1 : 0) + (s.ax == .granted ? 1 : 0)
    }

    private var agentPermissionsSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {


                SettingsSectionHeading(title: "Agent permissions")

                Spacer()

                HStack(spacing: Spacing.xxs) {
                    Circle()
                        .fill(agentAccentColor)
                        .frame(width: 6, height: 6)
                    Text(agentStatusLabel)
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(agentAccentColor)
                }
            }

            if agentState.isXPCConnected || agentHasPermissionSnapshot {
                let s = agentPermissionStatus
                VStack(spacing: Spacing.sm) {
                    SettingsPermissionRow(
                        icon: "mic.fill",
                        name: "Microphone",
                        description: "Hotkey recording and live dictation",
                        status: s.mic,
                        onRequest: { permissionsManager.requestAgentMicrophonePermission() }
                    )

                    SettingsPermissionRow(
                        icon: "accessibility",
                        name: "Accessibility",
                        description: "Direct text insertion after transcription",
                        status: s.ax,
                        onRequest: { permissionsManager.requestAgentAccessibilityPermission() }
                    )

                    if !agentState.isXPCConnected {
                        HStack(spacing: Spacing.sm) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundMuted)
                            Text(agentSnapshotDetail)
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                            Spacer()
                            if !agentState.isRunning {
                                Button("Launch Agent") {
                                    ServiceManager.shared.launchLive(resolvingConflicts: true)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(Spacing.sm)
                        .background(Theme.current.surface1)
                        .cornerRadius(CornerRadius.xs)
                    }
                }
            } else {
                HStack(spacing: Spacing.sm) {
                    Image(systemName: "info.circle")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundMuted)
                    Text("Talkie Agent permissions will appear here when the helper is available. This section no longer follows transient connection churn.")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundSecondary)
                    Spacer()
                    if !agentState.isRunning {
                        Button("Launch Agent") {
                            ServiceManager.shared.launchLive(resolvingConflicts: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(Spacing.sm)
                .background(Theme.current.surface1)
                .cornerRadius(CornerRadius.xs)
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private var agentAccentColor: Color {
        if agentState.isXPCConnected {
            return agentGrantedCount == 2 ? SemanticColor.positive : SemanticColor.warning
        }
        if agentHasPermissionSnapshot {
            return Theme.current.foregroundMuted
        }
        return .gray
    }

    private var agentStatusLabel: String {
        if agentState.isXPCConnected {
            return "\(agentGrantedCount)/2 GRANTED"
        }
        if agentHasPermissionSnapshot {
            return "LAST KNOWN"
        }
        return agentState.isRunning ? "Starting" : "Unavailable"
    }

    private var agentSnapshotDetail: String {
        if let lastCheck = agentState.lastPermissionCheck {
            return "Showing the last known Agent permission snapshot from \(TalkieDate.relativeCompact(lastCheck))."
        }
        return "Showing the last known Agent permission snapshot."
    }

    // MARK: - Support Section

    private var supportSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {


                SettingsSectionHeading(title: "Support")

                Spacer()
            }

            HStack(spacing: Spacing.sm) {
                supportButton("View Logs", icon: "list.bullet.rectangle") {
                    NavigationState.shared.navigateFromUI(to: .activityLog)
                }

                supportButton("Copy Debug Info", icon: "doc.on.doc") {
                    copyDebugInfo()
                }

                Spacer()
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private func supportButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                Text(title)
                    .font(Theme.current.typeRowTitle)
            }
            .foregroundColor(Theme.current.foregroundSecondary)
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)
            .background(Theme.current.surface1)
            .cornerRadius(CornerRadius.sm)
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.sm)
                    .stroke(Theme.current.divider, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    /// `isData` sets the value in mono: versions, identifiers, paths, counts.
    private func infoRow(label: String, value: String, icon: String, isData: Bool = false) -> some View {
        HStack {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundColor(Theme.current.foregroundMuted)
                .frame(width: 20)

            Text(label)
                .font(Theme.current.typeRowTitle)
                .foregroundColor(Theme.current.foregroundSecondary)

            Spacer()

            // Mono is wider, so data sits one step below its label.
            Text(value)
                .font(isData ? Theme.current.typeTechnicalValue : Theme.current.typeRowTitle)
                .foregroundColor(Theme.current.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(.vertical, Spacing.xxs)
    }

    private func copyDebugInfo() {
        let info = """
        Talkie Debug Info
        =================
        Version: \(version) (\(build))
        Bundle ID: \(bundleID)
        Environment: \(environment)
        Settings Config: \(settings.settingsConfigurationPath)
        Workflow Config: \(settings.workflowControlPlaneConfigPath)
        Context Rules Config: \(ContextRuleStore.shared.displayPath)

        System
        ------
        OS: \(systemInfo)
        Processor: \(chipInfo)

        Permissions
        -----------
        Microphone: \(permissionsManager.microphoneStatus.displayName)
        Accessibility: \(permissionsManager.accessibilityStatus.displayName)

        Data
        ----
        Voice Memos: \(memosVM.totalCount)
        """

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(info, forType: .string)

        withAnimation {
            showCopiedToast = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation {
                showCopiedToast = false
            }
        }
    }

    private var copiedToast: some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Theme.current.foregroundSecondary)
            Text("Debug info copied to clipboard")
                .font(Theme.current.typeCaption)
                .foregroundColor(Theme.current.foreground)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        .background(.ultraThinMaterial)
        .cornerRadius(CornerRadius.md)
        .shadow(color: .black.opacity(0.1), radius: 8, y: 4)
        .padding(.bottom, Spacing.lg)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Preview

#Preview {
    AboutSettingsView()
        .environment(SettingsManager.shared)
        .frame(width: 600, height: 700)
}
