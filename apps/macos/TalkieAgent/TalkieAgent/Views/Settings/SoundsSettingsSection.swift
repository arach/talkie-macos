//
//  SoundsSettingsSection.swift
//  TalkieAgent
//
//  Audio feedback for recording and paste events.
//

import SwiftUI
import TalkieKit

struct SoundsSettingsSection: View {
    @ObservedObject private var settings = LiveSettings.shared
    @State private var sequenceTask: Task<Void, Never>?
    @State private var isPlayingSequence = false

    enum SoundEvent: String, CaseIterable {
        case start = "Start"
        case finish = "Finish"
        case paste = "Paste"

        var title: String {
            switch self {
            case .start: "Recording starts"
            case .finish: "Recording ends"
            case .paste: "Text is pasted"
            }
        }
    }

    private func binding(for event: SoundEvent) -> Binding<TalkieSound> {
        switch event {
        case .start: $settings.startSound
        case .finish: $settings.finishSound
        case .paste: $settings.pastedSound
        }
    }

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "speaker.wave.2",
                title: "Sounds",
                subtitle: "Choose the sounds for recording and paste feedback."
            )
        } content: {
            SettingsCard(title: "Audio feedback") {
                VStack(alignment: .leading, spacing: SettingsLayout.rowSpacing) {
                    ForEach(Array(SoundEvent.allCases.enumerated()), id: \.element) { index, event in
                        if index > 0 {
                            Divider()
                        }
                        SettingsRow(event.title) {
                            HStack(spacing: 8) {
                                Picker(event.title, selection: binding(for: event)) {
                                    ForEach(TalkieSound.allCases, id: \.self) { sound in
                                        Text(sound.displayName).tag(sound)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .frame(width: 140)

                                Button("Preview sound: \(event.title)", systemImage: "play.fill") {
                                    SoundManager.shared.preview(binding(for: event).wrappedValue)
                                }
                                .labelStyle(.iconOnly)
                                .settingsRoutineAction()
                                .help("Preview")
                                .disabled(binding(for: event).wrappedValue == .none || isPlayingSequence)
                            }
                        }
                    }
                }
            }

            HStack {
                Button(isPlayingSequence ? "Playing sequence…" : "Play sequence", systemImage: "play.fill", action: playSequence)
                    .settingsRoutineAction()
                    .disabled(isPlayingSequence || [settings.startSound, settings.finishSound, settings.pastedSound].allSatisfy { $0 == .none })
                Text("Hear start, finish, and paste in order.")
                    .font(SettingsType.caption)
                    .foregroundStyle(OpsInk.muted)
            }
        }
        .onDisappear {
            sequenceTask?.cancel()
            sequenceTask = nil
            isPlayingSequence = false
        }
    }

    private func playSequence() {
        guard !isPlayingSequence else { return }
        isPlayingSequence = true
        let sounds = [settings.startSound, settings.finishSound, settings.pastedSound]
        sequenceTask = Task { @MainActor in
            defer { isPlayingSequence = false }
            for sound in sounds where sound != .none {
                guard !Task.isCancelled else { return }
                SoundManager.shared.preview(sound)
                do {
                    try await Task.sleep(for: .milliseconds(600))
                } catch {
                    return
                }
            }
        }
    }
}
