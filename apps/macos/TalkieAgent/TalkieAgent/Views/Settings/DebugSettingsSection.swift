//
//  DebugSettingsSection.swift
//  TalkieAgent
//
//  Debug settings dump - only visible in DEBUG builds
//

#if DEBUG
import SwiftUI
import TalkieKit

struct DebugSettingsSection: View {
    @State private var settingsJSON: String = "Loading..."
    @State private var dumpPath: String = ""
    @State private var hasSettingsDump = false
    @State private var simulateHALFailure = AudioEngine.simulateHALFailure
    @State private var simulateNoBuffers = AudioEngine.simulateNoBuffers

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "ladybug",
                title: "Debug",
                subtitle: "Settings dump for troubleshooting"
            )
        } content: {
            SettingsCard(title: "Audio debug") {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Toggle(isOn: $simulateHALFailure) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Simulate HAL Failure")
                                .font(SettingsType.rowTitle)
                            Text("Test recovery when audio device setup fails")
                                .font(SettingsType.caption)
                                .foregroundStyle(AgentTheme.textTertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .onChange(of: simulateHALFailure) { _, newValue in
                        AudioEngine.simulateHALFailure = newValue
                    }

                    if simulateHALFailure {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("HAL failure simulation ACTIVE - will fall back to system default")
                                .font(SettingsType.caption)
                                .foregroundStyle(.orange)
                        }
                        .padding(.top, 4)
                    }

                    Divider()
                        .background(AgentTheme.border)

                    Toggle(isOn: $simulateNoBuffers) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Simulate No Audio Buffers")
                                .font(SettingsType.rowTitle)
                            Text("Test recovery when mic produces no audio")
                                .font(SettingsType.caption)
                                .foregroundStyle(AgentTheme.textTertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .onChange(of: simulateNoBuffers) { _, newValue in
                        AudioEngine.simulateNoBuffers = newValue
                    }

                    if simulateNoBuffers {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text("NO BUFFERS simulation ACTIVE - recordings WILL FAIL after retries")
                                .font(SettingsType.caption)
                                .foregroundStyle(.red)
                        }
                        .padding(.top, 4)
                    }
                }
            }

            SettingsCard(title: "Settings dump") {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    HStack {
                        Text("Path:")
                            .font(SettingsType.caption)
                            .foregroundStyle(AgentTheme.textTertiary)
                        Text(dumpPath)
                            .font(SettingsType.technical)
                            .foregroundStyle(AgentTheme.textSecondary)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Refresh") {
                            loadSettings()
                        }
                        .settingsRoutineAction()
                    }

                    Divider()
                        .background(AgentTheme.border)

                    if !hasSettingsDump {
                        Text("Create a current settings snapshot for troubleshooting.")
                            .font(SettingsType.body)
                            .foregroundStyle(AgentTheme.textSecondary)
                        Button("Generate settings dump", systemImage: "doc.badge.gearshape") {
                            LiveSettings.shared.dumpSettingsToFile()
                            loadSettings()
                        }
                        .settingsRoutineAction()
                    }

                    ScrollView {
                        Text(settingsJSON)
                            .font(SettingsType.technical)
                            .foregroundStyle(AgentTheme.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 400)
                }
            }

            SettingsCard(title: "Actions") {
                HStack(spacing: Spacing.md) {
                    Button(action: {
                        NSWorkspace.shared.selectFile(dumpPath, inFileViewerRootedAtPath: "")
                    }) {
                        Label("Reveal in Finder", systemImage: "folder")
                            .font(SettingsType.body)
                    }
                    .settingsRoutineAction()
                    .disabled(!hasSettingsDump)

                    Button(action: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(settingsJSON, forType: .string)
                    }) {
                        Label("Copy JSON", systemImage: "doc.on.doc")
                            .font(SettingsType.body)
                    }
                    .settingsRoutineAction()
                    .disabled(!hasSettingsDump)
                }
            }
        }
        .onAppear {
            loadSettings()
        }
    }

    private func loadSettings() {
        let file = LiveSettings.settingsDumpURL
        dumpPath = file.path

        if let data = try? Data(contentsOf: file),
           let json = String(data: data, encoding: .utf8) {
            settingsJSON = json
            hasSettingsDump = true
        } else {
            settingsJSON = "No settings dump found."
            hasSettingsDump = false
        }
    }
}

#Preview {
    DebugSettingsSection()
        .frame(width: 500, height: 600)
        .background(AgentTheme.background)
        .preferredColorScheme(.dark)
}
#endif
