//
//  SelectionSettingsView.swift
//  Talkie macOS
//
//  Selection input settings: Trigger + Processing tabs
//  Configures the Quick Selection / Reader pipeline:
//  highlight text → hotkey → optional LLM processing → TTS readback
//

import AVFoundation
import SwiftUI
import TalkieKit

private let log = Log(.ui)

// MARK: - Selection Settings (Tabbed)

struct SelectionSettingsView: View {
    @Environment(AgentSettings.self) private var settings: AgentSettings
    @State private var selectedTab = SelectionTab(rawValue: SettingsSearchNavigation.shared.tab(for: .selection)) ?? .trigger

    enum SelectionTab: String, CaseIterable {
        case trigger = "TRIGGER"
        case processing = "PROCESSING"

    }

    var body: some View {
        SettingsPageContainer(contentMaxWidth: 1160) {
            SettingsPageHeader(
                icon: "text.cursor",
                title: "Selection",
                subtitle: "Select text, press your shortcut, and hear it read, summarized, or explained."
            )
        } content: {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Spacing.xl) {
                    SelectionSettingsForm(selectedTab: $selectedTab)
                        .frame(minWidth: 640, maxWidth: 800)
                    SelectionExamplePanel()
                        .frame(width: 312)
                }
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    SelectionSettingsForm(selectedTab: $selectedTab)
                    SelectionExamplePanel()
                }
                .frame(maxWidth: 800, alignment: .leading)
            }
        }
        .onAppear {
            log.debug("SelectionSettingsView appeared")
        }
    }

}

private struct SelectionSettingsForm: View {
    @Binding var selectedTab: SelectionSettingsView.SelectionTab

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            SettingsCategoryPicker(
                label: "Selection settings",
                selection: $selectedTab,
                options: SelectionSettingsView.SelectionTab.allCases
            ) { tab in
                tab == .trigger ? "Trigger" : "Processing"
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            switch selectedTab {
            case .trigger: SelectionTriggerContent()
            case .processing: SelectionProcessingContent()
            }
        }
    }
}

// MARK: - Trigger Tab

struct SelectionTriggerContent: View {
    @Environment(AgentSettings.self) private var settings: AgentSettings
    @State private var isRecordingHotkey = false

    private var selectionQuickHotkeyBinding: Binding<HotkeyConfig> {
        Binding(
            get: { settings.selectionQuickHotkey },
            set: { newValue in
                HotkeyRegistry.shared.setConfig(.selectionQuickAction, newValue)
            }
        )
    }

    var body: some View {
        @Bindable var s = settings

        VStack(alignment: .leading, spacing: Spacing.lg) {
            SelectionSettingsSection(title: "Shortcut") {
                SettingsRow(title: "Quick Selection", caption: "Read or summarize selected text with a shortcut.") {
                    HStack(spacing: Spacing.md) {
                        HotkeyRecorderButton(
                            hotkey: selectionQuickHotkeyBinding,
                            isRecording: $isRecordingHotkey,
                            showReset: s.selectionQuickHotkey != .defaultSelectionQuick,
                            resetValue: .defaultSelectionQuick,
                            usesSettingsStyle: true
                        )
                        Toggle("Quick Selection", isOn: $s.selectionEnabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                }
            }
            .settingsSearchAnchor("selection.shortcut")

            SelectionSettingsSection(title: "Feedback") {
                SettingsRow(title: "Show feedback overlay", caption: "Show playback controls near the cursor.") {
                    Toggle("Show feedback overlay", isOn: $s.selectionShowFeedbackOverlay)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                .settingsSearchAnchor("selection.feedback")
                SettingsRow(title: "Show text while reading", caption: "Keep the selected text visible so you can follow along.") {
                    Toggle("Show text while reading", isOn: $s.readoutShowSourceText)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                .settingsSearchAnchor("selection.showSourceText")
            }

            SelectionSettingsSection(title: "Capture and history") {
                SettingsRow(title: "Screenshot source window", caption: "Capture the app window when reading a selection.") {
                    Toggle("Screenshot source window", isOn: $s.selectionCaptureScreenshot)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                .settingsSearchAnchor("selection.screenshot")
                SettingsRow(title: "Keep history", caption: "Save readouts in the library.") {
                    Toggle("Keep history", isOn: $s.selectionKeepHistory)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                .settingsSearchAnchor("selection.history")
            }
        }
        .padding(.bottom, Spacing.lg)
    }
}

// MARK: - Processing Tab

struct SelectionProcessingContent: View {
    @Environment(AgentSettings.self) private var settings: AgentSettings
    @State private var showsTiming = SettingsSearchNavigation.shared.destination?.anchor == "selection.timeout"

    var body: some View {
        @Bindable var s = settings
        VStack(alignment: .leading, spacing: Spacing.lg) {
            SelectionSettingsSection(title: "Reading mode") {
                ForEach(SelectionMode.allCases) { mode in
                    RadioButtonRow(
                        title: selectionModeTitle(mode),
                        description: mode.description,
                        value: mode,
                        selectedValue: s.selectionDefaultMode,
                        onSelect: { s.selectionDefaultMode = mode }
                    )
                }
            }
            .settingsSearchAnchor("selection.mode")

            if s.selectionDefaultMode == .auto || ["selection.rules", "selection.threshold"].contains(SettingsSearchNavigation.shared.destination?.anchor ?? "") {
                SelectionSettingsSection(title: "Auto rules") {
                    if s.selectionDefaultMode != .auto {
                        Text("Choose Auto above to use these rules.")
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }
                    Text("Short selections are read as written. For longer text, choose what happens in each app category.")
                        .font(Theme.current.typeBody)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                    Stepper(value: $s.selectionShortTextThreshold, in: 10...200, step: 5) {
                        Text("Read as written up to \(s.selectionShortTextThreshold) words")
                    }
                    .settingsSearchAnchor("selection.threshold")
                    Divider()
                    ForEach(s.selectionAppOverrides.enumerated(), id: \.element.id) { index, override in
                        SelectionAppRuleRow(index: index, rule: override)
                    }
                    Text("Other apps use Summarize. Custom file rules take priority over these settings.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                }
                .settingsSearchAnchor("selection.rules")
            }

            SelectionSettingsSection(title: "Voice") {
                SelectionVoicePickerCard(selectionTTSVoiceId: $s.selectionTTSVoiceId)
                    .settingsSearchAnchor("selection.voice")
                Divider()
                SelectionVoicePickerCard(
                    selectionTTSVoiceId: $s.agentVoiceTTSVoiceId,
                    title: "Agent replies",
                    dedicatedDescription: "A separate voice for spoken Agent replies.",
                    inheritedDescription: "Follows the Selection voice above.",
                    defaultVoiceId: { s.selectionTTSVoiceId ?? SettingsManager.shared.selectedTTSVoiceId }
                )
                .settingsSearchAnchor("selection.agentVoice")
            }

            DisclosureGroup("Advanced timing", isExpanded: $showsTiming) {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Stepper(value: $s.selectionLLMTimeout, in: 3...15, step: 1) {
                        Text("Processing timeout: \(Int(s.selectionLLMTimeout)) seconds")
                    }
                    Text("If processing takes longer, Talkie reads the original text. Custom file rules can set their own timeout.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                }
                .padding(.top, Spacing.sm)
            }
            .tint(.primary)
            .settingsSearchAnchor("selection.timeout")
            .settingsSectionCard(padding: Spacing.lg)
        }
        .font(Theme.current.typeBody)
        .foregroundStyle(Theme.current.foreground)
    }
}

private struct SelectionSettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SettingsSectionHeading(title: title)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Same card as every other settings section, rather than ruled bands.
        .settingsSectionCard(padding: Spacing.lg)
    }
}

private struct SelectionAppRuleRow: View {
    @Environment(AgentSettings.self) private var settings: AgentSettings
    let index: Int
    let rule: SelectionAppCategoryOverride

    var body: some View {
        HStack {
            Text(rule.label)
            Spacer()
            Picker(rule.label, selection: Binding(
                get: { settings.selectionAppOverrides[index].mode },
                set: { settings.selectionAppOverrides[index].mode = $0 }
            )) {
                ForEach([SelectionMode.verbatim, .summary, .explanation], id: \.self) { mode in
                    Text(selectionModeTitle(mode)).tag(mode)
                }
            }
            .labelsHidden()
            .frame(width: 160)
            .disabled(!rule.enabled)
            if !rule.enabled {
                Text("Disabled").font(Theme.current.typeCaption)
            }
        }
    }
}

private func selectionModeTitle(_ mode: SelectionMode) -> String {
    switch mode {
    case .auto: "Auto"
    case .verbatim: "Read as written"
    case .summary: "Summarize"
    case .explanation: "Explain"
    }
}

private struct SelectionExamplePanel: View {
    @Environment(AgentSettings.self) private var settings: AgentSettings
    @State private var exampleMode = SelectionMode.explanation

    private var result: String {
        switch exampleMode {
        case .verbatim: "git switch -c new-feature"
        case .summary: "Create and switch to a new Git branch called new-feature."
        case .auto, .explanation: "This command creates a branch called new-feature and switches to it. Your next commits will be made on that branch."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            SettingsSectionHeading(title: "Preview")
                .help("This example does not change your reading mode. Playback uses your Selection voice.")
            Picker("Mode", selection: $exampleMode) {
                ForEach([SelectionMode.verbatim, .summary, .explanation], id: \.self) { mode in
                    Text(selectionModeTitle(mode)).tag(mode)
                }
            }
            .pickerStyle(.menu)
            Divider()
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Label("Selected text", systemImage: "text.cursor")
                    .font(Theme.current.typeRowTitle)
                Text("git switch -c new-feature")
                    .font(Theme.current.typeCode)
                    .textSelection(.enabled)
                    .padding(Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.current.surfaceInput, in: .rect(cornerRadius: CornerRadius.sm))
            }
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Label("Spoken result", systemImage: "speaker.wave.2")
                    .font(Theme.current.typeRowTitle)
                Text(result).font(Theme.current.typeBody)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SelectionPreviewButton(
                voiceId: settings.selectionTTSVoiceId ?? SettingsManager.shared.selectedTTSVoiceId,
                text: result,
                title: "Play example"
            )
            Text("Preview only · uses your Selection voice")
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
        }
        .foregroundStyle(Theme.current.foreground)
        // A rule beside the form instead of a filled card: the preview is
        // a margin note, not a second page.
        .padding(.leading, Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Theme.current.borderSubtle)
                .frame(width: BorderWidth.thin)
        }
    }
}

// MARK: - Voice Picker Card

private struct SelectionVoicePickerCard: View {
    @Binding var selectionTTSVoiceId: String?
    var title = "Selection"
    var dedicatedDescription = "A custom voice for reading selected text."
    var inheritedDescription = "Follows the default voice in Models settings."
    var defaultVoiceId: () -> String = {
        TalkieSharedSettings.string(forKey: AgentSettingsKey.selectedTTSVoiceId)
            ?? TTSVoiceCatalog.recommendedSettingsVoiceId(hasOpenAIKey: SettingsManager.shared.hasOpenAIKey())
    }

    @State private var availableVoices: [VoiceOption] = []
    @State private var configuredProviders: Set<TTSVoiceProvider> = [.apple]
    @State private var unconfiguredProviderNames: [String] = []
    @State private var isLoading = true
    @State private var voiceCatalogError: String?
    @State private var voiceInventoryTask: Task<Void, Never>?
    @State private var voiceInventoryGeneration = UUID()

    private var hasDedicatedVoice: Bool { selectionTTSVoiceId != nil }

    /// Effective voice ID — what's actually selected (or the global fallback label)
    private var effectiveVoiceId: String {
        selectionTTSVoiceId ?? defaultVoiceId()
    }

    /// A selection made before its provider key was removed still has to be legible,
    /// so an unconfigured provider is labelled rather than hidden.
    private var effectiveVoiceSummary: String {
        guard let voice = TTSVoiceCatalog.voice(byId: effectiveVoiceId) else { return effectiveVoiceId }
        let summary = "\(voice.displayName) · \(voice.provider.displayName)"
        guard !isLoading, !configuredProviders.contains(voice.provider) else { return summary }
        return summary + " · needs an API key"
    }

    private func unlistedVoiceLabel(for id: String) -> String {
        guard let voice = TTSVoiceCatalog.voice(byId: id) else { return id }
        guard !configuredProviders.contains(voice.provider) else { return voice.displayName }
        return "\(voice.displayName) — needs an \(voice.provider.displayName) key"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Theme.current.typeRowTitle)
                        .foregroundStyle(Theme.current.foreground)

                    Text(hasDedicatedVoice
                         ? dedicatedDescription
                         : inheritedDescription)
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundMuted)
                }

                Spacer()

                Picker("\(title) voice source", selection: Binding(
                    get: { hasDedicatedVoice },
                    set: { selectionTTSVoiceId = $0 ? defaultVoiceId() : nil }
                )) {
                    Text("Default").tag(false)
                    Text("Custom").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            }

            Text(effectiveVoiceSummary)
                .font(Theme.current.typeBody)
                .foregroundStyle(Theme.current.foregroundSecondary)

            SelectionPreviewButton(voiceId: effectiveVoiceId, text: "Talkie can read selected text back to you with this voice.", title: "Preview voice")

            if hasDedicatedVoice {
                Divider()

                if isLoading {
                    HStack(spacing: Spacing.sm) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading voices...")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundMuted)
                    }
                } else {
                    // Grouped voice picker
                    Picker("Voice", selection: Binding(
                        get: { selectionTTSVoiceId ?? "" },
                        set: { selectionTTSVoiceId = $0 }
                    )) {
                        if let selected = selectionTTSVoiceId, !availableVoices.contains(where: { $0.id == selected }) {
                            Text(unlistedVoiceLabel(for: selected)).tag(selected)
                        }
                        let grouped = Dictionary(grouping: availableVoices, by: \.provider)
                        let providerOrder: [String] = ["OpenAI", "ElevenLabs Free", "ElevenLabs Premium", "Apple"]

                        ForEach(providerOrder, id: \.self) { provider in
                            if let voices = grouped[provider], !voices.isEmpty {
                                Section(provider) {
                                    ForEach(voices) { voice in
                                        Text(voice.label).tag(voice.id)
                                    }
                                }
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()

                    if !unconfiguredProviderNames.isEmpty {
                        HStack(spacing: Spacing.xs) {
                            Text("\(unconfiguredProviderNames.joined(separator: " and ")) voices need an API key.")
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundMuted)

                            Button("Add provider") {
                                NavigationState.shared.navigateToSettings(.aiProviders)
                            }
                            .buttonStyle(.link)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .onAppear {
            if selectionTTSVoiceId?.hasPrefix("kokoro:") == true {
                selectionTTSVoiceId = nil
            }
            loadVoices()
        }
        .onDisappear {
            voiceInventoryGeneration = UUID()
            voiceInventoryTask?.cancel()
            voiceInventoryTask = nil
            isLoading = false
        }
        .alert("System voices unavailable", isPresented: Binding(
            get: { voiceCatalogError != nil },
            set: { if !$0 { voiceCatalogError = nil } }
        )) {
            Button("Try again") { loadVoices(force: true) }
            Button("Cancel", role: .cancel) { voiceCatalogError = nil }
        } message: {
            Text(voiceCatalogError ?? "")
        }
    }

    private func loadVoices(force: Bool = false) {
        // Only providers that are actually set up get listed — a cloud voice with no
        // key just fails at preview time. Read the key state once, here, never in body.
        let hasOpenAI = SettingsManager.shared.hasOpenAIKey()
        let hasElevenLabs = SettingsManager.shared.hasElevenLabsKey()

        var configured: Set<TTSVoiceProvider> = [.apple]
        var unconfigured: [String] = []
        if hasOpenAI { configured.insert(.openAI) } else { unconfigured.append("OpenAI") }
        if hasElevenLabs { configured.insert(.elevenLabs) } else { unconfigured.append("ElevenLabs") }
        configuredProviders = configured
        unconfiguredProviderNames = unconfigured

        voiceInventoryTask?.cancel()
        let token = UUID()
        voiceInventoryGeneration = token
        isLoading = true
        voiceCatalogError = nil
        voiceInventoryTask = Task { @MainActor in
            defer {
                if voiceInventoryGeneration == token { isLoading = false; voiceInventoryTask = nil }
            }
            do { _ = try await TTSVoiceCatalog.loadSystemVoices(force: force) }
            catch is CancellationError { return }
            catch {
                guard voiceInventoryGeneration == token else { return }
                voiceCatalogError = VoxSystemVoiceCatalog.unavailableMessage
            }
            guard !Task.isCancelled, voiceInventoryGeneration == token else { return }
            var voices: [VoiceOption] = []

            // OpenAI voices
            if hasOpenAI {
                for voice in TTSVoiceCatalog.openAIVoices {
                    voices.append(VoiceOption(
                        id: voice.id,
                        label: "\(voice.displayName) — \(voice.style)",
                        provider: "OpenAI"
                    ))
                }
            }

            // ElevenLabs voices
            if hasElevenLabs {
                for voice in TTSVoiceCatalog.elevenLabsVoices {
                    voices.append(VoiceOption(
                        id: voice.id,
                        label: "\(voice.displayName) — \(voice.style)",
                        provider: voice.accessTier == .included ? "ElevenLabs Free" : "ElevenLabs Premium"
                    ))
                }
            }

            // Apple system voices (English only, top quality first)
            let appleVoices = TTSVoiceCatalog.englishStarterSystemVoices(limit: 12)
            for voice in appleVoices {
                voices.append(VoiceOption(
                    id: voice.id,
                    label: "\(voice.displayName) — \(voice.style)",
                    provider: "Apple"
                ))
            }

            availableVoices = voices
        }
    }
}

/// Each preview owns its playback, so leaving the page or changing voices stops it.
private struct SelectionPreviewButton: View {
    let voiceId: String
    let text: String
    let title: String
    @State private var playback = SelectionPreviewPlayback()

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Button(playback.isActive ? "Stop preview" : title,
                   systemImage: playback.isActive ? "stop.fill" : "play.fill") {
                if playback.isActive { playback.stop() }
                else { playback.play(text: text, voiceId: voiceId) }
            }
            .settingsRoutineAction()
            if playback.isLoading {
                ProgressView("Preparing audio…").controlSize(.small)
            }
            if let error = playback.error {
                Text(error).font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .accessibilityLabel("Preview error: \(error)")
            }
        }
        .onChange(of: voiceId) { playback.stop() }
        .onChange(of: text) { playback.stop() }
        .onDisappear { playback.stop() }
    }
}

@MainActor @Observable
private final class SelectionPreviewPlayback: NSObject, AVAudioPlayerDelegate {
    var isActive = false
    var isLoading = false
    var error: String?
    private static weak var current: SelectionPreviewPlayback?
    private var player: AVAudioPlayer?
    private var request: Task<Void, Never>?

    func play(text: String, voiceId: String) {
        Self.current?.stop()
        stop()
        Self.current = self
        error = nil
        guard let voice = TTSVoiceCatalog.voice(byId: voiceId) else {
            error = "This voice is unavailable. Choose another voice in Models settings."
            return
        }
        isActive = true
        isLoading = true
        request = Task {
            do {
                let url: URL
                switch voice.provider {
                case .openAI:
                    url = try await TTSService.synthesizeOpenAI(text: text, voice: voice.voiceId, apiKey: SettingsManager.shared.openaiApiKey)
                case .elevenLabs:
                    url = try await TTSService.synthesizeElevenLabs(text: text, voiceId: voice.voiceId, apiKey: SettingsManager.shared.fetchElevenLabsKey())
                case .apple:
                    let data = try await VoxSpeechClient(clientId: "talkie-voice-preview").synthesize(text: text, modelId: "avspeech:system", voiceId: voice.voiceId)
                    url = URL.temporaryDirectory.appending(path: "talkie-preview-\(UUID().uuidString).wav")
                    try data.write(to: url, options: .atomic)
                }
                defer { try? FileManager.default.removeItem(at: url) }
                try Task.checkCancellation()
                let audio = try AVAudioPlayer(data: Data(contentsOf: url))
                audio.delegate = self
                player = audio
                isLoading = false
                guard audio.play() else {
                    throw CocoaError(.fileReadUnknown)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let detail = error.localizedDescription.lowercased()
                if detail.contains("quota_exceeded") || detail.contains("insufficient_quota") {
                    self.error = "This voice provider has no credits available. Add credits or choose an Apple voice."
                } else if detail.contains("api key") || detail.contains("unauthorized") || detail.contains("401") {
                    self.error = "Check this voice provider’s API key in Providers settings, then try again."
                } else {
                    self.error = "Couldn’t play this voice. Check the provider connection or choose another voice."
                }
                isActive = false
                isLoading = false
            }
        }
    }

    func stop() {
        request?.cancel()
        request = nil
        player?.stop()
        player = nil
        if Self.current === self { Self.current = nil }
        isActive = false
        isLoading = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            self.isActive = false
            self.player = nil
            if !flag { self.error = "Audio playback stopped unexpectedly. Try the preview again." }
        }
    }


}

private struct VoiceOption: Identifiable {
    let id: String
    let label: String
    let provider: String
}

// OpenAITTSVoiceCatalog is defined in ModelsCatalog.swift

// MARK: - Previews

#Preview("Selection Settings") {
    SelectionSettingsView()
        .environment(AgentSettings.shared)
        .frame(width: 600, height: 800)
}
