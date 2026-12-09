//
//  ReadoutSession.swift
//  TalkieAgent
//
//  The live readout, kept alive so the HUD can steer it after it starts.
//
//  Everything the HUD offers is an *override of a default that already ran*.
//  `SelectionQuickProcessor` still picks the mode from the file rules, the
//  default-mode setting, the word-count threshold and the per-app category
//  override; `SelectionSpeechPlaybackController` still resolves the voice from
//  the selection voice → global voice → provider fallback chain. This type only
//  remembers what those decided and what they were given, so that "actually,
//  summarize it" or "not that voice" can re-run the same pipeline with one
//  choice changed instead of asking the user to reselect and fire the hotkey
//  again.
//
//  Re-running is deliberately a full re-run rather than a cached swap: the
//  spoken text for `.summary` is not derivable from the spoken text for
//  `.verbatim`, so mode changes go back through the LLM. Voice changes do not —
//  they re-synthesize the text already produced.
//

import AppKit
import TalkieKit

private let log = Log(.system)

@MainActor
final class ReadoutSession: ObservableObject {
    static let shared = ReadoutSession()

    /// What the mode control steps through. Verbatim first because it is the
    /// cheapest answer to "no, just read it".
    static let modeLadder: [SelectionQuickResult.Mode] = [.verbatim, .summary, .explanation]

    /// The mode the pipeline settled on for the current readout, forced or not.
    @Published private(set) var mode: SelectionQuickResult.Mode?
    /// The voice the current readout is actually speaking in.
    @Published private(set) var voiceId: String?
    /// A mode or voice change is in flight. The HUD keeps its shape while this is
    /// true so it does not collapse and re-expand between takes.
    @Published private(set) var isReworking = false

    /// Set by the app delegate so status text stays with user-facing messaging.
    var onStatus: ((String, SelectionFeedbackMessage.Tone) -> Void)?

    private var sourceText: String?
    private var sourceApp: NSRunningApplication?
    /// The text actually spoken — what a voice change re-synthesizes.
    private var spokenText: String?
    private var preparationTask: Task<Void, Never>?
    private var reworkTask: Task<Void, Never>?

    private init() {}

    var isActive: Bool { sourceText != nil }

    /// The text this readout came from, for the HUD's follow-along block. Read
    /// only for display — the pipeline still owns what actually gets spoken.
    var sourceTextForDisplay: String? { sourceText }

    /// Keep initial preparation owned until the readout ends or is replaced.
    func prepare(_ work: @escaping @MainActor () async -> Void) {
        end()
        preparationTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await work()
        }
    }

    /// Record what the pipeline just did, so the HUD can vary it.
    func begin(
        sourceText: String,
        sourceApp: NSRunningApplication?,
        spokenText: String,
        mode: SelectionQuickResult.Mode,
        voiceId: String?
    ) {
        reworkTask?.cancel()
        reworkTask = nil
        self.sourceText = sourceText
        self.sourceApp = sourceApp
        self.spokenText = spokenText
        self.mode = mode
        self.voiceId = voiceId
        self.isReworking = false
    }

    func end() {
        preparationTask?.cancel()
        preparationTask = nil
        reworkTask?.cancel()
        reworkTask = nil
        sourceText = nil
        sourceApp = nil
        spokenText = nil
        mode = nil
        voiceId = nil
        isReworking = false
    }

    // MARK: - Mode

    func cycleMode() {
        guard let mode else { return }
        let ladder = Self.modeLadder
        let next = ladder.firstIndex(of: mode).map { ladder[($0 + 1) % ladder.count] } ?? ladder[0]
        setMode(next)
    }

    /// Re-run the readout in `newMode`. Goes back through the LLM because the
    /// spoken text for one mode says nothing about the spoken text for another.
    func setMode(_ newMode: SelectionQuickResult.Mode) {
        guard let sourceText, newMode != mode else { return }
        let app = sourceApp

        startRework(status: newMode.workingLabel) { [weak self] in
            let result = try await SelectionQuickProcessor.shared.process(
                text: sourceText,
                sourceApp: app,
                forcedMode: newMode
            )
            try Task.checkCancellation()
            guard let self else { return }
            self.spokenText = result.text
            self.mode = result.mode
            let playback = try await SelectionSpeechPlaybackController.shared.speakSelection(
                result.text,
                forcedVoiceId: self.voiceId
            )
            try Task.checkCancellation()
            self.voiceId = playback.voiceId
        }
    }

    // MARK: - Voice

    func cycleVoice() {
        let ladder = SelectionSpeechPlaybackController.shared.voiceLadder()
        guard !ladder.isEmpty else { return }
        let next = voiceId
            .flatMap { ladder.firstIndex(of: $0) }
            .map { ladder[($0 + 1) % ladder.count] } ?? ladder[0]
        setVoice(next)
    }

    /// Re-speak the text already produced in a different voice. No LLM round trip:
    /// the words do not change, only who says them.
    func setVoice(_ newVoiceId: String) {
        guard let spokenText, newVoiceId != voiceId else { return }

        startRework(status: "Switching voice") { [weak self] in
            let playback = try await SelectionSpeechPlaybackController.shared.speakSelection(
                spokenText,
                forcedVoiceId: newVoiceId
            )
            try Task.checkCancellation()
            self?.voiceId = playback.voiceId
        }
    }

    // MARK: - Rework plumbing

    /// One take at a time: a second tap on a chip replaces the take in flight
    /// rather than racing it to the speaker.
    private func startRework(status: String, _ work: @escaping () async throws -> Void) {
        reworkTask?.cancel()
        // Order matters: `stop()` fires onPlaybackFinished, which dismisses the HUD
        // unless it can already see that this is a rework rather than the end.
        isReworking = true
        SelectionSpeechPlaybackController.shared.stop()
        onStatus?(status, .active)

        reworkTask = Task { @MainActor [weak self] in
            defer {
                if !Task.isCancelled { self?.isReworking = false }
            }
            do {
                try Task.checkCancellation()
                try await work()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                log.error("Readout rework failed", detail: error.localizedDescription, error: error)
                self?.onStatus?("Couldn't redo that", .failure)
            }
        }
    }
}

// MARK: - Labels

extension SelectionQuickResult.Mode {
    /// Chip label. Short enough for a 40pt control.
    var hudLabel: String {
        switch self {
        case .verbatim: return "READ"
        case .summary: return "SUM"
        case .explanation: return "EXPL"
        }
    }

    /// Status plate text while this mode is being produced.
    var workingLabel: String {
        switch self {
        case .verbatim: return "Reading"
        case .summary: return "Summarizing"
        case .explanation: return "Explaining"
        }
    }
}

enum ReadoutVoiceLabel {
    /// Provider badge for a voice id, matching the badges the voice catalog uses.
    static func badge(for voiceId: String?) -> String {
        guard let voiceId else { return "—" }
        if voiceId.hasPrefix("openai:") { return "OAI" }
        if voiceId.hasPrefix("elevenlabs:") { return "11L" }
        return "APL"
    }

    /// Compact human name for a voice id, for the HUD's voice control.
    /// Apple voice identifiers are reverse-DNS, so the last component is the name.
    static func shortName(_ voiceId: String) -> String {
        if voiceId == "system" { return "System" }
        if let range = voiceId.range(of: ":") {
            let name = String(voiceId[range.upperBound...])
            // ElevenLabs ids are opaque, so fall back to the badge for those.
            return name.count <= 12 ? name.capitalized : badge(for: voiceId)
        }
        return voiceId.split(separator: ".").last.map(String.init)?.capitalized ?? voiceId
    }
}
