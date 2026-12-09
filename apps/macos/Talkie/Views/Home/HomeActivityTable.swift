import AppKit
import SwiftUI
import TalkieKit

struct HomeFilterTab: View {
    let label: String
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(isOn ? TypeScale.channel : TypeScale.chrome)
                .foregroundStyle(isOn ? Ink.primary : (hovering ? Ink.dim : Ink.faint))
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if isOn { Rectangle().fill(Accent.solid).frame(height: 1) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Column widths shared by the header and the rows. Title takes the rest.
private enum HomeColumn {
    static let app: CGFloat = 120
    static let words: CGFloat = 60
    static let length: CGFloat = 52
    static let when: CGFloat = 76
}

/// The activity stream as a table: day group rows, 26 pt rows, tabular numbers.
struct HomeActivityTable: View {
    let items: [HomeActivityItem]
    var presentation: HomeRowPresentation = .current
    var starters: [HomeStarter] = []
    var emptyNote: String?

    private struct Day: Identifiable {
        let id: Date
        var items: [HomeActivityItem]
    }

    private var days: [Day] {
        var out: [Day] = []
        let calendar = Calendar.current
        for item in items {
            let day = calendar.startOfDay(for: item.date)
            if out.last?.id == day { out[out.count - 1].items.append(item) } else { out.append(Day(id: day, items: [item])) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if items.isEmpty {
                        groupLabel(starters.isEmpty ? "Nothing yet" : "Start here")
                        ForEach(starters) { HomeStarterRow(starter: $0, presentation: presentation) }
                        if let emptyNote {
                            Text(emptyNote)
                                .font(TypeScale.caption)
                                .foregroundStyle(Ink.faint)
                                .padding(.horizontal, Gutter.column + presentation.kindColumnWidth)
                                .padding(.vertical, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    ForEach(days) { day in
                        groupLabel(Self.dayLabel(day.id))
                        ForEach(day.items) { item in
                            HomeActivityRow(item: item, presentation: presentation)
                        }
                    }
                }
            }
            .scrollIndicators(.automatic)
        }
        .background(Surface.pane)
    }

    /// A day header is a label, not a readout: sans, a step below rows.
    private func groupLabel(_ text: String) -> some View {
        Text(text)
            .font(TypeScale.caption.weight(.medium))
            .foregroundStyle(Ink.subtle)
            .padding(.horizontal, Gutter.column)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
            .background(Surface.canvas.opacity(0.6))
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text(presentation.showsKindWord ? "Kind" : "").frame(width: presentation.kindColumnWidth, alignment: .leading)
            Text("Title").frame(maxWidth: .infinity, alignment: .leading)
            Text("App").frame(width: HomeColumn.app, alignment: .leading)
            Text("Words").frame(width: HomeColumn.words, alignment: .trailing)
            Text("Length").frame(width: HomeColumn.length, alignment: .trailing)
            Text("When").frame(width: HomeColumn.when, alignment: .trailing)
        }
        // Column names are words: sans caption. Mono stays on the values.
        .font(TypeScale.caption)
        .foregroundStyle(Ink.faint)
        .padding(.horizontal, Gutter.column)
        .frame(height: 22)
        .background(Surface.pane)
    }

    static func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        let date = day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        if calendar.isDateInToday(day) { return "Today · \(date)" }
        if calendar.isDateInYesterday(day) { return "Yesterday · \(date)" }
        return date
    }

    /// Time today; weekday and time this week; the date before that.
    static func when(_ date: Date, withDay: Bool = false) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if !withDay || calendar.isDateInToday(date) { return time }
        if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

private struct HomeActivityRow: View {
    let item: HomeActivityItem
    let presentation: HomeRowPresentation
    @Environment(\.isCommandKeyHeld) private var isCommandKeyHeld
    @State private var hovering = false

    var body: some View {
        Button(action: item.open) {
            HStack(spacing: 0) {
                kindCell.frame(width: presentation.kindColumnWidth, alignment: .leading)
                titleCell.frame(maxWidth: .infinity, alignment: .leading)
                appCell.frame(width: HomeColumn.app, alignment: .leading)
                number(item.wordCount.map { $0.formatted() }).frame(width: HomeColumn.words, alignment: .trailing)
                number(item.duration.map(Self.length)).frame(width: HomeColumn.length, alignment: .trailing)
                number(HomeActivityTable.when(item.date)).frame(width: HomeColumn.when, alignment: .trailing)
            }
            .padding(.horizontal, Gutter.column)
            .frame(height: 26)
            .contentShape(.rect)
        }
        .buttonStyle(HomeRowButtonStyle(hovering: hovering))
        .onHover { hovering = $0 }
        .contextMenu {
            ForEach(item.menu) { entry in
                Button(role: entry.isDestructive ? .destructive : nil, action: entry.action) {
                    Label(entry.label, systemImage: entry.systemImage)
                }
            }
        }
    }

    private var kindCell: some View {
        HStack(spacing: 7) {
            if isCommandKeyHeld, let n = item.shortcut {
                HomeShortcutBadge(text: "⌘\(n)")
            } else {
                HomeKindLabel(kind: item.kind, style: presentation)
            }
        }
    }

    private var titleCell: some View {
        HStack(spacing: 8) {
            if let url = item.thumbnail {
                HomeThumbnail(url: url).frame(width: 22, height: 14)
            }
            Text("\(Text(item.title).foregroundStyle(hovering ? Ink.primary : Ink.dim))\(Text(item.detail.map { "  \($0)" } ?? "").foregroundStyle(Ink.subtle))")
                .font(TypeScale.body)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.trailing, 12)
    }

    @ViewBuilder
    private var appCell: some View {
        if item.app?.name?.isEmpty != false, let speakerCount = item.speakerCount {
            // Starts where an app's name starts, past the 13 pt icon slot.
            Text("\(speakerCount) \(speakerCount == 1 ? "voice" : "voices")")
                .font(HomeTypography.meta)
                .foregroundStyle(Ink.muted)
                .lineLimit(1)
                .padding(.leading, 19)
        } else if let app = item.app, let name = app.name, !name.isEmpty {
            HStack(spacing: 6) {
                HomeAppMark(context: app, size: 13)
                Text(name)
                    .font(HomeTypography.meta)
                    .foregroundStyle(Ink.muted)
                    .lineLimit(1)
            }
        } else {
            Text("—").font(HomeTypography.meta).foregroundStyle(Ink.subtle)
        }
    }

    /// Counts, lengths and times: sans with tabular digits, so "12:40 PM"
    /// keeps AM/PM in the text face and columns still align.
    private func number(_ value: String?) -> some View {
        Text(value ?? "—")
            .font(TypeScale.caption.monospacedDigit())
            .foregroundStyle(value == nil ? Ink.subtle : Ink.muted)
            .lineLimit(1)
    }

    static func length(_ seconds: Double) -> String { TimeFormat.length(seconds) }
}

/// The kind cell: a mark in a fixed slot, then the kind word, so the word
/// starts at one x on every row.
private struct HomeKindLabel: View {
    let kind: HomeActivityItem.Kind
    let style: HomeRowPresentation

    var body: some View {
        HStack(spacing: style.drawsGlyph ? 6 : 7) {
            if style.drawsGlyph {
                HomeKindGlyph(kind: kind)
            } else {
                HomeKindMark(kind: kind, tinted: style == .tint)
            }
            if style.showsKindWord {
                Text(kind.rawValue)
                    .font(HomeTypography.meta)
                    .foregroundStyle(Ink.faint)
            }
        }
        .help(style.showsKindWord ? "" : kind.rawValue.capitalized)
    }
}

/// The kind's glyph in a 16 pt slot; only dictation takes the accent.
private struct HomeKindGlyph: View {
    let kind: HomeActivityItem.Kind

    var body: some View {
        Image(systemName: kind.systemImageName)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(kind == .dictation ? Accent.solid : Ink.muted)
            .frame(width: 16, height: 14)
    }
}

private struct HomeKindMark: View {
    let kind: HomeActivityItem.Kind
    var tinted = false

    var body: some View {
        Group {
            if tinted {
                switch kind {
                case .dictation: RoundedRectangle(cornerRadius: 1.5).fill(Accent.solid)
                case .meeting: RoundedRectangle(cornerRadius: 1.5).fill(Positive.solid)
                case .memo: RoundedRectangle(cornerRadius: 1.5).strokeBorder(Accent.solid, lineWidth: 1)
                case .note: RoundedRectangle(cornerRadius: 1.5).fill(Ink.muted)
                case .capture: RoundedRectangle(cornerRadius: 1.5).strokeBorder(Ink.faint, lineWidth: 1)
                }
            } else {
                switch kind {
                case .dictation: RoundedRectangle(cornerRadius: 1.5).fill(Accent.solid)
                case .meeting: RoundedRectangle(cornerRadius: 1.5).fill(Ink.muted)
                case .memo: RoundedRectangle(cornerRadius: 1.5).strokeBorder(Ink.muted, lineWidth: 1)
                case .note: RoundedRectangle(cornerRadius: 1.5).fill(Ink.subtle)
                case .capture: RoundedRectangle(cornerRadius: 1.5).strokeBorder(Ink.subtle, lineWidth: 1)
                }
            }
        }
        .frame(width: tinted ? 7 : 6, height: tinted ? 7 : 6)
    }
}

/// A first-run row in the table's own columns: the kind it makes, what to
/// do, and the shortcut where the time would sit.
private struct HomeStarterRow: View {
    let starter: HomeStarter
    let presentation: HomeRowPresentation
    @State private var hovering = false

    var body: some View {
        Button(action: starter.action) {
            HStack(spacing: 0) {
                HomeKindLabel(kind: starter.kind, style: presentation)
                    .frame(width: presentation.kindColumnWidth, alignment: .leading)
                Text(starter.label)
                    .font(TypeScale.body)
                    .foregroundStyle(hovering ? Accent.solid : Ink.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(starter.keys)
                    .font(TypeScale.value)
                    .foregroundStyle(Ink.faint)
            }
            .padding(.horizontal, Gutter.column)
            .frame(height: 26)
            .contentShape(.rect)
        }
        .buttonStyle(HomeRowButtonStyle(hovering: hovering))
        .onHover { hovering = $0 }
    }
}
