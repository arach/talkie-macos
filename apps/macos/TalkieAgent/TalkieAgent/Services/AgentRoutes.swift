import AppKit
import Foundation
import Network
import TalkieKit

/// Route handlers for `/v1/agent/*` endpoints
enum AgentRoutes {

    private static let log = Log(.system)

    static func handle(_ request: ParsedRequest, subpath: String, connection: NWConnection) async {
        switch (request.method, subpath) {
        case ("GET", "/health"):
            await handleHealth(connection, context: request.context)

        case ("GET", "/windows"):
            await handleListWindows(connection, context: request.context)

        case ("GET", "/windows/claude"):
            await handleClaudeWindows(connection, context: request.context)

        case ("GET", "/screenshot/display"):
            await handleDisplayScreenshot(connection, request: request)

        case ("GET", "/screenshot/terminals"):
            await handleTerminalScreenshots(connection, context: request.context)

        case ("GET", let p) where p.hasPrefix("/screenshot/window/"):
            let windowIdStr = String(p.dropFirst("/screenshot/window/".count))
            if let windowId = UInt32(windowIdStr) {
                await handleWindowScreenshot(connection, windowID: windowId, request: request)
            } else {
                BridgeResponse.sendError(connection, code: .badRequest, message: "Invalid window ID", context: request.context)
            }

        case ("POST", "/companion/trigger"):
            await handleCompanionTrigger(connection, body: request.body, context: request.context)

        case ("POST", "/companion/paste-image"):
            await handleCompanionPasteImage(connection, body: request.body, context: request.context)

        case ("POST", "/companion/paste-text"):
            await handleCompanionPasteText(connection, body: request.body, context: request.context)

        case ("POST", "/companion/type"):
            await handleCompanionType(connection, body: request.body, context: request.context)

        case ("POST", "/companion/trackpad"):
            await handleCompanionTrackpad(connection, body: request.body, context: request.context)

        case ("GET", "/companion/runtime-state"):
            await handleCompanionRuntimeState(connection, context: request.context)

        case ("POST", "/meeting/start"):
            await handleMeetingStart(connection, body: request.body, context: request.context)

        case ("POST", "/meeting/stop"):
            await handleMeetingStop(connection, context: request.context)

        case ("POST", "/meeting/discard"):
            await handleMeetingDiscard(connection, context: request.context)

        case ("POST", "/meeting/keep"):
            await handleMeetingKeep(connection, context: request.context)

        case ("POST", "/meeting/pause"):
            await handleMeetingPause(connection, context: request.context)

        case ("POST", "/meeting/resume"):
            await handleMeetingResume(connection, context: request.context)

        case ("GET", "/meeting/status"):
            await handleMeetingStatus(connection, context: request.context)

        case ("GET", "/meeting/signals"):
            await handleMeetingSignals(connection, context: request.context)

        case ("GET", "/mic"):
            await handleMicStatus(connection, context: request.context)

        case ("POST", "/mic"):
            await handleMicSet(connection, body: request.body, context: request.context)

        default:
            BridgeResponse.sendError(connection, code: .notFound, message: "Unknown agent route: \(subpath)", context: request.context)
        }
    }

    // MARK: - Meeting capture (TLK-039)

    private static func handleMeetingStart(_ connection: NWConnection, body: Data?, context: RequestContext) async {
        guard #available(macOS 14.4, *) else {
            BridgeResponse.sendError(connection, code: .internalError, message: "Meeting capture requires macOS 14.4", context: context)
            return
        }
        let scopeSelection: MeetingStartRequestParser.Selection
        do {
            scopeSelection = try MeetingStartRequestParser.parse(body)
        } catch {
            log.warning("[\(context.requestId)] Rejected meeting start: \(error.localizedDescription)")
            BridgeResponse.sendError(
                connection,
                code: .badRequest,
                message: error.localizedDescription,
                context: context
            )
            return
        }

        let scopeOverride: SystemAudioTapService.Scope?
        switch scopeSelection {
        case .defaultMeetingApps:
            scopeOverride = nil
        case .global:
            scopeOverride = .global
        case .processes(let bundleIDs):
            scopeOverride = .processes(bundleIDs: bundleIDs)
        }
        log.info("[\(context.requestId)] Accepted meeting start scope=\(scopeSelection.logName)")

        do {
            let sessionID = try await MeetingSessionController.shared.start(scopeOverride: scopeOverride)
            // TLK-039 M4: tell the signal monitor which app this session belongs
            // to. Auto-stop refuses to act on a session it cannot attribute, so
            // a global scope deliberately passes nil here.
            switch scopeOverride ?? .processes(bundleIDs: MeetingSessionController.meetingBundleIDs) {
            case .processes(let bundleIDs):
                MeetingSignalMonitor.shared.noteSessionStarted(scopeBundleIDs: bundleIDs)
            case .global:
                MeetingSignalMonitor.shared.noteSessionStarted(scopeBundleIDs: nil)
            }
            await MeetingHUDController.shared.reveal()
            BridgeResponse.sendJSONDict(connection, data: ["sessionId": sessionID.uuidString, "state": "recording"], context: context)
        } catch {
            BridgeResponse.sendError(connection, code: .internalError, message: "\(error.localizedDescription)", context: context)
        }
    }

    private static func handleMeetingStop(_ connection: NWConnection, context: RequestContext) async {
        guard #available(macOS 14.4, *) else {
            BridgeResponse.sendError(connection, code: .internalError, message: "Meeting capture requires macOS 14.4", context: context)
            return
        }
        do {
            // Everything that reaches this route is somebody pressing stop, so
            // the reason stays `.user`; only the auto-stop path in
            // `MeetingSignalMonitor` passes `.autoStopped` (review B5).
            let result = try await MeetingSessionController.shared.stop(reason: .user)
            MeetingSignalMonitor.shared.noteSessionEnded()
            BridgeResponse.sendJSON(connection, data: result, context: context)
        } catch {
            BridgeResponse.sendError(connection, code: .internalError, message: "\(error.localizedDescription)", context: context)
        }
    }

    /// TLK-039 S7: pause the running meeting without ending it.
    ///
    /// Capture stays wired up and packets keep being measured, but nothing
    /// reaches a writer until `/meeting/resume`, and the manifest carries the
    /// pause range so the gap is a declared one. Idempotent — pausing twice is
    /// success, not a conflict — and answers 409 when there is no session.
    private static func handleMeetingPause(_ connection: NWConnection, context: RequestContext) async {
        guard #available(macOS 14.4, *) else {
            BridgeResponse.sendError(connection, code: .internalError, message: "Meeting capture requires macOS 14.4", context: context)
            return
        }
        do {
            try await MeetingSessionController.shared.pause()
            BridgeResponse.sendJSONDict(connection, data: ["state": "recording", "paused": true], context: context)
        } catch {
            BridgeResponse.sendError(connection, code: .conflict, message: "\(error.localizedDescription)", context: context)
        }
    }

    private static func handleMeetingResume(_ connection: NWConnection, context: RequestContext) async {
        guard #available(macOS 14.4, *) else {
            BridgeResponse.sendError(connection, code: .internalError, message: "Meeting capture requires macOS 14.4", context: context)
            return
        }
        do {
            try await MeetingSessionController.shared.resume()
            BridgeResponse.sendJSONDict(connection, data: ["state": "recording", "paused": false], context: context)
        } catch {
            BridgeResponse.sendError(connection, code: .conflict, message: "\(error.localizedDescription)", context: context)
        }
    }

    private static func handleMeetingDiscard(_ connection: NWConnection, context: RequestContext) async {
        guard #available(macOS 14.4, *) else {
            BridgeResponse.sendError(connection, code: .internalError, message: "Meeting capture requires macOS 14.4", context: context)
            return
        }
        do {
            try await MeetingSessionController.shared.discard()
            MeetingSignalMonitor.shared.noteSessionEnded()
            BridgeResponse.sendJSONDict(connection, data: ["state": "discarded"], context: context)
        } catch {
            BridgeResponse.sendError(connection, code: .internalError, message: "\(error.localizedDescription)", context: context)
        }
    }

    /// TLK-039 review B1: "Keep recording" on the meeting-ended prompt.
    ///
    /// Snoozes auto-stop for the end signal the user was answering. The snooze
    /// holds until the meeting resumes and ends again (a new end key), or until
    /// the session starts or ends — see `MeetingAutoStopEvaluator`. Answering
    /// with no session running is a 409, not a silent success: the user asked
    /// to keep a recording that is not there.
    private static func handleMeetingKeep(_ connection: NWConnection, context: RequestContext) async {
        guard #available(macOS 14.4, *) else {
            BridgeResponse.sendError(connection, code: .internalError, message: "Meeting capture requires macOS 14.4", context: context)
            return
        }
        switch MeetingSignalMonitor.shared.keepRecording() {
        case .snoozed(let endKey):
            BridgeResponse.sendJSONDict(
                connection,
                data: ["state": "recording", "autoStopSnoozed": true, "endKey": endKey],
                context: context)
        case .nothingArmed:
            BridgeResponse.sendJSONDict(
                connection,
                data: ["state": "recording", "autoStopSnoozed": false],
                context: context)
        case .notRecording:
            BridgeResponse.sendError(connection, code: .conflict,
                                     message: "No meeting recording is running", context: context)
        }
    }

    private static func handleMeetingStatus(_ connection: NWConnection, context: RequestContext) async {
        guard #available(macOS 14.4, *) else {
            BridgeResponse.sendError(connection, code: .internalError, message: "Meeting capture requires macOS 14.4", context: context)
            return
        }
        BridgeResponse.sendJSON(connection, data: MeetingSessionController.shared.status(), context: context)
    }

    /// TLK-039 M4: current meeting-detection state.
    ///
    /// Read-only and side-effect free. A candidate in the response is an
    /// invitation to prompt, never a recording — Talkie polls this, asks the
    /// user, and only then calls `POST /meeting/start`. On hosts below
    /// macOS 14.4 the route answers `available: false` rather than erroring, so
    /// the app's poller can degrade quietly instead of logging failures.
    private static func handleMeetingSignals(_ connection: NWConnection, context: RequestContext) async {
        guard #available(macOS 14.4, *) else {
            BridgeResponse.sendJSON(connection, data: MeetingSignalReport.unavailable(), context: context)
            return
        }
        BridgeResponse.sendJSON(connection, data: MeetingSignalMonitor.shared.report(), context: context)
    }

    // MARK: - Microphone selection

    /// GET /mic — persisted choice, what a recording would use now, and every
    /// input device on the host. Same shape as the POST response.
    private static func handleMicStatus(_ connection: NWConnection, context: RequestContext) async {
        let payload = await MainActor.run { MicSelectionCommand.snapshot() }
        BridgeResponse.sendJSONDict(connection, data: payload, context: context)
    }

    /// POST /mic { device?: String, default?: Bool }
    ///
    /// `device` is a uid or a name (exact, then unique substring). `default`
    /// returns to following the system input. Runs through AudioDeviceManager
    /// so the settings picker and LiveSettings update with it.
    private static func handleMicSet(_ connection: NWConnection, body: Data?, context: RequestContext) async {
        struct SetRequest: Decodable {
            var device: String?
            var `default`: Bool?
        }
        var request = SetRequest()
        if let body, !body.isEmpty {
            do {
                request = try JSONDecoder().decode(SetRequest.self, from: body)
            } catch {
                BridgeResponse.sendError(connection, code: .badRequest, message: "Invalid JSON body: \(error.localizedDescription)", context: context)
                return
            }
        }

        do {
            let device = request.device
            let useDefault = request.default ?? false
            let payload = try await MainActor.run { try MicSelectionCommand.apply(device: device, useDefault: useDefault) }
            BridgeResponse.sendJSONDict(connection, data: payload, context: context)
        } catch let error as MicSelectionError {
            let code: BridgeErrorCode
            switch error {
            case .missingArgument: code = .badRequest
            case .deviceNotFound: code = .notFound
            case .ambiguous: code = .conflict
            }
            BridgeResponse.sendError(connection, code: code, message: error.localizedDescription, context: context)
        } catch {
            BridgeResponse.sendError(connection, code: .internalError, message: error.localizedDescription, context: context)
        }
    }

    // MARK: - Handlers

    private static func handleHealth(_ connection: NWConnection, context: RequestContext) async {
        struct HealthResponse: Encodable {
            let status: String
            let service: String
            let port: Int
            let timestamp: String
            let version: Int
            /// Dictation phase (LiveState raw value). run.sh waits for idle
            /// before restarting so a rebuild never kills a dictation.
            let dictation: String
        }

        let response = HealthResponse(
            status: "ok",
            service: "TalkieAgent",
            port: TalkieNetworkPorts.agentHTTP,
            timestamp: ISO8601DateFormatter().string(from: Date()),
            version: 1,
            dictation: await MainActor.run { TalkieAgentXPCService.shared.currentState }
        )
        BridgeResponse.sendJSON(connection, data: response, context: context)
    }

    private static func handleListWindows(_ connection: NWConnection, context: RequestContext) async {
        let windows = await ScreenshotService.shared.listWindows()
        let dicts: [[String: Any]] = windows.map { windowToDict($0) }
        BridgeResponse.sendJSONDict(connection, data: ["windows": dicts], context: context)
    }

    private static func handleClaudeWindows(_ connection: NWConnection, context: RequestContext) async {
        let windows = await ScreenshotService.shared.findClaudeWindows()
        let dicts: [[String: Any]] = windows.map { windowToDict($0) }
        BridgeResponse.sendJSONDict(connection, data: ["windows": dicts], context: context)
    }

    /// `GET /screenshot/window/:id`
    ///
    /// Query:
    /// - `stage=clean` renders the window on a clean stage (wallpaper + menu
    ///   bar + window only) instead of capturing the window alone.
    /// - `pad=<points>` crops the clean stage to the window plus a margin.
    ///   Omit to keep the whole display.
    /// - `menubar=0` drops the menu bar from the clean stage.
    /// - `format=png` returns PNG instead of JPEG.
    private static func handleWindowScreenshot(_ connection: NWConnection, windowID: CGWindowID, request: ParsedRequest) async {
        let context = request.context
        let params = request.queryParams
        let cleanStage = params["stage"] == "clean"
        let wantsPNG = params["format"]?.lowercased() == "png"

        let image: NSImage?
        if cleanStage {
            let padding = params["pad"].flatMap(Double.init).map { CGFloat(max($0, 0)) }
            let includesMenuBar = params["menubar"].map { !["0", "false", "no"].contains($0.lowercased()) } ?? true
            image = await ScreenshotService.shared.captureWindowOnCleanStage(
                windowID: windowID,
                padding: padding,
                includesMenuBar: includesMenuBar
            )
        } else {
            image = await ScreenshotService.shared.captureWindow(windowID: windowID)
        }

        guard let image else {
            BridgeResponse.sendError(connection, code: .internalError, message: "Failed to capture window", context: context)
            return
        }

        let encoded: Data?
        if wantsPNG {
            encoded = await ScreenshotService.shared.encodeAsPNG(image)
        } else {
            encoded = await ScreenshotService.shared.encodeAsJPEG(image, quality: 0.85)
        }
        guard let encoded else {
            BridgeResponse.sendError(connection, code: .internalError, message: "Failed to encode window capture", context: context)
            return
        }

        BridgeResponse.sendImage(connection, data: encoded, contentType: wantsPNG ? "image/png" : "image/jpeg", context: context)
    }

    private static func handleDisplayScreenshot(_ connection: NWConnection, request: ParsedRequest) async {
        let maxDimension = request.queryParams["maxDimension"].flatMap(Int.init)
        let quality = request.queryParams["quality"]
            .flatMap(Double.init)
            .map { min(max($0, 0.1), 0.95) }
            ?? 0.6

        guard let image = await ScreenshotService.shared.captureMainDisplay(maxDimension: maxDimension),
              let jpegData = await ScreenshotService.shared.encodeAsJPEG(image, quality: CGFloat(quality)) else {
            BridgeResponse.sendError(connection, code: .internalError, message: "Failed to capture display", context: request.context)
            return
        }

        BridgeResponse.sendImage(connection, data: jpegData, contentType: "image/jpeg", context: request.context)
    }

    private static func handleTerminalScreenshots(_ connection: NWConnection, context: RequestContext) async {
        let terminals = await ScreenshotService.shared.captureTerminalWindows()

        if terminals.isEmpty {
            BridgeResponse.sendJSONDict(connection, data: ["screenshots": [] as [Any], "count": 0], context: context)
            return
        }

        var screenshots: [[String: Any]] = []
        for terminal in terminals {
            if let jpegData = await ScreenshotService.shared.encodeAsJPEG(terminal.image, quality: 0.75) {
                screenshots.append([
                    "windowID": terminal.windowID,
                    "bundleId": terminal.bundleId,
                    "title": terminal.title,
                    "imageBase64": jpegData.base64EncodedString()
                ])
            }
        }

        BridgeResponse.sendJSONDict(connection, data: [
            "screenshots": screenshots,
            "count": screenshots.count
        ], context: context)
    }

    // MARK: - Companion

    private struct CompanionTriggerRequest: Decodable {
        let shortcutId: String
    }

    private struct CompanionTriggerResponse: Encodable {
        let ok: Bool
        let handledShortcutId: String?
        let message: String?
        let error: String?
    }

    /// Text captured somewhere other than this Mac, headed for whatever has
    /// focus here. The companion deck's phone-mic mode is the caller: the phone
    /// records and transcribes, and only the finished words make the trip.
    private struct CompanionPasteTextRequest: Decodable {
        let text: String
        /// Target app. `nil` means the frontmost one, which is what a deck
        /// wants — you are looking at the screen and dictating into whatever
        /// is already in front of you.
        let bundleID: String?
        /// Press return after inserting. A dictated Codex instruction wants
        /// this; a dictated sentence into an editor does not.
        let submit: Bool?
    }

    /// Keys typed on the companion's keyboard, one burst at a time. Unlike
    /// paste-text this is not a finished thought headed through the
    /// clipboard — it is live keying, so whitespace is significant and nothing
    /// is trimmed. Exactly one of `text` or `key` is expected.
    private struct CompanionTypeRequest: Decodable {
        /// Characters to type as-is into whatever has focus.
        let text: String?
        /// A named key (`return`, `delete`, `tab`, `escape`, arrows) or a
        /// single letter, for presses a phone keyboard can't express as text.
        let key: String?
        /// `command`, `control`, `option`, `shift` held while `key` is pressed.
        let modifiers: [String]?
    }

    private struct CompanionPasteImageRequest: Decodable {
        let imageBase64: String
        let mimeType: String?
        let autoPaste: Bool?
    }

    private struct CompanionTrackpadRequest: Decodable {
        let event: String
        let dx: Double?
        let dy: Double?
    }

    private struct CompanionTrackpadResponse: Encodable {
        let ok: Bool
        let x: Double
        let y: Double
    }

    private struct CompanionDeckKeyPress {
        let keyCode: UInt16
        let modifiers: CGEventFlags
        let message: String
    }

    private struct CompanionTerminalImagePasteTarget {
        let bundleIdentifier: String
        let displayName: String
    }

    private struct CompanionTerminalImagePastePayload {
        let fileURL: URL
        let pasteText: String
        let pngData: Data
    }

    private struct CompanionShortcutRuntimeState: Encodable {
        let shortcutId: String
        let phase: String
        let canStop: Bool
        let detail: String?
        let elapsedSeconds: Double?
        let signalLevel: Double?
    }

    private struct CompanionShortcutRecentResult: Encodable {
        let shortcutId: String
        let resultText: String
        let completedAt: String
    }

    private struct CompanionAppSwitcherApp: Encodable {}

    private struct CompanionRuntimeStateResponse: Encodable {
        let shortcutStates: [CompanionShortcutRuntimeState]
        let recentResults: [CompanionShortcutRecentResult]
        let appSwitcherApps: [CompanionAppSwitcherApp]
    }

    private static func handleCompanionTrigger(_ connection: NWConnection, body: Data?, context: RequestContext) async {
        guard let body, !body.isEmpty else {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Missing request body", context: context)
            return
        }

        let request: CompanionTriggerRequest
        do {
            request = try JSONDecoder().decode(CompanionTriggerRequest.self, from: body)
        } catch {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Invalid JSON body", context: context)
            return
        }

        let shortcutId = request.shortcutId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shortcutId.isEmpty else {
            BridgeResponse.sendError(connection, code: .badRequest, message: "shortcutId is required", context: context)
            return
        }

        if let application = companionApplicationShortcut(for: shortcutId) {
            let ok = launchCompanionApplication(bundleIdentifier: application.bundleIdentifier)
            BridgeResponse.sendJSON(
                connection,
                data: CompanionTriggerResponse(
                    ok: ok,
                    handledShortcutId: ok ? shortcutId : nil,
                    message: ok ? "Opened \(application.name)" : nil,
                    error: ok ? nil : "\(application.name) is not installed on this Mac."
                ),
                status: ok ? 200 : 404,
                context: context
            )
            return
        }

        if shortcutId == "deck-launcher",
           NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.raycast.macos") != nil {
            let ok = launchCompanionApplication(bundleIdentifier: "com.raycast.macos")
            BridgeResponse.sendJSON(
                connection,
                data: CompanionTriggerResponse(
                    ok: ok,
                    handledShortcutId: ok ? shortcutId : nil,
                    message: ok ? "Raycast opened" : nil,
                    error: ok ? nil : "Could not open Raycast."
                ),
                status: ok ? 200 : 500,
                context: context
            )
            return
        }

        if let keyPress = companionDeckKeyPress(for: shortcutId) {
            let ok = performCompanionShortcutKeyPress(
                keyCode: keyPress.keyCode,
                modifiers: keyPress.modifiers
            )
            BridgeResponse.sendJSON(
                connection,
                data: CompanionTriggerResponse(
                    ok: ok,
                    handledShortcutId: ok ? shortcutId : nil,
                    message: ok ? keyPress.message : nil,
                    error: ok ? nil : "Could not send \(keyPress.message.lowercased())."
                ),
                status: ok ? 200 : 500,
                context: context
            )
            return
        }

        switch shortcutId {
        case "talkie-dictate":
            await dispatchDictationToggle(shortcutId: shortcutId, connection: connection, context: context)

        case "mac-windows":
            log.info("Companion mac-windows legacy trigger acknowledged without opening capture UI")
            BridgeResponse.sendJSON(
                connection,
                data: CompanionTriggerResponse(
                    ok: true,
                    handledShortcutId: shortcutId,
                    message: "Screen preview opens on the companion device",
                    error: nil
                ),
                context: context
            )

        case "talkie-capture-region":
            guard let appDelegate = await MainActor.run(body: {
                AppDelegate.current
            }) else {
                BridgeResponse.sendError(
                    connection,
                    code: .serviceUnavailable,
                    message: "TalkieAgent capture owner is not ready",
                    context: context
                )
                return
            }
            BridgeResponse.sendJSON(
                connection,
                data: CompanionTriggerResponse(
                    ok: true,
                    handledShortcutId: shortcutId,
                    message: "Region capture started",
                    error: nil
                ),
                context: context
            )
            Task { @MainActor in
                await appDelegate.handleCompanionRegionCaptureShortcut()
            }

        case "talkie-keyboard":
            guard let appDelegate = await MainActor.run(body: {
                AppDelegate.current
            }) else {
                BridgeResponse.sendError(
                    connection,
                    code: .serviceUnavailable,
                    message: "TalkieAgent capture owner is not ready",
                    context: context
                )
                return
            }
            BridgeResponse.sendJSON(
                connection,
                data: CompanionTriggerResponse(
                    ok: true,
                    handledShortcutId: shortcutId,
                    message: "Screen recording flow started",
                    error: nil
                ),
                context: context
            )
            Task { @MainActor in
                await appDelegate.handleCompanionScreenRecordingShortcut()
            }

        case "talkie-recent":
            let scheme = TalkieEnvironment.current.talkieURLScheme
            guard let url = URL(string: "\(scheme)://agent/recent") else {
                BridgeResponse.sendError(
                    connection,
                    code: .internalError,
                    message: "Could not create the Talkie Recent URL",
                    context: context
                )
                return
            }
            _ = await MainActor.run {
                TalkieAppOpener.open(url)
            }
            BridgeResponse.sendJSON(
                connection,
                data: CompanionTriggerResponse(
                    ok: true,
                    handledShortcutId: shortcutId,
                    message: "Recent activity opened",
                    error: nil
                ),
                context: context
            )

        default:
            BridgeResponse.sendError(
                connection,
                code: .notFound,
                message: "Shortcut not handled by agent: \(shortcutId)",
                context: context
            )
        }
    }

    private static func companionDeckKeyPress(for shortcutId: String) -> CompanionDeckKeyPress? {
        switch shortcutId {
        case "deck-enter":
            return CompanionDeckKeyPress(keyCode: 36, modifiers: [], message: "Return pressed")
        case "deck-delete":
            return CompanionDeckKeyPress(keyCode: 51, modifiers: [], message: "Delete pressed")
        case "deck-escape":
            return CompanionDeckKeyPress(keyCode: 53, modifiers: [], message: "Escape pressed")
        case "deck-up":
            return CompanionDeckKeyPress(keyCode: 126, modifiers: [], message: "Up arrow pressed")
        case "deck-down":
            return CompanionDeckKeyPress(keyCode: 125, modifiers: [], message: "Down arrow pressed")
        case "deck-left":
            return CompanionDeckKeyPress(keyCode: 123, modifiers: [], message: "Left arrow pressed")
        case "deck-right":
            return CompanionDeckKeyPress(keyCode: 124, modifiers: [], message: "Right arrow pressed")
        case "deck-select-all":
            return CompanionDeckKeyPress(keyCode: 0, modifiers: .maskCommand, message: "Select all sent")
        case "deck-copy":
            return CompanionDeckKeyPress(keyCode: 8, modifiers: .maskCommand, message: "Copy sent")
        case "deck-paste":
            return CompanionDeckKeyPress(keyCode: 9, modifiers: .maskCommand, message: "Paste sent")
        case "deck-space-left":
            return CompanionDeckKeyPress(keyCode: 123, modifiers: .maskControl, message: "Moved one space left")
        case "deck-space-right":
            return CompanionDeckKeyPress(keyCode: 124, modifiers: .maskControl, message: "Moved one space right")
        case "deck-launcher":
            return CompanionDeckKeyPress(keyCode: 49, modifiers: .maskCommand, message: "Spotlight opened")
        case "deck-quit-app":
            return CompanionDeckKeyPress(keyCode: 12, modifiers: .maskCommand, message: "Quit command sent")
        case "deck-mission-control":
            return CompanionDeckKeyPress(keyCode: 126, modifiers: .maskControl, message: "Mission Control opened")
        case "deck-show-desktop":
            return CompanionDeckKeyPress(keyCode: 99, modifiers: .maskCommand, message: "Desktop revealed")
        case "deck-lock-screen":
            return CompanionDeckKeyPress(keyCode: 12, modifiers: [.maskCommand, .maskControl], message: "Screen locked")
        case "deck-screenshot":
            return CompanionDeckKeyPress(keyCode: 23, modifiers: [.maskCommand, .maskShift], message: "Screen capture opened")
        default:
            return nil
        }
    }

    private static func companionApplicationShortcut(
        for shortcutId: String
    ) -> (name: String, bundleIdentifier: String)? {
        switch shortcutId {
        case "app-launch-finder": return ("Finder", "com.apple.finder")
        case "app-launch-raycast": return ("Raycast", "com.raycast.macos")
        case "app-launch-codex": return ("Codex", "com.openai.codex")
        case "app-launch-iterm": return ("iTerm", "com.googlecode.iterm2")
        case "app-launch-cursor": return ("Cursor", "com.todesktop.230313mzl4w4u92")
        case "app-launch-xcode": return ("Xcode", "com.apple.dt.Xcode")
        case "app-launch-safari": return ("Safari", "com.apple.Safari")
        case "app-launch-terminal": return ("Terminal", "com.apple.Terminal")
        case "app-launch-mail": return ("Mail", "com.apple.mail")
        case "app-launch-messages": return ("Messages", "com.apple.MobileSMS")
        case "app-launch-calendar": return ("Calendar", "com.apple.iCal")
        case "app-launch-notes": return ("Notes", "com.apple.Notes")
        case "app-launch-music": return ("Music", "com.apple.Music")
        case "app-launch-photos": return ("Photos", "com.apple.Photos")
        case "app-launch-settings": return ("System Settings", "com.apple.systempreferences")
        case "app-launch-activity-monitor": return ("Activity Monitor", "com.apple.ActivityMonitor")
        default: return nil
        }
    }

    private static func launchCompanionApplication(bundleIdentifier: String) -> Bool {
        if let runningApplication = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == bundleIdentifier
        }) {
            _ = runningApplication.unhide()
            return runningApplication.activate(options: [.activateAllWindows])
        }

        guard let applicationURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: bundleIdentifier
        ) else {
            return false
        }

        return NSWorkspace.shared.open(applicationURL)
    }

    private static func handleCompanionPasteText(_ connection: NWConnection, body: Data?, context: RequestContext) async {
        guard let body, !body.isEmpty else {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Missing request body", context: context)
            return
        }

        let request: CompanionPasteTextRequest
        do {
            request = try JSONDecoder().decode(CompanionPasteTextRequest.self, from: body)
        } catch {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Invalid JSON body", context: context)
            return
        }

        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            BridgeResponse.sendError(connection, code: .badRequest, message: "text is required", context: context)
            return
        }

        // `TextInserter` is the same path the Mac's own dictation ends on, so
        // phone-captured text lands exactly where Mac-captured text would —
        // including the per-app special cases (iTerm2, Terminal) it already
        // carries. The only difference is which microphone heard it.
        let inserted = (request.submit ?? false)
            ? await TextInserter.shared.insertAndSubmit(text, intoAppWithBundleID: request.bundleID)
            : await TextInserter.shared.insert(text, intoAppWithBundleID: request.bundleID)

        BridgeResponse.sendJSON(
            connection,
            data: CompanionTriggerResponse(
                ok: inserted,
                handledShortcutId: "companion-paste-text",
                message: inserted ? "Inserted \(text.count) characters" : nil,
                error: inserted ? nil : "Could not insert text into the frontmost app"
            ),
            status: inserted ? 200 : 500,
            context: context
        )
    }

    private static func handleCompanionType(_ connection: NWConnection, body: Data?, context: RequestContext) async {
        guard let body, !body.isEmpty else {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Missing request body", context: context)
            return
        }

        let request: CompanionTypeRequest
        do {
            request = try JSONDecoder().decode(CompanionTypeRequest.self, from: body)
        } catch {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Invalid JSON body", context: context)
            return
        }

        let ok: Bool
        let message: String
        if let key = request.key {
            guard let keyCode = companionTypeKeyCode(for: key) else {
                BridgeResponse.sendError(connection, code: .badRequest, message: "Unknown key: \(key)", context: context)
                return
            }
            let modifiers = companionTypeModifiers(request.modifiers ?? [])
            ok = performCompanionShortcutKeyPress(keyCode: keyCode, modifiers: modifiers)
            message = "\(key) pressed"
        } else if let text = request.text, !text.isEmpty {
            ok = typeCompanionText(text)
            message = "Typed \(text.count) characters"
        } else {
            BridgeResponse.sendError(connection, code: .badRequest, message: "text or key is required", context: context)
            return
        }

        BridgeResponse.sendJSON(
            connection,
            data: CompanionTriggerResponse(
                ok: ok,
                handledShortcutId: "companion-type",
                message: ok ? message : nil,
                error: ok ? nil : "Could not type on this Mac"
            ),
            status: ok ? 200 : 500,
            context: context
        )
    }

    private static func companionTypeKeyCode(for key: String) -> UInt16? {
        switch key.lowercased() {
        case "return", "enter": return 36
        case "tab": return 48
        case "space": return 49
        case "delete", "backspace": return 51
        case "escape", "esc": return 53
        case "forward-delete": return 117
        case "left": return 123
        case "right": return 124
        case "down": return 125
        case "up": return 126
        case "home": return 115
        case "end": return 119
        case "page-up": return 116
        case "page-down": return 121
        default:
            // ANSI virtual key codes for a–z, so chords like ⌃C reach the
            // terminal as a real key press rather than a typed letter.
            let letters: [Character: UInt16] = [
                "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
                "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
                "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37,
                "j": 38, "k": 40, "n": 45, "m": 46,
            ]
            guard key.count == 1, let letter = key.lowercased().first else { return nil }
            return letters[letter]
        }
    }

    private static func companionTypeModifiers(_ names: [String]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for name in names {
            switch name.lowercased() {
            case "command", "cmd": flags.insert(.maskCommand)
            case "control", "ctrl": flags.insert(.maskControl)
            case "option", "alt": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            default: break
            }
        }
        return flags
    }

    /// Types text as unicode key events rather than through the clipboard, so
    /// live keying never clobbers what the user copied. Newlines and tabs go
    /// out as real Return/Tab presses — terminals and editors treat those
    /// differently from the characters.
    private static func typeCompanionText(_ text: String) -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            log.error("Companion type failed to create source")
            return false
        }

        // CGEvent carries at most 20 UTF-16 units per event; stay under it and
        // only break between whole characters so surrogate pairs stay intact.
        var pending: [UniChar] = []

        func flush() -> Bool {
            guard !pending.isEmpty else { return true }
            defer { pending.removeAll(keepingCapacity: true) }
            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                return false
            }
            keyDown.flags = []
            keyUp.flags = []
            keyDown.keyboardSetUnicodeString(stringLength: pending.count, unicodeString: pending)
            keyUp.keyboardSetUnicodeString(stringLength: pending.count, unicodeString: pending)
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
            return true
        }

        for character in text {
            switch character {
            case "\n", "\r", "\r\n":
                guard flush(), performCompanionShortcutKeyPress(keyCode: 36) else { return false }
            case "\t":
                guard flush(), performCompanionShortcutKeyPress(keyCode: 48) else { return false }
            default:
                let units = Array(String(character).utf16)
                if pending.count + units.count > 16 {
                    guard flush() else { return false }
                }
                pending.append(contentsOf: units)
            }
        }
        return flush()
    }

    private static func handleCompanionPasteImage(_ connection: NWConnection, body: Data?, context: RequestContext) async {
        guard let body, !body.isEmpty else {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Missing request body", context: context)
            return
        }

        let request: CompanionPasteImageRequest
        do {
            request = try JSONDecoder().decode(CompanionPasteImageRequest.self, from: body)
        } catch {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Invalid JSON body", context: context)
            return
        }

        guard let imageData = Data(base64Encoded: request.imageBase64),
              let image = NSImage(data: imageData) else {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Invalid image payload", context: context)
            return
        }

        let autoPaste = request.autoPaste ?? true

        if let terminalTarget = await MainActor.run(body: { currentCompanionTerminalImagePasteTarget() }),
           let terminalPayload = makeCompanionTerminalImagePastePayload(from: image) {
            let clipboardWritten = await MainActor.run {
                writeCompanionTerminalImagePasteboard(terminalPayload)
            }

            guard clipboardWritten else {
                BridgeResponse.sendJSON(
                    connection,
                    data: CompanionTriggerResponse(
                        ok: false,
                        handledShortcutId: "companion-paste-image",
                        message: nil,
                        error: "Failed to write image path to clipboard"
                    ),
                    status: 500,
                    context: context
                )
                return
            }

            if autoPaste {
                try? await Task.sleep(for: .milliseconds(80))

                let inserted = insertCompanionTerminalImageReference(
                    terminalPayload.pasteText,
                    into: terminalTarget
                ) || performCompanionShortcutKeyPress(keyCode: 9, modifiers: .maskCommand)

                guard inserted else {
                    BridgeResponse.sendJSON(
                        connection,
                        data: CompanionTriggerResponse(
                            ok: false,
                            handledShortcutId: "companion-paste-image",
                            message: nil,
                            error: "Image saved and copied, but paste into \(terminalTarget.displayName) failed"
                        ),
                        status: 500,
                        context: context
                    )
                    return
                }
            }

            BridgeResponse.sendJSON(
                connection,
                data: CompanionTriggerResponse(
                    ok: true,
                    handledShortcutId: "companion-paste-image",
                    message: autoPaste
                        ? "Image path pasted into \(terminalTarget.displayName)"
                        : "Image path copied to clipboard",
                    error: nil
                ),
                context: context
            )
            return
        }

        let clipboardWritten = await MainActor.run { () -> Bool in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            return pasteboard.writeObjects([image])
        }

        guard clipboardWritten else {
            BridgeResponse.sendJSON(
                connection,
                data: CompanionTriggerResponse(
                    ok: false,
                    handledShortcutId: "companion-paste-image",
                    message: nil,
                    error: "Failed to write image to clipboard"
                ),
                status: 500,
                context: context
            )
            return
        }

        if autoPaste {
            try? await Task.sleep(for: .milliseconds(80))

            guard performCompanionShortcutKeyPress(keyCode: 9, modifiers: .maskCommand) else {
                BridgeResponse.sendJSON(
                    connection,
                    data: CompanionTriggerResponse(
                        ok: false,
                        handledShortcutId: "companion-paste-image",
                        message: nil,
                        error: "Image copied, but paste failed"
                    ),
                    status: 500,
                    context: context
                )
                return
            }
        }

        BridgeResponse.sendJSON(
            connection,
            data: CompanionTriggerResponse(
                ok: true,
                handledShortcutId: "companion-paste-image",
                message: autoPaste ? "Image pasted" : "Image copied to clipboard",
                error: nil
            ),
            context: context
        )
    }

    private static func handleCompanionTrackpad(_ connection: NWConnection, body: Data?, context: RequestContext) async {
        guard let body, !body.isEmpty else {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Missing request body", context: context)
            return
        }

        let request: CompanionTrackpadRequest
        do {
            request = try JSONDecoder().decode(CompanionTrackpadRequest.self, from: body)
        } catch {
            BridgeResponse.sendError(connection, code: .badRequest, message: "Invalid JSON body", context: context)
            return
        }

        let dx = companionTrackpadDelta(request.dx)
        let dy = companionTrackpadDelta(request.dy)
        let ok: Bool

        switch request.event {
        case "position":
            ok = true
        case "move":
            ok = performCompanionMouseMove(dx: dx, dy: dy)
        case "click":
            ok = performCompanionMouseClick(button: .left)
        case "rightClick":
            ok = performCompanionMouseClick(button: .right)
        case "scroll":
            ok = performCompanionMouseScroll(dx: dx, dy: dy)
        case "mouseDown":
            ok = performCompanionMouseButtonState(button: .left, isDown: true)
        case "mouseUp":
            ok = performCompanionMouseButtonState(button: .left, isDown: false)
        case "drag":
            ok = performCompanionMouseDrag(dx: dx, dy: dy)
        default:
            BridgeResponse.sendError(
                connection,
                code: .badRequest,
                message: "Unknown trackpad event: \(request.event)",
                context: context
            )
            return
        }

        let position = companionMousePosition()
        BridgeResponse.sendJSON(
            connection,
            data: CompanionTrackpadResponse(ok: ok, x: Double(position.x), y: Double(position.y)),
            context: context
        )
    }

    private static func companionTrackpadDelta(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 0 }
        return min(max(value, -2_000), 2_000)
    }

    private static func currentCompanionTerminalImagePasteTarget() -> CompanionTerminalImagePasteTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bundleIdentifier = app.bundleIdentifier?.lowercased() else {
            return nil
        }

        let terminalBundleIdentifiers: Set<String> = [
            "com.googlecode.iterm2",
            "com.apple.terminal",
            "com.github.wez.wezterm",
            "com.mitchellh.ghostty",
            "dev.warp.warp-stable",
            "net.kovidgoyal.kitty",
            "org.alacritty",
            "io.alacritty",
        ]

        guard terminalBundleIdentifiers.contains(bundleIdentifier) else {
            return nil
        }

        return CompanionTerminalImagePasteTarget(
            bundleIdentifier: bundleIdentifier,
            displayName: app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "terminal"
        )
    }

    private static func makeCompanionTerminalImagePastePayload(from image: NSImage) -> CompanionTerminalImagePastePayload? {
        guard let pngData = pngData(from: image) else {
            return nil
        }

        let imageSize = companionImagePixelSize(image)
        guard let fileURL = ScreenshotStorage.saveStandalone(
            pngData,
            capturedAt: Date(),
            captureMode: "devices/companion",
            width: imageSize.width,
            height: imageSize.height,
            appName: "iPhone",
            displayName: "Shared Image",
            relativeDirectory: "devices/companion"
        ) else {
            return nil
        }

        return CompanionTerminalImagePastePayload(
            fileURL: fileURL,
            pasteText: fileURL.path,
            pngData: pngData
        )
    }

    private static func writeCompanionTerminalImagePasteboard(
        _ payload: CompanionTerminalImagePastePayload
    ) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let wroteText = pasteboard.setString(payload.pasteText, forType: .string)
        pasteboard.setString(payload.fileURL.absoluteString, forType: .fileURL)
        pasteboard.setData(payload.pngData, forType: .png)
        return wroteText
    }

    private static func insertCompanionTerminalImageReference(
        _ text: String,
        into target: CompanionTerminalImagePasteTarget
    ) -> Bool {
        guard target.bundleIdentifier == "com.googlecode.iterm2" else {
            return false
        }

        guard text.count <= 120_000 else {
            log.info("Companion iTerm image path using clipboard paste", detail: "chars=\(text.count)")
            return false
        }

        let escaped = appleScriptStringLiteral(text)
        let script = """
        tell application id "com.googlecode.iterm2"
            tell current session of current window
                write text "\(escaped)" newline NO
            end tell
        end tell
        """

        return runAppleScript(script, failurePrefix: "Companion iTerm image path paste failed")
    }

    private static func pngData(from image: NSImage) -> Data? {
        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData) else {
            return nil
        }

        return bitmap.representation(using: .png, properties: [:])
    }

    private static func companionImagePixelSize(_ image: NSImage) -> (width: Int, height: Int) {
        let bestRepresentation = image.representations.max { lhs, rhs in
            (lhs.pixelsWide * lhs.pixelsHigh) < (rhs.pixelsWide * rhs.pixelsHigh)
        }

        if let bestRepresentation,
           bestRepresentation.pixelsWide > 0,
           bestRepresentation.pixelsHigh > 0 {
            return (bestRepresentation.pixelsWide, bestRepresentation.pixelsHigh)
        }

        return (
            max(1, Int(image.size.width.rounded(.up))),
            max(1, Int(image.size.height.rounded(.up)))
        )
    }

    private static func appleScriptStringLiteral(_ value: String) -> String {
        value
            .replacing("\\", with: "\\\\")
            .replacing("\"", with: "\\\"")
            .replacing("\r", with: " ")
            .replacing("\n", with: " ")
    }

    private static func runAppleScript(
        _ script: String,
        failurePrefix: String = "Companion AppleScript failed"
    ) -> Bool {
        guard let appleScript = NSAppleScript(source: script) else {
            log.warning("\(failurePrefix): could not create script")
            return false
        }

        var errorInfo: NSDictionary?
        appleScript.executeAndReturnError(&errorInfo)

        if let errorInfo {
            log.warning("\(failurePrefix): \(errorInfo)")
            return false
        }

        return true
    }

    private static func performCompanionShortcutKeyPress(
        keyCode: UInt16,
        modifiers: CGEventFlags = []
    ) -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            log.error("Companion shortcut key press failed to create source", detail: "keyCode=\(keyCode)")
            return false
        }

        let modifierEvents = modifierKeyEvents(for: modifiers, source: source)

        for event in modifierEvents.down {
            event.post(tap: .cghidEventTap)
        }

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            log.error("Companion shortcut key press failed to create events", detail: "keyCode=\(keyCode)")
            for event in modifierEvents.up {
                event.post(tap: .cghidEventTap)
            }
            return false
        }

        keyDown.flags = modifiers
        keyUp.flags = modifiers
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)

        for event in modifierEvents.up {
            event.post(tap: .cghidEventTap)
        }

        log.info("Companion shortcut key press sent", detail: "keyCode=\(keyCode) modifiers=\(modifiers.rawValue)")
        return true
    }

    private static func companionMousePosition() -> CGPoint {
        CGEvent(source: nil)?.location ?? NSEvent.mouseLocation
    }

    private static func performCompanionMouseMove(dx: Double, dy: Double) -> Bool {
        let current = companionMousePosition()
        let next = CGPoint(x: current.x + dx, y: current.y - dy)

        guard let source = CGEventSource(stateID: .combinedSessionState),
              let event = CGEvent(
                mouseEventSource: source,
                mouseType: .mouseMoved,
                mouseCursorPosition: next,
                mouseButton: .left
              ) else {
            return false
        }

        event.post(tap: .cghidEventTap)
        return true
    }

    private static func performCompanionMouseClick(button: CGMouseButton) -> Bool {
        let position = companionMousePosition()
        let downType: CGEventType = button == .left ? .leftMouseDown : .rightMouseDown
        let upType: CGEventType = button == .left ? .leftMouseUp : .rightMouseUp

        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(
                mouseEventSource: source,
                mouseType: downType,
                mouseCursorPosition: position,
                mouseButton: button
              ),
              let up = CGEvent(
                mouseEventSource: source,
                mouseType: upType,
                mouseCursorPosition: position,
                mouseButton: button
              ) else {
            return false
        }

        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func performCompanionMouseButtonState(button: CGMouseButton, isDown: Bool) -> Bool {
        let position = companionMousePosition()
        let eventType: CGEventType

        switch (button, isDown) {
        case (.left, true):
            eventType = .leftMouseDown
        case (.left, false):
            eventType = .leftMouseUp
        case (.right, true):
            eventType = .rightMouseDown
        case (.right, false):
            eventType = .rightMouseUp
        default:
            eventType = .leftMouseDown
        }

        guard let source = CGEventSource(stateID: .combinedSessionState),
              let event = CGEvent(
                mouseEventSource: source,
                mouseType: eventType,
                mouseCursorPosition: position,
                mouseButton: button
              ) else {
            return false
        }

        event.post(tap: .cghidEventTap)
        return true
    }

    private static func performCompanionMouseDrag(dx: Double, dy: Double) -> Bool {
        let current = companionMousePosition()
        let next = CGPoint(x: current.x + dx, y: current.y - dy)

        guard let source = CGEventSource(stateID: .combinedSessionState),
              let event = CGEvent(
                mouseEventSource: source,
                mouseType: .leftMouseDragged,
                mouseCursorPosition: next,
                mouseButton: .left
              ) else {
            return false
        }

        event.post(tap: .cghidEventTap)
        return true
    }

    private static func performCompanionMouseScroll(dx: Double, dy: Double) -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let event = CGEvent(
                scrollWheelEvent2Source: source,
                units: .pixel,
                wheelCount: 2,
                wheel1: companionScrollDelta(dy),
                wheel2: companionScrollDelta(dx),
                wheel3: 0
              ) else {
            return false
        }

        event.post(tap: .cghidEventTap)
        return true
    }

    private static func companionScrollDelta(_ value: Double) -> Int32 {
        let bounded = min(max(value.rounded(), Double(Int32.min)), Double(Int32.max))
        return Int32(bounded)
    }

    private static func modifierKeyEvents(
        for modifiers: CGEventFlags,
        source: CGEventSource
    ) -> (down: [CGEvent], up: [CGEvent]) {
        let modifierKeyCodes: [(flag: CGEventFlags, keyCode: UInt16)] = [
            (.maskCommand, 55),
            (.maskShift, 56),
            (.maskAlternate, 58),
            (.maskControl, 59),
        ]

        let active = modifierKeyCodes.filter { modifiers.contains($0.flag) }
        let down = active.compactMap { item in
            let event = CGEvent(keyboardEventSource: source, virtualKey: item.keyCode, keyDown: true)
            event?.flags = modifiers
            return event
        }
        let up = active.reversed().compactMap { item in
            let event = CGEvent(keyboardEventSource: source, virtualKey: item.keyCode, keyDown: false)
            event?.flags = modifiers
            return event
        }

        return (down, up)
    }

    private static func dispatchDictationToggle(shortcutId: String, connection: NWConnection, context: RequestContext) async {
        let agentController = await MainActor.run { TalkieAgentXPCService.shared.agentController }
        guard let agentController else {
            BridgeResponse.sendError(
                connection,
                code: .serviceUnavailable,
                message: "Agent not ready",
                context: context
            )
            return
        }

        let state = await MainActor.run { agentController.state }

        let response: CompanionTriggerResponse
        switch state {
        case .idle:
            await AgentCompanionRuntimeStore.shared.markStarted(shortcutId: shortcutId)
            Task { @MainActor in await agentController.toggleListening(interstitial: false) }
            response = CompanionTriggerResponse(ok: true, handledShortcutId: shortcutId, message: "Dictation started", error: nil)

        case .listening:
            Task { @MainActor in await agentController.toggleListening(interstitial: false) }
            response = CompanionTriggerResponse(ok: true, handledShortcutId: shortcutId, message: "Dictation stopped", error: nil)

        case .transcribing, .routing, .refining:
            response = CompanionTriggerResponse(ok: true, handledShortcutId: shortcutId, message: "Dictation is finishing", error: nil)
        }

        BridgeResponse.sendJSON(connection, data: response, context: context)
    }

    private static func handleCompanionRuntimeState(_ connection: NWConnection, context: RequestContext) async {
        let snapshot = await AgentCompanionRuntimeStore.shared.snapshot()
        let agentController = await MainActor.run { TalkieAgentXPCService.shared.agentController }

        guard let agentController else {
            BridgeResponse.sendJSON(
                connection,
                data: CompanionRuntimeStateResponse(shortcutStates: [], recentResults: [], appSwitcherApps: []),
                context: context
            )
            return
        }

        let state = await MainActor.run { agentController.state }
        var shortcutStates: [CompanionShortcutRuntimeState] = []

        if let shortcutId = snapshot.activeShortcutId {
            switch state {
            case .listening:
                shortcutStates.append(
                    CompanionShortcutRuntimeState(
                        shortcutId: shortcutId,
                        phase: "recording",
                        canStop: true,
                        detail: "Listening on your Mac",
                        elapsedSeconds: elapsedSince(snapshot.lastStartedAt),
                        signalLevel: await MainActor.run { Double(AudioLevelMonitor.shared.level) }
                    )
                )

            case .transcribing, .routing, .refining:
                shortcutStates.append(
                    CompanionShortcutRuntimeState(
                        shortcutId: shortcutId,
                        phase: "processing",
                        canStop: false,
                        detail: "Finishing dictation on your Mac",
                        elapsedSeconds: elapsedSince(snapshot.lastStartedAt),
                        signalLevel: nil
                    )
                )

            case .idle:
                await AgentCompanionRuntimeStore.shared.markInactive()
            }
        }

        let activeShortcutIDs = Set(shortcutStates.map(\.shortcutId))
        let recentResults = await currentCompanionRecentResults(
            snapshot: snapshot,
            state: state,
            activeShortcutIDs: activeShortcutIDs
        )

        if !shortcutStates.isEmpty || !recentResults.isEmpty {
            log.debug(
                "Agent companion runtime state",
                detail: "state=\(state.rawValue) active=\(shortcutStates.count) recent=\(recentResults.count)"
            )
        }

        BridgeResponse.sendJSON(
            connection,
            data: CompanionRuntimeStateResponse(
                shortcutStates: shortcutStates,
                recentResults: recentResults,
                appSwitcherApps: []
            ),
            context: context
        )
    }

    private static func currentCompanionRecentResults(
        snapshot: AgentCompanionRuntimeSnapshot,
        state: LiveState,
        activeShortcutIDs: Set<String>
    ) async -> [CompanionShortcutRecentResult] {
        guard state == .idle,
              let shortcutId = snapshot.lastShortcutId,
              let startedAt = snapshot.lastStartedAt,
              !activeShortcutIDs.contains(shortcutId) else {
            return []
        }

        let recentDictations = UnifiedDatabase.recentDictations(limit: 5)
        guard let latestDictation = recentDictations.first(where: {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else {
            return []
        }

        let completionDate = latestDictation.createdAt
        let elapsedSinceCompletion = Date().timeIntervalSince(completionDate)
        guard elapsedSinceCompletion >= 0,
              elapsedSinceCompletion <= 120,
              completionDate >= startedAt.addingTimeInterval(-5) else {
            return []
        }

        let resultText = latestDictation.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resultText.isEmpty else { return [] }

        return [
            CompanionShortcutRecentResult(
                shortcutId: shortcutId,
                resultText: resultText,
                completedAt: ISO8601DateFormatter().string(from: completionDate)
            )
        ]
    }

    private static func elapsedSince(_ date: Date?) -> Double? {
        guard let date else { return nil }
        return max(0, Date().timeIntervalSince(date))
    }

    // MARK: - Helpers

    private static func windowToDict(_ window: WindowInfo) -> [String: Any] {
        var dict: [String: Any] = [
            "windowID": window.windowID,
            "pid": window.pid,
            "appName": window.appName,
            "layer": window.layer,
            "isOnScreen": window.isOnScreen
        ]
        if let bundleId = window.bundleId { dict["bundleId"] = bundleId }
        if let title = window.title { dict["title"] = title }
        if let bounds = window.bounds {
            dict["bounds"] = [
                "x": bounds.origin.x,
                "y": bounds.origin.y,
                "width": bounds.width,
                "height": bounds.height
            ]
        }
        return dict
    }
}

private struct AgentCompanionRuntimeSnapshot: Sendable {
    let activeShortcutId: String?
    let lastShortcutId: String?
    let lastStartedAt: Date?
}

private actor AgentCompanionRuntimeStore {
    static let shared = AgentCompanionRuntimeStore()

    private var activeShortcutId: String?
    private var lastShortcutId: String?
    private var lastStartedAt: Date?

    func markStarted(shortcutId: String) {
        activeShortcutId = shortcutId
        lastShortcutId = shortcutId
        lastStartedAt = Date()
    }

    func markInactive() {
        activeShortcutId = nil
    }

    func snapshot() -> AgentCompanionRuntimeSnapshot {
        AgentCompanionRuntimeSnapshot(
            activeShortcutId: activeShortcutId,
            lastShortcutId: lastShortcutId,
            lastStartedAt: lastStartedAt
        )
    }
}
