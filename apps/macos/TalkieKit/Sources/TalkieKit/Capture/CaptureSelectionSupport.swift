#if os(macOS)
//
//  CaptureSelectionSupport.swift
//  TalkieKit
//
//  AppKit/ApplicationServices adapters for CaptureSelectionModel: display
//  enumeration and the accessibility focused-window probe used to seed
//  window selection (TLK-037). The model itself stays pure; everything here
//  is a thin, prompt-free bridge.
//

import AppKit
import ApplicationServices

public enum CaptureSelectionDisplays {

    public static func displayID(for screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    public static func current() -> [CaptureSelectionDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let id = displayID(for: screen) else { return nil }
            return CaptureSelectionDisplay(
                id: id,
                frame: screen.frame,
                scale: screen.backingScaleFactor,
                name: screen.localizedName
            )
        }
    }

    public static func screen(for displayID: UInt32) -> NSScreen? {
        NSScreen.screens.first(where: { self.displayID(for: $0) == displayID })
    }
}

/// Reads the focused window through Accessibility when — and only when — the
/// process is already trusted. Never presents a permission prompt mid-capture;
/// without trust the caller falls back to capture-native candidate order.
public enum CaptureAXFocusReader {

    public struct FocusedWindow: Sendable {
        public let pid: pid_t
        /// Cocoa global coordinates (bottom-left origin), like NSScreen.frame.
        public let frame: CGRect?
        public let title: String?
    }

    @MainActor
    public static func focusedWindow() -> FocusedWindow? {
        guard AXIsProcessTrusted() else { return nil }
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier

        let axApp = AXUIElementCreateApplication(pid)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return FocusedWindow(pid: pid, frame: nil, title: nil)
        }
        let windowElement = unsafeDowncast(focusedRef as AnyObject, to: AXUIElement.self)

        var title: String?
        var titleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(windowElement, kAXTitleAttribute as CFString, &titleRef) == .success {
            title = titleRef as? String
        }

        var frame: CGRect?
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(windowElement, kAXPositionAttribute as CFString, &positionRef) == .success,
           AXUIElementCopyAttributeValue(windowElement, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let positionRef, CFGetTypeID(positionRef) == AXValueGetTypeID(),
           let sizeRef, CFGetTypeID(sizeRef) == AXValueGetTypeID() {
            var position = CGPoint.zero
            var size = CGSize.zero
            let positionValue = unsafeDowncast(positionRef as AnyObject, to: AXValue.self)
            let sizeValue = unsafeDowncast(sizeRef as AnyObject, to: AXValue.self)
            if AXValueGetValue(positionValue, .cgPoint, &position),
               AXValueGetValue(sizeValue, .cgSize, &size),
               size.width > 1, size.height > 1 {
                // AX reports top-left-origin global coordinates; convert to
                // the Cocoa space the selection model uses.
                let referenceHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
                    ?? NSScreen.screens.first?.frame.height
                    ?? 0
                frame = CGRect(
                    x: position.x,
                    y: referenceHeight - position.y - size.height,
                    width: size.width,
                    height: size.height
                ).standardized
            }
        }

        return FocusedWindow(pid: pid, frame: frame, title: title)
    }
}
#endif
