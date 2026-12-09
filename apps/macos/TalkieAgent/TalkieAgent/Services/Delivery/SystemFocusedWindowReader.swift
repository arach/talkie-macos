//
//  SystemFocusedWindowReader.swift
//  TalkieAgent
//
//  Reads the focused window of an app as a CGWindowID: the AX focused window
//  first, the app's frontmost on-screen window as the fallback. Each AX read
//  is bounded so a hung app cannot stall the caller.
//

import AppKit
import ApplicationServices
import TalkieKit

private let log = Log(.system)

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

struct SystemFocusedWindowReader: FocusedWindowReading {
    /// AX's default messaging timeout is ~6 s; a delivery check cannot wait that long.
    static let axTimeoutSeconds: Float = 0.1

    enum Source: String {
        case ax, cg, none
    }

    typealias WindowRead = (id: CGWindowID, title: String?)

    @MainActor
    func focusedWindow() -> DeliveryWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return Self.window(pid: app.processIdentifier, appName: app.localizedName).window
    }

    /// The pid's focused window. Safe off the main thread.
    nonisolated static func window(pid: pid_t, appName: String?) -> (window: DeliveryWindow, source: Source) {
        let ax = axFocusedWindow(pid: pid)
        // CG is only consulted when AX has no answer: it is a full window-list copy.
        let cg = ax == nil ? PlaceShots.frontWindow(pid: pid).map { (id: $0.id, title: $0.title) } : nil
        let (read, source) = pick(ax: ax, cg: cg)
        return (DeliveryWindow(pid: pid, windowID: read?.id, appName: appName, title: read?.title), source)
    }

    /// AX wins when it identified a window; the CG front window stands in otherwise.
    nonisolated static func pick(ax: WindowRead?, cg: WindowRead?) -> (WindowRead?, Source) {
        if let ax { return (ax, .ax) }
        if let cg { return (cg, .cg) }
        return (nil, .none)
    }

    private nonisolated static func axFocusedWindow(pid: pid_t) -> WindowRead? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)

        var ref: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &ref)
        guard result == .success, let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            if result != .success && result != .noValue {
                log.debug("Focused window read failed", detail: "pid=\(pid) ax=\(result.rawValue)")
            }
            return nil
        }
        let window = ref as! AXUIElement
        AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)

        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(window, &id) == .success, id != 0 else { return nil }

        var titleRef: CFTypeRef?
        let title = AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success
            ? titleRef as? String
            : nil
        return (id, title)
    }
}
