//
//  AudioDeviceSelector.swift
//  Talkie
//
//  Audio device selector with live level monitoring for Live settings
//  Ported from TalkieAgent with instrumentation
//

import SwiftUI
import TalkieKit

private let logger = Log(.ui)

// MARK: - Audio Device Selector with Level Meter

struct AudioDeviceSelector: View {
    private let audioDevices = AudioDeviceManager.shared
    private let liveState = ServiceManager.shared.live
    @State private var isHovered = false

    private var selectedDeviceName: String {
        let mode = AgentSettings.shared.selectedMicrophoneMode
        if mode == .systemDefault {
            return "System Default"
        }
        if let device = audioDevices.inputDevices.first(where: { $0.id == audioDevices.selectedDeviceID }) {
            return device.name
        }
        // Fixed device not available - show saved name with warning indicator
        if let savedName = AgentSettings.shared.selectedMicrophoneName {
            return "\(savedName) (unavailable)"
        }
        return "System Default"
    }

    private var isSystemDefaultMode: Bool {
        AgentSettings.shared.selectedMicrophoneMode == .systemDefault
    }

    var body: some View {
        SettingsRow(title: "Input device", caption: "System Default follows macOS Sound settings.") {
            HStack(spacing: Spacing.md) {
            // Device Dropdown
            Menu {
                // System Default option
                Button(action: {
                    audioDevices.selectSystemDefault()
                    logger.info("User selected System Default microphone")
                }) {
                    HStack {
                        Text("System Default")
                        if isSystemDefaultMode {
                            Spacer()
                            Image(systemName: "checkmark")
                        }
                    }
                }

                Divider()

                // Specific devices
                ForEach(audioDevices.inputDevices) { device in
                    Button(action: {
                        audioDevices.selectDevice(device)
                        logger.info("User selected audio device: \(device.name) (uid: \(device.uid))")
                    }) {
                        HStack {
                            Text(device.name)
                            if device.isDefault {
                                Text("(default)")
                                    .foregroundStyle(Theme.current.foregroundSecondary)
                            }
                            if !isSystemDefaultMode && device.id == audioDevices.selectedDeviceID {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "mic")
                        .font(Theme.current.typeBody)
                        .foregroundStyle(Theme.current.foregroundSecondary)

                    Text(selectedDeviceName)
                        .font(Theme.current.typeBody)
                        .foregroundStyle(Theme.current.foreground)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(Theme.current.typeTechnicalValue)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                }
                .padding(.horizontal, Spacing.sm)
                .padding(.vertical, Spacing.xs)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.xs)
                        .fill(Color.primary.opacity(isHovered ? Opacity.light : Opacity.subtle))
                )
            }
            .menuStyle(.borderlessButton)
            .tint(Theme.current.foregroundSecondary)
            .accessibilityLabel("Microphone input device")
            .accessibilityValue(selectedDeviceName)
            .help(selectedDeviceName)
            .onHover { isHovered = $0 }

            Divider().frame(height: 28)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Input level")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                if liveState.isRunning {
                    AudioLevelMeter()
                        .frame(width: 64, height: 14)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Microphone input level")
                        .accessibilityValue("\(Int(max(0, min(1, liveState.audioLevel)) * 100)) percent")
                } else {
                    Text("Agent off")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .help("Enable Agent Mode to see levels")
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: liveState.isRunning)
        .onAppear {
            // Initialize CoreAudio on first use (deferred from startup)
            audioDevices.ensureInitialized()
            logger.debug("AudioDeviceSelector appeared, device count: \(audioDevices.inputDevices.count)")
        }
    }
}

// MARK: - Audio Level Meter

struct AudioLevelMeter: View {
    private let liveState = ServiceManager.shared.live

    private let barCount = 8
    private let barSpacing: CGFloat = 2

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: barSpacing) {
                ForEach(0..<barCount, id: \.self) { index in
                    AudioLevelBar(
                        level: liveState.audioLevel,
                        index: index,
                        totalBars: barCount
                    )
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.xs)
                .fill(Color.primary.opacity(Opacity.subtle))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.xs)
                .strokeBorder(Color.primary.opacity(Opacity.light), lineWidth: 0.5)
        )
        .onAppear {
            logger.debug("AudioLevelMeter appeared")
        }
    }
}

// MARK: - Individual Audio Level Bar

struct AudioLevelBar: View {
    let level: Float
    let index: Int
    let totalBars: Int

    private var isActive: Bool {
        let threshold = Float(index) / Float(totalBars)
        return level >= threshold
    }

    private var barColor: Color {
        let ratio = Float(index) / Float(totalBars)
        if ratio < 0.6 {
            return .green
        } else if ratio < 0.85 {
            return .yellow
        } else {
            return .red
        }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(isActive ? barColor : Color.primary.opacity(0.1))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.1), value: isActive)
    }
}
