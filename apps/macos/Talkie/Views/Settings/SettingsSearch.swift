import SwiftUI
import TalkieKit

/// Search destinations include a tab and optional control anchor, not just a page.
struct SettingsSearchEntry: Identifiable {
    let id: String
    let section: SettingsSection
    let page: String
    let title: String
    let keywords: String
    let tab: String
    let anchor: String?

    static var all: [Self] {
        entries.filter {
            EmbeddedTerminalCapability.isEnabled || ($0.section != .terminal && $0.id != "appearance.terminal")
        }
    }

    private static let entries: [Self] = [
        .init(id: "about", section: .about, page: "About", title: "About Talkie", keywords: "version updates permissions microphone accessibility screen recording", tab: "", anchor: nil),
        .init(id: "account", section: .account, page: "Account", title: "Account", keywords: "sign in login subscription", tab: "", anchor: nil),
        .init(id: "appearance.theme", section: .appearance, page: "Appearance", title: "Appearance mode and accent", keywords: "Scope light dark system theme color", tab: "", anchor: "appearance.theme"),
        .init(id: "appearance.typography", section: .appearance, page: "Appearance", title: "Fonts and text size", keywords: "typography reading chrome typeface", tab: "", anchor: "appearance.typography"),
        .init(id: "appearance.sidebar", section: .appearance, page: "Appearance", title: "Sidebar transparency", keywords: "sidebar opacity transparency translucency blur tint material border vibrancy glass", tab: "", anchor: "appearance.sidebar"),
        .init(id: "appearance.window", section: .appearance, page: "Appearance", title: "Window transparency", keywords: "window opacity transparency blur tint material see-through vibrancy glass", tab: "", anchor: "appearance.window"),
        .init(id: "appearance.terminal", section: .appearance, page: "Appearance", title: "Terminal appearance", keywords: "terminal font colors", tab: "", anchor: "appearance.terminal"),
        .init(id: "capture.enable", section: .camera, page: "Capture", title: "Enable Capture", keywords: "tray screenshot global shortcuts", tab: CaptureSection.screenshots.rawValue, anchor: "capture.enable"),
        .init(id: "capture.screenshots", section: .camera, page: "Capture", title: "Screenshot storage", keywords: "quality resolution size image", tab: CaptureSection.screenshots.rawValue, anchor: "capture.screenshots"),
        .init(id: "capture.clips", section: .camera, page: "Capture", title: "Screen clip storage", keywords: "video fps duration countdown", tab: CaptureSection.screenshots.rawValue, anchor: "capture.clips"),
        .init(id: "capture.editor", section: .camera, page: "Capture", title: "Screenshot editor", keywords: "edit tool markup annotation", tab: CaptureSection.screenshots.rawValue, anchor: "capture.editor"),
        .init(id: "capture.shortcuts", section: .camera, page: "Capture", title: "Capture shortcuts", keywords: "hotkeys keyboard screen window", tab: CaptureSection.screenshots.rawValue, anchor: "capture.shortcuts"),
        .init(id: "capture.camera", section: .camera, page: "Capture", title: "Camera device", keywords: "webcam input permission", tab: CaptureSection.camera.rawValue, anchor: "capture.camera"),
        .init(id: "capture.shape", section: .camera, page: "Capture", title: "Camera shape", keywords: "circle square rounded", tab: CaptureSection.camera.rawValue, anchor: "capture.shape"),
        .init(id: "capture.placement", section: .camera, page: "Capture", title: "Camera placement", keywords: "position bubble", tab: CaptureSection.camera.rawValue, anchor: "capture.placement"),
        .init(id: "capture.quality", section: .camera, page: "Capture", title: "Camera recording quality", keywords: "bitrate video", tab: CaptureSection.camera.rawValue, anchor: "capture.quality"),
        .init(id: "capture.format", section: .camera, page: "Capture", title: "Camera video format", keywords: "codec encoding", tab: CaptureSection.camera.rawValue, anchor: "capture.format"),
        .init(id: "capture.duration", section: .camera, page: "Capture", title: "Maximum camera clip duration", keywords: "limit time recording", tab: CaptureSection.camera.rawValue, anchor: "capture.duration"),
        .init(id: "dictation.shortcut", section: .voiceIO, page: "Dictation", title: "Recording shortcut", keywords: "push to talk hotkey keyboard", tab: VoiceIOSettingsView.VoiceIOSection.recording.rawValue, anchor: "dictation.shortcut"),
        .init(id: "dictation.microphone", section: .voiceIO, page: "Dictation", title: "Microphone", keywords: "audio input device", tab: VoiceIOSettingsView.VoiceIOSection.recording.rawValue, anchor: "dictation.microphone"),
        .init(id: "dictation.model", section: .voiceIO, page: "Dictation", title: "Dictation model", keywords: "local transcription Parakeet v3 Cohere Nano", tab: VoiceIOSettingsView.VoiceIOSection.recording.rawValue, anchor: "dictation.model"),
        .init(id: "dictation.sounds", section: .voiceIO, page: "Dictation", title: "Recording sounds", keywords: "start finish paste feedback chime", tab: VoiceIOSettingsView.VoiceIOSection.recording.rawValue, anchor: "dictation.sounds"),
        .init(id: "dictation.display", section: .voiceIO, page: "Dictation", title: "Recording feedback position", keywords: "HUD overlay notch display agent", tab: VoiceIOSettingsView.VoiceIOSection.recording.rawValue, anchor: "dictation.display"),
        .init(id: "dictation.delivery", section: .voiceIO, page: "Dictation", title: "Text delivery", keywords: "paste clipboard drafts output", tab: VoiceIOSettingsView.VoiceIOSection.delivery.rawValue, anchor: "dictation.delivery"),
        .init(id: "selection.shortcut", section: .selection, page: "Selection", title: "Quick Selection shortcut", keywords: "enable hotkey read selected text", tab: SelectionSettingsView.SelectionTab.trigger.rawValue, anchor: "selection.shortcut"),
        .init(id: "selection.feedback", section: .selection, page: "Selection", title: "Selection feedback overlay", keywords: "toast HUD cursor", tab: SelectionSettingsView.SelectionTab.trigger.rawValue, anchor: "selection.feedback"),
        .init(id: "selection.screenshot", section: .selection, page: "Selection", title: "Screenshot source window", keywords: "capture selected text context", tab: SelectionSettingsView.SelectionTab.trigger.rawValue, anchor: "selection.screenshot"),
        .init(id: "selection.history", section: .selection, page: "Selection", title: "Keep selection history", keywords: "readouts save ephemeral", tab: SelectionSettingsView.SelectionTab.trigger.rawValue, anchor: "selection.history"),
        .init(id: "selection.mode", section: .selection, page: "Selection", title: "Selection processing mode", keywords: "auto verbatim summarize summary explain explanation read as written", tab: SelectionSettingsView.SelectionTab.processing.rawValue, anchor: "selection.mode"),
        .init(id: "selection.voice", section: .selection, page: "Selection", title: "Selection voice", keywords: "dedicated speaking read aloud", tab: SelectionSettingsView.SelectionTab.processing.rawValue, anchor: "selection.voice"),
        .init(id: "selection.rules", section: .selection, page: "Selection", title: "Selection Auto app rules", keywords: "overrides categories terminals browsers code documents", tab: SelectionSettingsView.SelectionTab.processing.rawValue, anchor: "selection.rules"),
        .init(id: "selection.threshold", section: .selection, page: "Selection", title: "Selection short text threshold", keywords: "auto words length read written", tab: SelectionSettingsView.SelectionTab.processing.rawValue, anchor: "selection.threshold"),
        .init(id: "selection.agentVoice", section: .selection, page: "Selection", title: "Agent reply voice", keywords: "selection dedicated custom default speaking", tab: SelectionSettingsView.SelectionTab.processing.rawValue, anchor: "selection.agentVoice"),
        .init(id: "selection.timeout", section: .selection, page: "Selection", title: "Selection processing timeout", keywords: "LLM fallback timing", tab: SelectionSettingsView.SelectionTab.processing.rawValue, anchor: "selection.timeout"),
        .init(id: "meetings.detection", section: .meetings, page: "Meetings", title: "Meeting detection", keywords: "microphone prompt enable record", tab: "", anchor: "meetings.detection"),
        .init(id: "meetings.apps", section: .meetings, page: "Meetings", title: "Meeting app preferences", keywords: "never always ask excluded apps", tab: "", anchor: "meetings.apps"),
        .init(id: "meetings.stop", section: .meetings, page: "Meetings", title: "Meeting auto-stop", keywords: "silence countdown end recording", tab: "", anchor: "meetings.stop"),
        .init(id: "meetings.cloud", section: .meetings, page: "Meetings", title: "Meeting speaker labels", keywords: "cloud annotation upload provider privacy", tab: "", anchor: "meetings.cloud"),
        .init(id: "context", section: .context, page: "Context", title: "Context overview", keywords: "app profiles routing", tab: ContextTab.overview.rawValue, anchor: nil),
        .init(id: "context.apps", section: .context, page: "Context", title: "App profiles", keywords: "context per app defaults", tab: ContextTab.apps.rawValue, anchor: nil),
        .init(id: "context.processing", section: .context, page: "Context", title: "Text cleanup rules", keywords: "processing transforms formatting", tab: ContextTab.processing.rawValue, anchor: nil),
        .init(id: "context.dictionary", section: .context, page: "Context", title: "Dictionary", keywords: "vocabulary replacements spelling", tab: ContextTab.dictionary.rawValue, anchor: nil),
        .init(id: "context.actions", section: .context, page: "Context", title: "Quick action buttons", keywords: "workflow prompts interstitial drafts", tab: ContextTab.actions.rawValue, anchor: nil),
        .init(id: "providers", section: .aiProviders, page: "Providers", title: "AI provider keys", keywords: "API OpenAI Anthropic Gemini Groq credentials", tab: "", anchor: nil),
        .init(id: "models.stt", section: .models, page: "Models", title: "Transcription models", keywords: "speech to text STT whisper parakeet download", tab: ModelsSettingsView.ModelCategory.speechToText.rawValue, anchor: nil),
        .init(id: "models.tts", section: .models, page: "Models", title: "Speaking voices", keywords: "text to speech TTS synthesis", tab: ModelsSettingsView.ModelCategory.textToSpeech.rawValue, anchor: nil),
        .init(id: "models.llm", section: .models, page: "Models", title: "Language models", keywords: "LLM AI assistant", tab: ModelsSettingsView.ModelCategory.llm.rawValue, anchor: nil),
        .init(id: "storage.retention", section: .storage, page: "Storage", title: "Dictation retention", keywords: "delete expiry TTL history days", tab: StorageSettingsView.StorageSection.database.rawValue, anchor: "storage.retention"),
        .init(id: "storage.memo", section: .storage, page: "Storage", title: "Memo original retention", keywords: "audio originals problem recordings", tab: StorageSettingsView.StorageSection.database.rawValue, anchor: "storage.memo"),
        .init(id: "storage.files", section: .storage, page: "Storage", title: "Local files", keywords: "audio transcripts folder export", tab: StorageSettingsView.StorageSection.files.rawValue, anchor: nil),
        .init(id: "terminal.shell", section: .terminal, page: "Terminal", title: "Shell", keywords: "session executable command", tab: "", anchor: "terminal.shell"),
        .init(id: "terminal.directory", section: .terminal, page: "Terminal", title: "Starting directory", keywords: "cwd workspace folder", tab: "", anchor: "terminal.directory"),
        .init(id: "helpers", section: .helpers, page: "Helpers", title: "Background helpers", keywords: "agent server engine services performance", tab: "", anchor: nil),
        .init(id: "feature-flags", section: .featureFlags, page: "Feature Flags", title: "Feature flags", keywords: "rollout experimental enabled", tab: "", anchor: nil),
        .init(id: "feedback", section: .feedback, page: "Feedback", title: "Send feedback", keywords: "bug report support", tab: "", anchor: nil),
    ]

    static func matching(_ query: String) -> [Self] {
        let words = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return [] }
        return all.filter { entry in
            let text = "\(entry.page) \(entry.title) \(entry.keywords)"
            return words.allSatisfy { text.localizedStandardContains($0) }
        }.sorted { lhs, rhs in
            let left = lhs.title.localizedStandardContains(query)
            let right = rhs.title.localizedStandardContains(query)
            return left != right ? left : lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }
}

@MainActor @Observable
final class SettingsSearchNavigation {
    static let shared = SettingsSearchNavigation()
    var destination: SettingsSearchEntry?
    var revision = 0

    func open(_ entry: SettingsSearchEntry) {
        destination = entry
        revision += 1
    }

    func tab(for section: SettingsSection) -> String {
        destination?.section == section ? destination?.tab ?? "" : ""
    }
}

private struct SettingsSearchAnchor: ViewModifier {
    let name: String
    @AccessibilityFocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .id(name)
            .accessibilityFocused($focused)
            .background {
                if SettingsSearchNavigation.shared.destination?.anchor == name {
                    RoundedRectangle(cornerRadius: 3).fill(Accent.wash)
                }
            }
            .task(id: SettingsSearchNavigation.shared.revision) {
                guard SettingsSearchNavigation.shared.destination?.anchor == name else { return }
                await Task.yield()
                focused = true
            }
    }
}

extension View {
    func settingsSearchAnchor(_ name: String) -> some View {
        modifier(SettingsSearchAnchor(name: name))
    }
}

struct SettingsSearchResults: View {
    let query: String
    let open: (SettingsSearchEntry) -> Void

    var body: some View {
        let results = SettingsSearchEntry.matching(query)
        if results.isEmpty {
            Text("No matching settings")
                .font(.callout)
                .foregroundStyle(Ink.dim)
                .padding(.horizontal, Gutter.column)
                .padding(.vertical)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(results) { result in
                    Button { open(result) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(result.title).font(.callout)
                            Text(result.page).font(.caption).foregroundStyle(Ink.dim)
                        }
                        .foregroundStyle(Ink.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Gutter.column)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(result.title), \(result.page)")
                }
            }
        }
    }
}
