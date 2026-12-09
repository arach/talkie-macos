//
//  CaptureMarkupSuggestions.swift
//  TalkieKit
//
//  Derives composer "try" chip suggestions from OCR text of the captured
//  image. The markup editor's suggestion row used to show three static
//  placeholders; these heuristics ground them in what the capture actually
//  contains (an email address to blur, a failing service line to circle),
//  which quietly demonstrates what kinds of prompts work.
//

import Foundation

public enum CaptureMarkupSuggestions {
    /// Static placeholders used when OCR finds nothing worth referencing.
    public static let fallback: [String] = [
        "circle the error and label it",
        "blur the email address",
        "arrow to the failed line",
    ]

    /// Build up to three suggestion chips from recognized text. Pure
    /// function of the OCR text so it is trivially testable.
    public static func examples(fromOCRText text: String) -> [String] {
        var examples: [String] = []

        if containsEmailAddress(text) {
            examples.append("blur the email address")
        }

        if let snippet = quotedErrorSnippet(in: text) {
            examples.append("circle the line that says \(snippet)")
        }

        guard !examples.isEmpty else { return fallback }
        // Pad with untouched fallbacks so there are always three chips.
        for candidate in fallback where examples.count < 3 && !examples.contains(candidate) {
            examples.append(candidate)
        }
        return Array(examples.prefix(3))
    }

    private static func containsEmailAddress(_ text: String) -> Bool {
        text.range(
            of: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}",
            options: .regularExpression
        ) != nil
    }

    /// First short line containing an error-ish keyword, trimmed and quoted.
    /// Long lines are skipped — quoting a full log dump makes an unusable chip.
    private static func quotedErrorSnippet(in text: String) -> String? {
        let keywords = [
            "error", "failed", "failure", "not running", "exception",
            "invalid", "denied", "warning", "fatal",
        ]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line.count <= 48 else { continue }
            let lowercased = line.lowercased()
            guard keywords.contains(where: { lowercased.contains($0) }) else { continue }
            return "“\(String(line.prefix(40)))”"
        }
        return nil
    }
}
