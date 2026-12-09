//
//  ModifierGestureMonitor.swift
//  TalkieAgent
//
//  Watches bare modifier keys and reports hold / tap / double-tap gestures.
//
//  Carbon hotkeys cannot express a single modifier key, so push-to-talk on
//  "hold right ⌥" (and the double-tap gestures beside it) are read from
//  flagsChanged events instead. Local + global monitors cover both the agent's
//  own windows and every other app; the physical keycode distinguishes left
//  from right, which Carbon also cannot do.
//
//  Registrations are keyed by catalog id, and several may share one modifier —
//  right ⌥ can hold-to-talk while its double-tap latches hands-free recording.
//
//  Requires the Accessibility / Input Monitoring trust the agent already holds
//  for text insertion. Without it macOS silently drops the events.
//
//  Down/up is read from the side-specific device bits, not the shared ⌘/⌥/⌃/⇧
//  flag: releasing right ⌘ while left ⌘ is still held leaves .command set, and
//  reading that as "still down" left a push-to-talk take open for minutes.
//  A watchdog backs this up while a hold is open — if the system drops the
//  key-up (secure input, a tap timeout), polling the physical key state ends
//  the hold anyway.
//

import AppKit
import ApplicationServices
import TalkieKit

private let log = Log(.system)

@MainActor
final class ModifierGestureMonitor {
    static let shared = ModifierGestureMonitor()

    private struct Registration {
        let modifier: HotkeyModifierKey
        var onHoldBegan: ((HotKeyTimestamp) -> Void)?
        var onHoldEnded: (() -> Void)?
        var onAborted: (() -> Void)?
        var onDoubleTap: (() -> Void)?
    }

    private var registrations: [String: Registration] = [:]
    private var recognizers: [HotkeyModifierKey: ModifierGestureRecognizer] = [:]
    private var localMonitor: Any?
    private var globalMonitor: Any?

    /// True while a hotkey recorder is capturing, so the binding being recorded
    /// does not also fire the gesture it is replacing.
    private var isSuspended = false

    /// How often an open hold re-checks that its key is physically down.
    static let watchdogInterval: TimeInterval = 0.25

    /// Reads the physical key state, so a lost key-up cannot hold a take open.
    private let keyIsDown: (UInt16) -> Bool
    /// Clock on the same base as NSEvent.timestamp (seconds since boot).
    private let now: () -> TimeInterval
    /// False in tests: no NSEvent monitors and no timer, events and polls are fed by hand.
    private let installsSystemHooks: Bool

    private var watchdogTimer: Timer?
    /// True while some recognizer is holding and the watchdog should poll.
    private(set) var isWatchdogArmed = false

    var isRunning: Bool { localMonitor != nil || globalMonitor != nil }

    init(
        keyIsDown: @escaping (UInt16) -> Bool = { keyCode in
            CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keyCode))
        },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        installsSystemHooks: Bool = true
    ) {
        self.keyIsDown = keyIsDown
        self.now = now
        self.installsSystemHooks = installsSystemHooks
    }

    // MARK: - Registration

    func register(
        id: String,
        modifier: HotkeyModifierKey,
        onHoldBegan: ((HotKeyTimestamp) -> Void)? = nil,
        onHoldEnded: (() -> Void)? = nil,
        onAborted: (() -> Void)? = nil,
        onDoubleTap: (() -> Void)? = nil
    ) {
        registrations[id] = Registration(
            modifier: modifier,
            onHoldBegan: onHoldBegan,
            onHoldEnded: onHoldEnded,
            onAborted: onAborted,
            onDoubleTap: onDoubleTap
        )
        if recognizers[modifier] == nil {
            recognizers[modifier] = ModifierGestureRecognizer()
        }
        installMonitorsIfNeeded()
        log.info("Modifier gesture registered", detail: "id=\(id) key=\(modifier.displayString)")
    }

    func unregister(id: String) {
        guard let removed = registrations.removeValue(forKey: id) else { return }
        let stillUsed = Set(registrations.values.map(\.modifier))
        if !stillUsed.contains(removed.modifier) {
            recognizers.removeValue(forKey: removed.modifier)
        }
        if registrations.isEmpty {
            removeMonitors()
        }
        updateWatchdog()
    }

    func unregisterAll() {
        registrations.removeAll()
        recognizers.removeAll()
        removeMonitors()
        updateWatchdog()
    }

    func isRegistered(id: String) -> Bool { registrations[id] != nil }

    /// Pause gesture recognition while the user is recording a new binding.
    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        for modifier in recognizers.keys {
            recognizers[modifier]?.reset()
        }
        updateWatchdog()
    }

    // MARK: - Monitors

    private func installMonitorsIfNeeded() {
        guard installsSystemHooks, localMonitor == nil, globalMonitor == nil else { return }

        if !AXIsProcessTrusted() {
            log.warning(
                "Modifier gestures need Accessibility trust; keys will not arrive until it is granted"
            )
        }

        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]

        // Local: events delivered to the agent's own windows (settings, HUDs).
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
            return event
        }

        // Global: every other app. The callback is not on the main actor, so
        // only the primitives cross the hop — NSEvent is not Sendable.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let type = event.type
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            let timestamp = event.timestamp
            Task { @MainActor in
                self?.handle(type: type, keyCode: keyCode, flags: flags, timestamp: timestamp)
            }
        }

        log.info("Modifier gesture monitor installed")
    }

    private func removeMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        localMonitor = nil
        globalMonitor = nil
    }

    // MARK: - Event handling

    private func handle(_ event: NSEvent) {
        handle(type: event.type, keyCode: event.keyCode, flags: event.modifierFlags, timestamp: event.timestamp)
    }

    func handle(
        type: NSEvent.EventType,
        keyCode: UInt16,
        flags: NSEvent.ModifierFlags,
        timestamp: TimeInterval
    ) {
        guard !isSuspended, !registrations.isEmpty else { return }

        switch type {
        case .flagsChanged:
            guard let modifier = HotkeyModifierKey.from(keyCode: keyCode) else { return }

            guard recognizers[modifier] != nil else {
                // Some other modifier moved. It cannot be tracked itself, but
                // it does break a pending double-tap and invalidates an open
                // hold on the keys we do watch.
                for tracked in Array(recognizers.keys) {
                    recognizers[tracked]?.interference()
                }
                return
            }

            // A tracked modifier interferes with the others just like an
            // untracked one: left ⌘ has its own gesture, but pressing it still
            // breaks a pending left ⌥ double-tap.
            for tracked in Array(recognizers.keys) where tracked != modifier {
                recognizers[tracked]?.interference()
            }

            let isDown = Self.isModifierDown(modifier, in: flags)
            let chordContext = isDown && Self.otherModifierHeld(modifier, in: flags)
            let gesture = isDown
                ? recognizers[modifier]?.modifierDown(at: timestamp, chordContext: chordContext)
                : recognizers[modifier]?.modifierUp(at: timestamp)

            if let gesture {
                dispatch(gesture, from: modifier)
            }
            updateWatchdog()

        case .keyDown:
            // A real key while a modifier is held means a chord or typing, not
            // talking. It also breaks a pending double-tap.
            for modifier in recognizers.keys {
                recognizers[modifier]?.interference()
            }

        default:
            break
        }
    }

    /// Whether this event leaves the tracked key itself down. The shared flag
    /// stays set while the other side is held, so the device bit decides; the
    /// shared flag is trusted only when the event carries no side bits at all
    /// for this pair (synthetic events can omit them).
    nonisolated static func isModifierDown(
        _ modifier: HotkeyModifierKey,
        in flags: NSEvent.ModifierFlags
    ) -> Bool {
        guard let sideMask = modifier.deviceFlagMask else {
            return flags.contains(modifier.nsModifierFlag)
        }
        let raw = flags.rawValue
        if raw & sideMask != 0 { return true }
        let pairMask = sideMask | (modifier.twin?.deviceFlagMask ?? 0)
        return raw & pairMask == 0 && flags.contains(modifier.nsModifierFlag)
    }

    // MARK: - Watchdog

    /// Arms polling while any recognizer holds, disarms it once none does.
    private func updateWatchdog() {
        let anyHolding = !isSuspended && recognizers.values.contains { $0.isHolding }
        guard anyHolding != isWatchdogArmed else { return }
        isWatchdogArmed = anyHolding

        if anyHolding {
            guard installsSystemHooks else { return }
            watchdogTimer = Timer.scheduledTimer(
                withTimeInterval: Self.watchdogInterval,
                repeats: true
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pollHeldKeys()
                }
            }
        } else {
            watchdogTimer?.invalidate()
            watchdogTimer = nil
        }
    }

    /// Ends any hold whose key is no longer physically down, as if its key-up
    /// had arrived. Called by the watchdog timer; tests call it directly.
    func pollHeldKeys() {
        for modifier in Array(recognizers.keys) where recognizers[modifier]?.isHolding == true {
            guard !keyIsDown(modifier.keyCode) else { continue }
            log.warning(
                "Modifier key-up was lost; ending the hold",
                detail: "key=\(modifier.displayString)"
            )
            if let gesture = recognizers[modifier]?.modifierUp(at: now()) {
                dispatch(gesture, from: modifier)
            }
        }
        updateWatchdog()
    }

    private static func otherModifierHeld(
        _ modifier: HotkeyModifierKey,
        in flags: NSEvent.ModifierFlags
    ) -> Bool {
        var active = flags.intersection(HotkeyModifierKey.nsModifierMask)
        active.remove(modifier.nsModifierFlag)
        if !active.isEmpty { return true }
        // The twin shares this key's flag, so only its device bit shows it
        // held: right ⌘ pressed while left ⌘ is down is a ⌘ chord, not a take.
        guard let twinMask = modifier.twin?.deviceFlagMask else { return false }
        return flags.rawValue & twinMask != 0
    }

    private func dispatch(_ gesture: ModifierGestureRecognizer.Gesture, from modifier: HotkeyModifierKey) {
        let matching = registrations.values.filter { $0.modifier == modifier }
        guard !matching.isEmpty else { return }

        switch gesture {
        case .holdBegan, .doubleTap:
            log.info(
                "Modifier gesture",
                detail: "\(gesture) key=\(modifier.displayString)"
            )
        case .holdEnded, .aborted:
            break
        }

        // One timestamp for the whole dispatch, taken as close to the event as
        // this layer can manage — it feeds the recording-latency measurement.
        let timestamp = HotKeyTimestamp()

        for registration in matching {
            switch gesture {
            case .holdBegan: registration.onHoldBegan?(timestamp)
            case .holdEnded: registration.onHoldEnded?()
            case .aborted: registration.onAborted?()
            case .doubleTap: registration.onDoubleTap?()
            }
        }
    }
}

private extension HotkeyModifierKey {
    /// The device-dependent bit (NX_DEVICE*KEYMASK) this physical key sets in
    /// NSEvent.modifierFlags.rawValue. Fn has none; it uses .function.
    var deviceFlagMask: UInt? {
        switch self {
        case .leftControl: return 0x0000_0001
        case .leftShift: return 0x0000_0002
        case .rightShift: return 0x0000_0004
        case .leftCommand: return 0x0000_0008
        case .rightCommand: return 0x0000_0010
        case .leftOption: return 0x0000_0020
        case .rightOption: return 0x0000_0040
        case .rightControl: return 0x0000_2000
        case .fn: return nil
        }
    }

    /// The same modifier on the other side of the keyboard.
    var twin: HotkeyModifierKey? {
        switch self {
        case .leftCommand: return .rightCommand
        case .rightCommand: return .leftCommand
        case .leftOption: return .rightOption
        case .rightOption: return .leftOption
        case .leftControl: return .rightControl
        case .rightControl: return .leftControl
        case .leftShift: return .rightShift
        case .rightShift: return .leftShift
        case .fn: return nil
        }
    }
}
