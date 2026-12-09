//
//  ReadoutHUDPicker.swift
//  TalkieAgent
//
//  Shows the readout HUD in `.read` mode and lets the user choose where
//  readout text should come from. Swapping this in for
//  `AutoFirstCandidatePicker` is what turns the old silent fallback into an
//  explicit choice — the router does not know the difference.
//
//  The panel and the keyboard both belong to `ReadoutHUD`, not to this type.
//  Picking a source is the first act of a readout, not a separate transaction:
//  when the user confirms, this hands the same panel forward to the speak
//  pipeline mid-flight rather than tearing it down and letting some other
//  surface announce the result.
//

import AppKit
import TalkieKit

private let log = Log(.system)

@MainActor
final class ReadoutHUDPicker: ReadoutCandidatePicker {
    private let timeoutSeconds: TimeInterval = 30

    private var panel: CaptureHUDPanel { ReadoutHUD.shared.panel }
    private var keyTap: HUDKeyTap { ReadoutHUD.shared.keyTap }

    /// Virtual keycodes for the letters readout rows can claim. Kept explicit
    /// rather than derived, because the tap sees keycodes and the candidates
    /// declare characters.
    private static let keyCodesByCharacter: [Character: Int64] = [
        "a": HUDKey.a, "c": HUDKey.c, "d": HUDKey.d,
        "e": HUDKey.e, "r": HUDKey.r, "w": HUDKey.w,
    ]

    func pick(
        from candidates: [ReadoutCandidate],
        in context: ReadoutContext,
        resolve: @escaping @MainActor (ReadoutCandidate) async -> ReadoutResolution
    ) async -> ReadoutSelection? {
        guard !candidates.isEmpty else { return nil }

        // Arm the strongest candidate so ↵ does the likely-right thing, while
        // still requiring a deliberate keystroke. Readout never speaks a
        // source the user did not choose.
        var armedIndex = candidates.firstIndex(where: \.isPreselectable) ?? 0

        return await withCheckedContinuation { continuation in
            var resumed = false
            var isResolving = false
            // A selection means the readout continues on this same panel, so the
            // handoff leaves it standing; only a dismissal takes it down.
            let resume: (ReadoutSelection?) -> Void = { [weak self] selection in
                guard !resumed else { return }
                resumed = true
                self?.finish(handingOff: selection != nil)
                continuation.resume(returning: selection)
            }

            ReadoutHUD.shared.markActive()
            panel.show(
                mode: .read,
                showCameraOption: false,
                showTrayOption: false,
                showSelectionOption: false,
                showMarkupOption: false,
                trayCount: 0,
                palette: ReadoutHUD.readoutPalette,
                readoutCandidates: candidates,
                selectedReadoutIndex: armedIndex
            )
            panel.state.readoutStage = .sources
            panel.state.readoutSourceLabel = ""
            panel.state.readoutModeChoice = .auto
            panel.state.readoutVoiceId = nil
            panel.state.readoutShowsSourceText = false
            panel.state.onCancel = { resume(nil) }

            // `try?` on the sleep would swallow the CancellationError and fall
            // straight into `resume(nil)` — cancelling the timeout would *fire*
            // it instead of stopping it, tearing the panel down the instant the
            // user picked a row. Catch and return instead.
            let timeout = Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(self.timeoutSeconds))
                } catch {
                    return
                }
                resume(nil)
            }

            // Step 1 → step 2. The same panel steps forward; the source picker is
            // not torn down and replaced by some other window.
            let choose: (ReadoutCandidate) -> Void = { [weak self] candidate in
                guard let self, !resumed, !isResolving else { return }
                isResolving = true
                timeout.cancel()
                // Region OCR puts up its own key window and needs Escape to reach
                // it, but this tap swallows every keyDown while it is listening.
                // It comes down for the duration of resolution and back up for the
                // confirm step.
                self.keyTap.stop()
                self.panel.setReadoutStage(.resolving, sourceLabel: candidate.kind.hudSourceLabel)

                // Region OCR takes over the whole screen, and this HUD sits at
                // `.screenSaver + 1` — above the region overlay. Get out of the way
                // for the drag, then come back for the result.
                let ownsScreen = candidate.kind == .ocrRegion || candidate.kind == .ocrWindow
                if ownsScreen { self.panel.setPanelHidden(true) }

                Task { @MainActor in
                    let outcome = await resolve(candidate)
                    guard !resumed else { return }
                    if ownsScreen { self.panel.setPanelHidden(false) }

                    switch outcome {
                    case .resolved(let resolved):
                        log.info("Readout: resolved \(resolved.text.count) chars from \(resolved.kind.logLabel)")
                        self.presentConfirm(resolved: resolved, resume: resume)
                    case .cancelled:
                        log.debug("Readout: \(candidate.kind.logLabel) resolution cancelled")
                        resume(nil)
                    case .failed(let reason):
                        log.info("Readout: \(candidate.kind.logLabel) resolution failed — \(reason)")
                        self.presentFailure(reason: reason, resume: resume)
                    }
                }
            }

            panel.state.onReadoutPick = { candidate in choose(candidate) }

            keyTap.start { [weak self] keyCode in
                guard let self else { return }
                switch keyCode {
                case HUDKey.escape:
                    timeout.cancel()
                    resume(nil)

                case HUDKey.return:
                    choose(candidates[armedIndex])

                case HUDKey.arrowUp:
                    armedIndex = (armedIndex - 1 + candidates.count) % candidates.count
                    self.panel.state.selectedReadoutIndex = armedIndex

                case HUDKey.arrowDown:
                    armedIndex = (armedIndex + 1) % candidates.count
                    self.panel.state.selectedReadoutIndex = armedIndex

                default:
                    guard let match = candidates.first(where: {
                        Self.keyCodesByCharacter[$0.chordKey] == keyCode
                    }) else { return }
                    choose(match)
                }
            }
        }
    }

    /// Dead end, said out loud. Any key or the auto-timeout closes it.
    private func presentFailure(reason: String, resume: @escaping (ReadoutSelection?) -> Void) {
        panel.state.readoutFailureMessage = reason
        panel.setReadoutStage(.failed)
        panel.state.onCancel = { resume(nil) }

        keyTap.start { _ in resume(nil) }

        Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
            resume(nil)
        }
    }

    // MARK: - Confirm step

    /// Step 3: show what was resolved and how it will be read. Deliberately a
    /// preview and not an editor — this panel cannot take key focus, which is why
    /// the tap exists at all, and an uneditable excerpt is honest about that.
    private func presentConfirm(
        resolved: ReadoutResolvedText,
        resume: @escaping (ReadoutSelection?) -> Void
    ) {
        panel.setReadoutStage(
            .confirm,
            sourceLabel: resolved.kind.hudSourceLabel,
            preview: resolved.text.readoutPreview,
            length: resolved.text.count
        )

        let commit: () -> Void = { [weak self] in
            guard let self else { return }
            resume(
                ReadoutSelection(
                    resolved: resolved,
                    forcedMode: self.panel.state.readoutModeChoice.forcedMode,
                    forcedVoiceId: self.panel.state.readoutVoiceId
                )
            )
        }

        let cycleMode: (Int) -> Void = { [weak self] delta in
            guard let self else { return }
            let all = ReadoutModeChoice.allCases
            let current = all.firstIndex(of: self.panel.state.readoutModeChoice) ?? 0
            let next = (current + delta + all.count) % all.count
            self.panel.state.readoutModeChoice = all[next]
        }

        // Auto sits at the head of the ladder, so the first press of V moves off
        // the default rather than landing back on it.
        let cycleVoice: () -> Void = { [weak self] in
            guard let self else { return }
            let ladder: [String?] = [nil] + SelectionSpeechPlaybackController.shared.voiceLadder()
            let current = ladder.firstIndex(where: { $0 == self.panel.state.readoutVoiceId }) ?? 0
            self.panel.state.readoutVoiceId = ladder[(current + 1) % ladder.count]
        }

        panel.state.onReadoutConfirm = commit
        panel.state.onReadoutCycleMode = cycleMode
        panel.state.onReadoutCycleVoice = cycleVoice
        // Before the readout starts, a mode tab is an override to carry forward,
        // not a request to redo anything.
        panel.state.onReadoutSelectMode = { [weak self] choice in
            self?.panel.state.readoutModeChoice = choice
        }
        panel.state.onCancel = { resume(nil) }

        keyTap.start { keyCode in
            switch keyCode {
            case HUDKey.escape: resume(nil)
            case HUDKey.return: commit()
            case HUDKey.arrowLeft: cycleMode(-1)
            case HUDKey.arrowRight: cycleMode(1)
            case HUDKey.v: cycleVoice()
            default: break
            }
        }
    }

    // MARK: - Teardown

    /// Release the picker's claim on the shared surface. On a handoff the panel
    /// and its keyboard stay up for the speak pipeline; only the picker's own
    /// callbacks and keymap come off.
    private func finish(handingOff: Bool) {
        keyTap.stop()
        panel.state.onReadoutPick = nil
        panel.state.onReadoutConfirm = nil
        panel.state.onReadoutCycleMode = nil
        panel.state.onReadoutCycleVoice = nil
        panel.state.onReadoutSelectMode = nil
        panel.state.onCancel = nil

        guard !handingOff else { return }
        panel.state.readoutStage = .sources
        ReadoutHUD.shared.dismiss()
    }
}
