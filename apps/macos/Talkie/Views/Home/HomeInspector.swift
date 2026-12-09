import AppKit
import SwiftUI
import TalkieKit

struct HomeInspector: View {
    @Environment(\.navigationState) private var navigation
    let snapshot: TalkieHomeSnapshot
    let meetings: [TalkieObject]
    let isLoaded: Bool
    let workflowRuns: [WorkflowRunModel]
    let successfulWorkflowRunsToday: Int
    let width: CGFloat
    @Binding var selectedMeetingID: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HomeInspectorSection(title: "This week", detail: weekRangeLabel) { weekReadouts }
                HomeInspectorSection(
                    title: "Activity",
                    detail: activityDetail
                ) {
                    HomeActivityBars(days: activityDays)
                }
                meetingsInspector
                workflowsInspector
            }
        }
        .scrollIndicators(.never)
        .background(Surface.canvas)
    }

    /// As many weeks as fit the inspector at about 12 pt a cell, so the grid
    /// fills the column's width at a steady height and gains weeks as the
    /// inspector widens. Derived from the committed width, not measured, so
    /// layout never feeds back into state.
    private var activityWeeks: Int {
        let width = width - 2 * Gutter.column
        return max(Int((width + 2) / 14), 1)
    }

    private var activityDays: [Int] {
        Array(snapshot.dailyDictations.suffix(activityWeeks * 7))
    }

    private var activityDetail: String {
        let days = activityDays
        let total = days.reduce(0, +)
        return total == 0 ? "None yet" : "\(total.formatted()) in \((days.count + 6) / 7) weeks"
    }

    private var weekRangeLabel: String {
        let today = Calendar.current.startOfDay(for: Date())
        let start = Calendar.current.date(byAdding: .day, value: -6, to: today) ?? today
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        return "\(start.formatted(style)) – \(today.formatted(style))"
    }

    private var weekReadouts: some View {
        let today = ["dictation", "memo", "note", "meeting", "capture"].reduce(0) { $0 + snapshot.todayCounts[$1, default: 0] }
        let words = snapshot.weekDictationWords
        let seconds = snapshot.weekDictationSeconds
        let wpm = seconds >= 30 ? (Double(words) / seconds * 60).rounded().formatted() : "—"
        return HStack(spacing: 0) {
            HomeReadout(value: today.formatted(), label: "today")
            Hairline(axis: .vertical).padding(.vertical, 8)
            HomeReadout(value: snapshot.weekCounts["dictation", default: 0].formatted(), label: "dictations")
            Hairline(axis: .vertical).padding(.vertical, 8)
            HomeReadout(value: words.formatted(.number.notation(.compactName)), label: "words")
            Hairline(axis: .vertical).padding(.vertical, 8)
            HomeReadout(value: wpm, label: "wpm")
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Surface.pane, in: RoundedRectangle(cornerRadius: 5))
        .overlay(HairlineBorder(cornerRadius: 5, color: Stroke.subtle))
    }

    @ViewBuilder
    private var meetingsInspector: some View {
        let meetings = Array(meetings.prefix(4))
        HomeInspectorSection(
            title: "Meetings",
            link: meetings.isEmpty ? nil : HomeSectionLink(label: "All") { navigation.navigate(to: .recordings) }
        ) {
            if let meeting = meetings.first(where: { $0.id == selectedMeetingID }) ?? meetings.first {
                VStack(alignment: .leading, spacing: 8) {
                    HomeMeetingCard(meeting: meeting)
                        .background(Surface.pane)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(HairlineBorder(cornerRadius: 5, color: Stroke.subtle))
                    if meetings.count > 1 {
                        VStack(spacing: 0) {
                            ForEach(meetings) { item in
                                MeetingBeamRow(meeting: item, isSelected: item.id == meeting.id) {
                                    selectedMeetingID = item.id
                                }
                                .overlay(alignment: .top) {
                                    if item.id != meetings.first?.id { Hairline() }
                                }
                            }
                        }
                        // The list runs to the inspector's edges, so the
                        // selection stripe and wash do too.
                        .padding(.horizontal, -Gutter.column)
                    }
                }
            } else if isLoaded {
                Text("No meetings yet. Talkie records one when a call starts.")
                    .font(TypeScale.note)
                    .foregroundStyle(Ink.faint)
            }
        }
    }

    private var workflowsInspector: some View {
        let runs = Array(workflowRuns.prefix(4))
        let today = successfulWorkflowRunsToday
        return HomeInspectorSection(
            title: "Workflows",
            detail: today > 0 ? "\(today) today" : nil,
            link: HomeSectionLink(label: "All") { navigation.navigate(to: .workflows) }
        ) {
            if runs.isEmpty {
                HStack(spacing: 6) {
                    Text("No runs yet.")
                        .foregroundStyle(Ink.faint)
                    Button("Build one") { navigation.navigate(to: .workflows) }
                        .buttonStyle(.plain)
                        .foregroundStyle(Accent.solid)
                }
                .font(TypeScale.note)
            } else {
                VStack(spacing: 0) {
                    ForEach(runs) { run in
                        HomeWorkflowRow(run: run)
                            .overlay(alignment: .top) {
                                if run.id != runs.first?.id { Hairline() }
                            }
                    }
                }
            }
        }
    }

}

// MARK: - Inspector

private struct HomeInspectorSection<Content: View>: View {
    let title: String
    var detail: String?
    var link: HomeSectionLink?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The shared section header; detail and link trail it.
            SectionHeader(title) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let detail {
                        Text(detail)
                            .font(TypeScale.caption.monospacedDigit())
                            .foregroundStyle(Ink.faint)
                    }
                    if let link { HomeLinkButton(link: link) }
                }
            }
            content
        }
        .padding(.horizontal, Gutter.column)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

/// The shared stat idiom at pane scale, padded for the readout strip.
private struct HomeReadout: View {
    let value: String
    let label: String

    var body: some View {
        StatReadout(value, label: label, scale: .compact)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HomeWorkflowRow: View {
    let run: WorkflowRunModel
    @Environment(\.navigationState) private var navigation
    @State private var hovering = false

    var body: some View {
        Button {
            navigation.navigate(to: .workflows, params: ["workflowId": run.workflowId.uuidString])
        } label: {
            HStack(spacing: 8) {
                Image(systemName: run.workflowIcon ?? "bolt")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Ink.faint)
                    .frame(width: 14)
                Text(run.workflowName)
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(hovering ? Accent.solid : Ink.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(HomeActivityTable.when(run.runDate, withDay: true))
                    .font(HomeTypography.meta.monospacedDigit())
                    .foregroundStyle(Ink.faint)
            }
            .frame(height: 26)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// The selected meeting at inspector width: title, a mono dateline, one lane
/// per voice from the speaker turns, and the first line of notes.
private struct HomeMeetingCard: View {
    let meeting: TalkieObject
    @Environment(\.navigationState) private var navigation

    @State private var hovering = false

    private struct Lane: Identifiable {
        let id: String
        let label: String
        let color: Color
        let spans: [ClosedRange<Double>]
    }

    private var turns: [MeetingSpeakerTurn] { meeting.assets?.speakerTurns ?? [] }

    private var lanes: [Lane] {
        let tints = MeetingSpeakerPalette.tints(for: turns)
        var spoken: [String: Double] = [:]
        for turn in turns { spoken[turn.speakerID, default: 0] += max(0, turn.end - turn.start) }
        let order = spoken.keys.sorted {
            if ($0 == "local") != ($1 == "local") { return $0 == "local" }
            return spoken[$0, default: 0] > spoken[$1, default: 0]
        }
        let kept = Array(order.prefix(MeetingSpeakerPalette.identityLimit + 1))
        return kept.map { id in
            let own = turns.filter { $0.speakerID == id }
            return Lane(
                id: id,
                label: id == "local" ? "You" : (own.first?.speakerLabel ?? id),
                color: tints[id] ?? Ink.faint,
                spans: own.map { $0.start...max($0.start, $0.end) }
            )
        }
    }

    private var span: Double {
        max(meeting.duration, turns.map(\.end).max() ?? 0, 1)
    }

    private var dateline: String {
        let day = meeting.createdAt.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let time = meeting.createdAt.formatted(.dateTime.hour().minute())
        let minutes = meeting.duration < 60 ? "\(Int(meeting.duration.rounded())) sec" : "\(Int((meeting.duration / 60).rounded())) min"
        let speakerCount = MeetingSpeakerPalette.speakerCount(in: turns)
        return [day, time, minutes, speakerCount > 0 ? "\(speakerCount) \(speakerCount == 1 ? "voice" : "voices")" : nil]
            .compactMap { $0 }
            .joined(separator: " \u{00B7} ")
    }

    private var title: String {
        if MeetingCaptureDisplay.isPlaceholderTitle(meeting.title) {
            return MeetingCaptureDisplay.placeholderHeadline(duration: meeting.duration)
        }
        return meeting.title ?? MeetingCaptureDisplay.placeholderHeadline(duration: meeting.duration)
    }

    var body: some View {
        Button { navigation.navigateToMeeting(meeting.id) } label: {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(TypeScale.body)
                        .foregroundStyle(Ink.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(dateline)
                        .font(HomeTypography.meta.monospacedDigit())
                        .foregroundStyle(Ink.faint)
                        .lineLimit(1)
                }
                if lanes.isEmpty {
                    Text(MeetingCaptureDisplay.beamPendingStage(
                        hasDigest: meeting.assets?.meetingDigestJSON != nil,
                        transcriptionStatus: meeting.transcriptionStatus,
                        hasSpeakerTurns: false
                    ) ?? "No speaker turns")
                        .font(HomeTypography.meta)
                        .foregroundStyle(Ink.faint)
                } else {
                    VStack(spacing: 4) {
                        ForEach(lanes) { lane in
                            HStack(spacing: 8) {
                                Text(lane.label)
                                    .font(HomeTypography.meta)
                                    .foregroundStyle(Ink.muted)
                                    .lineLimit(1)
                                    .frame(width: 64, alignment: .leading)
                                laneTrack(lane)
                            }
                        }
                    }
                }
                if let summary = MeetingBeamNotes.run(for: meeting)?.summary?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                    Text(summary)
                        .font(TypeScale.note)
                        .foregroundStyle(Ink.dim)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(Rectangle().fill(hovering ? Accent.wash : .clear))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: meeting.id)
    }

    private func laneTrack(_ lane: Lane) -> some View {
        let total = span
        return Canvas { context, size in
            context.fill(Path(CGRect(x: 0, y: size.height / 2 - 0.5, width: size.width, height: 1)), with: .color(Stroke.subtle))
            for range in lane.spans {
                let x = range.lowerBound / total * size.width
                let w = max(1.5, (range.upperBound - range.lowerBound) / total * size.width)
                context.fill(Path(roundedRect: CGRect(x: x, y: 1, width: w, height: size.height - 2), cornerRadius: 1), with: .color(lane.color))
            }
        }
        .frame(height: 8)
    }
}
