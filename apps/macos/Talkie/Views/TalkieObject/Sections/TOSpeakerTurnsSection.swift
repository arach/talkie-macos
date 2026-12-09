//
//  TOSpeakerTurnsSection.swift
//  Talkie
//
//  TLK-039: speaker-turn conversation for .meeting objects.
//  Renders assets.speakerTurns as a labeled conversation with per-speaker
//  tints and inline pause markers ("paused 4:12–4:50") so a user-initiated
//  pause gap never reads as a transcription failure.
//  Self-gates: renders nothing if the object has no speaker turns.
//

import SwiftUI
import TalkieKit

struct TOSpeakerTurnsSection: View {
    let slot: SectionSlot
    let recording: TalkieObject
    let settings: SettingsManager

    private var turns: [MeetingSpeakerTurn] {
        recording.assets?.speakerTurns ?? []
    }

    private var pauses: [MeetingPauseRange] {
        recording.assets?.pauses ?? []
    }

    private var entries: [MeetingTimelineEntry] {
        MeetingTimeline.entries(turns: turns, pauses: pauses)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            if !turns.isEmpty {
                HStack {
                    Text("Conversation")
                        .objectSectionEyebrow()

                    Spacer()

                    Text("\(turns.count)")
                        .font(.techLabelSmall)
                        .foregroundColor(Theme.current.foregroundSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.current.foreground.opacity(0.08))
                        .clipShape(Capsule())
                }

                // Timeline: turns + inline pause markers
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    let tints = Self.speakerTints(for: turns)
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        switch entry {
                        case .turn(let turn):
                            TurnRow(
                                turn: turn,
                                tint: tints[turn.speakerID] ?? ThemedScopeInk.muted
                            )
                        case .pause(let pause):
                            PauseMarker(pause: pause)
                        }
                    }
                }
                .padding(Spacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.md)
                        .fill(Theme.current.foreground.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.md)
                        .stroke(Theme.current.foreground.opacity(0.06), lineWidth: 0.5)
                )
            }
        }
    }

    /// Per-speaker tints, from the shared meeting palette so the conversation
    /// and the chapter band can never disagree about who is which colour.
    private static func speakerTints(for turns: [MeetingSpeakerTurn]) -> [String: Color] {
        MeetingSpeakerPalette.tints(for: turns)
    }
}

// MARK: - Turn Row

private struct TurnRow: View {
    let turn: MeetingSpeakerTurn
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            RoundedRectangle(cornerRadius: 1)
                .fill(tint.opacity(0.7))
                .frame(width: 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Spacing.xs) {
                    Text(turn.speakerLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(tint)

                    Text(MeetingTimeline.timestampLabel(turn.start))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(ThemedScopeInk.faint)
                }

                Text(turn.text)
                    .font(Theme.current.contentFontBody)
                    .foregroundColor(ThemedScopeInk.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Pause Marker

private struct PauseMarker: View {
    let pause: MeetingPauseRange

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "pause.circle")
                .font(.system(size: 9, weight: .medium))
            Text(MeetingTimeline.pauseLabel(pause))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
        }
        .foregroundColor(ThemedScopeInk.faint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(Theme.current.foreground.opacity(0.05))
        )
        .frame(maxWidth: .infinity, alignment: .center)
    }
}
