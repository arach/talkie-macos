//
//  HUDKeyTap.swift
//  TalkieAgent
//
//  A CGEvent tap that gives a non-activating HUD a keyboard.
//
//  The agent is a background accessory app, so its panels cannot take key
//  focus: `makeKey()` on a `.nonactivatingPanel` does nothing, and any key the
//  user presses goes to whatever app is actually frontmost. A session tap is
//  the only way to read those keys — and, just as importantly, to *stop* them,
//  so that pressing "v" to change the voice does not also type a "v" into the
//  document the user was reading.
//
//  Shared by every step of the readout HUD (source pick, confirm, playback)
//  so the keymap can change without the tap being torn down and rebuilt with
//  slightly different lifetime rules each time.
//

import AppKit
import TalkieKit

private let log = Log(.system)

/// Virtual keycodes, kept explicit: the tap sees keycodes, and the code that
/// installs a handler thinks in keys.
enum HUDKey {
    static let escape: Int64 = 53
    static let `return`: Int64 = 36
    static let space: Int64 = 49
    static let arrowLeft: Int64 = 123
    static let arrowRight: Int64 = 124
    static let arrowUp: Int64 = 126
    static let arrowDown: Int64 = 125
    static let a: Int64 = 0
    static let c: Int64 = 8
    static let d: Int64 = 2
    static let e: Int64 = 14
    static let m: Int64 = 46
    static let r: Int64 = 15
    static let v: Int64 = 9
    static let w: Int64 = 13
}

@MainActor
final class HUDKeyTap {
    private var keyTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var handler: ((Int64) -> Void)?

    /// Read from the tap callback, which runs off the main actor. Cleared at the
    /// *start* of teardown so keys pressed between "we are done" and "the tap is
    /// actually gone" reach the app instead of vanishing.
    private nonisolated(unsafe) var isTapActive = false

    var isRunning: Bool { keyTap != nil }

    /// Install `handler` as the keymap, creating the tap if it is not already up.
    /// Calling this again with a new handler swaps the keymap in place — that is
    /// how the HUD moves between steps without a gap where keys leak through.
    func start(_ handler: @escaping (Int64) -> Void) {
        self.handler = handler
        guard keyTap == nil else { return }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: hudKeyTapCallback,
            userInfo: refcon
        ) else {
            // Degrade rather than fail: the HUD still works by click, but
            // keystrokes will reach the app underneath. Worth saying out loud
            // because it is the difference between "picked the clipboard" and
            // "picked the clipboard AND typed a c into your editor".
            log.warning("HUD event tap failed; keys may reach the focused app")
            return
        }

        keyTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        isTapActive = true
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Drop the tap. Safe to call when it is not running.
    func stop() {
        isTapActive = false
        handler = nil
        if let keyTap {
            CGEvent.tapEnable(tap: keyTap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        runLoopSource = nil
        keyTap = nil
    }

    fileprivate func consume(keyCode: Int64) {
        handler?(keyCode)
    }

    fileprivate nonisolated var isListening: Bool { isTapActive }
}

/// C-compatible tap callback. Swallows every keyDown while a HUD is listening —
/// a half-consumed keymap (arrows handled, letters leaking) would be worse than
/// none.
private func hudKeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard type == .keyDown, let refcon else {
        return Unmanaged.passUnretained(event)
    }

    let tap = Unmanaged<HUDKeyTap>.fromOpaque(refcon).takeUnretainedValue()
    guard tap.isListening else {
        return Unmanaged.passUnretained(event)
    }
    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

    // The tap runs off the main actor; hop before touching its state.
    Task { @MainActor in
        tap.consume(keyCode: keyCode)
    }

    return nil
}
