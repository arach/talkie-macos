//
//  MeetingSpeakerPalette.swift
//  Talkie
//
//  One source of speaker colour for every meeting surface.
//
//  The conversation and the chapter band assign the same colour to the same
//  person or the tape is lying about who held the floor — so neither owns the
//  palette, this does.
//

import SwiftUI
import TalkieKit

@MainActor
enum MeetingSpeakerPalette {

    /// Above this many people, colour has stopped being a name.
    ///
    /// The chapter band switches from "who spoke" to "how many spoke" here,
    /// and the palette never has to produce a fourth remote hue for a glance
    /// surface. The conversation still tints every speaker — there the label
    /// is right next to the colour, so it stays a cue rather than a code.
    static let identityLimit = 3

    /// Remote-speaker tints.
    ///
    /// Two constraints, and they pull against each other. The ramp has to stay
    /// in one cool family — six unrelated system chromas turn a dense
    /// transcript into a toy — but it also has to clear the LOCAL speaker,
    /// who is `KindColor.memo` navy, or "me" stops being legible at a glance.
    /// A navy-adjacent blue satisfies the first and fails the second.
    ///
    /// So the ramp opens on teal and violet: cool, same weight, unmistakably
    /// not navy. Those are the only two that matter for the chapter band,
    /// which stops using identity past `identityLimit`; the rest exist for a
    /// crowded conversation, where the name sits next to the swatch.
    ///
    /// None of these may be a `KindColor` value. Those colours mean OBJECT
    /// TYPE everywhere else in the app, and a speaker tinted `KindColor.dict`
    /// reads as "this turn is a dictation".
    private static let remoteRamp: [Color] = [
        Color.hex("1E7A8C"),
        Color.hex("6B5CA5"),
        Color.hex("2E8B6F"),
        Color.hex("8C6BA8"),
        Color.hex("5A7D9A"),
        Color.hex("3D7C7A"),
    ]

    /// The local mic speaker's colour — the meeting kind accent, always, so
    /// "me" is stable across every meeting regardless of who else is present.
    static var local: Color { ThemedScopeAccent.kind(for: .meeting) }

    /// Stable per-speaker tints, assigned in first-appearance order so the
    /// colours don't reshuffle between renders.
    static func tints(for turns: [MeetingSpeakerTurn]) -> [String: Color] {
        var tints: [String: Color] = [:]
        var remoteIndex = 0
        for turn in turns where tints[turn.speakerID] == nil {
            if turn.speakerID == "local" {
                tints[turn.speakerID] = local
            } else {
                tints[turn.speakerID] = remoteRamp[remoteIndex % remoteRamp.count]
                remoteIndex += 1
            }
        }
        return tints
    }

    /// How many distinct people spoke across the whole meeting.
    static func speakerCount(in turns: [MeetingSpeakerTurn]) -> Int {
        Set(turns.map(\.speakerID)).count
    }
}
