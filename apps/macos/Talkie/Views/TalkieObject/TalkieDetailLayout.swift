//
//  TalkieDetailLayout.swift
//  Talkie
//
//  Layout recipe system for TalkieObject detail views.
//  Each TalkieObjectType declares an ordered list of SectionSlots
//  that determines what sections appear, in what order, with what emphasis.
//

import Foundation
import TalkieKit

// MARK: - Section Kind

/// All possible sections a TalkieObject detail can contain.
/// Each section self-gates: renders nothing if the object has no relevant data.
enum SectionKind: String, CaseIterable, Sendable {
    case transcript
    case playback
    case readout
    case mediaGallery
    case attachments
    case notes
    case workflowRuns
    case refinement
    case dictationContext
    case actionBar
    case segments
    case textProvenance
    case speakerTurns
    /// TLK-039 M5: generated meeting notes (distinct from `.notes`, the
    /// user-owned scratchpad).
    case meetingNotes
    /// The tape: a chaptered scrubber over the conversation.
    case meetingChapters
}

// MARK: - Section Mode

/// How a section presents its content.
enum SectionMode: String, Sendable {
    case hero       // Large, prominent, primary content
    case reader     // Read-only display
    case editor     // Editable inline
    case compact    // Minimal footprint
    case gallery    // Grid/gallery layout for visual content
}

// MARK: - Section Chrome

/// Visual container treatment for a section.
enum SectionChrome: String, Sendable {
    case card       // Rounded card with background
    case inline     // No container, blends into page
    case fullBleed  // Edge-to-edge, no padding
    /// Self-sized card on the pane-as-desk. TalkieView reads this on
    /// the recipe and renders the slip container instead of the
    /// article (content column + margin rail). A small-object idiom —
    /// dictation is first; capture / selection / segment opt in by
    /// using this chrome, not a second layout.
    case slip
}

// MARK: - Section Slot

/// A single slot in a layout recipe: what section, how it looks, how it's wrapped.
struct SectionSlot: Sendable {
    let kind: SectionKind
    let mode: SectionMode
    let chrome: SectionChrome

    init(_ kind: SectionKind, mode: SectionMode, chrome: SectionChrome) {
        self.kind = kind
        self.mode = mode
        self.chrome = chrome
    }
}

// MARK: - Recipes Per Type

// MARK: - Contextual Recipe Overrides

enum DetailRecipeOverride {
    /// Screenshot-forward: media gallery as hero at top, then the type's remaining sections.
    static func screenshotForward(for type: TalkieObjectType) -> [SectionSlot] {
        let base = type.detailRecipe.filter { $0.kind != .mediaGallery }
        return [SectionSlot(.mediaGallery, mode: .hero, chrome: .fullBleed)] + base
    }
}

extension TalkieObjectType {
    /// The layout recipe for this type's detail view.
    /// Sections self-gate — only render if the object has relevant data.
    /// Order here is the display order.
    var detailRecipe: [SectionSlot] {
        switch self {
        case .memo:
            // actionBar + workflow pills dropped from the recipe — the
            // toolbar slug at the top of TOHeaderSection now carries
            // Copy/Share/Export/⋯ (and the workflow picker lives in the
            // overflow menu). Keeping the action pills below the body
            // duplicated those affordances and orphaned the workflow
            // icons in dead space.
            //
            // Playback dropped — TalkieView pins it as a fixed footer.
            // textProvenance dropped — its data lives in the right-margin
            // metadata column alongside the masthead.
            // .notes (scratchpad) removed per arach 2026-05-21 — never used,
            // adds dead chrome to every memo detail.
            return [
                SectionSlot(.transcript,    mode: .reader,  chrome: .card),
                SectionSlot(.segments,      mode: .compact, chrome: .card),
                SectionSlot(.workflowRuns,  mode: .compact, chrome: .card),
                SectionSlot(.mediaGallery,  mode: .compact, chrome: .card),
                SectionSlot(.attachments,   mode: .compact, chrome: .card),
            ]

        case .dictation:
            // Article, like a memo: the details rail carries app, window,
            // route, model and latency up front, where the slip folded
            // them behind a "details" toggle, and the page no longer
            // floats a small card in an empty pane. The slip container
            // stays available for types that opt in with `.slip`.
            return [
                SectionSlot(.transcript,       mode: .reader,  chrome: .card),
            ]

        case .note:
            // Notes are content-first. The transcript editor IS the
            // note; everything else is supplementary. Previous recipe
            // had actionBar (Command / Fix Grammar / Concise /
            // Professional chips), mediaGallery, a Scratchpad
            // (`.notes` slot), and workflowRuns — that whole stack made
            // a note look like a Compose surface, not a note.
            //
            // Filtered to: the note's text + its attachments. Sections
            // self-gate, so attachments only render when there's data.
            return [
                SectionSlot(.transcript,  mode: .editor,  chrome: .inline),
                SectionSlot(.attachments, mode: .gallery, chrome: .card),
            ]

        case .segment:
            return [
                SectionSlot(.transcript,    mode: .reader,  chrome: .card),
            ]

        case .selection:
            return [
                SectionSlot(.transcript,       mode: .reader,  chrome: .card),
                SectionSlot(.actionBar,        mode: .compact, chrome: .inline),
                SectionSlot(.mediaGallery,     mode: .compact, chrome: .inline),
                SectionSlot(.readout,          mode: .compact, chrome: .card),
                SectionSlot(.refinement,       mode: .compact, chrome: .inline),
                SectionSlot(.dictationContext, mode: .hero,    chrome: .card),
                SectionSlot(.workflowRuns,     mode: .compact, chrome: .card),
                // .notes (scratchpad) removed per arach 2026-05-21.
            ]

        case .capture:
            return [
                SectionSlot(.transcript,     mode: .editor,  chrome: .inline),
                SectionSlot(.actionBar,      mode: .compact, chrome: .inline),
                SectionSlot(.mediaGallery,   mode: .compact, chrome: .inline),
                SectionSlot(.attachments,    mode: .gallery, chrome: .card),
                SectionSlot(.workflowRuns,   mode: .compact, chrome: .card),
                // .notes (scratchpad) removed per arach 2026-05-21.
            ]

        case .meeting:
            // Meeting (TLK-039): modeled on .memo, but the diarized
            // conversation leads — speaker turns (with inline pause
            // markers) are the primary content; the plain transcript
            // follows as the searchable/copyable text. Sections
            // self-gate, so speakerTurns only renders once the merge
            // has published turns.
            //
            // Notes lead (TLK-039 M5): the generated summary / decisions /
            // action items are what a user comes back to a meeting for, so
            // they sit above both the conversation and the transcript. The
            // section self-gates on speaker turns, so a meeting with no
            // annotation shows nothing there.
            //
            // The tape sits above even that: it is a control, not a reading,
            // and it is how you get from "what was this meeting" to the forty
            // seconds you actually came back for. It self-gates below two
            // chapters, so a short meeting never draws one.
            return [
                SectionSlot(.meetingChapters, mode: .reader, chrome: .card),
                SectionSlot(.meetingNotes,  mode: .reader,  chrome: .card),
                SectionSlot(.speakerTurns,  mode: .reader,  chrome: .card),
                SectionSlot(.transcript,    mode: .reader,  chrome: .card),
                SectionSlot(.segments,      mode: .compact, chrome: .card),
                SectionSlot(.workflowRuns,  mode: .compact, chrome: .card),
                SectionSlot(.mediaGallery,  mode: .compact, chrome: .card),
                SectionSlot(.attachments,   mode: .compact, chrome: .card),
            ]
        }
    }

    /// True when this type's recipe asks for the slip container instead
    /// of the article (content column + margin rail). Driven by chrome,
    /// not by a type switch in the view.
    var usesSlipContainer: Bool {
        detailRecipe.contains { $0.chrome == .slip }
    }
}

extension Array where Element == SectionSlot {
    var usesSlipContainer: Bool {
        contains { $0.chrome == .slip }
    }
}
