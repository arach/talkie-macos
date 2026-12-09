//
//  AppsRuntime.swift
//  Talkie
//
//  Runtime for Talkie Apps.
//
//  Architecture:
//  - Background scripts run in JSContext (JavaScriptCore) - lightweight, no sandbox noise
//  - UI panels (when requested) use WKWebView - contained, lazy-loaded
//
//  JS API follows Chrome extension conventions (talkie.events, talkie.storage, etc.)
//

import JavaScriptCore
import WebKit
import SwiftUI
import TalkieKit

private let log = Log(.system)

// MARK: - Apps Runtime

@MainActor
@Observable
final class AppsRuntime: NSObject {
    // MARK: - Singleton

    static let shared = AppsRuntime()

    // MARK: - State

    /// Apps discovered and managed by AppManager
    internal var loadedApps: [String: LoadedApp] = [:]

    /// JSContext for each app's background script (lightweight, no WebContent)
    private var contexts: [String: JSContext] = [:]

    /// WKWebView for apps that need UI rendering (lazy, only created on demand)
    private var uiWebViews: [String: WKWebView] = [:]
    private var panels: [String: [AppHTMLPanel]] = [:]
    private var deliveredCaptures: [UUID] = []
    private var backgroundScriptsLoaded = false
    private var hasStarted = false

    private(set) var appManager: AppManager!

    private var isFrameworkEnabled: Bool {
        SettingsManager.shared.extensionsFrameworkEnabled
    }

    var isStarted: Bool {
        hasStarted
    }

    // MARK: - Directories

    var userAppsDirectory: URL {
        TalkieEnvironment.current.appSupportDirectory
            .appending(path: "Apps", directoryHint: .isDirectory)
    }

    var bundledAppsDirectory: URL? {
        // Apps are in Resources/Apps/ within the bundled Resources folder
        Bundle.main.resourceURL?.appendingPathComponent("Resources/Apps", isDirectory: true)
    }

    /// Data directory for a specific app (for JSON storage, etc.)
    func dataDirectory(for appId: String) -> URL {
        userAppsDirectory.appendingPathComponent("\(appId)/data", isDirectory: true)
    }

    /// Storage file path for an app's local storage
    func storageFile(for appId: String) -> URL {
        dataDirectory(for: appId).appendingPathComponent("storage.json")
    }

    // MARK: - Init

    private override init() {
        super.init()
        appManager = AppManager(runtime: self)
        ensureDirectories()
    }

    private func ensureDirectories() {
        try? FileManager.default.createDirectory(at: userAppsDirectory, withIntermediateDirectories: true)
        log.debug("Apps directory: \(userAppsDirectory.path)")
    }

    /// Ensure data directory exists for an app
    private func ensureDataDirectory(for appId: String) {
        let dataDir = dataDirectory(for: appId)
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    }

    // MARK: - JSON Storage Helpers

    /// Pending storage writes (for debouncing)
    private var pendingWrites: [String: [String: Any]] = [:]
    private var writeTimers: [String: Timer] = [:]
    private let writeDebounceInterval: TimeInterval = 0.5  // 500ms debounce

    /// Read all stored data for an app from its JSON file
    private func readStorage(for appId: String) -> [String: Any] {
        // Return pending writes if available (not yet flushed to disk)
        if let pending = pendingWrites[appId] {
            return pending
        }
        let file = storageFile(for: appId)
        guard FileManager.default.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return json
    }

    /// Queue a storage write with debouncing (coalesces rapid writes)
    private func queueStorageWrite(_ storage: [String: Any], for appId: String) {
        pendingWrites[appId] = storage

        // Cancel existing timer for this app
        writeTimers[appId]?.invalidate()

        // Schedule new write after debounce interval
        writeTimers[appId] = Timer.scheduledTimer(withTimeInterval: writeDebounceInterval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushStorage(for: appId)
            }
        }
    }

    /// Flush pending writes to disk
    private func flushStorage(for appId: String) {
        guard let storage = pendingWrites.removeValue(forKey: appId) else { return }
        writeTimers.removeValue(forKey: appId)

        let success = writeStorageToDisk(storage, for: appId)
        if !success {
            log.warning("Storage write failed for app \(appId), data may be lost")
        }
    }

    /// Write storage data for an app to its JSON file
    /// - Returns: true if write succeeded, false otherwise
    @discardableResult
    private func writeStorageToDisk(_ storage: [String: Any], for appId: String) -> Bool {
        ensureDataDirectory(for: appId)
        let file = storageFile(for: appId)

        guard let data = try? JSONSerialization.data(withJSONObject: storage, options: [.prettyPrinted, .sortedKeys]) else {
            log.error("Failed to serialize storage for app \(appId)")
            return false
        }

        do {
            try data.write(to: file, options: .atomic)
            log.debug("Storage written for app \(appId)")
            return true
        } catch {
            log.error("Failed to write storage for app \(appId): \(error)")
            return false
        }
    }

    /// Flush all pending storage writes (call on app termination)
    func flushAllPendingWrites() {
        for appId in pendingWrites.keys {
            flushStorage(for: appId)
        }
    }

    // MARK: - Lifecycle

    func start(preloadBackgroundScripts: Bool = false) {
        guard isFrameworkEnabled else {
            if hasStarted || backgroundScriptsLoaded || !contexts.isEmpty || !uiWebViews.isEmpty || !loadedApps.isEmpty {
                stop()
            }
            return
        }

        if !hasStarted {
            appManager.discoverApps()
            hasStarted = true
            log.info("AppsRuntime started: \(loadedApps.count) apps discovered")
        }

        if preloadBackgroundScripts {
            loadEnabledBackgroundScriptsIfNeeded()
        }
    }

    func ensureStarted(preloadBackgroundScripts: Bool = false) {
        start(preloadBackgroundScripts: preloadBackgroundScripts)
    }

    func stop() {
        // Flush any pending storage writes before stopping
        flushAllPendingWrites()
        for timer in writeTimers.values {
            timer.invalidate()
        }
        writeTimers.removeAll()
        pendingWrites.removeAll()

        contexts.removeAll()

        for (_, webView) in uiWebViews {
            webView.stopLoading()
        }
        uiWebViews.removeAll()
        panels.values.flatMap { $0 }.forEach { $0.panel.close() }
        panels.removeAll()

        for appId in Array(loadedApps.keys) {
            guard var app = loadedApps[appId] else { continue }
            app.isLoaded = false
            loadedApps[appId] = app
        }

        backgroundScriptsLoaded = false
        hasStarted = false
        loadedApps.removeAll()
        log.info("AppsRuntime stopped")
    }

    private func loadEnabledBackgroundScriptsIfNeeded() {
        guard hasStarted else { return }
        guard !backgroundScriptsLoaded else { return }
        for (id, app) in loadedApps where app.isEnabled {
            loadApp(id)
        }
        backgroundScriptsLoaded = true
    }

    // MARK: - App Loading

    func loadApp(_ appId: String) {
        guard isFrameworkEnabled else { return }
        ensureStarted()
        guard hasStarted else { return }

        guard var app = loadedApps[appId] else {
            log.error("App not found: \(appId)")
            return
        }

        guard let scriptURL = app.backgroundScriptURL else {
            log.error("App has no background script: \(appId)")
            return
        }

        guard let scriptContent = try? String(contentsOf: scriptURL, encoding: .utf8) else {
            log.error("Failed to read script: \(scriptURL.path)")
            app.loadError = "Failed to read script"
            loadedApps[appId] = app
            return
        }

        guard let context = JSContext() else {
            log.error("Failed to create JSContext for app: \(appId)")
            return
        }

        context.exceptionHandler = { _, exception in
            if let exception = exception {
                log.error("JS Exception in app \(appId): \(exception)")
            }
        }

        setupBridge(context: context, appId: appId, appDirectory: app.directory)
        contexts[appId] = context
        context.evaluateScript(scriptContent)

        app.isLoaded = true
        app.loadedAt = Date()
        app.loadError = nil
        loadedApps[appId] = app

        log.info("Loaded app: \(app.manifest.name)")
    }

    func unloadApp(_ appId: String) {
        guard hasStarted else { return }

        guard var app = loadedApps[appId] else { return }

        contexts.removeValue(forKey: appId)

        panels.removeValue(forKey: appId)?.forEach { $0.panel.close() }

        // Clean up any UI WebView
        if let webView = uiWebViews.removeValue(forKey: appId) {
            webView.stopLoading()
        }

        app.isLoaded = false
        loadedApps[appId] = app

        log.info("Unloaded app: \(app.manifest.name)")
    }

    func reloadApp(_ appId: String) {
        guard isFrameworkEnabled else { return }
        ensureStarted()
        guard hasStarted else { return }
        unloadApp(appId)
        loadApp(appId)
    }

    func reloadAllApps() {
        guard isFrameworkEnabled else { return }
        ensureStarted()
        guard hasStarted else { return }
        for id in Array(contexts.keys) {
            reloadApp(id)
        }
    }

    // MARK: - Bridge Setup (JSContext)

    private func setupBridge(context: JSContext, appId: String, appDirectory: URL) {
        // Console logging
        let consoleLog: @convention(block) (String) -> Void = { message in
            log.debug("[App:\(appId)] \(message)")
        }
        context.setObject(consoleLog, forKeyedSubscript: "_consoleLog" as NSString)
        context.evaluateScript("console = { log: _consoleLog, error: _consoleLog, warn: _consoleLog, info: _consoleLog };")

        // Core API structure + event system
        context.evaluateScript("""
        (function() {
            'use strict';
            const eventListeners = {};

            globalThis.__talkieEmit = function(event, data) {
                const listeners = eventListeners[event] || [];
                listeners.forEach(fn => {
                    try { fn(data); } catch (e) { console.error('Event handler error: ' + e); }
                });
            };

            const createEvent = (name) => ({
                addListener: (fn) => {
                    if (!eventListeners[name]) eventListeners[name] = [];
                    eventListeners[name].push(fn);
                },
                removeListener: (fn) => {
                    const arr = eventListeners[name] || [];
                    const idx = arr.indexOf(fn);
                    if (idx >= 0) arr.splice(idx, 1);
                },
                hasListener: (fn) => (eventListeners[name] || []).includes(fn)
            });

            globalThis.talkie = {
                events: {
                    onScreenshotCompleted: createEvent('screenshotCompleted'),
                    onScreenshotAction: createEvent('screenshotAction'),
                    onMemoCreated: createEvent('memoCreated'),
                    onDictationCompleted: createEvent('dictationCompleted'),
                    onPolishCompleted: createEvent('polishCompleted'),
                    onSessionStarted: createEvent('sessionStarted')
                },
                storage: { local: { get: null, set: null } },
                state: { get: null },
                notifications: { create: null },
                ui: { showPanel: null },
                data: { getActivityByDay: null },
                navigation: { goToDate: null }
            };

            console.log('Talkie API initialized');
        })();
        """)

        // Storage API (JSON file-based, per-app isolation)
        let storageGet: @convention(block) (JSValue, JSValue) -> Void = { [weak self] keysValue, callbackValue in
            guard let self = self else { return }
            let keys: [String] = keysValue.isString ? [keysValue.toString()] :
                                 keysValue.isArray ? (keysValue.toArray() as? [String] ?? []) : []
            let storage = self.readStorage(for: appId)
            var result: [String: Any] = [:]
            for key in keys {
                if let value = storage[key] {
                    result[key] = value
                }
            }
            if callbackValue.isObject && !callbackValue.isUndefined {
                callbackValue.call(withArguments: [result])
            }
        }
        context.setObject(storageGet, forKeyedSubscript: "_storageGet" as NSString)
        context.evaluateScript("talkie.storage.local.get = _storageGet;")

        let storageSet: @convention(block) (JSValue, JSValue) -> Void = { [weak self] itemsValue, callbackValue in
            guard let self = self else { return }
            if let items = itemsValue.toDictionary() as? [String: Any] {
                var storage = self.readStorage(for: appId)
                for (key, value) in items {
                    storage[key] = value
                }
                self.queueStorageWrite(storage, for: appId)
            }
            if callbackValue.isObject && !callbackValue.isUndefined {
                callbackValue.call(withArguments: [])
            }
        }
        context.setObject(storageSet, forKeyedSubscript: "_storageSet" as NSString)
        context.evaluateScript("talkie.storage.local.set = _storageSet;")

        // State API
        let stateGet: @convention(block) (JSValue, JSValue) -> Void = { keysValue, callbackValue in
            let keys: [String] = keysValue.isString ? [keysValue.toString()] :
                                 keysValue.isArray ? (keysValue.toArray() as? [String] ?? []) : []
            Task { @MainActor in
                let manager = ExtensionManager.shared
                var result: [String: Any] = [:]
                for key in keys {
                    switch key {
                    case "memoCount": result[key] = manager.memoCount
                    case "dictationCount": result[key] = manager.dictationCount
                    case "totalWords": result[key] = manager.totalWords
                    case "currentStreak": result[key] = manager.currentStreak
                    case "sessionCount": result[key] = manager.sessionCount
                    case "polishCount": result[key] = manager.polishCount
                    case "workflowCount": result[key] = manager.workflowCount
                    default: break
                    }
                }
                if callbackValue.isObject && !callbackValue.isUndefined {
                    callbackValue.call(withArguments: [result])
                }
            }
        }
        context.setObject(stateGet, forKeyedSubscript: "_stateGet" as NSString)
        context.evaluateScript("talkie.state.get = _stateGet;")

        // Notifications API (native toasts)
        let jsString: (JSValue, String) -> String? = { object, key in
            guard let value = object.objectForKeyedSubscript(key),
                  !value.isUndefined, !value.isNull else { return nil }
            return value.toString()
        }
        let notificationsCreate: @convention(block) (String, JSValue, JSValue) -> Void = { _, optionsValue, callbackValue in
            let title = jsString(optionsValue, "title") ?? ""
            let message = jsString(optionsValue, "message") ?? ""
            let iconUrl = jsString(optionsValue, "iconUrl")
            let tip = jsString(optionsValue, "tip")
            let actionTitle = jsString(optionsValue, "actionTitle")
            let action = jsString(optionsValue, "action")

            Task { @MainActor in
                ExtensionManager.shared.showToast(ExtensionToast(
                    title: title,
                    subtitle: message,
                    icon: iconUrl ?? "star.fill",
                    tip: tip,
                    actionTitle: actionTitle,
                    action: action
                ))
                if callbackValue.isObject && !callbackValue.isUndefined {
                    callbackValue.call(withArguments: [])
                }
            }
        }
        context.setObject(notificationsCreate, forKeyedSubscript: "_notificationsCreate" as NSString)
        context.evaluateScript("talkie.notifications.create = _notificationsCreate;")

        // Data API (activity data for widgets)
        let dataGetActivityByDay: @convention(block) (JSValue, JSValue) -> Void = { daysValue, callbackValue in
            let days = daysValue.isNumber ? Int(daysValue.toInt32()) : 91
            Task { @MainActor in
                guard DatabaseManager.shared.isInitialized else {
                    if callbackValue.isObject && !callbackValue.isUndefined {
                        callbackValue.call(withArguments: [[:] as [String: Any]])
                    }
                    return
                }
                let repo = TalkieObjectRepository()
                var result: [String: Any] = [:]
                if let dictationActivity = try? await repo.dictationActivityByDay(days: days) {
                    for (key, val) in dictationActivity {
                        result[key] = val
                    }
                }
                // Also add memo heatmap data
                let memoData = MemosViewModel.shared.heatmapData
                for (key, val) in memoData {
                    result[key] = (result[key] as? Int ?? 0) + val
                }
                if callbackValue.isObject && !callbackValue.isUndefined {
                    callbackValue.call(withArguments: [result])
                }
            }
        }
        context.setObject(dataGetActivityByDay, forKeyedSubscript: "_dataGetActivityByDay" as NSString)
        context.evaluateScript("talkie.data.getActivityByDay = _dataGetActivityByDay;")

        // Navigation API (navigate to date-filtered views)
        let navigationGoToDate: @convention(block) (JSValue) -> Void = { dateValue in
            let dateString = dateValue.toString() ?? ""
            Task { @MainActor in
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd"
                if let date = formatter.date(from: dateString) {
                    NavigationState.shared.navigateToDate(date)
                }
            }
        }
        context.setObject(navigationGoToDate, forKeyedSubscript: "_navigationGoToDate" as NSString)
        context.evaluateScript("talkie.navigation.goToDate = _navigationGoToDate;")

        // UI API (for showing HTML panels - lazy WebView creation)
        let showPanel: @convention(block) (JSValue, JSValue) -> Void = { [weak self] optionsValue, callbackValue in
            guard let self = self else { return }

            let htmlFile = optionsValue.objectForKeyedSubscript("html")?.toString() ?? "panel.html"
            let width = optionsValue.objectForKeyedSubscript("width")?.toInt32() ?? 400
            let height = optionsValue.objectForKeyedSubscript("height")?.toInt32() ?? 300

            let input = optionsValue.objectForKeyedSubscript("input")?.toDictionary() as? [String: Any] ?? [:]
            Task { @MainActor in
                self.showUIPanel(
                    appId: appId,
                    appDirectory: appDirectory,
                    htmlFile: htmlFile,
                    width: Int(width),
                    height: Int(height),
                    input: input
                )
                if callbackValue.isObject && !callbackValue.isUndefined {
                    callbackValue.call(withArguments: [])
                }
            }
        }
        context.setObject(showPanel, forKeyedSubscript: "_showPanel" as NSString)
        context.evaluateScript("talkie.ui.showPanel = _showPanel;")
    }

    // MARK: - UI Panel (WKWebView - lazy)

    func showSettings(for app: LoadedApp) {
        guard let html = app.manifest.settingsPanel else { return }
        showUIPanel(appId: app.id, appDirectory: app.directory, htmlFile: html, width: 640, height: 760, input: [:])
    }

    private func showUIPanel(appId: String, appDirectory: URL, htmlFile: String, width: Int, height: Int, input: [String: Any]) {
        guard isFrameworkEnabled, let app = loadedApps[appId], app.isEnabled else { return }
        log.info("Capture app opening panel", detail: "app=\(appId)")
        let root = appDirectory.resolvingSymlinksInPath().standardizedFileURL
        let htmlURL = root.appendingPathComponent(htmlFile).resolvingSymlinksInPath().standardizedFileURL
        guard htmlURL.path.hasPrefix(root.path + "/"),
              FileManager.default.fileExists(atPath: htmlURL.path) else { return }

        let controller = AppHTMLPanel(title: app.manifest.name, url: htmlURL, root: root,
                                      width: min(max(width, 360), 1000), height: min(max(height, 300), 900), input: input)
        controller.handle = { [weak self] method, arguments in
            guard let self, self.isFrameworkEnabled,
                  let current = self.loadedApps[appId], current.isEnabled else {
                throw NSError(domain: "TalkieApp", code: 1, userInfo: [NSLocalizedDescriptionKey: "App is disabled"])
            }
            func require(_ permission: Permission) throws {
                guard current.manifest.permissions?.contains(permission) == true else {
                    throw NSError(domain: "TalkieApp", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing permission: \(permission.rawValue)"])
                }
            }
            switch method {
            case "storage.get":
                try require(.storage)
                return self.readStorage(for: appId)
            case "storage.set":
                try require(.storage)
                self.flushStorage(for: appId)
                var stored = self.readStorage(for: appId)
                stored.merge(arguments) { _, new in new }
                guard self.writeStorageToDisk(stored, for: appId) else {
                    throw NSError(domain: "TalkieApp", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not save settings"])
                }
                return [:]
            case "workflows.run":
                try require(.workflows)
                guard let workflowID = arguments["workflowId"] as? String, let id = UUID(uuidString: workflowID),
                      let recordingID = input["recordingId"] as? String, let recording = UUID(uuidString: recordingID),
                      let filename = input["filename"] as? String else {
                    throw NSError(domain: "TalkieApp", code: 4, userInfo: [NSLocalizedDescriptionKey: "A captured screenshot and workflow are required"])
                }
                let response = try await WorkflowDomainAPI.run(id: id, request: .init(recordingId: recording, runId: nil,
                    parameters: arguments["parameters"] as? [String: String], selectedScreenshotFilename: filename))
                return ["outputs": response.outputs, "runId": response.runId.uuidString]
            case "clipboard.write":
                try require(.clipboard)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(arguments["text"] as? String ?? "", forType: .string)
                return [:]
            case "openExternal":
                try require(.openExternal)
                guard let value = arguments["url"] as? String, let url = URL(string: value),
                      url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
                    throw NSError(domain: "TalkieApp", code: 5, userInfo: [NSLocalizedDescriptionKey: "A valid HTTPS address is required"])
                }
                guard NSWorkspace.shared.open(url) else {
                    throw NSError(domain: "TalkieApp", code: 6, userInfo: [NSLocalizedDescriptionKey: "Could not open the browser"])
                }
                return [:]
            default:
                throw NSError(domain: "TalkieApp", code: 7, userInfo: [NSLocalizedDescriptionKey: "Unknown app request"])
            }
        }
        // Keep in-progress drafts when another capture arrives. Each panel owns immutable input.
        var appPanels = panels[appId, default: []].filter { $0.panel.isVisible }
        appPanels.append(controller)
        panels[appId] = appPanels
        controller.panel.center()
        if input["dictation"] != nil {
            // Do not take focus from the application receiving the dictated paste.
            controller.panel.orderFrontRegardless()
        } else {
            controller.panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Widget Apps

    /// Apps that declare a widget in their manifest (for Home page inline rendering)
    var widgetApps: [LoadedApp] {
        guard isFrameworkEnabled else { return [] }
        ensureStarted()
        guard hasStarted else { return [] }
        return loadedApps.values.filter { $0.manifest.widget != nil && $0.isEnabled }
    }

    /// Create a WKWebView configured for inline widget rendering
    func createWidgetWebView(for app: LoadedApp, messageHandler: WKScriptMessageHandler) -> WKWebView? {
        guard isFrameworkEnabled else { return nil }
        ensureStarted()
        guard hasStarted else { return nil }

        guard let widgetURL = app.widgetURL,
              FileManager.default.fileExists(atPath: widgetURL.path) else {
            log.warning("Widget HTML not found for app \(app.id)")
            return nil
        }

        let config = WKWebViewConfiguration()
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")

        // Add message handler for JS -> Swift communication
        let contentController = config.userContentController
        contentController.add(messageHandler, name: "talkie")

        // Inject theme CSS variables and bridge APIs
        let themeScript = WKUserScript(
            source: Self.themeInjectionScript(),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        contentController.addUserScript(themeScript)

        let bridgeScript = WKUserScript(
            source: Self.widgetBridgeScript(),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        contentController.addUserScript(bridgeScript)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")  // Transparent background
        webView.loadFileURL(widgetURL, allowingReadAccessTo: app.directory)

        return webView
    }

    /// CSS variables matching current theme colors, injected into widget WebViews
    static func themeInjectionScript() -> String {
        let theme = Theme.current
        return """
        (function() {
            const style = document.createElement('style');
            style.textContent = `
                :root {
                    --foreground: \(theme.foreground.cssHex);
                    --foreground-secondary: \(theme.foregroundSecondary.cssHex);
                    --foreground-muted: \(theme.foregroundMuted.cssHex);
                    --background: transparent;
                    --surface-1: \(theme.surface1.cssHex);
                    --surface-2: \(theme.surface2.cssHex);
                    --border: \(theme.border.cssHex);
                    --accent: \(theme.accent.cssHex);
                    --activity-color: \(theme.activityHeatmapColor.cssHex);
                }
                body {
                    background: transparent !important;
                    margin: 0;
                    padding: 0;
                    font-family: -apple-system, BlinkMacSystemFont, sans-serif;
                    color: var(--foreground);
                    -webkit-user-select: none;
                    cursor: default;
                }
            `;
            document.documentElement.appendChild(style);
        })();
        """
    }

    /// Bridge API available in widget HTML (talkie.data, talkie.navigation via postMessage)
    static func widgetBridgeScript() -> String {
        return """
        (function() {
            'use strict';
            const callbacks = {};
            let callbackId = 0;

            window.talkie = {
                data: {
                    getActivityByDay: function(days, callback) {
                        const id = ++callbackId;
                        callbacks[id] = callback;
                        window.webkit.messageHandlers.talkie.postMessage({
                            type: 'data.getActivityByDay',
                            days: days || 91,
                            callbackId: id
                        });
                    }
                },
                navigation: {
                    goToDate: function(dateString) {
                        window.webkit.messageHandlers.talkie.postMessage({
                            type: 'navigation.goToDate',
                            date: dateString
                        });
                    }
                },
                _resolveCallback: function(id, data) {
                    if (callbacks[id]) {
                        callbacks[id](data);
                        delete callbacks[id];
                    }
                }
            };
        })();
        """
    }

    // MARK: - Event Emission

    func emit(event: String, data: [String: Any]) {
        guard isFrameworkEnabled else { return }
        // Defer extension runtime bootstrap and JSContext creation until first event.
        ensureStarted(preloadBackgroundScripts: true)
        guard hasStarted else { return }

        guard let jsonData = try? JSONSerialization.data(withJSONObject: data),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            log.error("Failed to serialize event data")
            return
        }

        let js = "__talkieEmit('\(event)', \(jsonString));"
        for (appId, context) in contexts {
            if ["screenshotCompleted", "screenshotAction"].contains(event), loadedApps[appId]?.manifest.permissions?.contains(.screenshots) != true { continue }
            context.evaluateScript(js)
        }
    }

    // Read canonical saved metadata rather than trusting an interprocess notification payload.
    func notifyScreenshotCompleted(recordingID: UUID, requestedFilename: String? = nil) async {
        let explicitAction = requestedFilename != nil
        log.info("Capture app delivery", detail: "recording=\(recordingID) explicit=\(explicitAction) enabled=\(isFrameworkEnabled)")
        guard isFrameworkEnabled, explicitAction || !deliveredCaptures.contains(recordingID),
              let recording = try? await TalkieObjectRepository().fetchRecording(id: recordingID),
              let screenshot = recording.screenshots.first(where: { requestedFilename == nil || $0.filename == requestedFilename }) else { return }
        if !explicitAction {
            guard !deliveredCaptures.contains(recordingID) else { return }
            deliveredCaptures.append(recordingID)
            if deliveredCaptures.count > 128 { deliveredCaptures.removeFirst() }
        }
        var input: [String: Any] = [
            "recordingId": recordingID.uuidString, "filename": screenshot.filename,
            "captureMode": screenshot.captureMode, "appName": screenshot.appName ?? "",
            "appBundleID": screenshot.appBundleID ?? "", "windowTitle": screenshot.windowTitle ?? ""
        ]
        // The explanation belongs to this capture's recording, never the most recent unrelated dictation.
        if recording.type == .dictation, let transcript = recording.text, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            input["dictation"] = transcript
        }
        let root = ScreenshotStorage.screenshotsDirectory.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(screenshot.filename).resolvingSymlinksInPath()
        if url.path.hasPrefix(root.path + "/"), let source = NSImage(contentsOf: url) {
            let size = source.size
            let ratio = min(1, 640 / max(size.width, size.height, 1))
            let thumbnail = NSImage(size: NSSize(width: size.width * ratio, height: size.height * ratio))
            thumbnail.lockFocus()
            source.draw(in: NSRect(origin: .zero, size: thumbnail.size))
            thumbnail.unlockFocus()
            if let tiff = thumbnail.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
               let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) {
                input["preview"] = "data:image/jpeg;base64," + data.base64EncodedString()
            }
        }
        log.info("Capture app canonical input resolved", detail: "recording=\(recordingID)")
        emit(event: explicitAction ? "screenshotAction" : "screenshotCompleted", data: input)
    }

    // MARK: - Event Hooks

    func notifyMemoCreated(wordCount: Int, memoCount: Int, totalWords: Int) {
        log.debug("Emitting memoCreated to \(contexts.count) app(s)")
        emit(event: "memoCreated", data: [
            "wordCount": wordCount,
            "memoCount": memoCount,
            "totalWords": totalWords
        ])
    }

    func notifyDictationCompleted(wordCount: Int, dictationCount: Int) {
        log.debug("Emitting dictationCompleted to \(contexts.count) app(s)")
        emit(event: "dictationCompleted", data: [
            "wordCount": wordCount,
            "dictationCount": dictationCount
        ])
    }

    func notifyPolishCompleted(instruction: String, polishCount: Int) {
        log.debug("Emitting polishCompleted to \(contexts.count) app(s)")
        emit(event: "polishCompleted", data: [
            "instruction": instruction,
            "polishCount": polishCount
        ])
    }

    func notifySessionStarted(sessionNumber: Int) {
        log.debug("Emitting sessionStarted to \(contexts.count) app(s)")
        emit(event: "sessionStarted", data: [
            "sessionNumber": sessionNumber
        ])
    }
}

// MARK: - Color CSS Hex Extension

extension Color {
    /// Convert SwiftUI Color to CSS hex string (e.g., "#ffffff")
    var cssHex: String {
        let nsColor = NSColor(self).usingColorSpace(.sRGB) ?? NSColor(self)
        let r = Int((nsColor.redComponent * 255).rounded())
        let g = Int((nsColor.greenComponent * 255).rounded())
        let b = Int((nsColor.blueComponent * 255).rounded())
        let a = nsColor.alphaComponent
        if a < 1.0 {
            return String(format: "rgba(%d,%d,%d,%.2f)", r, g, b, a)
        }
        return String(format: "#%02x%02x%02x", r, g, b)
    }
}

// A panel owns its WebKit bridge; the runtime owns the panel for its app's lifetime.
@MainActor
private final class AppHTMLPanel: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate {
    let panel: NSPanel
    private let webView: WKWebView
    private let root: URL
    var handle: ((String, [String: Any]) async throws -> [String: Any])?

    init(title: String, url: URL, root: URL, width: Int, height: Int, input: [String: Any]) {
        self.root = root
        let config = WKWebViewConfiguration()
        let inputData = (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8)
        let inputJSON = String(decoding: inputData, as: UTF8.self)
        config.userContentController.addUserScript(WKUserScript(source: """
        (() => {
            let sequence = 0;
            const pending = new Map();
            window.talkie = {
                input: \(inputJSON),
                request(method, args = {}) {
                    return new Promise((resolve, reject) => {
                        const id = ++sequence;
                        pending.set(id, {resolve, reject});
                        window.webkit.messageHandlers.appPanel.postMessage({id, method, args});
                    });
                },
                resolve(id, result, error) {
                    const callback = pending.get(id);
                    if (!callback) return;
                    pending.delete(id);
                    error ? callback.reject(new Error(error)) : callback.resolve(result);
                }
            };
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
        panel = NSPanel(contentRect: webView.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        config.userContentController.add(self, name: "appPanel")
        webView.navigationDelegate = self
        panel.delegate = self
        panel.title = title
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = webView
        webView.loadFileURL(url, allowingReadAccessTo: root)
    }

    func windowWillClose(_ notification: Notification) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "appPanel")
        webView.stopLoading()
        handle = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, url.isFileURL,
              url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else {
            log.warning("App panel navigation rejected", detail: "url=\(navigationAction.request.url?.absoluteString ?? "nil") root=\(root.path)")
            decisionHandler(.cancel)
            return
        }
        log.info("App panel navigation allowed")
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        log.info("App panel page loaded")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        log.error("App panel load failed", detail: error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        log.error("App panel navigation failed", detail: error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        log.error("App panel web process terminated")
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              let url = message.frameInfo.request.url, url.isFileURL,
              url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
              let body = message.body as? [String: Any], let id = body["id"] as? Int,
              let method = body["method"] as? String else { return }
        Task { @MainActor [weak self] in
            guard let self, let handle else { return }
            var result: [String: Any] = [:]
            var failure: Any = NSNull()
            do { result = try await handle(method, body["args"] as? [String: Any] ?? [:]) }
            catch { failure = error.localizedDescription }
            guard let data = try? JSONSerialization.data(withJSONObject: [id, result, failure]),
                  let json = String(data: data, encoding: .utf8) else { return }
            try? await webView.evaluateJavaScript("window.talkie.resolve(...\(json))")
        }
    }
}
