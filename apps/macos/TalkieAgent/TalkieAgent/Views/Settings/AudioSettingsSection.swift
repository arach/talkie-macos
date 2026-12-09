//
//  AudioSettingsSection.swift
//  TalkieAgent
//
//  Audio settings: microphone selection and troubleshooting
//

import SwiftUI
import TalkieKit

// MARK: - Audio Settings Section

struct AudioSettingsSection: View {
    @ObservedObject private var audioDevices = AudioDeviceManager.shared
    @ObservedObject private var settings = LiveSettings.shared

    private var selectedDeviceName: String {
        let mode = settings.selectedMicrophoneMode
        if mode == .systemDefault {
            return "System Default"
        }
        if let device = audioDevices.inputDevices.first(where: { $0.id == audioDevices.selectedDeviceID }) {
            return device.name
        }
        // Fixed device not available - show saved name with warning indicator
        if let savedName = settings.selectedMicrophoneName {
            return "\(savedName) (unavailable)"
        }
        return "System Default"
    }

    private var isSystemDefaultMode: Bool {
        settings.selectedMicrophoneMode == .systemDefault
    }

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "mic",
                title: "Audio",
                subtitle: "Microphone selection and audio troubleshooting."
            )
        } content: {
            SettingsCard {
                SettingsRow("Microphone", description: "Used for dictation and recordings.") {
                    Menu {
                        Button {
                            audioDevices.selectSystemDefault()
                        } label: {
                            if isSystemDefaultMode {
                                Label("System Default", systemImage: "checkmark")
                            } else {
                                Text("System Default")
                            }
                        }
                        Divider()
                        ForEach(audioDevices.inputDevices) { device in
                            Button {
                                audioDevices.selectDevice(device)
                            } label: {
                                if !isSystemDefaultMode && device.id == audioDevices.selectedDeviceID {
                                    Label(device.name, systemImage: "checkmark")
                                } else {
                                    Text(device.name + (device.isDefault ? " (default)" : ""))
                                }
                            }
                        }
                    } label: {
                        Text(selectedDeviceName)
                            .font(SettingsType.body)
                    }
                    .menuStyle(.borderedButton)
                    .tint(.primary)
                    .fixedSize()
                    .accessibilityLabel("Microphone")
                }

                Divider()

                SettingsRow("Diagnostics", description: "Check input levels, permissions, and common audio issues.") {
                    Button("Run Diagnostics", systemImage: "wrench.and.screwdriver") {
                        AudioTroubleshooterController.shared.show()
                    }
                    .settingsRoutineAction()
                }
            }
        }
    }
}
