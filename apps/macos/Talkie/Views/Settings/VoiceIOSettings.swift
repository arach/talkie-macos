//
//  VoiceIOSettings.swift
//  Talkie macOS
//
//  Dictation settings: Recording + Delivery tabs
//

import SwiftUI
import TalkieKit

private let log = Log(.ui)

// MARK: - Dictation Settings (Tabbed)

/// Dictation settings with Recording and Delivery tabs
struct VoiceIOSettingsView: View {
    @Environment(AgentSettings.self) private var liveSettings: AgentSettings
    @State private var expandedSection: VoiceIOSection? = VoiceIOSection(rawValue: SettingsSearchNavigation.shared.tab(for: .voiceIO)) ?? .recording

    enum VoiceIOSection: String, CaseIterable {
        case recording = "RECORDING"
        case delivery = "DELIVERY"

        var icon: String {
            switch self {
            case .recording: return "mic.fill"
            case .delivery: return "arrow.right.doc.on.clipboard"
            }
        }

        @MainActor var color: Color { Theme.current.accent }

        var description: String {
            switch self {
            case .recording: return "Shortcuts, mic, sounds, HUD"
            case .delivery: return "Paste, drafts, context"
            }
        }
    }

    var body: some View {
        SettingsPageContainer(contentMaxWidth: 860) {
            SettingsPageHeader(
                icon: "mic.and.signal.meter",
                title: "Dictation",
                subtitle: "Choose how you record and deliver text."
            )
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                SettingsCategoryPicker(
                    label: "Dictation section",
                    selection: Binding(get: { expandedSection ?? .recording }, set: { expandedSection = $0 }),
                    options: VoiceIOSection.allCases
                ) { section in
                    section.rawValue.sentenceCased
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Content based on selected section
                Group {
                    switch expandedSection {
                    case .recording:
                        DictationRecordingSettingsContent()
                            .padding(.top, Spacing.md)
                    case .delivery:
                        DictationDeliverySettingsContent()
                            .padding(.top, Spacing.md)
                    case .none:
                        Text("Select a tab above")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundSecondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(Spacing.xl)
                    }
                }
            }
        }
        .onAppear {
            log.debug("VoiceIOSettingsView appeared")
        }
    }
}

// MARK: - Previews

#Preview("Voice I/O") {
    VoiceIOSettingsView()
        .environment(AgentSettings.shared)
        .environment(SettingsManager.shared)
        .environment(EngineClient.shared)
        .frame(width: 600, height: 800)
}
