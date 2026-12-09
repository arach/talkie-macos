//
//  ReadoutSources.swift
//  TalkieAgent
//
//  Concrete `ReadoutSourceProvider`s.
//
//  Only the region-OCR source ships in the routing phase, because it is the
//  only fallback readout has today. The clipboard source is deliberately held
//  back until there is a picker to choose it in: with an auto-picker in front,
//  adding it would mean silently speaking whatever happens to be on the
//  pasteboard, which is exactly the behavior this design exists to prevent.
//

import AppKit
import TalkieKit

private let log = Log(.system)

// MARK: - Clipboard

/// Whatever is already sitting on the pasteboard.
///
/// This is the source that rescues copy-on-select editors and TUIs: they put
/// the selection on the clipboard and drop the highlight in the same gesture,
/// so by the time the hotkey fires there is nothing for Accessibility to read
/// and nothing for a synthetic ⌘C to copy — but the text has been sitting in
/// the pasteboard the whole time.
///
/// It is never resolved without an explicit pick. The clipboard holds the
/// user's other business — a password, a token, something from an hour ago —
/// and "read my highlighted text" must not quietly become "read my clipboard".
@MainActor
struct ClipboardReadoutSource: ReadoutSourceProvider {
    let kind: ReadoutSourceKind = .clipboard

    func candidate(in context: ReadoutContext) -> ReadoutCandidate? {
        // A local pasteboard read: no capture, no OCR, no synthetic events.
        // The contents are used for an on-screen excerpt only — never spoken
        // or persisted unless the user picks this row.
        guard let raw = NSPasteboard.general.string(forType: .string) else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let freshness = PasteboardMonitor.shared.freshness()
        return ReadoutCandidate(
            kind: kind,
            title: "Clipboard",
            preview: text.readoutPreview,
            detail: Self.detail(for: freshness),
            freshness: freshness,
            chordKey: "c"
        )
    }

    func resolve(in context: ReadoutContext) async -> ReadoutResolution {
        guard let raw = NSPasteboard.general.string(forType: .string) else {
            return .failed("The clipboard is empty.")
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return .failed("The clipboard is empty.")
        }
        return .resolved(ReadoutResolvedText(text: text, kind: kind))
    }

    private static func detail(for freshness: ReadoutFreshness) -> String {
        let origin = PasteboardMonitor.shared.lastUserChange?.appName
        let suffix = origin.map { " from \($0)" } ?? ""
        switch freshness {
        case .recent(let age):
            let seconds = Swift.max(1, Int(age.rounded()))
            return "Copied \(seconds)s ago\(suffix)"
        case .stale:
            return "Copied earlier\(suffix)"
        case .unknown, .live:
            return "Already on the clipboard"
        }
    }
}

// MARK: - Region OCR

/// Drag a rectangle, OCR it. Wraps the existing `SelectionOCRFlow` unchanged.
@MainActor
struct RegionOCRReadoutSource: ReadoutSourceProvider {
    let kind: ReadoutSourceKind = .ocrRegion

    func candidate(in context: ReadoutContext) -> ReadoutCandidate? {
        guard Self.isEnabled else { return nil }
        // No preview: knowing the text would mean capturing and OCRing the
        // screen, which `candidate(in:)` is contractually not allowed to do.
        return ReadoutCandidate(
            kind: kind,
            title: "Highlight an area",
            preview: nil,
            detail: "Drag around text to read it",
            freshness: .live,
            chordKey: "a"
        )
    }

    func resolve(in context: ReadoutContext) async -> ReadoutResolution {
        await SelectionOCRFlow.shared.capture()
    }

    static var isEnabled: Bool {
        TalkieSharedSettings.object(forKey: AgentSettingsKey.selectionOCRFallbackEnabled) as? Bool ?? true
    }
}
