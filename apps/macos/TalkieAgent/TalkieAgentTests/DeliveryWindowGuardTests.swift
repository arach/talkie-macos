import Foundation
import Testing
@testable import TalkieAgent

/// Delivery pastes only into the window a dictation started in. These tests
/// drive the guard with a scripted focus reader and a fake clock: no real
/// windows, no key events.
@MainActor
struct DeliveryWindowGuardTests {
    private static let windowA = DeliveryWindow(pid: 100, windowID: 111, appName: "Ghostty", title: "lattices · spare")
    private static let windowB = DeliveryWindow(pid: 100, windowID: 222, appName: "Ghostty", title: "lattices · layers")
    private static let otherApp = DeliveryWindow(pid: 200, windowID: 333, appName: "Safari")

    /// Returns scripted focused windows in order; the last one repeats.
    @MainActor
    private final class ScriptedReader: FocusedWindowReading {
        var script: [DeliveryWindow?]
        private(set) var reads = 0

        init(_ script: [DeliveryWindow?]) { self.script = script }

        func focusedWindow() -> DeliveryWindow? {
            defer { reads += 1 }
            return script[min(reads, script.count - 1)]
        }
    }

    @MainActor
    private final class Harness {
        let reader: ScriptedReader
        var clock: TimeInterval = 50
        var pastes = 0
        var enters = 0
        var sleeps: [Duration] = []
        var readsAtPaste: Int?

        init(_ script: [DeliveryWindow?]) { reader = ScriptedReader(script) }

        func run(_ destination: PasteDestination, pressEnter: Bool = true) async -> GuardedPaste.Outcome {
            var guarded = GuardedPaste(reader: reader, submitDelay: .milliseconds(180))
            guarded.now = { [unowned self] in clock }
            guarded.sleep = { [unowned self] duration in
                sleeps.append(duration)
                clock += Double(duration.components.attoseconds) / 1e18 + Double(duration.components.seconds)
            }
            return await guarded.run(
                destination: destination,
                pressEnter: pressEnter,
                paste: { [unowned self] in pastes += 1; readsAtPaste = reader.reads; return true },
                enter: { [unowned self] in enters += 1; return true }
            )
        }
    }

    // MARK: - Verdict matrix

    @Test("Same window allows paste and Enter")
    func sameWindowAllows() {
        #expect(DeliveryWindowGuard.verdict(origin: Self.windowA, current: Self.windowA) == .allow)
    }

    @Test("Another window of the same app holds")
    func otherWindowHolds() {
        #expect(DeliveryWindowGuard.verdict(origin: Self.windowA, current: Self.windowB) == .hold(reason: "window changed"))
    }

    @Test("Another app holds")
    func otherAppHolds() {
        #expect(DeliveryWindowGuard.verdict(origin: Self.windowA, current: Self.otherApp) == .hold(reason: "app changed"))
    }

    @Test("Unknown start window holds")
    func unknownOriginHolds() {
        #expect(DeliveryWindowGuard.verdict(origin: nil, current: Self.windowA) == .hold(reason: "start window unknown"))
    }

    @Test("No focused app holds")
    func noFocusedAppHolds() {
        #expect(DeliveryWindowGuard.verdict(origin: Self.windowA, current: nil) == .hold(reason: "no focused app"))
    }

    @Test("Unreadable focused window holds when the start window was known")
    func unreadableCurrentHolds() {
        let current = DeliveryWindow(pid: 100, windowID: nil, appName: "Ghostty")
        #expect(DeliveryWindowGuard.verdict(origin: Self.windowA, current: current) == .hold(reason: "focused window unreadable"))
    }

    @Test("Unreadable start window in the same app pastes without Enter")
    func unreadableOriginPastesWithoutSubmit() {
        let origin = DeliveryWindow(pid: 100, windowID: nil, appName: "Ghostty")
        #expect(DeliveryWindowGuard.verdict(origin: origin, current: Self.windowB) == .allowNoSubmit(reason: "start window unreadable"))
        #expect(DeliveryWindowGuard.verdict(origin: origin, current: Self.otherApp) == .hold(reason: "app changed"))
    }

    // MARK: - Guarded paste

    @Test("Staying in the start window pastes and submits")
    func stayingPastesAndSubmits() async {
        let h = Harness([Self.windowA])
        let outcome = await h.run(.origin(Self.windowA))
        #expect(outcome == .pastedAndSubmitted)
        #expect(h.pastes == 1)
        #expect(h.enters == 1)
        #expect(h.sleeps == [.milliseconds(180)])
    }

    @Test("Switching windows while talking holds the transcript and types nothing")
    func switchedWindowHolds() async {
        let h = Harness([Self.windowB])
        let outcome = await h.run(.origin(Self.windowA))
        #expect(outcome == .held(reason: "window changed"))
        #expect(h.pastes == 0)
        #expect(h.enters == 0)
    }

    @Test("A closed start window holds")
    func closedOriginHolds() async {
        // The start window is gone; focus fell to the app's other window.
        let h = Harness([Self.windowB])
        #expect(await h.run(.origin(Self.windowA)) == .held(reason: "window changed"))
        #expect(h.pastes == 0)
    }

    @Test("A nil origin holds without polling")
    func nilOriginHoldsImmediately() async {
        let h = Harness([Self.windowA])
        #expect(await h.run(.origin(nil)) == .held(reason: "start window unknown"))
        #expect(h.sleeps.isEmpty)
        #expect(h.pastes == 0)
    }

    @Test("Focus leaving between paste and Enter skips Enter")
    func focusLeavesBeforeEnter() async {
        let h = Harness([Self.windowA, Self.windowB])
        let outcome = await h.run(.origin(Self.windowA))
        #expect(outcome == .pastedEnterSkipped(reason: "window changed"))
        #expect(h.pastes == 1)
        #expect(h.enters == 0)
    }

    @Test("Enter off: pastes once, never presses Enter")
    func enterOffPastesOnly() async {
        let h = Harness([Self.windowA])
        #expect(await h.run(.origin(Self.windowA), pressEnter: false) == .pasted)
        #expect(h.enters == 0)
        #expect(h.sleeps.isEmpty)
    }

    @Test("Unreadable start window pastes but does not submit")
    func unreadableOriginSkipsEnter() async {
        let origin = DeliveryWindow(pid: 100, windowID: nil, appName: "Ghostty")
        let h = Harness([Self.windowA])
        #expect(await h.run(.origin(origin)) == .pastedEnterSkipped(reason: "start window unreadable"))
        #expect(h.pastes == 1)
        #expect(h.enters == 0)
    }

    @Test("A paste that fails to post reports failure and skips Enter")
    func pasteFailure() async {
        let reader = ScriptedReader([Self.windowA])
        var enters = 0
        let outcome = await GuardedPaste(reader: reader, submitDelay: .zero).run(
            destination: .origin(Self.windowA),
            pressEnter: true,
            paste: { false },
            enter: { enters += 1; return true }
        )
        #expect(outcome == .pasteFailed)
        #expect(enters == 0)
    }

    @Test("Frontmost pastes wherever focus is and still re-checks Enter")
    func frontmostRechecksEnter() async {
        let stays = Harness([Self.otherApp])
        #expect(await stays.run(.frontmost) == .pastedAndSubmitted)

        let moves = Harness([Self.windowA, Self.windowB])
        #expect(await moves.run(.frontmost) == .pastedEnterSkipped(reason: "window changed"))
        #expect(moves.pastes == 1)

        // Unreadable focus keeps the old behavior: paste and submit.
        let unreadable = Harness([nil])
        #expect(await unreadable.run(.frontmost) == .pastedAndSubmitted)
    }

    // MARK: - Waiting for a settling focus change

    @Test("A focus change that settles on the start window within the window pastes")
    func settlingFocusPastes() async {
        let h = Harness([Self.windowB, Self.windowB, Self.windowA])
        let outcome = await h.run(.origin(Self.windowA))
        #expect(outcome == .pastedAndSubmitted)
        #expect(h.readsAtPaste == 3)
        #expect(h.sleeps.prefix(2) == [.milliseconds(25), .milliseconds(25)])
    }

    @Test("Polling gives up at the timeout")
    func pollingTimesOut() async {
        let reader = ScriptedReader([Self.windowB])
        var clock: TimeInterval = 0
        var sleeps = 0
        let (verdict, current) = await DeliveryWindowGuard.waitForMatch(
            Self.windowA,
            reader: reader,
            now: { clock },
            sleep: { _ in sleeps += 1; clock += 0.03125 }
        )
        #expect(verdict == .hold(reason: "window changed"))
        #expect(current == Self.windowB)
        // A 250 ms window at 31.25 ms per wait (exact in binary): eight waits, nine reads.
        #expect(sleeps == 8)
        #expect(reader.reads == 9)
    }

    // MARK: - Reader precedence

    @Test("The AX focused window wins over the CG front window")
    func readerPrefersAX() {
        let (read, source) = SystemFocusedWindowReader.pick(ax: (id: 111, title: "ax"), cg: (id: 222, title: "cg"))
        #expect(read?.id == 111)
        #expect(source == .ax)

        let (fallback, fallbackSource) = SystemFocusedWindowReader.pick(ax: nil, cg: (id: 222, title: "cg"))
        #expect(fallback?.id == 222)
        #expect(fallbackSource == .cg)

        let (none, noneSource) = SystemFocusedWindowReader.pick(ax: nil, cg: nil)
        #expect(none == nil)
        #expect(noneSource == .none)
    }
}
