//
//  MeetingBeamRow.swift
//  Talkie
//
//  One meeting on the Home beam: a quiet line, plus a shared readout.
//
//  The density question got settled in three rounds. Everything-at-rest was
//  too loud. Grow-on-hover moved the page under the cursor. A floating drape
//  occluded unpredictably and was hard to execute well. What survived is the
//  instrument idiom: rows are fixed one-liners, and the CARD reserves one
//  constant-height readout strip at the bottom. Hovering a row changes what
//  the strip shows - never the geometry of anything. At rest the strip idles
//  on the newest meeting, dimmed; hover wakes it.
//
//  Which row the strip is reading is said out loud by a cobalt mark down
//  the row's leading edge - full strength under the cursor, a quarter of
//  that on the newest row while nothing is hovered, so the card always
//  visibly belongs to a line in the list instead of floating beside them.
//

import SwiftUI
import TalkieKit

struct MeetingBeamRow: View {
    let meeting: TalkieObject
    /// Whether the shared readout is describing this row. Selection is
    /// STICKY: it changes on click and never follows the cursor. Hover-driven
    /// selection made the readout twitch with every mouse pass and reset to
    /// the newest meeting whenever the cursor left the card - reading a
    /// specific meeting meant parking the mouse on its row forever.
    let isSelected: Bool
    /// Selects this row's meeting. Opening the detail page moved to the
    /// readout card - the list picks, the card opens.
    let onSelect: () -> Void

    @State private var hovering = false

    private var notes: MeetingNotesRun? {
        MeetingBeamNotes.run(for: meeting)
    }

    var body: some View {
        Button {
            onSelect()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(meetingDisplayTitle)
                    .font(TypeScale.body)
                    .foregroundStyle(titleInk)
                    .lineLimit(1)
                    .layoutPriority(1)

                Spacer(minLength: 12)

                if let items = notes?.actionItems, !items.isEmpty {
                    Text("\(items.count) \(items.count == 1 ? "action" : "actions")")
                        .font(Self.meta)
                        .foregroundStyle(Ink.muted)
                }

                Text(whenLabel)
                    .font(Self.meta)
                    .foregroundStyle(Ink.faint)
                    .lineLimit(1)
            }
            .padding(.horizontal, Gutter.column)
            .padding(.vertical, 7)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(Rectangle().fill(wash))
        .overlay(alignment: .leading) {
            // Always drawn, always the same width - only its opacity answers
            // selection. It sits in the row's leading gutter, so nothing it
            // does can reflow the line beside it.
            Rectangle()
                .fill(Accent.solid)
                .frame(width: Self.markWidth)
                .opacity(isSelected ? 1.0 : 0)
        }
        .animation(.easeOut(duration: 0.12), value: isSelected)
        .onHover { hovering = $0 }
    }

    /// Wide enough to read as a deliberate mark at a glance, narrow enough to
    /// live inside the row's leading gutter without crowding the title.
    private static let markWidth: CGFloat = 2
    /// "Sat 9:03 AM" beside a row title mixes a word with a time: sans
    /// caption with tabular digits, a step below the title.
    private static let meta = TextRole.caption.font().monospacedDigit()

    private var wash: Color {
        if isSelected { return Ink.wash }
        // Hover is an affordance ("this is clickable"), never a selection.
        if hovering { return Accent.wash }
        return .clear
    }

    /// An auto-named meeting is still a title, but it should not claim the
    /// authority of one somebody chose - it only lifts a step while read.
    private var titleInk: Color {
        guard isUntitled else { return isSelected || hovering ? Ink.primary : Ink.dim }
        return isSelected ? Ink.dim : Ink.muted
    }

    private var isUntitled: Bool {
        MeetingCaptureDisplay.isPlaceholderTitle(meeting.title)
    }

    private var meetingDisplayTitle: String {
        if isUntitled {
            return MeetingCaptureDisplay.placeholderHeadline(duration: meeting.duration)
        }
        return meeting.title ?? MeetingCaptureDisplay.placeholderHeadline(duration: meeting.duration)
    }

    private var whenLabel: String {
        let day = meeting.createdAt.formatted(.dateTime.weekday(.abbreviated))
        let time = meeting.createdAt.formatted(.dateTime.hour().minute())
        return "\(day) \(time)"
    }
}

/// The one notes-run selection rule, shared by row and readout.
enum MeetingBeamNotes {
    /// A stale run is treated as absent rather than shown with a warning - a
    /// conclusion drawn from turns that have since changed is worse than no
    /// conclusion.
    static func run(for meeting: TalkieObject) -> MeetingNotesRun? {
        guard let run = MeetingNotesSelection.selectedRun(in: meeting.assets),
              !MeetingNotesSelection.isStale(assets: meeting.assets),
              run.status == "success" else { return nil }
        return run
    }
}

/// The card's shared readout: a constant-height strip that shows one
/// meeting's story - summary and decisions on the left, the energy trace
/// with its scrub readout on the right.
///
/// The card NEVER changes size, and its subject changes only when a row is
/// CLICKED - never on hover. Clicking the card itself opens the meeting's
/// detail page: the list picks, the card opens. All visual response is
/// opacity and content; the geometry the cursor moves over is immovable.
struct MeetingBeamReadout: View {
    let meeting: TalkieObject

    @State private var hoverTime: TimeInterval?
    @State private var hovering = false

    private var digest: MeetingDigestSummary? {
        MeetingDigestSummary.from(json: meeting.assets?.meetingDigestJSON)
    }

    private var notes: MeetingNotesRun? {
        MeetingBeamNotes.run(for: meeting)
    }

    private var pendingStage: String? {
        MeetingCaptureDisplay.beamPendingStage(
            hasDigest: digest != nil,
            transcriptionStatus: meeting.transcriptionStatus,
            hasSpeakerTurns: meeting.assets?.speakerTurns?.isEmpty == false
        )
    }

    var body: some View {
        Button {
            NavigationState.shared.navigateToMeeting(meeting.id)
        } label: {
            readoutContent
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(Rectangle().fill(hovering ? Accent.wash : .clear))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var meetingDisplayTitle: String {
        if MeetingCaptureDisplay.isPlaceholderTitle(meeting.title) {
            return MeetingCaptureDisplay.placeholderHeadline(duration: meeting.duration)
        }
        return meeting.title ?? MeetingCaptureDisplay.placeholderHeadline(duration: meeting.duration)
    }

    private var readoutContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Card head: which meeting this is, when, how big. The identity
            // travels WITH the swap so a change reads as "different meeting",
            // not as text mysteriously rewriting itself.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(meetingDisplayTitle)
                    .font(TypeScale.body)
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                // Laid out permanently, revealed on hover - the card's only
                // hint that it opens the meeting. Reserving the space keeps
                // the dateline from shifting when it appears.
                Text("Open \u{2197}")
                    .font(TypeScale.body)
                    .foregroundStyle(Accent.solid)
                    .opacity(hovering ? 1 : 0)
                Text(cardDateline)
                    .font(HomeTypography.meta.monospacedDigit())
                    .foregroundStyle(Ink.faint)
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                statPair(durationLabel(meeting.duration), "long")
                if let digest {
                    statPair("\(digest.participantCount)", digest.participantCount == 1 ? "voice" : "voices")
                    statPair("\(digest.passages.count)", digest.passages.count == 1 ? "passage" : "passages")
                }
                Spacer(minLength: 8)
                if let digest, !digest.remoteVoices.isEmpty {
                    participantNames(digest)
                }
            }
            .padding(.bottom, 2)

            if let summary = notes?.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
               !summary.isEmpty {
                Text(summary)
                    .font(TypeScale.note)
                    .foregroundStyle(Ink.dim)
                    .lineLimit(2)
            }
            if let decision = notes?.decisions?.first {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\u{25B8}")
                        .font(TypeScale.value)
                        .foregroundStyle(Ink.faint)
                    Text(decision)
                        .font(TypeScale.note)
                        .foregroundStyle(Ink.dim)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 2)

            if let digest {
                MeetingEnergyLine(
                    values: digest.energy.values,
                    duration: digest.duration,
                    hoverTime: $hoverTime
                )
                .frame(height: 20)

                readoutCaption(digest: digest)
            } else if let stage = pendingStage {
                // The trace's slot, spoken instead of drawn. A meeting with no
                // digest is still on the beam; this is the card admitting what
                // it is missing rather than showing empty space.
                Text(stage)
                    .font(HomeTypography.meta)
                    .foregroundStyle(Ink.faint)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // Constant height regardless of which meeting is showing (a sparse
        // meeting must not shrink the card mid-hover) - clipped, top-aligned.
        .frame(height: Self.cardHeight, alignment: .top)
        .clipped()
        // Full strength always: with sticky click-selection the card is
        // never a passive preview - it is the selected meeting, period.
        .animation(.easeOut(duration: 0.12), value: meeting.id)
    }

    /// Sized to the full card: head, stats, two summary lines, a decision,
    /// and the trace. Sparse meetings leave quiet space instead of resizing.
    static let cardHeight: CGFloat = 148

    private var cardDateline: String {
        let day = meeting.createdAt.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let time = meeting.createdAt.formatted(.dateTime.hour().minute())
        return "\(day) \u{00B7} \(time)"
    }

    private func durationLabel(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(Int(seconds.rounded())) sec" }
        return "\(Int((seconds / 60).rounded())) min"
    }

    private func statPair(_ value: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(HomeTypography.meta.monospacedDigit())
                .foregroundStyle(Ink.dim)
            Text(label)
                .font(HomeTypography.meta)
                .foregroundStyle(Ink.faint.opacity(0.75))
        }
    }

    /// Names while they fit, a +count once the room is bigger than the line -
    /// the same identity limit the tape uses for its lanes.
    private func participantNames(_ digest: MeetingDigestSummary) -> some View {
        let named = digest.remoteVoices.prefix(MeetingSpeakerPalette.identityLimit)
        let overflow = digest.remoteVoices.count - named.count
        return HStack(spacing: 4) {
            Text(named.map(\.displayName).joined(separator: ", "))
                .font(HomeTypography.meta)
                .foregroundStyle(Ink.muted)
                .lineLimit(1)
            if overflow > 0 {
                Text("+\(overflow)")
                    .font(TypeScale.value)
                    .foregroundStyle(Ink.faint)
            }
        }
    }

    @ViewBuilder
    private func readoutCaption(digest: MeetingDigestSummary) -> some View {
        if let hoverTime, let passage = digest.passage(at: hoverTime) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(timecode(passage.start))
                    .font(TypeScale.value)
                    .foregroundStyle(Accent.solid)
                Text(passage.title ?? passage.excerpt ?? "")
                    .font(TypeScale.note)
                    .foregroundStyle(Ink.muted)
                    .lineLimit(1)
            }
        } else {
            HStack {
                Text("0:00")
                Spacer(minLength: 0)
                Text(timecode(digest.duration))
            }
            .font(TypeScale.value)
            .foregroundStyle(Ink.faint.opacity(0.7))
        }
    }

    private func timecode(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

// MARK: - Skeleton

/// The beam while its meetings are still on their way from the database.
///
/// It exists because the fetch used to land after everything else on Home and
/// shove the page down under the reader's eyes. The rule it follows is the
/// same one the rest of this card follows: what stands here occupies exactly
/// what the real thing will occupy. Placeholder bars are drawn INSIDE real
/// text line boxes of the real fonts rather than given hand-picked heights, so
/// a skeleton row stays the height of the row it stands in for even after
/// somebody changes a font step.
struct MeetingBeamSkeleton: View {
    /// Matches the beam's display limit so the column arrives at its final
    /// height, not a guess at it.
    let rowCount: Int

    @State private var pulsing = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<rowCount, id: \.self) { index in
                    row(index: index)
                        .overlay(alignment: .top) {
                            if index > 0 {
                                SectionRule(.subtle)
                            }
                        }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            SectionRule(.row, axis: .vertical)

            readout
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        // Slow and shallow, and scoped to the skeleton: a repeating
        // `withAnimation` in onAppear would carry into the column's layout.
        .animation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true), value: pulsing)
        .onAppear { pulsing = true }
    }

    /// Uneven title widths - a column of identical bars reads as a rendering
    /// bug rather than as a list arriving.
    private static let titleWidths: [CGFloat] = [124, 96, 142, 108]

    private var barInk: Color {
        Ink.faint.opacity(pulsing ? 0.20 : 0.09)
    }

    private func row(index: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            bar(width: Self.titleWidths[index % Self.titleWidths.count],
                font: TypeScale.rowTitle)
            Spacer(minLength: 12)
            bar(width: 84, font: .system(size: 11, design: .monospaced))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var readout: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                bar(width: 136, font: TypeScale.rowTitle)
                Spacer(minLength: 8)
                bar(width: 92, font: .system(size: 11, design: .monospaced))
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                bar(width: 44, font: .system(size: 11, weight: .medium, design: .monospaced))
                bar(width: 52, font: .system(size: 11, weight: .medium, design: .monospaced))
                bar(width: 66, font: .system(size: 11, weight: .medium, design: .monospaced))
                Spacer(minLength: 8)
            }
            .padding(.bottom, 2)

            stretchBar(font: TypeScale.note)
            stretchBar(font: TypeScale.note, trailingGap: 72)
            stretchBar(font: TypeScale.note, trailingGap: 138)

            Spacer(minLength: 2)

            // Where the energy trace goes: a flat baseline, because a fake
            // waveform would be a claim about a meeting nobody has read yet.
            ZStack(alignment: .bottom) {
                Color.clear
                Rectangle()
                    .fill(barInk)
                    .frame(height: 1)
            }
            .frame(height: 20)

            HStack(spacing: 0) {
                bar(width: 24, font: .system(size: 11, design: .monospaced))
                Spacer(minLength: 0)
                bar(width: 28, font: .system(size: 11, design: .monospaced))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(height: MeetingBeamReadout.cardHeight, alignment: .top)
    }

    /// A placeholder laid inside the line box of the font it stands in for:
    /// the invisible space sets the height, the overlay draws the bar.
    private func bar(width: CGFloat, font: Font) -> some View {
        Text(" ")
            .font(font)
            .frame(width: width)
            .overlay(
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(barInk)
                    .padding(.vertical, 2)
            )
    }

    /// Same idea, stretched to the column. `trailingGap` shortens the drawn
    /// bar without shortening the box it sits in, which is how a last line
    /// gets to look like a last line.
    private func stretchBar(font: Font, trailingGap: CGFloat = 0) -> some View {
        Text(" ")
            .font(font)
            .frame(maxWidth: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(barInk)
                    .padding(.vertical, 2)
                    .padding(.trailing, trailingGap)
            )
    }
}

// MARK: - The line

/// Engagement over the length of the meeting, as one stroked line.
///
/// Borrows the agent bay's sparkline treatment so Home reads as one visual
/// language, but takes its samples from the digest instead of a seed —
/// `StatSparkline` draws a seeded sine; this draws what actually happened.
///
/// The values arrive on a FIXED scale shared by every meeting: 1 means four or
/// more people trading the floor about eighteen times a minute without a gap,
/// and nothing real reaches it. That is deliberate and it is what makes a list
/// of meetings comparable — a quiet dictation sits visibly lower than an
/// argument instead of both being stretched to full height. The digest also
/// carries `energy.peak` for surfaces that DO want one meeting's own full
/// range; the detail tape is the one that should use it, not this.
private struct MeetingEnergyLine: View {
    let values: [Double]
    let duration: TimeInterval
    @Binding var hoverTime: TimeInterval?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let points = samplePoints(width: w, height: h)

            ZStack(alignment: .topLeading) {
                if points.count > 1 {
                    // Area first, so the stroke sits on top of its own fill.
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: h))
                        for point in points { path.addLine(to: point) }
                        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: h))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            // Quiet wash: the stroke is the signal; the area
                            // under it only grounds the line, so it stays a
                            // ghost rather than a lavender field.
                            colors: [Ink.primary.opacity(0.06), Ink.primary.opacity(0.01)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Path { path in
                        path.move(to: points[0])
                        for point in points.dropFirst() { path.addLine(to: point) }
                    }
                    .stroke(Ink.muted.opacity(0.75), lineWidth: 1)
                }

                if let hoverTime, duration > 0 {
                    let x = w * CGFloat(hoverTime / duration)
                    Rectangle()
                        .fill(Accent.solid.opacity(0.55))
                        .frame(width: 1, height: h)
                        .offset(x: x)
                }
            }
            .contentShape(.rect)
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    guard w > 0, duration > 0 else { return }
                    hoverTime = min(max(0, Double(location.x / w) * duration), duration)
                case .ended:
                    hoverTime = nil
                }
            }
        }
    }

    /// One point per drawn column, keeping the loudest sample in each.
    ///
    /// MAX per column, not mean. This is a peak display: an hour of meeting is
    /// over seventeen hundred samples, and averaging them down to a few hundred
    /// columns turns every column into the same middling value — which is
    /// exactly how the first version of this row managed to smear a real signal
    /// into a grey wire. Anyone tempted to "fix" this to a mean should draw an
    /// hour-long meeting first.
    private func samplePoints(width: CGFloat, height: CGFloat) -> [CGPoint] {
        guard values.count > 1, width > 0 else { return [] }

        // Roughly one column per 3 points of width; more is noise at this size.
        let columns = max(Int(width / 3), 8)
        let scaled: [Double]
        if values.count <= columns {
            scaled = values
        } else {
            let per = Double(values.count) / Double(columns)
            scaled = (0..<columns).map { index in
                let from = Int(Double(index) * per)
                let to = max(Int(Double(index + 1) * per), from + 1)
                return values[from..<min(to, values.count)].max() ?? 0
            }
        }

        let step = width / CGFloat(max(scaled.count - 1, 1))
        return scaled.enumerated().map { index, value in
            CGPoint(x: CGFloat(index) * step, y: height - CGFloat(value) * height)
        }
    }
}
