//
//  ReadoutRouter.swift
//  TalkieAgent
//
//  Decides where readout text comes from. Everything above this (the hotkey)
//  and below it (LLM prep → TTS → persistence) is unchanged; this owns only
//  the middle question of *which source wins*.
//
//  Two stages, deliberately separate:
//
//    1. Fast path — text the user already highlighted. Deliberately NOT a
//       provider: it is the primary contract, it must never require a
//       keystroke, and keeping it out of the provider array means it cannot
//       re-fire while a picker is open.
//    2. Fallback — poll providers for cheap candidates, let the picker choose
//       one, resolve only that one.
//
//  Swapping the picker is the whole extension point. Today it is
//  `AutoFirstCandidatePicker`, which reproduces the historical silent
//  fallback. Handing in a HUD-backed picker turns the same routing into an
//  explicit choice without touching this file.
//

import AppKit
import TalkieKit

private let log = Log(.system)

@MainActor
final class ReadoutRouter {
    private let providers: [any ReadoutSourceProvider]
    private let picker: any ReadoutCandidatePicker

    init(providers: [any ReadoutSourceProvider], picker: any ReadoutCandidatePicker) {
        self.providers = providers
        self.picker = picker
    }

    /// The standard wiring for the readout hotkey. Order is offer order in
    /// the picker: clipboard first because it is the likelier rescue when a
    /// highlight could not be read, OCR as the always-available fallback.
    ///
    /// Registering the clipboard here is only safe because the picker is
    /// interactive. With an auto-picker in front it would mean speaking
    /// whatever happens to be on the pasteboard without asking.
    static func standard(picker: any ReadoutCandidatePicker) -> ReadoutRouter {
        ReadoutRouter(
            providers: [ClipboardReadoutSource(), RegionOCRReadoutSource()],
            picker: picker
        )
    }

    /// Convenience for callers that can afford a runloop hop before the
    /// selection is read. Hotkey handlers generally cannot — see
    /// `resolveHighlighted(in:)`.
    func run(in context: ReadoutContext) async -> ReadoutSelection? {
        if let resolved = await resolveHighlighted(in: context) {
            return ReadoutSelection(resolved: resolved, forcedMode: nil, forcedVoiceId: nil)
        }
        return await resolveFallback(in: context)
    }

    /// Stage 1. Callers on the hotkey path must call this directly rather than
    /// going through `run` so the selection is sampled before the picker opens.
    func resolveHighlighted(in context: ReadoutContext) async -> ReadoutResolvedText? {
        guard let text = await fastPathText(in: context) else { return nil }
        return ReadoutResolvedText(text: text, kind: .highlighted)
    }

    /// Whether any source has something to offer. Cheap — this is exactly the
    /// `candidate(in:)` poll, so callers can distinguish "nothing available"
    /// from "user dismissed the picker" without opening one.
    func hasFallbackCandidates(in context: ReadoutContext) -> Bool {
        providers.contains { $0.candidate(in: context) != nil }
    }

    /// Stage 2. Poll providers for cheap candidates and hand them to the picker,
    /// along with the means to resolve whichever one wins. Resolution moved into
    /// the picker's hands so a confirm step can show the text before it is spoken;
    /// the router still owns *which provider* does the resolving.
    func resolveFallback(in context: ReadoutContext) async -> ReadoutSelection? {
        let candidates = providers.compactMap { $0.candidate(in: context) }
        guard !candidates.isEmpty else {
            log.info("Readout: no highlight and no fallback candidates available")
            return nil
        }

        let providers = self.providers
        let selection = await picker.pick(from: candidates, in: context) { chosen in
            guard let provider = providers.first(where: { $0.kind == chosen.kind }) else {
                log.error("Readout: picked \(chosen.kind.rawValue) with no matching provider")
                return .failed("That source is unavailable.")
            }
            return await provider.resolve(in: context)
        }

        if selection == nil {
            log.debug("Readout: picker dismissed without a choice")
        }
        return selection
    }

    /// Accessibility read, then the synthetic ⌘C grab. Unchanged from the
    /// original waterfall, including the `changeCount` guard inside
    /// `getSelectedTextViaClipboard` — as "did ⌘C capture a *live* selection?"
    /// that guard is correct. Pre-existing pasteboard content is a separate
    /// source, surfaced as its own candidate rather than smuggled in here.
    private func fastPathText(in context: ReadoutContext) async -> String? {
        let captured: String?
        if let text = ContextCaptureService.shared.getSelectedText(in: context.sourceApp) {
            captured = text
        } else {
            captured = await ContextCaptureService.shared.getSelectedTextViaClipboard(in: context.sourceApp)
        }
        guard let text = captured?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        return text
    }
}

// MARK: - Pickers

/// Takes the first available candidate without asking. Preserves the
/// historical behavior of dropping straight into the OCR region picker when
/// no highlight was found.
///
/// This is a transitional implementation. It is safe only while region-OCR is
/// the sole registered provider — OCR at least prompts the user with a visible
/// overlay before it reads anything. Any provider that could resolve silently
/// (the clipboard, notably) must not be registered until a real picker is in
/// place.
@MainActor
struct AutoFirstCandidatePicker: ReadoutCandidatePicker {
    /// Hook for the pre-fallback toast, so user-facing messaging stays with
    /// the app delegate rather than leaking into routing.
    var willPick: (@MainActor (ReadoutCandidate) -> Void)?

    func pick(
        from candidates: [ReadoutCandidate],
        in context: ReadoutContext,
        resolve: @escaping @MainActor (ReadoutCandidate) async -> ReadoutResolution
    ) async -> ReadoutSelection? {
        guard let first = candidates.first else { return nil }
        willPick?(first)
        guard case .resolved(let resolved) = await resolve(first) else { return nil }
        return ReadoutSelection(resolved: resolved, forcedMode: nil, forcedVoiceId: nil)
    }
}
