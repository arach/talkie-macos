//
//  ModifierGestureRecognizer.swift
//  TalkieAgent
//
//  Turns raw modifier-key events into hold / tap / double-tap gestures.
//
//  A bare modifier has no Carbon hotkey — RegisterEventHotKey needs a
//  non-modifier keycode — so "hold right ⌥ to talk" is recognized here
//  instead. The recognizer is deliberately free of AppKit: the monitor feeds
//  it key events and timestamps, and tests drive it directly.
//
//  Gestures, per modifier key:
//    • holdBegan  — the key went down on its own, with no other modifier held
//    • holdEnded  — the hold ran long enough to be speech, so keep the audio
//    • aborted    — released too fast, or interrupted by another key: no speech
//    • doubleTap  — a second quick tap: latch dictation, screenshot, agent voice
//
//  A press that arrives as part of a chord (another modifier already down) is
//  ignored outright, so right ⌥ can talk while ⌥⌘; keeps working.
//

import Foundation

struct ModifierGestureRecognizer {
    enum Gesture: Equatable {
        case holdBegan
        case holdEnded
        case aborted
        case doubleTap
    }

    struct Timing {
        /// Releases inside this window are taps, not holds.
        var tapMaxDuration: TimeInterval = 0.30
        /// A press this soon after a tap is the second half of a double-tap.
        var doubleTapWindow: TimeInterval = 0.35

        static let standard = Timing()
    }

    var timing: Timing = .standard

    private enum State: Equatable {
        case idle
        /// Down, but pressed as part of a chord — ignore it entirely.
        case ignored
        /// Down on its own: a push-to-talk hold in progress.
        case holding(startedAt: TimeInterval, interrupted: Bool)
        /// Second tap of a double-tap: ignore the release that follows.
        case consumed
    }

    private var state: State = .idle
    /// When the last clean tap ended, for double-tap matching.
    private var lastTapAt: TimeInterval?

    var isHolding: Bool {
        if case .holding = state { return true }
        return false
    }

    /// The tracked modifier went down. `chordContext` is true when another
    /// modifier is already held — the user is typing a chord, not talking.
    mutating func modifierDown(at now: TimeInterval, chordContext: Bool) -> Gesture? {
        // A chord press is never the second tap: ⌥ then ⌥⌘← is typing.
        if !chordContext, let lastTapAt, now - lastTapAt <= timing.doubleTapWindow {
            self.lastTapAt = nil
            state = .consumed
            return .doubleTap
        }
        lastTapAt = nil

        guard !chordContext else {
            state = .ignored
            return nil
        }
        state = .holding(startedAt: now, interrupted: false)
        return .holdBegan
    }

    /// The tracked modifier went up.
    mutating func modifierUp(at now: TimeInterval) -> Gesture? {
        switch state {
        case .holding(let startedAt, let interrupted):
            state = .idle
            let duration = now - startedAt

            if interrupted {
                // Interrupted holds keep their audio once they were long
                // enough to contain speech; anything shorter is a false start.
                return duration >= timing.tapMaxDuration ? .holdEnded : .aborted
            }
            guard duration < timing.tapMaxDuration else {
                return .holdEnded
            }
            lastTapAt = now
            return .aborted

        case .idle, .ignored, .consumed:
            state = .idle
            return nil
        }
    }

    /// Any other key or modifier moved. Breaks a pending double-tap, and
    /// invalidates an open hold so its release cannot be mistaken for speech.
    mutating func interference() {
        switch state {
        case .holding(let startedAt, _):
            state = .holding(startedAt: startedAt, interrupted: true)
        case .idle, .ignored, .consumed:
            lastTapAt = nil
        }
    }

    mutating func reset() {
        state = .idle
        lastTapAt = nil
    }
}
