//
//  MarkdownPreviewWebView.swift
//  TalkieKit
//
//  A read-only rendered-markdown preview for library text views.
//
//  This is deliberately NOT MarkdownStudioView: that surface is an editor
//  (toolbar, autosave bridge, revisions) and would fight the transcript's
//  own persistence. This view renders and nothing else. It reuses the
//  MarkdownStudio bundle's marked.min.js so preview and editor agree on
//  what a piece of markdown means.
//
//  The document is generated as one self-contained HTML string — the
//  vendor script is inlined because WKWebView refuses file subresources
//  under loadHTMLString, and a bundle copy step would be a second thing
//  to keep in sync.
//

#if os(macOS)
import AppKit
import SwiftUI
import WebKit

public struct MarkdownPreviewWebView: NSViewRepresentable {
    private let markdown: String
    @Binding private var contentHeight: CGFloat

    public init(markdown: String, contentHeight: Binding<CGFloat>) {
        self.markdown = markdown
        self._contentHeight = contentHeight
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onHeight: { contentHeight = $0 })
    }

    public func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = false
        load(markdown, into: webView, coordinator: context.coordinator)
        return webView
    }

    public func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onHeight = { contentHeight = $0 }
        if context.coordinator.loadedMarkdown != markdown {
            load(markdown, into: webView, coordinator: context.coordinator)
        }
    }

    private func load(_ markdown: String, into webView: WKWebView, coordinator: Coordinator) {
        coordinator.loadedMarkdown = markdown
        guard let html = Self.document(for: markdown) else {
            Log(.ui).error("MarkdownPreview could not build its document")
            return
        }
        webView.loadHTMLString(html, baseURL: nil)
    }

    // MARK: - Document

    private static func vendorMarked() -> String? {
        guard let url = Bundle.module.url(
            forResource: "marked.min", withExtension: "js",
            subdirectory: "MarkdownStudio/vendor")
        else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func document(for markdown: String) -> String? {
        guard let marked = vendorMarked(),
              let encoded = try? JSONSerialization.data(
                withJSONObject: markdown, options: .fragmentsAllowed),
              let quoted = String(data: encoded, encoding: .utf8)
        else { return nil }
        // "</script>" inside the markdown would end the inline script tag
        // mid-string; "<\/" is the same text to the JS parser.
        let safeQuoted = quoted.replacingOccurrences(of: "</", with: "<\\/")

        return """
        <!doctype html><html><head><meta charset="utf-8">
        <style>
        :root { color-scheme: light dark; }
        body {
          margin: 0; padding: 2px 0 8px;
          background: transparent;
          font: 13px/1.55 -apple-system, sans-serif;
          color: #1B1F23;
          -webkit-text-size-adjust: none;
          word-wrap: break-word;
        }
        h1,h2,h3,h4 { line-height: 1.25; margin: 1.1em 0 0.4em; font-weight: 600; }
        h1 { font-size: 1.5em; } h2 { font-size: 1.25em; } h3 { font-size: 1.1em; }
        h1:first-child,h2:first-child,h3:first-child,p:first-child { margin-top: 0; }
        p, ul, ol { margin: 0 0 0.7em; }
        ul, ol { padding-left: 1.4em; }
        li { margin: 0.15em 0; }
        a { color: #2F63D8; text-decoration: none; }
        a:hover { text-decoration: underline; }
        code { font: 11.5px ui-monospace, monospace; background: rgba(20,24,28,.06);
               padding: 1px 4px; border-radius: 3px; }
        pre { background: rgba(20,24,28,.05); border: 1px solid rgba(20,24,28,.08);
              border-radius: 6px; padding: 10px 12px; overflow-x: auto; }
        pre code { background: none; padding: 0; }
        blockquote { margin: 0 0 0.7em; padding: 2px 0 2px 12px;
                     border-left: 2px solid rgba(47,99,216,.45); color: #5C6168; }
        hr { border: 0; border-top: 1px solid rgba(20,24,28,.12); margin: 1em 0; }
        table { border-collapse: collapse; margin: 0 0 0.7em; display: block; overflow-x: auto; }
        th, td { border: 1px solid rgba(20,24,28,.12); padding: 4px 9px; font-size: 12px; }
        th { background: rgba(20,24,28,.04); text-align: left; }
        img { max-width: 100%; }
        @media (prefers-color-scheme: dark) {
          body { color: #F3F7FC; }
          a { color: #78A6FF; }
          code { background: rgba(214,225,237,.10); }
          pre { background: rgba(214,225,237,.07); border-color: rgba(214,225,237,.12); }
          blockquote { border-left-color: rgba(120,166,255,.5); color: #AFC0D2; }
          hr { border-top-color: rgba(214,225,237,.16); }
          th, td { border-color: rgba(214,225,237,.16); }
          th { background: rgba(214,225,237,.06); }
        }
        </style></head><body>
        <div id="doc"></div>
        <script>\(marked)</script>
        <script>
        document.getElementById("doc").innerHTML =
          window.marked.parse(\(safeQuoted), { gfm: true, breaks: false });
        </script>
        </body></html>
        """
    }

    // MARK: - Coordinator

    public final class Coordinator: NSObject, WKNavigationDelegate {
        var onHeight: (CGFloat) -> Void
        var loadedMarkdown: String?

        init(onHeight: @escaping (CGFloat) -> Void) {
            self.onHeight = onHeight
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            measure(webView)
            // Second pass after layout settles (fonts, table sizing) —
            // the immediate reading routinely lands a few lines short.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak webView] in
                guard let webView else { return }
                self.measure(webView)
            }
        }

        private func measure(_ webView: WKWebView) {
            webView.evaluateJavaScript("document.body.scrollHeight") { value, _ in
                guard let height = value as? CGFloat, height > 0 else { return }
                DispatchQueue.main.async { self.onHeight(height) }
            }
        }

        public func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            // The preview is a reading surface; links leave the app.
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
#endif
