//
//  MeetingTapeWebView.swift
//  Talkie
//
//  Hosts Resources/MeetingTape as the meeting detail navigator.
//
//  The tape is HTML rather than SwiftUI on purpose. It is a dense, custom
//  instrument — two tracks, sub-lanes, hatched splices, a passage strip — and
//  the same markup is meant to work at three scales (player rail, thumbnail,
//  full tape). Expressing that in Canvas would mean re-deriving the design in
//  a second language every time it changed.
//
//  The page is developed by opening index.html directly in a browser, with no
//  build step and no app rebuild. That only stays true if this host remains
//  the ONLY thing that injects state, through the one documented contract:
//
//      window.__TALKIE_DIGEST__       the talkie.meeting.digest/3 document
//      window.__TALKIE_TAPE_CONFIG__  { mode, currentTime, identityLimit }
//
//  With no host present the page falls back to its bundled fixture, which is
//  why a designer can iterate on it in Chrome. Do not add a second injection
//  path; add fields to the config instead.
//
//  Seeks arrive back on the `meetingTape` message handler as { seconds }.
//

import SwiftUI
import WebKit
import TalkieKit

/// The meeting tape, rendered by the bundled web instrument.
///
/// Takes an already-computed digest. This view never derives anything — the
/// single implementation of the derivation lives in TalkieServer and its
/// result is cached on the object by `MeetingDigestService`, so the tape draws
/// offline and does not depend on that server being reachable.
struct MeetingTapeWebView: NSViewRepresentable {

    /// A `talkie.meeting.digest/3` document, as stored on the object.
    let digestJSON: String

    /// Which scale to draw at: "detail" for the full instrument, "mini" for
    /// the thumbnail and player-rail forms. The page hides its ruler, filters,
    /// passage strip and readout in mini and pins the band to 28px, which is
    /// how one component serves three scales.
    var mode: String = "detail"

    /// Playhead position, so the tape can mark where the audio is.
    let currentTime: TimeInterval

    /// Where identity stops being a name and becomes "the room". Passed in
    /// rather than hardcoded so the tape agrees with the rest of the app.
    let identityLimit: Int

    /// Called when the reader clicks a passage.
    let onSeekSeconds: (TimeInterval) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSeek: onSeekSeconds) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "meetingTape")

        // Inject before the page's own scripts run, so `tape.js` finds the
        // digest already present and never flashes its fixture fallback.
        if let script = Self.injectionScript(digestJSON: digestJSON,
                                             mode: mode,
                                             currentTime: currentTime,
                                             identityLimit: identityLimit) {
            configuration.userContentController.addUserScript(script)
        }

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = false

        if let index = Self.bundledTapeDirectory()?.appendingPathComponent("index.html") {
            webView.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
        } else {
            Log(.ui).error("MeetingTape resources missing from the app bundle")
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onSeek = onSeekSeconds

        // Push only the time. Re-injecting the digest would rebuild everything
        // on every tick, and the page exposes exactly this entry point for it.
        //
        // Guarded because the handle appears only after the digest resolves;
        // an update can land before that and must be a no-op, not an error.
        //
        // Note for later: `setCurrentTime` currently re-renders the whole tape,
        // so this is one full render per playhead tick. Fine at the ~4Hz the
        // detail view updates at; if the transport ever drives it per frame,
        // the playhead needs to move without re-drawing the bars.
        let js = "window.meetingTape && window.meetingTape.setCurrentTime(\(currentTime));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController
            .removeScriptMessageHandler(forName: "meetingTape")
    }

    // MARK: - Injection

    private static func injectionScript(
        digestJSON: String,
        mode: String,
        currentTime: TimeInterval,
        identityLimit: Int
    ) -> WKUserScript? {
        // The digest is already JSON, so it is parsed rather than re-encoded —
        // string-splicing it into a literal would break on any quote it holds.
        guard let digestData = digestJSON.data(using: .utf8),
              let encoded = try? JSONSerialization.data(withJSONObject: digestJSON, options: .fragmentsAllowed),
              let quoted = String(data: encoded, encoding: .utf8),
              !digestData.isEmpty
        else {
            Log(.ui).error("MeetingTape digest could not be prepared for injection")
            return nil
        }

        let source = """
        window.__TALKIE_DIGEST__ = JSON.parse(\(quoted));
        window.__TALKIE_TAPE_CONFIG__ = {
          mode: "\(mode)",
          currentTime: \(currentTime),
          identityLimit: \(identityLimit)
        };
        """
        return WKUserScript(source: source,
                            injectionTime: .atDocumentStart,
                            forMainFrameOnly: true)
    }

    /// Where the web instrument lives in the built app.
    ///
    /// Two candidates because the resource lands at a different depth
    /// depending on how the target copies it — the same lookup
    /// `CaptureMarkupWebSession` does for its own bundle.
    private static func bundledTapeDirectory() -> URL? {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("Resources/MeetingTape", isDirectory: true),
            Bundle.main.resourceURL?.appendingPathComponent("MeetingTape", isDirectory: true),
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var onSeek: (TimeInterval) -> Void

        init(onSeek: @escaping (TimeInterval) -> Void) {
            self.onSeek = onSeek
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == "meetingTape",
                  let body = message.body as? [String: Any],
                  let seconds = body["seconds"] as? Double
            else { return }
            onSeek(seconds)
        }
    }
}
