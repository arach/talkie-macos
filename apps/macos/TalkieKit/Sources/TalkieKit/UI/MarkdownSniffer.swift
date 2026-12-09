//
//  MarkdownSniffer.swift
//  TalkieKit
//
//  One heuristic, shared by every surface that decides whether a piece of
//  library text deserves the rendered-markdown preview. Kept deliberately
//  conservative: plain spoken prose must never trip it — a PREVIEW chip
//  appearing on an ordinary transcript reads as noise.
//

public enum MarkdownSniffer {
    /// A fenced block or a heading is decisive; otherwise it takes a few
    /// list/quote/link/bold signals to tip.
    public static func looksLikeMarkdown(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if text.contains("```") { return true }
        var score = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).prefix(80) {
            let t = line.drop(while: { $0 == " " })
            if t.hasPrefix("# ") || t.hasPrefix("## ") || t.hasPrefix("### ") { return true }
            if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("> ") { score += 1 }
        }
        if text.contains("](") { score += 2 }
        if text.contains("**") { score += 1 }
        return score >= 3
    }
}
