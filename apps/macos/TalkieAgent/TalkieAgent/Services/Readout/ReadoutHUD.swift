//
//  ReadoutHUD.swift
//  TalkieAgent
//
//  One panel for the whole readout.
//
//  Readout used to hand the user between two unrelated surfaces: the capture
//  HUD asked where the text should come from, and then a differently-styled
//  toast in a different corner of a different screen reported that it was
//  speaking. Same interaction, two vocabularies, and a jump between them at the
//  exact moment the user was waiting to find out whether anything worked.
//
//  This owns a single `CaptureHUDPanel` for the entire span — sources →
//  resolving → confirm → preparing → speaking — so the surface grows and
//  shrinks in place rather than being replaced. The panel is created once, at
//  the position the readout started from, and every step after that is a height
//  change on the same window.
//
//  It is deliberately not the owner of *state*: `ReadoutSession` still holds
//  what is being read and how, and `SelectionSpeechPlaybackController` still
//  owns the audio. This mirrors both into the panel's `@Observable` state and
//  routes the panel's controls back to them.
//

import AppKit
import Combine
import TalkieKit

private let log = Log(.system)

@MainActor
final class ReadoutHUD {
    static let shared = ReadoutHUD()

    /// The one panel. Handed to `ReadoutHUDPicker` for the picking steps and
    /// driven directly by the speak pipeline for the rest.
    let panel = CaptureHUDPanel()
    /// The one keyboard. Each step installs its own keymap; the tap itself
    /// persists so there is no window where keys leak into the frontmost app.
    let keyTap = HUDKeyTap()

    /// True from the moment a readout puts the panel up until it comes down.
    /// Read by the shared playback callbacks, which also serve agent replies and
    /// must not steal their toast.
    private(set) var isActive = false

    private var cancellables: Set<AnyCancellable> = []
    private var didWireControls = false
    private var failureDismissalTask: Task<Void, Never>?

    private init() {}

    // MARK: - Lifecycle

    /// Claim the surface for a readout. The picker calls this because it puts the
    /// panel up itself; everything else goes through `presentIfNeeded`.
    func markActive() {
        failureDismissalTask?.cancel()
        failureDismissalTask = nil
        isActive = true
    }

    /// Put the panel up if it is not already, at the position readout uses.
    /// Idempotent: the picker's panel is reused as-is, which is the whole point —
    /// the confirm step becomes the speaking step without a window swap.
    func presentIfNeeded(at mouseLocation: NSPoint) {
        markActive()
        guard !panel.isPresented else { return }

        // No wallpaper sampling: readout draws from `DarkPanel`, so the pixels
        // behind the panel do not change how it looks — and sampling them costs
        // a screen capture on the path to putting the HUD up.
        panel.show(
            mode: .read,
            showCameraOption: false,
            showTrayOption: false,
            showSelectionOption: false,
            showMarkupOption: false,
            trayCount: 0,
            palette: Self.readoutPalette
        )
    }

    /// The pipeline is working on the text. Same block the source step used, so
    /// the panel does not flash a different shape between "getting it" and
    /// "getting it ready".
    func setPreparing(_ status: String, sourceLabel: String? = nil) {
        isActive = true
        wireControlsIfNeeded()
        panel.state.readoutStatusText = status
        panel.setReadoutStage(.preparing, sourceLabel: sourceLabel)
    }

    /// Audio is playing. Grows the panel to the transport + options page, and
    /// shows the source text underneath when the setting asks for it.
    func enterSpeaking(sourceText: String) {
        isActive = true
        wireControlsIfNeeded()

        let showSource = Self.showsSourceText && !sourceText.isEmpty
        panel.state.readoutSourceText = sourceText
        panel.state.readoutShowsSourceText = showSource
        panel.state.readoutResolvedLength = sourceText.count
        syncPlaybackState()
        panel.setReadoutStage(.speaking)
    }

    /// What the pipeline settled on, once it knows. Drives the chips rather than
    /// the other way around: these are reports, and tapping one asks
    /// `ReadoutSession` to redo the readout.
    func updateReadout(mode: SelectionQuickResult.Mode?, voiceId: String?) {
        panel.state.readoutModeChoice = ReadoutModeChoice(mode: mode)
        panel.state.readoutVoiceId = voiceId
    }

    func dismiss() {
        failureDismissalTask?.cancel()
        failureDismissalTask = nil
        ReadoutSession.shared.end()
        guard isActive else { return }
        isActive = false
        keyTap.stop()
        cancellables.removeAll()
        didWireControls = false
        panel.state.onReadoutSelectMode = nil
        panel.state.onReadoutCycleVoice = nil
        panel.state.onReadoutTogglePlayPause = nil
        panel.state.onReadoutSkip = nil
        panel.state.onReadoutCycleRate = nil
        panel.state.onReadoutStop = nil
        panel.state.onCancel = nil
        panel.state.readoutShowsSourceText = false
        panel.state.readoutSourceText = ""
        panel.state.readoutStage = .sources
        panel.dismiss()
    }

    /// Show a named dead end on the same panel instead of vanishing, then close.
    func showFailure(_ reason: String) {
        guard panel.isPresented else { return }
        isActive = true
        panel.state.readoutFailureMessage = reason
        panel.setReadoutStage(.failed)
        keyTap.start { [weak self] _ in self?.dismiss() }

        failureDismissalTask?.cancel()
        failureDismissalTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(2.6))
            } catch {
                return
            }
            self?.dismiss()
        }
    }

    /// `CaptureHUDPanel` still takes a `Palette`, but readout's chrome comes from
    /// `DarkPanel` and ignores it. Any value does; this one names the intent.
    static let readoutPalette: Palette = .carbon

    // MARK: - Settings

    /// Whether the speaking step shows the text it is reading. On by default:
    /// the readout is easier to follow when you can see what is being read, and
    /// the panel is already on screen either way.
    static var showsSourceText: Bool {
        TalkieSharedSettings.object(forKey: AgentSettingsKey.readoutShowSourceText) as? Bool ?? true
    }

    // MARK: - Controls

    private func wireControlsIfNeeded() {
        guard !didWireControls else { return }
        didWireControls = true

        let playback = SelectionSpeechPlaybackController.shared

        panel.state.onReadoutTogglePlayPause = { playback.togglePlayPause() }
        panel.state.onReadoutSkip = { playback.skip(by: $0) }
        panel.state.onReadoutCycleRate = { playback.cycleRate() }
        panel.state.onReadoutStop = { [weak self] in
            self?.dismiss()
            playback.stop()
        }
        panel.state.onCancel = { [weak self] in
            self?.dismiss()
            playback.stop()
        }
        panel.state.onReadoutCycleVoice = { ReadoutSession.shared.cycleVoice() }
        panel.state.onReadoutSelectMode = { choice in
            guard let mode = choice.forcedMode else { return }
            ReadoutSession.shared.setMode(mode)
        }

        // Mirror the two owners into the panel's own state. The panel is
        // @Observable and both owners are ObservableObjects, so pushing beats
        // making one SwiftUI view observe three worlds.
        playback.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncPlaybackState() }
            .store(in: &cancellables)

        ReadoutSession.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                let session = ReadoutSession.shared
                self?.updateReadout(mode: session.mode, voiceId: session.voiceId)
            }
            .store(in: &cancellables)
    }

    private func syncPlaybackState() {
        let playback = SelectionSpeechPlaybackController.shared
        panel.state.readoutIsPlaying = playback.isPlaying
        panel.state.readoutIsPaused = playback.isPaused
        panel.state.readoutRate = playback.rate
        panel.state.readoutCanSeek = playback.canSeek
    }

    // No key tap once the readout is under way, deliberately.
    //
    // The tap swallows *every* keyDown while it is up — a half-consumed keymap
    // (arrows handled, letters leaking into the document underneath) is worse
    // than none, which is why the picker takes the whole keyboard. But the
    // picker is a modal moment measured in seconds, and playback is ambient:
    // a minute-long readout that eats every keystroke the user types elsewhere
    // is a far worse bug than the convenience of a space bar. The transport,
    // mode, voice, rate and stop are all click targets instead.
}

extension ReadoutModeChoice {
    /// The chip that reports a mode the pipeline already chose. `.auto` has no
    /// mode of its own, so a readout that has started is always one of the three.
    init(mode: SelectionQuickResult.Mode?) {
        switch mode {
        case .verbatim: self = .verbatim
        case .summary: self = .summary
        case .explanation: self = .explanation
        case nil: self = .auto
        }
    }
}
