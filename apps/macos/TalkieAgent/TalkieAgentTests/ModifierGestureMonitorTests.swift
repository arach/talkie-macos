import AppKit
import Testing
import TalkieKit
@testable import TalkieAgent

/// The monitor turns flagsChanged events into gestures. These tests feed it
/// events by hand (no NSEvent monitors, no timer) and drive the watchdog poll
/// directly, with a fake key state and clock.
@MainActor
struct ModifierGestureMonitorTests {
    // NX_DEVICE*KEYMASK bits, as they appear in NSEvent.modifierFlags.rawValue.
    private static let leftCommandBit: UInt = 0x08
    private static let rightCommandBit: UInt = 0x10
    private static let rightOptionBit: UInt = 0x40

    @MainActor
    private final class Harness {
        var physicallyDown: Set<UInt16> = []
        var clock: TimeInterval = 100
        var began = 0
        var ended = 0
        var aborted = 0
        var doubleTaps = 0
        var monitor: ModifierGestureMonitor!

        init(modifier: HotkeyModifierKey) {
            monitor = ModifierGestureMonitor(
                keyIsDown: { [unowned self] in physicallyDown.contains($0) },
                now: { [unowned self] in clock },
                installsSystemHooks: false
            )
            monitor.register(
                id: "push-to-talk",
                modifier: modifier,
                onHoldBegan: { [unowned self] _ in began += 1 },
                onHoldEnded: { [unowned self] in ended += 1 },
                onAborted: { [unowned self] in aborted += 1 },
                onDoubleTap: { [unowned self] in doubleTaps += 1 }
            )
        }

        func flags(_ keyCode: UInt16, _ generic: NSEvent.ModifierFlags, _ deviceBits: UInt, at time: TimeInterval) {
            clock = time
            monitor.handle(
                type: .flagsChanged,
                keyCode: keyCode,
                flags: NSEvent.ModifierFlags(rawValue: generic.rawValue | deviceBits),
                timestamp: time
            )
        }
    }

    @Test("Releasing right ⌘ while left ⌘ is still held ends the hold")
    func releaseWithTwinHeldEndsHold() {
        let h = Harness(modifier: .rightCommand)
        let right = HotkeyModifierKey.rightCommand.keyCode
        let left = HotkeyModifierKey.leftCommand.keyCode

        h.flags(right, .command, Self.rightCommandBit, at: 10.0)
        #expect(h.began == 1)

        // Left ⌘ goes down mid-hold (a ⌘-shortcut), then right ⌘ is released
        // while left ⌘ is still held: .command stays set, only the right bit clears.
        h.flags(left, .command, Self.rightCommandBit | Self.leftCommandBit, at: 11.0)
        h.flags(right, .command, Self.leftCommandBit, at: 12.0)

        #expect(h.ended == 1)
        #expect(h.began == 1)
        #expect(h.doubleTaps == 0)
        #expect(!h.monitor.isWatchdogArmed)

        // Left ⌘ coming up afterwards is not a gesture on right ⌘.
        h.flags(left, [], 0, at: 12.5)
        #expect(h.began == 1)
        #expect(h.ended == 1)
    }

    @Test("Pressing right ⌘ while left ⌘ is already held is a chord, not a hold")
    func pressWithTwinHeldIsChord() {
        let h = Harness(modifier: .rightCommand)
        let right = HotkeyModifierKey.rightCommand.keyCode
        let left = HotkeyModifierKey.leftCommand.keyCode

        h.flags(left, .command, Self.leftCommandBit, at: 10.0)
        h.flags(right, .command, Self.leftCommandBit | Self.rightCommandBit, at: 10.1)
        #expect(h.began == 0)
        #expect(!h.monitor.isWatchdogArmed)

        h.flags(right, .command, Self.leftCommandBit, at: 11.0)
        h.flags(left, [], 0, at: 11.1)
        #expect(h.began == 0)
        #expect(h.ended == 0)
        #expect(h.aborted == 0)

        // A clean press afterwards still talks.
        h.flags(right, .command, Self.rightCommandBit, at: 20.0)
        #expect(h.began == 1)
    }

    @Test("A lost key-up is recovered by the watchdog")
    func watchdogRecoversLostKeyUp() {
        let h = Harness(modifier: .rightOption)
        let key = HotkeyModifierKey.rightOption.keyCode

        h.physicallyDown = [key]
        h.flags(key, .option, Self.rightOptionBit, at: 10.0)
        #expect(h.began == 1)
        #expect(h.monitor.isWatchdogArmed)

        // Still physically down: the poll leaves the hold alone.
        h.clock = 10.25
        h.monitor.pollHeldKeys()
        #expect(h.ended == 0)
        #expect(h.monitor.isWatchdogArmed)

        // The key-up never arrives, but the key is no longer down.
        h.physicallyDown = []
        h.clock = 12.0
        h.monitor.pollHeldKeys()
        #expect(h.ended == 1)
        #expect(h.aborted == 0)
        #expect(!h.monitor.isWatchdogArmed)

        // The next press starts a fresh hold instead of latching a double-tap.
        h.physicallyDown = [key]
        h.flags(key, .option, Self.rightOptionBit, at: 20.0)
        #expect(h.began == 2)
        #expect(h.doubleTaps == 0)
    }

    @Test("A lost key-up on a quick press ends as a false start")
    func watchdogAbortsShortHold() {
        let h = Harness(modifier: .rightOption)
        let key = HotkeyModifierKey.rightOption.keyCode

        h.flags(key, .option, Self.rightOptionBit, at: 10.0)
        h.clock = 10.1
        h.monitor.pollHeldKeys()

        #expect(h.aborted == 1)
        #expect(h.ended == 0)
    }

    @Test("Down is read from the side's own bit, not the shared flag")
    func sideSpecificDownDetection() {
        let command = NSEvent.ModifierFlags.command.rawValue

        #expect(ModifierGestureMonitor.isModifierDown(
            .rightCommand, in: NSEvent.ModifierFlags(rawValue: command | Self.rightCommandBit)))
        #expect(!ModifierGestureMonitor.isModifierDown(
            .rightCommand, in: NSEvent.ModifierFlags(rawValue: command | Self.leftCommandBit)))
        #expect(ModifierGestureMonitor.isModifierDown(
            .leftCommand, in: NSEvent.ModifierFlags(rawValue: command | Self.leftCommandBit)))
        #expect(!ModifierGestureMonitor.isModifierDown(.rightCommand, in: []))
        // No side bits at all (a synthetic event): fall back to the shared flag.
        #expect(ModifierGestureMonitor.isModifierDown(.rightCommand, in: .command))
        #expect(ModifierGestureMonitor.isModifierDown(.fn, in: .function))
        #expect(!ModifierGestureMonitor.isModifierDown(.fn, in: []))
    }
}
