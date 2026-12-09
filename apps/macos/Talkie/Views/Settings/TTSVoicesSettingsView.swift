//
//  TTSVoicesSettingsView.swift
//  Talkie
//
//  The default voice and preview, with the full catalog available on demand.
//

import AppKit
import SwiftUI
import TalkieKit

/// Content only: ModelsSettingsView owns the page container and scrolling.
struct TTSVoicesSettingsView: View {
    @State private var settings = SettingsManager.shared
    @State private var appleVoices: [TTSVoiceMetadata] = []
    @State private var isLoadingAppleVoices = true
    @State private var showingVoiceChooser = false
    @State private var voiceInventoryTask: Task<Void, Never>?
    @State private var voiceInventoryGeneration = UUID()
    @State private var previewVoiceId: String?
    @State private var previewText = "Talkie can read selected text back to you with the voice you choose here."
    @State private var isPreviewing = false
    @State private var previewError: String?
    @State private var previewTask: Task<Void, Never>?
    @State private var previewSound: NSSound?
    @State private var previewSpeech: SpeechSynthesisService?
    @State private var previewRequestId: UUID?

    private var resolvedSelectedVoiceId: String {
        TTSVoiceCatalog.resolvedSettingsVoiceId(settings.selectedTTSVoiceId, hasOpenAIKey: settings.hasOpenAIKey())
    }

    private var selectedVoice: TTSVoiceMetadata? {
        appleVoices.first { $0.id == resolvedSelectedVoiceId }
            ?? TTSVoiceCatalog.voice(byId: resolvedSelectedVoiceId)
    }

    private var previewTargetVoice: TTSVoiceMetadata? {
        guard let previewVoiceId else { return selectedVoice }
        return appleVoices.first { $0.id == previewVoiceId }
            ?? TTSVoiceCatalog.voice(byId: previewVoiceId)
    }

    private var allVoices: [TTSVoiceMetadata] {
        appleVoices + TTSVoiceCatalog.openAIVoices + TTSVoiceCatalog.elevenLabsVoices
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            VoicePreviewSection(
                selectedVoice: selectedVoice,
                previewVoice: previewTargetVoice,
                previewText: $previewText,
                isPreviewing: isPreviewing,
                previewError: previewError,
                showingVoiceChooser: $showingVoiceChooser,
                onPlay: playPreview,
                onStop: stopPreview,
                onResetPreview: {
                    stopPreview()
                    previewVoiceId = nil
                    previewError = nil
                }
            )

            if showingVoiceChooser {
                VoiceChooser(
                    voices: allVoices,
                    selectedVoiceId: resolvedSelectedVoiceId,
                    previewVoiceId: previewVoiceId,
                    isLoadingAppleVoices: isLoadingAppleVoices,
                    hasOpenAIKey: settings.hasOpenAIKey(),
                    hasElevenLabsKey: settings.hasElevenLabsKey(),
                    onPreview: { voice in
                        previewVoiceId = voice.id
                        playPreview()
                    },
                    onSelect: selectVoice
                )
            }

            VoiceOptionsSection(
                isLoadingAppleVoices: isLoadingAppleVoices,
                onReload: { loadAppleVoicesIfNeeded(force: true) },
                onOpenAppleSettings: openAppleVoiceSettings
            )
        }
        .onAppear {
            migrateLegacyVoiceSelectionIfNeeded()
            loadAppleVoicesIfNeeded()
        }
        .onDisappear {
            stopPreview()
            voiceInventoryGeneration = UUID()
            voiceInventoryTask?.cancel()
            voiceInventoryTask = nil
            isLoadingAppleVoices = false
        }
    }

    private func selectVoice(_ voice: TTSVoiceMetadata) {
        stopPreview()
        settings.selectedTTSVoiceId = voice.id
        previewVoiceId = nil
        previewError = nil
        if voice.provider == .apple {
            SpeechSynthesisService.shared.selectedVoiceIdentifier = voice.voiceId
        }
        showingVoiceChooser = false
    }

    private func loadAppleVoicesIfNeeded(force: Bool = false) {
        if !force, !appleVoices.isEmpty { return }

        voiceInventoryTask?.cancel()
        let token = UUID()
        voiceInventoryGeneration = token
        isLoadingAppleVoices = true
        voiceInventoryTask = Task { @MainActor in
            defer {
                if voiceInventoryGeneration == token { isLoadingAppleVoices = false; voiceInventoryTask = nil }
            }
            do {
                let voices = try await TTSVoiceCatalog.loadSystemVoices(force: force)
                try Task.checkCancellation()
                guard voiceInventoryGeneration == token else { return }
                appleVoices = voices
            } catch is CancellationError {
                // A dismissed/cancelled load must not rewrite a saved selection.
            } catch {
                guard voiceInventoryGeneration == token else { return }
                previewError = VoxSystemVoiceCatalog.unavailableMessage
            }
        }
    }

    private func migrateLegacyVoiceSelectionIfNeeded() {
        guard settings.selectedTTSVoiceId.hasPrefix("kokoro:") else { return }
        settings.selectedTTSVoiceId = TTSVoiceCatalog.recommendedSettingsVoiceId(hasOpenAIKey: settings.hasOpenAIKey())
    }

    private func openAppleVoiceSettings() {
        if let voiceSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Accessibility?SpokenContent") {
            NSWorkspace.shared.open(voiceSettingsURL)
            return
        }
        if let settingsURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            NSWorkspace.shared.openApplication(at: settingsURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func playPreview() {
        guard !previewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let voice = previewTargetVoice else { return }
        stopPreview()
        previewError = nil
        isPreviewing = true
        let requestId = UUID()
        previewRequestId = requestId

        if voice.provider == .apple {
            // Preview owns its player so auditioning a voice cannot change the
            // shared reply voice or stop a readout elsewhere in the app.
            // A fresh service also keeps a cancelled utterance's delayed
            // delegate callback from clearing the new preview's completion.
            let speechService = SpeechSynthesisService()
            previewSpeech = speechService
            speechService.selectedVoiceIdentifier = voice.voiceId
            speechService.speak(previewText) {
                guard previewRequestId == requestId else { return }
                isPreviewing = false
            }
            return
        }

        let text = previewText
        previewTask = Task {
            do {
                let audioURL: URL
                switch voice.provider {
                case .openAI:
                    audioURL = try await TTSService.synthesizeOpenAI(
                        text: text,
                        voice: voice.voiceId,
                        apiKey: settings.openaiApiKey
                    )
                case .elevenLabs:
                    audioURL = try await TTSService.synthesizeElevenLabs(
                        text: text,
                        voiceId: voice.voiceId,
                        apiKey: settings.fetchElevenLabsKey()
                    )
                case .apple:
                    return
                }
                defer { try? FileManager.default.removeItem(at: audioURL) }
                try Task.checkCancellation()
                guard previewRequestId == requestId else { return }
                guard let sound = NSSound(contentsOf: audioURL, byReference: true), sound.play() else {
                    previewError = "Preview audio was generated but could not be played."
                    isPreviewing = false
                    return
                }
                previewSound = sound
                while sound.isPlaying {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard previewRequestId == requestId else { return }
                previewSound = nil
                isPreviewing = false
            } catch is CancellationError {
                // Stopping or changing previews intentionally cancels synthesis.
            } catch {
                guard previewRequestId == requestId else { return }
                previewError = "Preview failed: \(error.localizedDescription)"
                isPreviewing = false
            }
        }
    }

    private func stopPreview() {
        previewRequestId = nil
        previewTask?.cancel()
        previewTask = nil
        previewSound?.stop()
        previewSound = nil
        previewSpeech?.stop()
        previewSpeech = nil
        isPreviewing = false
    }
}

private struct VoicePreviewSection: View {
    let selectedVoice: TTSVoiceMetadata?
    let previewVoice: TTSVoiceMetadata?
    @Binding var previewText: String
    let isPreviewing: Bool
    let previewError: String?
    @Binding var showingVoiceChooser: Bool
    let onPlay: () -> Void
    let onStop: () -> Void
    let onResetPreview: () -> Void
    @State private var editingPreviewText = false

    private var isAuditioning: Bool {
        previewVoice?.id != selectedVoice?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(alignment: .center, spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(selectedVoice?.displayName ?? "Apple voice")
                        .font(Theme.current.typeSectionTitle)
                        .foregroundStyle(Theme.current.foreground)
                    if let selectedVoice {
                        Text(voiceDetails(selectedVoice))
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }
                    Text("Default for readouts and agent replies. Selection can use its own voice.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Combined so VoiceOver reads the name, details, and scope as one summary.
                .accessibilityElement(children: .combine)
                Spacer(minLength: Spacing.md)
                Button(showingVoiceChooser ? "Done browsing" : "Change voice…") {
                    showingVoiceChooser.toggle()
                }
                .settingsRoutineAction(controlSize: .regular)
            }

            Divider()

            if isAuditioning, let previewVoice {
                HStack {
                    Text("Previewing \(previewVoice.displayName) · not selected")
                        .font(Theme.current.typeRowTitle)
                    Spacer()
                    Button("Use default preview", action: onResetPreview)
                        .buttonStyle(.borderless)
                        .tint(.primary)
                }
            }

            // Preview reads as one row: what will be spoken on the left, the action on the right.
            HStack(alignment: .center, spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Preview")
                        .font(Theme.current.typeRowTitle)
                        .foregroundStyle(Theme.current.foreground)
                    Text(previewText)
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    if let previewVoice, previewVoice.provider != .apple {
                        Text("Sends preview text to \(previewVoice.provider.displayName)")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }
                }
                Spacer(minLength: Spacing.md)
                if isPreviewing {
                    Button("Stop", systemImage: "stop.fill", action: onStop)
                        .settingsRoutineAction(controlSize: .regular)
                        .accessibilityLabel("Stop preview")
                } else {
                    Button("Play", systemImage: "play.fill", action: onPlay)
                        .settingsRoutineAction(controlSize: .regular)
                        .accessibilityLabel("Play preview")
                        .disabled(previewVoice == nil || previewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            DisclosureGroup("Edit preview text", isExpanded: $editingPreviewText) {
                TextEditor(text: $previewText)
                    .font(Theme.current.typeBody)
                    .frame(height: 72)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Theme.current.surfaceInput)
                    .clipShape(.rect(cornerRadius: CornerRadius.sm))
                    .overlay {
                        RoundedRectangle(cornerRadius: CornerRadius.sm)
                            .stroke(Theme.current.divider, lineWidth: BorderWidth.thin)
                    }
                    .accessibilityLabel("Voice preview text")
                    .padding(.top, Spacing.sm)
            }
            .font(Theme.current.typeCaption)

            if let previewError, !previewError.isEmpty {
                Text(previewError)
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(SemanticColor.warning)
                    .textSelection(.enabled)
            }
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private func voiceDetails(_ voice: TTSVoiceMetadata) -> String {
        let location = voice.provider == .apple ? "On this Mac" : "Cloud"
        return "\(voice.provider.displayName) · \(voice.language) · \(location)"
    }
}

private struct VoiceChooser: View {
    let voices: [TTSVoiceMetadata]
    let selectedVoiceId: String
    let previewVoiceId: String?
    let isLoadingAppleVoices: Bool
    let hasOpenAIKey: Bool
    let hasElevenLabsKey: Bool
    let onPreview: (TTSVoiceMetadata) -> Void
    let onSelect: (TTSVoiceMetadata) -> Void
    @State private var searchText = ""
    @State private var providerFilter = "all"
    @State private var languageFilter = "all"

    private var languages: [String] {
        Set(voices.map(languageCode)).sorted {
            languageName($0).localizedStandardCompare(languageName($1)) == .orderedAscending
        }
    }

    private var filteredVoices: [TTSVoiceMetadata] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return voices.filter { voice in
            (providerFilter == "all" || voice.provider.rawValue == providerFilter)
                && (languageFilter == "all" || languageCode(voice) == languageFilter)
                && (query.isEmpty || [voice.displayName, voice.language, voice.style, voice.provider.displayName, voice.description]
                    .contains { $0.localizedStandardContains(query) })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SettingsSectionHeading(title: "Choose a voice", subtitle: "Preview any available voice before making it your default.")

            TextField("Search voices", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search voices")

            HStack(spacing: Spacing.md) {
                Picker("Provider", selection: $providerFilter) {
                    Text("All providers").tag("all")
                    ForEach(TTSVoiceProvider.allCases, id: \.rawValue) { provider in
                        Text(provider.displayName).tag(provider.rawValue)
                    }
                }
                .pickerStyle(.menu)
                Picker("Language", selection: $languageFilter) {
                    Text("All languages").tag("all")
                    ForEach(languages, id: \.self) { code in
                        Text(languageName(code)).tag(code)
                    }
                }
                .pickerStyle(.menu)
            }

            if isLoadingAppleVoices {
                HStack(spacing: Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Loading voices installed on this Mac…")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                }
            }

            if filteredVoices.isEmpty && !isLoadingAppleVoices {
                Text("No voices match these filters. Try another language or clear the search.")
                    .font(Theme.current.typeBody)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .padding(.vertical, Spacing.md)
            } else {
                Text(filteredVoices.count == 1 ? "1 voice" : "\(filteredVoices.count) voices")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)

                // A bounded browser keeps the current voice and preview nearby.
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredVoices, id: \.id) { voice in
                            VoiceChooserRow(
                                voice: voice,
                                isSelected: selectedVoiceId == voice.id,
                                isPreviewTarget: previewVoiceId == voice.id,
                                isAvailable: isAvailable(voice),
                                onPreview: { onPreview(voice) },
                                onSelect: { onSelect(voice) }
                            )
                            Divider()
                        }
                    }
                }
                .frame(height: 340)
            }

            Text("Apple voices run on this Mac. Cloud voices require a provider key; ElevenLabs premium voices may require a paid plan.")
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
        }
        .settingsSectionCard(padding: Spacing.md)
    }

    private func isAvailable(_ voice: TTSVoiceMetadata) -> Bool {
        switch voice.provider {
        case .apple: return true
        case .openAI: return hasOpenAIKey
        case .elevenLabs: return hasElevenLabsKey
        }
    }

    private func languageCode(_ voice: TTSVoiceMetadata) -> String {
        let identifier = voice.localeIdentifier ?? voice.language
        return identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? identifier
    }

    private func languageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}

private struct VoiceChooserRow: View {
    let voice: TTSVoiceMetadata
    let isSelected: Bool
    let isPreviewTarget: Bool
    let isAvailable: Bool
    let onPreview: () -> Void
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Spacing.sm) {
                    Text(voice.displayName)
                        .font(Theme.current.typeRowTitle)
                        .foregroundStyle(Theme.current.foreground)
                    if isSelected {
                        Label("Selected", systemImage: "checkmark")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(.secondary)
                    } else if isPreviewTarget {
                        Text("Previewing")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }
                }
                Text("\(voice.provider.displayName) · \(voice.language) · \(voice.style)")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                if voice.provider == .elevenLabs {
                    Text(voice.accessTier == .premium ? "Premium · paid access may be required" : "Included on free plans")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isAvailable {
                Button("Preview", systemImage: "play.fill", action: onPreview)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .tint(.primary)
                    .help("Preview \(voice.displayName)")
                    .accessibilityLabel("Preview \(voice.displayName)")
                Button("Use voice", action: onSelect)
                    .settingsRoutineAction(controlSize: .regular)
                    .disabled(isSelected)
                    .accessibilityLabel("Use \(voice.displayName) as the default voice")
            } else {
                Button("Add key…") {
                    NavigationState.shared.navigateToSettings(.aiProviders)
                }
                .buttonStyle(.borderless)
                .tint(.primary)
                .accessibilityLabel("Add a \(voice.provider.displayName) API key")
            }
        }
        .padding(.vertical, Spacing.sm)
    }
}

private struct VoiceOptionsSection: View {
    let isLoadingAppleVoices: Bool
    let onReload: () -> Void
    let onOpenAppleSettings: () -> Void
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup("Voice options", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack {
                    Text("Cloud providers")
                        .font(Theme.current.typeRowTitle)
                    Spacer()
                    Button("Manage provider keys…") {
                        NavigationState.shared.navigateToSettings(.aiProviders)
                    }
                    .settingsRoutineAction(controlSize: .regular)
                }
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Apple voices")
                            .font(Theme.current.typeRowTitle)
                        Text("Add voices in System Settings, then refresh the catalog.")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }
                    Spacer()
                    Button("Refresh", action: onReload)
                        .settingsRoutineAction(controlSize: .regular)
                        .disabled(isLoadingAppleVoices)
                    Button("System Settings…", action: onOpenAppleSettings)
                        .settingsRoutineAction(controlSize: .regular)
                }
            }
            .padding(.top, Spacing.md)
        }
        .font(Theme.current.typeRowTitle)
        .settingsSectionCard(padding: Spacing.md)
    }
}

#Preview("TTS Voices Settings") {
    SettingsPageContainer {
        SettingsPageHeader(icon: "speaker.wave.2", title: "Voices", subtitle: "Choose the voice Talkie uses to read aloud.")
    } content: {
        TTSVoicesSettingsView()
    }
    .frame(width: 720, height: 640)
}
