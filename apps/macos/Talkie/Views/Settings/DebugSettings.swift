//
//  DebugSettings.swift
//  Talkie macOS
//
//  Extracted from SettingsView.swift
//

import SwiftUI
import TalkieKit

// Note: DebugSettingsView was removed as dead code. Settings now routes to:
// - Debug → DebugInfoView()
// - Performance → PerformanceSettingsView()
// - Server → ServerSettingsView()
// - Dev Control → DevControlPanelView()
// See SettingsColumns.swift for routing.

// MARK: - Debug Info Content

/// Extracted debug info content for use in tabbed view
struct DebugInfoContent: View {
    @Environment(SettingsManager.self) private var settingsManager: SettingsManager
    private var memosVM: MemosViewModel { MemosViewModel.shared }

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

    var body: some View {
        @Bindable var settings = settingsManager

        VStack(alignment: .leading, spacing: Spacing.lg) {
            // MARK: - App Info
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    Text("App information")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()

                    // Environment badge
                    Text(environment)
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(.white)
                        .padding(.horizontal, Spacing.xs)
                        .padding(.vertical, Spacing.xxs)
                        .background(environment == "Development" ? SemanticColor.warning : SemanticColor.positive)
                        .cornerRadius(CornerRadius.xs)
                }

                VStack(spacing: Spacing.sm) {
                    debugRow(label: "Bundle ID", value: bundleID, icon: "app.badge")
                    debugRow(label: "Version", value: "\(version) (\(build))", icon: "number")
                    debugRow(label: "Voice Memos", value: "\(memosVM.totalCount)", icon: "doc.text")
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Rendering
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    Text("Rendering")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()

                    if settingsManager.glassEffectsNeedsRestart {
                        Text("Restart required")
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundStyle(SemanticColor.warning)
                            .padding(.horizontal, Spacing.xs)
                            .padding(.vertical, Spacing.xxs)
                            .background(SemanticColor.warning.opacity(0.2))
                            .cornerRadius(CornerRadius.xs)
                    }
                }

                Toggle(isOn: $settings.enableGlassEffects) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Glass Effects")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foreground)
                        Text("Liquid glass backgrounds with blur and depth. Disable for better performance on older Macs.")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundMuted)
                    }
                }
                .toggleStyle(.switch)

                HStack(spacing: Spacing.xs) {
                    Image(systemName: "info.circle")
                        .font(Theme.current.typeCaption)
                    Text("Current: \(GlassConfig.enableGlassEffects ? "Enabled" : "Disabled"). Changes require app restart.")
                        .font(Theme.current.typeCaption)
                }
                .foregroundColor(Theme.current.foregroundMuted)
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Onboarding
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    Text("Onboarding")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()
                }

                HStack(spacing: Spacing.sm) {
                    Image(systemName: "wand.and.stars")
                        .font(Theme.current.typeSectionTitle)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text("Setup Wizard")
                            .font(Theme.current.typeRowTitle)
                        Text("Re-run the setup wizard to configure permissions, services, and models.")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundSecondary)
                    }

                    Spacer()

                    Button(action: {
                        OnboardingManager.shared.resetOnboarding()
                    }) {
                        Text("Restart")
                            .font(Theme.current.typeTechnicalLabel)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(Spacing.sm)
                .background(Theme.current.surface1)
                .cornerRadius(CornerRadius.sm)
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Configuration (JSON)
            SettingsJSONExportView()

            #if DEBUG
            // MARK: - Live Settings Dump
            LiveSettingsDumpView()
            #endif
        }
        .task {
            await memosVM.loadCount()
        }
    }

    @ViewBuilder
    private func debugRow(label: String, value: String, icon: String, valueColor: Color? = nil) -> some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: icon)
                .font(Theme.current.typeCaption)
                .foregroundColor(Theme.current.foregroundSecondary)
                .frame(width: 16)

            Text(label)
                .font(Theme.current.typeCaption)
                .foregroundColor(Theme.current.foregroundSecondary)
                .frame(width: 100, alignment: .leading)

            Text(value)
                .font(Theme.current.typeRowTitle)
                .foregroundColor(valueColor ?? Theme.current.foreground)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.sm)
        .background(Theme.current.surface1)
        .cornerRadius(CornerRadius.xs)
    }

}

// MARK: - Server Settings Content

/// Server settings content wrapper - embeds ServerSettingsEmbeddable
struct ServerSettingsContent: View {
    @Environment(SettingsManager.self) private var settingsManager: SettingsManager
    @State private var bridgeManager = BridgeManager.shared
    @State private var showEnableAlert = false
    @State private var showClaudeEnableAlert = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            // ACCESS section
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {
                    Text("Server access")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)
                    Spacer()
                }

                Toggle(isOn: serverEnabledBinding) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Enable TalkieServer")
                            .font(Theme.current.typeRowTitle)
                        Text("Explicitly unlock Bridge and Gateway server controls.")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundSecondary)
                    }
                }
                .toggleStyle(.switch)
            }
            .settingsSectionCard(padding: Spacing.md)

            // STATUS section
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {
                    Text("Server status")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)
                    Spacer()
                    HStack(spacing: Spacing.xxs) {
                        Circle()
                            .fill(bridgeManager.bridgeStatus == .running ? SemanticColor.positive : SemanticColor.warning)
                            .frame(width: 6, height: 6)
                        Text(bridgeManager.bridgeStatus.rawValue)
                            .font(Theme.current.typeCaption)
                            .foregroundColor(bridgeManager.bridgeStatus == .running ? SemanticColor.positive : SemanticColor.warning)
                    }
                }

                HStack(spacing: Spacing.sm) {
                    Image(systemName: bridgeManager.bridgeStatus.icon)
                        .font(Theme.current.typeSectionTitle)
                        .foregroundColor(Theme.current.foregroundSecondary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text(bridgeManager.bridgeStatus == .running ? "Server Running" : "Server \(bridgeManager.bridgeStatus.rawValue)")
                            .font(Theme.current.typeRowTitle)
                        Text(
                            bridgeManager.bridgeStatus == .running
                                ? "Port \(TalkieNetworkPorts.gateway) • Modules loaded"
                                : "Server is not running"
                        )
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundSecondary)
                    }

                    Spacer()

                    if bridgeManager.bridgeStatus == .running {
                        Button(action: { Task { await bridgeManager.stopBridge() } }) {
                            Text("Stop")
                                .font(Theme.current.typeTechnicalLabel)
                        }
                        .buttonStyle(.bordered)
                    } else if settingsManager.talkieServerEnabled {
                        Button(action: { Task { await bridgeManager.startBridge() } }) {
                            Text("Start")
                                .font(Theme.current.typeTechnicalLabel)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(Spacing.sm)
                .background(Theme.current.surface1)
                .cornerRadius(CornerRadius.sm)
            }
            .settingsSectionCard(padding: Spacing.md)

            // INFO
            HStack(alignment: .top, spacing: Spacing.sm) {
                Image(systemName: "info.circle")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundSecondary)

                Text("TalkieServer runs Bridge (remote connectivity) and Gateway (external APIs) as modules. Both require Tailscale for secure networking. Full settings available at Settings → Helpers.")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Spacing.sm)
            .background(Theme.current.surface1)
            .cornerRadius(CornerRadius.sm)
        }
        .onAppear {
            bridgeManager.checkStatus()
        }
        .alert("Enable TalkieServer?", isPresented: $showEnableAlert) {
            Button("Enable") {
                settingsManager.talkieServerEnabled = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This starts a local server for Bridge and optional Gateway modules.")
        }
    }

    private var serverEnabledBinding: Binding<Bool> {
        Binding(
            get: { settingsManager.talkieServerEnabled },
            set: { newValue in
                if newValue {
                    showEnableAlert = true
                } else {
                    settingsManager.talkieServerEnabled = false
                    Task { await bridgeManager.stopBridge() }
                }
            }
        )
    }
}

// MARK: - Dev Control Content

#if DEBUG
/// Dev control content - embeds key dev panel features
struct DevControlContent: View {
    private let serviceManager = ServiceManager.shared
    @Environment(EngineClient.self) private var engineClient

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            // Service Status
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {
                    Text("Active connections")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)
                    Spacer()
                    Button(action: { serviceManager.scan() }) {
                        HStack(spacing: Spacing.xxs) {
                            Image(systemName: "arrow.clockwise")
                            Text("Refresh")
                        }
                        .font(Theme.current.typeCaption)
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(Theme.current.foregroundSecondary)
                }

                HStack(spacing: Spacing.md) {
                    // Engine status
                    HStack(spacing: Spacing.sm) {
                        Circle()
                            .fill(engineClient.isConnected ? SemanticColor.positive : SemanticColor.error)
                            .frame(width: 8, height: 8)
                        Text("Engine")
                            .font(Theme.current.typeCaption)
                        if let pid = engineClient.status?.pid {
                            Text("PID \(pid)")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                        }
                    }
                    .padding(Spacing.sm)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)

                    // Agent status
                    HStack(spacing: Spacing.sm) {
                        Circle()
                            .fill(serviceManager.live.isRunning ? SemanticColor.positive : SemanticColor.error)
                            .frame(width: 8, height: 8)
                        Text("Agent")
                            .font(Theme.current.typeCaption)
                        if let pid = serviceManager.live.processId {
                            Text("PID \(pid)")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                        }
                    }
                    .padding(Spacing.sm)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // Process Management
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {
                    Text("Process management")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)
                    Spacer()
                }

                HStack(spacing: Spacing.sm) {
                    Button(action: {
                        _ = serviceManager.killAllDaemons(service: "TalkieEngine")
                        _ = serviceManager.killAllXcode(service: "TalkieEngine")
                    }) {
                        HStack(spacing: Spacing.xs) {
                            Image(systemName: "xmark.circle")
                            Text("Kill All Engines")
                        }
                        .font(Theme.current.typeCaption)
                    }
                    .buttonStyle(.bordered)

                    Button(action: {
                        _ = serviceManager.killAllDaemons(service: "TalkieAgent")
                        _ = serviceManager.killAllXcode(service: "TalkieAgent")
                    }) {
                        HStack(spacing: Spacing.xs) {
                            Image(systemName: "xmark.circle")
                            Text("Kill All Agent")
                        }
                        .font(Theme.current.typeCaption)
                    }
                    .buttonStyle(.bordered)

                    Spacer()
                }
                .padding(Spacing.sm)
                .background(Theme.current.surface1)
                .cornerRadius(CornerRadius.sm)
            }
            .settingsSectionCard(padding: Spacing.md)

            // Link to full panel
            HStack(alignment: .top, spacing: Spacing.sm) {
                Image(systemName: "info.circle")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundSecondary)

                Text("This is a summary view. For full dev controls including TTS testing, external data audit, and detailed logs, open the full Dev Control Panel from the Debug menu.")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Spacing.sm)
            .background(Theme.current.surface1)
            .cornerRadius(CornerRadius.sm)
        }
        .onAppear {
            serviceManager.scan()
            serviceManager.live.startMonitoring()
        }
    }
}
#endif

// MARK: - Debug Info View (Legacy - kept for compatibility)

struct DebugInfoView: View {
    @Environment(SettingsManager.self) private var settingsManager: SettingsManager
    private var memosVM: MemosViewModel { MemosViewModel.shared }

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

    var body: some View {
        @Bindable var settings = settingsManager

        return SettingsPageContainer {
            SettingsPageHeader(
                icon: "info.circle",
                title: "Debug info",
                subtitle: "Diagnostic information about the app environment."
            )
        } content: {
            // MARK: - App Info
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    Text("App information")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()

                    // Environment badge
                    Text(environment)
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(.white)
                        .padding(.horizontal, Spacing.xs)
                        .padding(.vertical, Spacing.xxs)
                        .background(environment == "Development" ? SemanticColor.warning : SemanticColor.positive)
                        .cornerRadius(CornerRadius.xs)
                }

                VStack(spacing: Spacing.sm) {
                    debugRow(label: "Bundle ID", value: bundleID, icon: "app.badge")
                    debugRow(label: "Version", value: "\(version) (\(build))", icon: "number")
                    debugRow(label: "Voice Memos", value: "\(memosVM.totalCount)", icon: "doc.text")
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Rendering
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    Text("Rendering")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()

                    if settingsManager.glassEffectsNeedsRestart {
                        Text("Restart required")
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundStyle(SemanticColor.warning)
                            .padding(.horizontal, Spacing.xs)
                            .padding(.vertical, Spacing.xxs)
                            .background(SemanticColor.warning.opacity(0.2))
                            .cornerRadius(CornerRadius.xs)
                    }
                }

                Toggle(isOn: $settings.enableGlassEffects) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Glass Effects")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foreground)
                        Text("Liquid glass backgrounds with blur and depth. Disable for better performance on older Macs.")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundMuted)
                    }
                }
                .toggleStyle(.switch)

                HStack(spacing: Spacing.xs) {
                    Image(systemName: "info.circle")
                        .font(Theme.current.typeCaption)
                    Text("Current: \(GlassConfig.enableGlassEffects ? "Enabled" : "Disabled"). Changes require app restart.")
                        .font(Theme.current.typeCaption)
                }
                .foregroundColor(Theme.current.foregroundMuted)
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Onboarding
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    Text("Onboarding")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()
                }

                HStack(spacing: Spacing.sm) {
                    Image(systemName: "wand.and.stars")
                        .font(Theme.current.typeSectionTitle)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text("Setup Wizard")
                            .font(Theme.current.typeRowTitle)
                        Text("Re-run the setup wizard to configure permissions, services, and models.")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundSecondary)
                    }

                    Spacer()

                    Button(action: {
                        OnboardingManager.shared.resetOnboarding()
                    }) {
                        Text("Restart")
                            .font(Theme.current.typeTechnicalLabel)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(Spacing.sm)
                .background(Theme.current.surface1)
                .cornerRadius(CornerRadius.sm)
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Configuration (JSON)
            SettingsJSONExportView()

            #if DEBUG
            // MARK: - Live Settings Dump
            LiveSettingsDumpView()
            #endif
        }
        .task {
            await memosVM.loadCount()
        }
    }

    @ViewBuilder
    private func debugRow(label: String, value: String, icon: String, valueColor: Color? = nil) -> some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: icon)
                .font(Theme.current.typeCaption)
                .foregroundColor(Theme.current.foregroundSecondary)
                .frame(width: 16)

            Text(label)
                .font(Theme.current.typeCaption)
                .foregroundColor(Theme.current.foregroundSecondary)
                .frame(width: 100, alignment: .leading)

            Text(value)
                .font(Theme.current.typeRowTitle)
                .foregroundColor(valueColor ?? Theme.current.foreground)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.sm)
        .background(Theme.current.surface1)
        .cornerRadius(CornerRadius.xs)
    }

}

// MARK: - Settings JSON Export View

struct SettingsJSONExportView: View {
    @Environment(SettingsManager.self) private var settingsManager

    @State private var jsonText: String = ""
    @State private var showCopiedConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.sm) {

                Text("Configuration")
                    .font(Theme.current.typeTechnicalLabel)
                    .foregroundColor(Theme.current.foregroundSecondary)

                Spacer()

                Button(action: copyJSON) {
                    HStack(spacing: 4) {
                        Image(systemName: showCopiedConfirmation ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                        Text(showCopiedConfirmation ? "Copied" : "Copy")
                            .font(Theme.current.typeTechnicalLabel)
                    }
                }
                .buttonStyle(.bordered)
            }

            Text("Current settings as JSON (API keys are masked). Use this to understand your configuration or export for backup.")
                .font(Theme.current.typeCaption)
                .foregroundColor(Theme.current.foregroundSecondary)

            ScrollView {
                Text(jsonText)
                    .font(Theme.current.typeTechnicalValue)
                    .foregroundColor(Theme.current.foreground)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.sm)
            }
            .frame(height: 300)
            .background(Theme.current.background)
            .cornerRadius(CornerRadius.xs)
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.xs)
                    .strokeBorder(Theme.current.divider, lineWidth: 1)
            )
        }
        .settingsSectionCard(padding: Spacing.md)
        .onAppear {
            refreshJSON()
        }
    }

    private func refreshJSON() {
        jsonText = settingsManager.exportSettingsAsJSON()
    }

    private func copyJSON() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(jsonText, forType: .string)

        showCopiedConfirmation = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            showCopiedConfirmation = false
        }
    }
}

// MARK: - Live Settings Dump View

#if DEBUG
struct LiveSettingsDumpView: View {
    @State private var settingsJSON: String = "Loading..."
    @State private var dumpPath: String = ""
    @State private var showCopiedConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.sm) {

                Text("Live settings dump")
                    .font(Theme.current.typeTechnicalLabel)
                    .foregroundColor(Theme.current.foregroundSecondary)

                Spacer()

                Button(action: loadSettings) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10))
                        Text("Refresh")
                            .font(Theme.current.typeTechnicalLabel)
                    }
                }
                .buttonStyle(.bordered)

                Button(action: copyJSON) {
                    HStack(spacing: 4) {
                        Image(systemName: showCopiedConfirmation ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                        Text(showCopiedConfirmation ? "Copied" : "Copy")
                            .font(Theme.current.typeTechnicalLabel)
                    }
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: Spacing.xs) {
                Text("Path:")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundMuted)
                Text(dumpPath)
                    .font(Theme.current.typeTechnicalValue)
                    .foregroundColor(Theme.current.foregroundSecondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            ScrollView {
                Text(settingsJSON)
                    .font(Theme.current.typeTechnicalValue)
                    .foregroundColor(Theme.current.foreground)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.sm)
            }
            .frame(height: 250)
            .background(Theme.current.background)
            .cornerRadius(CornerRadius.xs)
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.xs)
                    .strokeBorder(Theme.current.divider, lineWidth: 1)
            )

            Button(action: revealInFinder) {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                    Text("Reveal in Finder")
                        .font(Theme.current.typeCaption)
                }
            }
            .buttonStyle(.plain)
            .foregroundColor(Theme.current.accent)
        }
        .settingsSectionCard(padding: Spacing.md)
        .onAppear {
            loadSettings()
        }
    }

    private func loadSettings() {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("Talkie")
        let file = tmpDir.appendingPathComponent("settings-dump.json")
        dumpPath = file.path

        if let data = try? Data(contentsOf: file),
           let json = String(data: data, encoding: .utf8) {
            settingsJSON = json
        } else {
            settingsJSON = "No settings dump found.\nSettings will be dumped on next app launch or settings change."
        }
    }

    private func copyJSON() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(settingsJSON, forType: .string)
        showCopiedConfirmation = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            showCopiedConfirmation = false
        }
    }

    private func revealInFinder() {
        NSWorkspace.shared.selectFile(dumpPath, inFileViewerRootedAtPath: "")
    }
}
#endif

// MARK: - Performance Settings View

struct PerformanceSettingsView: View {
    @State private var selectedTab: PerformanceTab = .appPerformance

    enum PerformanceTab: String, CaseIterable {
        case appPerformance = "APP PERFORMANCE"
        case startup = "BOOT METRICS"

        var icon: String {
            switch self {
            case .appPerformance: return "chart.bar"
            case .startup: return "bolt"
            }
        }


    }

    var body: some View {
        SettingsPageContainer {
            // No header - tabs are self-explanatory
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                // Tab bar
                HStack(spacing: 0) {
                    ForEach(PerformanceTab.allCases, id: \.rawValue) { tab in
                        performanceTabItem(tab)
                    }
                    Spacer()

                    // Quick links to external app settings
                    helperLinksMenu
                }
                .padding(.horizontal, Spacing.sm)

                // Tab indicator line
                Rectangle()
                    .fill(Theme.current.divider)
                    .frame(height: 1)

                // Content based on selected tab
                Group {
                    switch selectedTab {
                    case .appPerformance:
                        PerformanceDebugView()
                    case .startup:
                        StartupProfileView()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func performanceTabItem(_ tab: PerformanceTab) -> some View {
        let isSelected = selectedTab == tab

        Button(action: { selectedTab = tab }) {
            VStack(spacing: Spacing.xs) {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: tab.icon)
                        .font(.system(size: 11))

                    Text(tab.rawValue)
                        .font(Theme.current.typeTechnicalLabel)
                }
                .foregroundColor(isSelected ? Theme.current.accent : Theme.current.foregroundSecondary)
                .padding(.horizontal, Spacing.md)
                .padding(.top, Spacing.sm)
                .padding(.bottom, Spacing.xs)

                // Active indicator
                Rectangle()
                    .fill(isSelected ? Theme.current.accent : Color.clear)
                    .frame(height: 2)
                    .cornerRadius(1)
            }
        }
        .buttonStyle(.plain)
    }

    private var helperLinksMenu: some View {
        Button(action: openLivePerformance) {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 10))
                Text("Agent Performance")
                    .font(Theme.current.typeCaption)
            }
            .foregroundColor(Theme.current.foregroundSecondary)
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xs)
        }
        .buttonStyle(.plain)
    }

    private func openLivePerformance() {
        ServiceManager.shared.openHelperRoute(.agent, route: "performance")
    }
}

// MARK: - Startup Profile View

struct StartupProfileView: View {
    @State private var milestones: [StartupProfiler.Milestone] = []

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Startup timeline")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(.secondary)

                    HStack(spacing: 4) {
                        Circle()
                            .fill(SemanticColor.positive)
                            .frame(width: 6, height: 6)
                        Text("From process start")
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                if let lastMilestone = milestones.last {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Total Time")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(.secondary)
                        Text("\(Int(lastMilestone.ms))ms")
                            .font(Theme.current.typeCode)
                            .foregroundColor(startupTimeColor(lastMilestone.ms))
                    }
                }

                Button(action: refresh) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9))
                        Text("Refresh")
                            .font(Theme.current.typeCaption)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(16)

            Divider()

            if milestones.isEmpty {
                emptyStateView
            } else {
                milestonesListView
            }
        }
        .frame(minWidth: 600, minHeight: 400)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { refresh() }
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "bolt.slash")
                .font(.system(size: 32))
                .foregroundColor(.secondary)
            Text("No startup data")
                .font(Theme.current.typeBody)
                .foregroundColor(.secondary)
            Text("Startup profiling happens on app launch")
                .font(Theme.current.typeCaption)
                .foregroundColor(.secondary)
            Spacer()
        }
    }

    private var milestonesListView: some View {
        ScrollView {
            VStack(spacing: 0) {
                // Header row
                HStack(spacing: 8) {
                    Text("Elapsed")
                        .frame(width: 80, alignment: .leading)
                    Text("Delta")
                        .frame(width: 70, alignment: .leading)
                    Text("Milestone")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(Theme.current.typeTechnicalLabel)
                .foregroundColor(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))

                // Milestones
                ForEach(Array(milestones.enumerated()), id: \.offset) { index, milestone in
                    milestoneRow(milestone, previousTime: index > 0 ? milestones[index - 1].ms : 0)
                    if index < milestones.count - 1 {
                        Divider().padding(.leading, 16)
                    }
                }
            }
        }
    }

    private func milestoneRow(_ milestone: StartupProfiler.Milestone, previousTime: Double) -> some View {
        let delta = milestone.ms - previousTime

        return HStack(spacing: 8) {
            // Elapsed time
            Text("\(Int(milestone.ms))ms")
                .font(Theme.current.typeTechnicalLabel)
                .foregroundColor(startupTimeColor(milestone.ms))
                .frame(width: 80, alignment: .leading)

            // Delta
            if delta > 0.5 {
                Text("+\(Int(delta))ms")
                    .font(Theme.current.typeTechnicalValue)
                    .foregroundColor(deltaColor(delta))
                    .frame(width: 70, alignment: .leading)
            } else {
                Text("—")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(.secondary)
                    .frame(width: 70, alignment: .leading)
            }

            // Milestone name
            Text(milestone.name)
                .font(Theme.current.typeCaption)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func startupTimeColor(_ ms: Double) -> Color {
        if ms >= 3000 { return SemanticColor.error }
        if ms >= 1500 { return SemanticColor.warning }
        return SemanticColor.positive
    }

    private func deltaColor(_ ms: Double) -> Color {
        if ms >= 500 { return SemanticColor.error }
        if ms >= 200 { return SemanticColor.warning }
        if ms >= 50 { return Theme.current.foregroundSecondary }
        return .secondary
    }

    private func refresh() {
        milestones = StartupProfiler.shared.milestones
    }
}
