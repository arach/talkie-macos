import Foundation
import Testing
@testable import TalkieAgent

/// The recognizer decides whether a bare modifier press was push-to-talk, a
/// stray tap, or the second half of a double-tap. Timing is injected so the
/// tests do not sleep.
struct ModifierGestureRecognizerTests {
    private func makeRecognizer() -> ModifierGestureRecognizer {
        ModifierGestureRecognizer()
    }

    @Test("A held key talks from press to release")
    func holdReportsBothEnds() {
        var recognizer = makeRecognizer()

        #expect(recognizer.modifierDown(at: 10.0, chordContext: false) == .holdBegan)
        #expect(recognizer.isHolding)
        #expect(recognizer.modifierUp(at: 11.4) == .holdEnded)
        #expect(!recognizer.isHolding)
    }

    @Test("A quick tap keeps nothing and arms the double-tap window")
    func quickTapIsAborted() {
        var recognizer = makeRecognizer()

        #expect(recognizer.modifierDown(at: 10.0, chordContext: false) == .holdBegan)
        #expect(recognizer.modifierUp(at: 10.1) == .aborted)
    }

    @Test("A second tap inside the window is a double-tap")
    func doubleTapFiresOnSecondPress() {
        var recognizer = makeRecognizer()

        _ = recognizer.modifierDown(at: 10.0, chordContext: false)
        #expect(recognizer.modifierUp(at: 10.1) == .aborted)

        #expect(recognizer.modifierDown(at: 10.3, chordContext: false) == .doubleTap)
        // The release that ends the double-tap belongs to the gesture, not to a hold.
        #expect(recognizer.modifierUp(at: 10.35) == nil)
    }

    @Test("A slow second press starts a new hold instead of a double-tap")
    func slowSecondPressIsAHold() {
        var recognizer = makeRecognizer()

        _ = recognizer.modifierDown(at: 10.0, chordContext: false)
        _ = recognizer.modifierUp(at: 10.1)

        #expect(recognizer.modifierDown(at: 10.9, chordContext: false) == .holdBegan)
        #expect(recognizer.modifierUp(at: 12.0) == .holdEnded)
    }

    @Test("Pressing the key while another modifier is held is a chord, not talk")
    func chordPressIsIgnored() {
        var recognizer = makeRecognizer()

        #expect(recognizer.modifierDown(at: 10.0, chordContext: true) == nil)
        #expect(!recognizer.isHolding)
        #expect(recognizer.modifierUp(at: 10.05) == nil)
    }

    @Test("A key pressed mid-hold ends it: long holds keep their audio, short ones are false starts")
    func interferenceEndsTheHold() {
        var longHold = makeRecognizer()
        _ = longHold.modifierDown(at: 10.0, chordContext: false)
        longHold.interference()
        #expect(longHold.modifierUp(at: 11.0) == .holdEnded)

        var shortHold = makeRecognizer()
        _ = shortHold.modifierDown(at: 10.0, chordContext: false)
        shortHold.interference()
        #expect(shortHold.modifierUp(at: 10.1) == .aborted)
    }

    @Test("A key between two taps breaks the double-tap")
    func interferenceBreaksPendingDoubleTap() {
        var recognizer = makeRecognizer()

        _ = recognizer.modifierDown(at: 10.0, chordContext: false)
        _ = recognizer.modifierUp(at: 10.1)
        recognizer.interference()

        #expect(recognizer.modifierDown(at: 10.2, chordContext: false) == .holdBegan)
    }

    @Test("Reset drops a pending hold and a pending double-tap")
    func resetClearsPendingState() {
        var recognizer = makeRecognizer()

        _ = recognizer.modifierDown(at: 10.0, chordContext: false)
        recognizer.reset()
        #expect(!recognizer.isHolding)
        #expect(recognizer.modifierUp(at: 10.2) == nil)

        _ = recognizer.modifierDown(at: 20.0, chordContext: false)
        _ = recognizer.modifierUp(at: 20.05)
        recognizer.reset()
        #expect(recognizer.modifierDown(at: 20.1, chordContext: false) == .holdBegan)
    }

    @Test("A tap followed by a chord press is not a double-tap")
    func chordAfterTapIsNotDoubleTap() {
        var recognizer = makeRecognizer()

        // ⌥ tapped, then ⌥⌘← typed inside the double-tap window.
        _ = recognizer.modifierDown(at: 10.0, chordContext: false)
        #expect(recognizer.modifierUp(at: 10.1) == .aborted)
        #expect(recognizer.modifierDown(at: 10.3, chordContext: true) == nil)
        #expect(recognizer.modifierUp(at: 10.5) == nil)
    }

    @Test("Custom timing widens the tap window")
    func timingIsConfigurable() {
        var recognizer = makeRecognizer()
        recognizer.timing = ModifierGestureRecognizer.Timing(tapMaxDuration: 0.8, doubleTapWindow: 0.9)

        _ = recognizer.modifierDown(at: 10.0, chordContext: false)
        #expect(recognizer.modifierUp(at: 10.6) == .aborted)
    }
}
