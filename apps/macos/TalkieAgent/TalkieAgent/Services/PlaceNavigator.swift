//
//  PlaceNavigator.swift
//  TalkieAgent
//
//  Takes the user back to a place: reopens its URL or file in the app it
//  was used in, or brings the app forward and raises the window whose
//  title matches where they last dictated.
//

import AppKit
import ApplicationServices
import TalkieKit

private let logger = Log(.ui)

@MainActor
enum PlaceNavigator {
    static func open(_ place: Place) {
        Task { await go(to: place) }
    }

    /// Exact window first: the window id seen when the user last dictated
    /// there, focused through Lattices (which also crosses Spaces). Then the
    /// place's own route: reopen its URL, or raise a window by title.
    private static func go(to place: Place) async {
        if place.kind != .page, place.kind != .document,
           let windowID = place.windowID, isAlive(windowID, bundleID: place.bundleID) {
            if await LatticesClient.focusWindow(windowID) { return }
        }
        route(place)
    }

    /// Window ids are reused after a window closes; trust one only while its
    /// owner is still the place's app.
    private static func isAlive(_ windowID: UInt32, bundleID: String) -> Bool {
        guard let pid = PlaceShots.ownerPID(of: windowID) else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID
    }

    private static func route(_ place: Place) {
        switch place.kind {
        case .page, .document:
            if let target = place.target.flatMap(URL.init(string:)) {
                openURL(target, bundleID: place.bundleID)
                return
            }
            bringForward(place)
        case .folder:
            // Prefer the terminal window already sitting in that folder;
            // opening the folder would spawn a new one.
            if raiseWindow(of: place) { return }
            if let target = place.target.flatMap(URL.init(string:)) {
                openURL(target, bundleID: place.bundleID)
                return
            }
            bringForward(place)
        case .window, .app:
            bringForward(place)
        }
    }

    private static func openURL(_ url: URL, bundleID: String) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSWorkspace.shared.open(url)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration) { _, error in
            if let error {
                logger.error("Places: failed to open \(url.absoluteString) in \(bundleID): \(error.localizedDescription)")
            }
        }
    }

    /// Activate the app (launching it if needed), then raise the matching window.
    private static func bringForward(_ place: Place) {
        if raiseWindow(of: place) { return }
        if place.kind == .window, runningApp(place.bundleID) != nil {
            // The window may sit on another Space, out of AX's reach.
            Task {
                if await LatticesClient.focusWindow(app: place.appName, title: place.title) { return }
                activateOrLaunch(place)
            }
            return
        }
        activateOrLaunch(place)
    }

    private static func activateOrLaunch(_ place: Place) {
        if let app = runningApp(place.bundleID) {
            app.activate()
            return
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: place.bundleID) else {
            logger.warning("Places: \(place.bundleID) is not installed")
            return
        }
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Raise the running app's window whose title matches the place. Titles
    /// drift (spinners, unsaved markers), so an exact match on the last raw
    /// title wins, then any window containing the cleaned title.
    @discardableResult
    private static func raiseWindow(of place: Place) -> Bool {
        guard let app = runningApp(place.bundleID) else { return false }
        let windows = axWindows(of: app)
        let exact = place.windowTitle
        let loose = place.kind == .folder ? place.windowTitle : place.title
        let match = windows.first { title(of: $0) == exact }
            ?? loose.flatMap { needle in windows.first { title(of: $0)?.localizedCaseInsensitiveContains(needle) == true } }
        guard let window = match else { return false }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        app.activate()
        return true
    }

    private static func runningApp(_ bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    private static func axWindows(of app: NSRunningApplication) -> [AXUIElement] {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func title(of window: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
