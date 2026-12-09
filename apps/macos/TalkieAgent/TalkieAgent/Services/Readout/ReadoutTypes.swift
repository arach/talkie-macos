//
//  ReadoutTypes.swift
//  TalkieAgent
//
//  The routing vocabulary for Readout (the "speak what I'm looking at"
//  hotkey). Readout has one fast path — text the user already highlighted —
//  and a set of fallback *sources* that come into play when no highlight is
//  available.
//
//  The seam that matters is `ReadoutSourceProvider`'s two methods:
//
//    candidate(in:)  cheap + synchronous. Answers "could you supply text?"
//                    without capturing the screen, running OCR, synthesizing
//                    keystrokes, or sleeping. This populates the picker.
//    resolve(in:)    expensive + async. Runs only after the user has
//                    explicitly chosen this source.
//
//  Keeping those apart is what lets the picker list "Region (OCR)" without
//  OCRing anything, and what lets later phases add window-OCR and
//  Accessibility-subtree sources by dropping in one file each — no changes to
//  routing or to the picker's rendering.
//

import AppKit

/// Where readout text can come from. Cases beyond `.clipboard` are declared
/// ahead of their implementations so the picker's key assignments and logging
/// stay stable as phases land.
enum ReadoutSourceKind: String, CaseIterable, Sendable {
    /// Text the user had highlighted when the hotkey fired. The fast path.
    case highlighted
    /// Contents already sitting on the pasteboard — the copy-on-select case.
    case clipboard
    /// User drags a rectangle, Vision OCRs it.
    case ocrRegion
    /// User picks a window, Vision OCRs its pixels. (Phase 2)
    case ocrWindow
    /// Text read structurally out of a window's Accessibility tree. (Phase 3)
    case axSubtree

    /// Short badge for the readout HUD's confirm step.
    var hudSourceLabel: String {
        switch self {
        case .highlighted: "SELECTION"
        case .clipboard: "CLIPBOARD"
        case .ocrRegion: "REGION"
        case .ocrWindow: "WINDOW"
        case .axSubtree: "STRUCTURE"
        }
    }

    /// Stable label for logs and persisted metadata. Deliberately not
    /// `rawValue` — the raw values can churn as cases are added, and these
    /// strings end up in stored objects.
    var logLabel: String {
        switch self {
        case .highlighted: "highlighted"
        case .clipboard: "clipboard"
        case .ocrRegion, .ocrWindow: "ocr"
        case .axSubtree: "ax"
        }
    }
}

/// How much a candidate's text can be trusted to be what the user meant.
/// Chiefly for the clipboard: something copied two seconds ago is almost
/// certainly the copy-on-select text being chased; something copied an hour
/// ago is unrelated and must not be preselected.
enum ReadoutFreshness: Equatable, Sendable {
    /// Read live at trigger time — no staleness possible.
    case live
    /// Known to have changed this recently.
    case recent(TimeInterval)
    /// Known to be old.
    case stale
    /// No age information available (e.g. content predates monitoring).
    case unknown
}

/// What the user was looking at when the hotkey fired. Captured once and
/// passed to every provider so they agree on the target, even though the
/// frontmost app can change while a picker is open.
struct ReadoutContext {
    let sourceApp: NSRunningApplication?
    let sourceWindowTitle: String?
    let mouseLocation: NSPoint
    let triggeredAt: Date

    var sourceAppName: String { sourceApp?.localizedName ?? "Current App" }
}

/// One offerable source, as shown in the picker. Built by `candidate(in:)`, so
/// everything here must be cheap to produce.
struct ReadoutCandidate: Identifiable {
    let kind: ReadoutSourceKind
    /// Primary row label, e.g. "Clipboard" or "Highlight an area".
    let title: String
    /// Short excerpt of the actual text, when it can be had for free.
    /// `nil` for sources that would have to capture or OCR to know — those
    /// rows describe an action instead of previewing content.
    let preview: String?
    /// Secondary line, e.g. "Copied 4s ago from Ghostty".
    let detail: String?
    let freshness: ReadoutFreshness
    /// Single-key accelerator in the picker.
    let chordKey: Character

    var id: ReadoutSourceKind { kind }

    /// Whether this candidate is a strong enough guess to arm as the default
    /// (still requiring an explicit ↵ — readout never speaks something the
    /// user did not choose).
    var isPreselectable: Bool {
        switch freshness {
        case .live: true
        case .recent(let age): age <= ReadoutTuning.preselectableClipboardAge
        case .stale, .unknown: false
        }
    }
}

/// Text that actually got resolved, tagged with where it came from so the
/// downstream pipeline can log and persist provenance.
struct ReadoutResolvedText {
    let text: String
    let kind: ReadoutSourceKind
}

/// The outcome of resolving a source. `cancelled` and `failed` are separate
/// because they deserve different UI: backing out of the region picker is not an
/// error and should just close the HUD, while OCR finding nothing is something
/// the HUD has to say out loud instead of silently disappearing.
enum ReadoutResolution {
    case resolved(ReadoutResolvedText)
    case cancelled
    case failed(String)
}

/// What the readout HUD's mode control offers. `auto` is the default and the
/// point: it means "whatever the rules would have picked", so the control adds
/// an override without replacing the defaults with a decision the user now has
/// to make every time.
enum ReadoutModeChoice: CaseIterable, Equatable, Sendable {
    case auto
    case verbatim
    case summary
    case explanation

    var label: String {
        switch self {
        case .auto: "Auto"
        case .verbatim: "Read"
        case .summary: "Sum"
        case .explanation: "Expl"
        }
    }

    /// `nil` for `.auto` — nothing is forced, so the pipeline's own choice stands.
    var forcedMode: SelectionQuickResult.Mode? {
        switch self {
        case .auto: nil
        case .verbatim: .verbatim
        case .summary: .summary
        case .explanation: .explanation
        }
    }
}

/// Everything the HUD collected: which source won, and any override the user
/// applied on the confirm step. Both overrides are optional because both
/// default to the pipeline's own choice.
struct ReadoutSelection {
    let resolved: ReadoutResolvedText
    /// `nil` when the user left the mode on Auto.
    let forcedMode: SelectionQuickResult.Mode?
    /// `nil` when the user left the voice on Auto.
    let forcedVoiceId: String?
}

enum ReadoutTuning {
    /// A clipboard change within this window is treated as "probably the thing
    /// the user just tried to read" — copy-on-select editors land well inside it.
    static let preselectableClipboardAge: TimeInterval = 8
    /// Excerpt length for picker rows. Long enough to recognize, short enough
    /// that a full secret does not land on a possibly-shared screen.
    static let previewCharacterLimit = 80
}

/// A source of readout text. Conformers are cheap to poll and expensive only
/// on demand.
@MainActor
protocol ReadoutSourceProvider {
    var kind: ReadoutSourceKind { get }

    /// Cheap availability check. Must not capture the screen, run OCR,
    /// synthesize events, or block. Return `nil` when this source has nothing
    /// to offer for this trigger.
    func candidate(in context: ReadoutContext) -> ReadoutCandidate?

    /// Do the real work. Called only after the user picks this source.
    func resolve(in context: ReadoutContext) async -> ReadoutResolution
}

/// Decides which candidate wins. Swapping the implementation is how the
/// silent auto-fallback becomes an explicit HUD choice, without routing
/// knowing the difference.
@MainActor
protocol ReadoutCandidatePicker {
    /// `resolve` is handed in by the router rather than called by it, because the
    /// confirm step has to show the real text: the picker resolves the chosen
    /// source, previews what came back, and only then returns. A picker that does
    /// not confirm anything can just resolve and return.
    func pick(
        from candidates: [ReadoutCandidate],
        in context: ReadoutContext,
        resolve: @escaping @MainActor (ReadoutCandidate) async -> ReadoutResolution
    ) async -> ReadoutSelection?
}

extension String {
    /// Single-line, length-capped excerpt for picker rows.
    var readoutPreview: String {
        let flattened = split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard flattened.count > ReadoutTuning.previewCharacterLimit else { return flattened }
        return flattened.prefix(ReadoutTuning.previewCharacterLimit) + "…"
    }
}
