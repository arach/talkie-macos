//
//  LearnKnowledgeWebView.swift
//  Talkie macOS
//
//  WKWebView wrapper for Learn KB articles. The web view renders local
//  article content; navigation and app actions are handed back to Swift.
//

import AppKit
import SwiftUI
import TalkieKit
import WebKit

private let learnWebLog = Log(.ui)

struct LearnKnowledgeWebView: NSViewRepresentable {
    let article: LearnArticle
    let colorScheme: ColorScheme
    let onBridgeAction: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onBridgeAction: onBridgeAction)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        #if DEBUG
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        #endif

        let contentController = configuration.userContentController
        contentController.addUserScript(themeScript(for: colorScheme))
        configuration.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.currentArticleID = article.id
        load(article, in: webView, colorScheme: colorScheme)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onBridgeAction = onBridgeAction

        let theme = themeName(for: colorScheme)
        webView.evaluateJavaScript("document.documentElement.dataset.theme = '\(theme)'")

        guard context.coordinator.currentArticleID != article.id else { return }
        context.coordinator.currentArticleID = article.id
        load(article, in: webView, colorScheme: colorScheme)
    }

    private func load(_ article: LearnArticle, in webView: WKWebView, colorScheme: ColorScheme) {
        if let fileURL = article.fileURL {
            webView.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        } else {
            webView.loadHTMLString(article.htmlDocument(theme: themeName(for: colorScheme)), baseURL: Bundle.main.resourceURL)
        }
    }

    private func themeName(for colorScheme: ColorScheme) -> String {
        colorScheme == .dark ? "midnight" : "scope"
    }

    private func themeScript(for colorScheme: ColorScheme) -> WKUserScript {
        WKUserScript(
            source: "document.documentElement.dataset.theme = '\(themeName(for: colorScheme))';",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var currentArticleID: String?
        var onBridgeAction: (URL) -> Void

        init(onBridgeAction: @escaping (URL) -> Void) {
            self.onBridgeAction = onBridgeAction
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            if url.scheme == TalkieEnvironment.current.talkieURLScheme || url.scheme == "talkie" {
                onBridgeAction(url)
                decisionHandler(.cancel)
                return
            }

            if let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            learnWebLog.warning("Learn article navigation failed: \(error.localizedDescription)")
        }
    }
}

private extension LearnArticle {
    func htmlDocument(theme: String) -> String {
        """
        <!doctype html>
        <html data-theme="\(theme)">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <style>\(LearnArticleHTML.css)</style>
        </head>
        <body>
          <main class="article-shell">
            <section class="hero">
              <div class="eyebrow">\(eyebrow.htmlEscaped)</div>
              <h1>\(title.htmlEscaped)</h1>
              <p class="summary">\(summary.htmlEscaped)</p>
            </section>
            \(metadataHTML)
            \(articleBodyHTML)
            \(shortcutHTML)
            \(calloutHTML)
            \(stepsHTML)
            \(actionsHTML)
            \(tagsHTML)
          </main>
        </body>
        </html>
        """
    }

    private var articleBodyHTML: String {
        if let bodyMarkdown, !bodyMarkdown.isEmpty {
            return "<section class=\"article-body\">\(LearnMarkdownRenderer.html(from: bodyMarkdown))</section>"
        }
        return "<p class=\"lead\">\(fallback.lead.htmlEscaped)</p>"
    }

    private var metadataHTML: String {
        guard !fallback.metadata.isEmpty else { return "" }
        let rows = fallback.metadata.map { item in
            """
            <div class="ledger-row">
              <span>\(item.label.htmlEscaped)</span>
              <strong>\(item.value.htmlEscaped)</strong>
            </div>
            """
        }.joined()
        return "<section class=\"ledger\">\(rows)</section>"
    }

    private var shortcutHTML: String {
        guard !shortcuts.isEmpty else { return "" }
        let rows = shortcuts.map { shortcut in
            """
            <div class="shortcut-row">
              <kbd>\(shortcut.keys.htmlEscaped)</kbd>
              <span>\(shortcut.label.htmlEscaped)</span>
            </div>
            """
        }.joined()
        return """
        <section class="block">
          <div class="block-title">Shortcuts</div>
          <div class="shortcut-strip">\(rows)</div>
        </section>
        """
    }

    private var calloutHTML: String {
        // Only render when the article (bundled or markdown-frontmatter)
        // provides a callout body. No generic "Native bridge" filler —
        // empty space here is better than boilerplate.
        guard let title = fallback.calloutTitle,
              let body = fallback.calloutBody,
              !title.isEmpty,
              !body.isEmpty
        else { return "" }
        return """
        <section class="callout">
          <div class="callout-kicker">NOTE</div>
          <h2>\(title.htmlEscaped)</h2>
          <p>\(body.htmlEscaped)</p>
        </section>
        """
    }

    private var stepsHTML: String {
        guard !fallback.steps.isEmpty else { return "" }
        let items = fallback.steps.enumerated().map { index, step in
            """
            <li>
              <span class="step-index">\(index + 1)</span>
              <span>\(step.htmlEscaped)</span>
            </li>
            """
        }.joined()
        return """
        <section class="block">
          <div class="block-title">How it works</div>
          <ol class="steps">\(items)</ol>
        </section>
        """
    }

    private var actionsHTML: String {
        guard !actions.isEmpty else { return "" }
        let rows = actions.map { action in
            """
            <a class="action-row" href="\(action.url.htmlAttributeEscaped)">
              <span>
                <strong>\(action.title.htmlEscaped)</strong>
                <em>\(action.detail.htmlEscaped)</em>
              </span>
              <b>Open ›</b>
            </a>
            """
        }.joined()
        return """
        <section class="block">
          <div class="block-title">Open in Talkie</div>
          <div class="actions">\(rows)</div>
        </section>
        """
    }

    private var tagsHTML: String {
        guard !tags.isEmpty else { return "" }
        return """
        <footer class="tags">
          \(tags.map { "<span>\($0.htmlEscaped)</span>" }.joined())
        </footer>
        """
    }
}

private enum LearnArticleHTML {
    static let css = """
    :root {
      color-scheme: light dark;
      --ink: #15171A;
      --ink-muted: #4D5258;
      --ink-faint: #7A7F86;
      --edge: rgba(15,17,18,0.10);
      --wash: rgba(15,17,18,0.04);
      --accent: #C96F22;
      --accent-faint: rgba(201,111,34,0.07);
      --sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
      --mono: ui-monospace, "SF Mono", monospace;
    }
    :root[data-theme="midnight"] {
      --ink: #F2F3F5;
      --ink-muted: #B4B8BE;
      --ink-faint: #868B92;
      --edge: rgba(250,250,250,0.10);
      --wash: rgba(250,250,250,0.05);
      --accent: #F0A462;
      --accent-faint: rgba(240,164,98,0.10);
    }
    * { box-sizing: border-box; }
    html, body {
      margin: 0;
      min-height: 100%;
      background: transparent;
      color: var(--ink);
      font-family: var(--sans);
      -webkit-font-smoothing: antialiased;
    }
    body {
      padding: 0;
      user-select: text;
    }
    .article-shell {
      width: min(100%, 720px);
      margin: 0 auto;
      padding: 28px 32px 32px;
    }
    .hero {
      border-bottom: 1px solid var(--edge);
      padding-bottom: 20px;
    }
    .eyebrow, .callout-kicker {
      color: var(--ink-faint);
      font: 500 11px/1.2 var(--sans);
    }
    .block-title {
      color: var(--ink);
      font: 600 14px/1.2 var(--sans);
      padding-bottom: 8px;
    }
    h1 {
      margin: 6px 0 0;
      font: 500 22px/1.2 var(--sans);
      letter-spacing: -0.01em;
    }
    @media (max-width: 620px) {
      .article-shell { padding: 22px 20px 28px; }
    }
    .summary {
      max-width: 600px;
      margin: 8px 0 0;
      color: var(--ink-muted);
      font-size: 13px;
      line-height: 1.55;
    }
    .lead {
      margin: 24px 0;
      color: var(--ink);
      font-size: 13px;
      line-height: 1.7;
    }
    .ledger {
      margin-top: 16px;
      border-top: 1px solid var(--edge);
    }
    .ledger-row {
      display: grid;
      grid-template-columns: minmax(110px, 0.3fr) 1fr;
      gap: 16px;
      min-height: 34px;
      align-items: center;
      border-bottom: 1px solid var(--edge);
    }
    .ledger-row span, .shortcut-row span, .action-row b {
      color: var(--ink-faint);
      font: 400 11px/1.3 var(--sans);
    }
    .ledger-row strong {
      color: var(--ink);
      font-size: 13px;
      font-weight: 500;
    }
    .block {
      margin-top: 28px;
    }
    .shortcut-strip {
      display: grid;
      margin-top: 8px;
      border-top: 1px solid var(--edge);
    }
    .shortcut-row {
      display: flex;
      align-items: center;
      gap: 14px;
      border-bottom: 1px solid var(--edge);
      padding: 10px 0;
    }
    kbd {
      min-width: 88px;
      border: 1px solid var(--edge);
      border-radius: 5px;
      background: var(--wash);
      color: var(--ink);
      padding: 5px 8px;
      font: 500 12px/1 var(--mono);
      text-align: center;
    }
    .article-body {
      margin-top: 24px;
      color: var(--ink-muted);
      font-size: 13px;
      line-height: 1.7;
    }
    .article-body h2,
    .article-body h3 {
      margin: 26px 0 8px;
      color: var(--ink);
      font-weight: 600;
      line-height: 1.25;
    }
    .article-body h2 { font-size: 14px; }
    .article-body h3 { font-size: 13px; }
    .article-body p {
      margin: 0 0 12px;
    }
    .article-body ul {
      margin: 10px 0 14px;
      padding: 0;
      list-style: none;
      border-top: 1px solid var(--edge);
    }
    .article-body ul li {
      position: relative;
      border-bottom: 1px solid var(--edge);
      padding: 9px 0 9px 16px;
    }
    .article-body ul li::before {
      content: "";
      position: absolute;
      left: 2px;
      top: 18px;
      width: 4px;
      height: 4px;
      background: var(--ink-faint);
      border-radius: 50%;
    }
    .article-body ol {
      margin: 10px 0 14px;
      padding: 0;
      list-style: none;
      counter-reset: step;
      border-top: 1px solid var(--edge);
    }
    .article-body ol li {
      display: grid;
      grid-template-columns: 22px 1fr;
      border-bottom: 1px solid var(--edge);
      padding: 9px 0;
      counter-increment: step;
    }
    .article-body ol li::before {
      content: counter(step);
      color: var(--ink-faint);
      font: 400 11px/2 var(--mono);
    }
    .article-body strong {
      color: var(--ink);
      font-weight: 600;
    }
    .callout {
      margin-top: 28px;
      border-left: 2px solid var(--edge);
      background: var(--wash);
      border-radius: 0 6px 6px 0;
      padding: 14px 16px;
    }
    .callout h2 {
      margin: 4px 0 6px;
      font: 600 14px/1.25 var(--sans);
    }
    .callout p {
      margin: 0;
      color: var(--ink-muted);
      font-size: 13px;
      line-height: 1.6;
    }
    .steps {
      margin: 8px 0 0;
      padding: 0;
      list-style: none;
      border-top: 1px solid var(--edge);
    }
    .steps li {
      display: grid;
      grid-template-columns: 28px 1fr;
      gap: 10px;
      border-bottom: 1px solid var(--edge);
      padding: 12px 0;
      color: var(--ink-muted);
      font-size: 13px;
      line-height: 1.55;
    }
    .step-index {
      color: var(--ink-faint);
      font: 400 11px/1.75 var(--mono);
    }
    .actions {
      margin-top: 8px;
      border-top: 1px solid var(--edge);
    }
    .action-row {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 20px;
      min-height: 52px;
      border-bottom: 1px solid var(--edge);
      padding: 10px 6px;
      margin: 0 -6px;
      border-radius: 6px;
      color: inherit;
      text-decoration: none;
    }
    .action-row:hover {
      background: var(--wash);
    }
    .action-row strong {
      display: block;
      color: var(--ink);
      font-size: 13px;
      font-weight: 500;
    }
    .action-row em {
      display: block;
      margin-top: 3px;
      color: var(--ink-faint);
      font-size: 11px;
      font-style: normal;
      line-height: 1.4;
    }
    .action-row:hover b {
      color: var(--accent);
    }
    .tags {
      display: flex;
      flex-wrap: wrap;
      gap: 6px;
      margin-top: 24px;
      padding-top: 14px;
      border-top: 1px solid var(--edge);
    }
    .tags span {
      border-radius: 4px;
      background: var(--wash);
      color: var(--ink-faint);
      padding: 4px 7px;
      font: 400 11px/1 var(--sans);
    }
    """
}

private enum LearnMarkdownRenderer {
    static func html(from markdown: String) -> String {
        var html = ""
        var paragraphLines: [String] = []
        var openList: String?

        func closeParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let paragraph = paragraphLines.joined(separator: " ")
            html += "<p>\(inlineHTML(paragraph))</p>"
            paragraphLines.removeAll()
        }

        func closeList() {
            guard let tag = openList else { return }
            html += "</\(tag)>"
            openList = nil
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                closeParagraph()
                closeList()
                continue
            }

            if line.hasPrefix("### ") {
                closeParagraph()
                closeList()
                html += "<h3>\(line.dropFirst(4).description.htmlEscaped)</h3>"
            } else if line.hasPrefix("## ") {
                closeParagraph()
                closeList()
                html += "<h2>\(line.dropFirst(3).description.htmlEscaped)</h2>"
            } else if line.hasPrefix("- ") {
                closeParagraph()
                if openList != "ul" {
                    closeList()
                    html += "<ul>"
                    openList = "ul"
                }
                html += "<li>\(inlineHTML(String(line.dropFirst(2))))</li>"
            } else if let marker = line.range(of: #"^\d+\. "#, options: .regularExpression) {
                closeParagraph()
                if openList != "ol" {
                    closeList()
                    html += "<ol>"
                    openList = "ol"
                }
                html += "<li><span>\(inlineHTML(String(line[marker.upperBound...])))</span></li>"
            } else if let tag = openList {
                // Wrapped list item: fold the continuation into the open <li>.
                let close = tag == "ol" ? "</span></li>" : "</li>"
                html.removeLast(close.count)
                html += " \(inlineHTML(line))\(close)"
            } else {
                paragraphLines.append(line)
            }
        }

        closeParagraph()
        closeList()
        return html
    }

    private static func inlineHTML(_ text: String) -> String {
        var result = ""
        var remainder = text[...]
        var isStrong = false

        while let range = remainder.range(of: "**") {
            result += remainder[..<range.lowerBound].description.htmlEscaped
            result += isStrong ? "</strong>" : "<strong>"
            isStrong.toggle()
            remainder = remainder[range.upperBound...]
        }

        result += remainder.description.htmlEscaped
        if isStrong {
            result += "</strong>"
        }
        return result
    }
}

private extension String {
    var htmlEscaped: String {
        replacing("&", with: "&amp;")
            .replacing("<", with: "&lt;")
            .replacing(">", with: "&gt;")
            .replacing("\"", with: "&quot;")
            .replacing("'", with: "&#39;")
    }

    var htmlAttributeEscaped: String {
        htmlEscaped.replacing("\n", with: " ")
    }
}
