//
//  LibraryEmptyState.swift
//  Talkie
//
//  The Library "no-selection" detail pane.
//
//  With items in scope it summarises the newest active day: how much was
//  spoken, a week-by-hour activity grid, the apps the words went to (real icons,
//  bars by share), and the latest item read in full. It does not repeat
//  the list beside it.
//
//  Everything derives from the passed-in `items`, the list's visible
//  (scope-filtered) set, so ALL / Captures / Memos adapt for free.
//
//  When the scope has no items, the pane shows the genuine zero-state —
//  a quiet, inviting canvas — instead of a sad placeholder.
//

import SwiftUI
import AppKit
import ImageIO
import TalkieKit

struct LibraryEmptyState: View {
    /// Items from the newest active day, preselected off the main actor.
    let items: [TalkieObject]
    var week: [TalkieDayActivity] = []
    let day: Date?
    let libraryCount: Int
    let mediaSnapshots: [UUID: TalkieObjectMediaSnapshot]
    var filter: RecordingTypeFilter = .all
    var onSelectRecording: (UUID) -> Void = { _ in }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                Group {
                    if libraryCount == 0 {
                        EmptyInvite(filter: filter)
                            .frame(maxWidth: .infinity, minHeight: max(360, geo.size.height - 8))
                    } else {
                        OverviewDigest(
                            items: items,
                            week: week,
                            day: day ?? Date(),
                            isToday: day.map { Calendar.current.isDateInToday($0) } ?? true,
                            filter: filter,
                            libraryCount: libraryCount,
                            mediaSnapshots: mediaSnapshots,
                            width: geo.size.width,
                            onSelect: onSelectRecording
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: - Item classification

private enum ItemKind { case capture, voice, note }

private func kind(of item: TalkieObject) -> ItemKind {
    switch item.type {
    case .capture, .selection: return .capture
    case .note: return .note
    default:
        if item.duration > 0 || item.isDictation || item.isMemo || item.hasAudio { return .voice }
        return .note
    }
}

private func sourceLabel(
    _ item: TalkieObject,
    mediaSnapshot: TalkieObjectMediaSnapshot?
) -> String {
    if let app = mediaSnapshot?.metadata?.app?.name, !app.isEmpty { return app }
    return item.source.displayName
}

// MARK: - Overview digest
// The day at a glance, not a second copy of the list: how much was said,
// when, where it went, and the latest item read in full. The list beside
// it already carries every row.

private struct OverviewDigest: View {
    let items: [TalkieObject]
    let week: [TalkieDayActivity]
    let day: Date
    let isToday: Bool
    let filter: RecordingTypeFilter
    let libraryCount: Int
    let mediaSnapshots: [UUID: TalkieObjectMediaSnapshot]
    let width: CGFloat
    let onSelect: (UUID) -> Void

    private var padX: CGFloat { width < 560 ? Gutter.column : Gutter.page }
    private var sorted: [TalkieObject] { items.sorted { $0.createdAt > $1.createdAt } }

    private var spokenSeconds: Double { items.reduce(0) { $0 + max(0, $1.duration) } }
    private var words: Int { items.reduce(0) { $0 + $1.wordCount } }

    private var apps: [AppTally] {
        var map: [String: AppTally] = [:]
        for item in items {
            let app = mediaSnapshots[item.id]?.metadata?.app
            let name = sourceLabel(item, mediaSnapshot: mediaSnapshots[item.id])
            var tally = map[name] ?? AppTally(name: name, bundleID: app?.bundleId, count: 0, words: 0)
            tally.count += 1
            tally.words += item.wordCount
            if tally.bundleID == nil { tally.bundleID = app?.bundleId }
            map[name] = tally
        }
        return map.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    var body: some View {
        let tallies = apps
        VStack(alignment: .leading, spacing: 0) {
            specLabel("\(filter == .all ? "Library" : filter.label) · \(isToday ? "Today" : dayOfWeek(day))")

            Text(longDate(day))
                .textRole(.title)
                .foregroundStyle(Ink.primary)
                .padding(.top, 10)

            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Figure(value: TimeFormat.spelled(spokenSeconds), label: "Spoken")
                Figure(value: words.formatted(), label: "Words")
                Figure(value: "\(items.count)", label: items.count == 1 ? "Item" : "Items")
                Figure(value: "\(tallies.count)", label: tallies.count == 1 ? "App" : "Apps")
            }
            .padding(.top, 22)

            if !week.isEmpty {
                sectionRule("Last 7 days · by hour")
                    .padding(.top, 30)
                ActivityGrid(week: week, width: width - padX * 2)
                    .padding(.top, 14)
            }

            sectionRule("Where it went")
                .padding(.top, 30)
            VStack(spacing: 2) {
                let maxCount = max(1, tallies.first?.count ?? 1)
                ForEach(tallies.prefix(8), id: \.name) { tally in
                    AppTallyRow(tally: tally, fraction: CGFloat(tally.count) / CGFloat(maxCount))
                }
            }
            .padding(.top, 10)

            if let latest = sorted.first {
                sectionRule("Latest")
                    .padding(.top, 30)
                LatestItem(
                    item: latest,
                    mediaSnapshot: mediaSnapshots[latest.id],
                    onTap: { onSelect(latest.id) }
                )
                .padding(.top, 12)
            }
        }
        .padding(.horizontal, padX)
        .padding(.vertical, 32)
    }

    /// The shared section header over a hairline.
    private func sectionRule(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(text)
            Rectangle().fill(Stroke.subtle).frame(height: 0.5)
        }
    }

}

private struct AppTally {
    let name: String
    var bundleID: String?
    var count: Int
    var words: Int
}

/// The shared stat idiom, one column of the day's figures.
private struct Figure: View {
    let value: String
    let label: String

    var body: some View {
        StatReadout(value, label: label)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// App icon, name, a bar sized by share of the day, then count and words.
private struct AppTallyRow: View {
    let tally: AppTally
    let fraction: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            AppMark(bundleID: tally.bundleID, appName: tally.name, glyph: "doc.text", size: 18)

            Text(tally.name)
                .textRole(.rowTitle)
                .foregroundStyle(Ink.dim)
                .lineLimit(1)
                .frame(width: 96, alignment: .leading)

            GeometryReader { geo in
                Capsule()
                    .fill(Accent.solid.opacity(0.55))
                    .frame(width: max(4, geo.size.width * fraction), height: 4)
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 18)

            Text("\(tally.count)")
                .font(TypeScale.chrome)
                .monospacedDigit()
                .foregroundStyle(Ink.muted)
                .frame(width: 24, alignment: .trailing)
            Text(tally.words > 0 ? "\(tally.words.formatted())w" : "—")
                .font(TypeScale.chrome)
                .monospacedDigit()
                .foregroundStyle(Ink.faint)
                .frame(width: 52, alignment: .trailing)
        }
        .padding(.vertical, 4)
    }
}

/// The newest item, read in full: its app, title and time, then the
/// text itself. Opens the item on click.
private struct LatestItem: View {
    let item: TalkieObject
    let mediaSnapshot: TalkieObjectMediaSnapshot?
    let onTap: () -> Void
    @State private var hovered = false

    private var title: String {
        if let t = item.title, !t.isEmpty { return t }
        return "Untitled \(item.type.displayName)"
    }

    private var excerpt: String? {
        let text = (item.text ?? item.transcriptPreview ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    AppMark(
                        bundleID: mediaSnapshot?.metadata?.app?.bundleId,
                        appName: mediaSnapshot?.metadata?.app?.name,
                        glyph: "doc.text",
                        size: 16
                    )
                    Text(sourceLabel(item, mediaSnapshot: mediaSnapshot))
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.muted)
                    Text("·").foregroundStyle(Ink.subtle)
                    Text(item.type.displayName)
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.faint)
                    Spacer(minLength: 8)
                    Text(timeOfDay(item.createdAt))
                        .font(TypeScale.chrome)
                        .monospacedDigit()
                        .foregroundStyle(Ink.faint)
                }
                if let asset = mediaSnapshot?.primaryMedia {
                    OverviewCaptureThumb(media: asset)
                        .frame(height: 160)
                } else if let excerpt {
                    Text(excerpt)
                        .textRole(.reading)
                        .lineSpacing(4)
                        .foregroundStyle(Ink.primary)
                        .lineLimit(6)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(title)
                        .textRole(.rowTitle, weight: .medium)
                        .foregroundStyle(Ink.primary)
                }
            }
            // Sits under the Latest rule like the rows above it; hover
            // is the only fill.
            .padding(.vertical, 10)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Surface.paneHover : Color.clear)
            )
            .padding(.horizontal, -8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    private func timeOfDay(_ date: Date) -> String {
        TimeFormat.clock(date)
    }
}

/// A small sentence-case label above the page title. Words, so sans.
private func specLabel(_ text: String) -> some View {
    Text(text)
        .textRole(.caption, weight: .medium)
        .foregroundStyle(Ink.faint)
        .lineLimit(1)
}

// MARK: - Activity grid
// The week's shape: seven day rows by 24 hour columns, each cell shaded by
// how many items landed in that hour. Empty hours keep a faint cell so a
// quiet day still reads as a day. The newest day's label is lit.

/// Shared by the Library week grid and Home's streak grid so both read the
/// same: a faint empty cell, then four steps of trace by share of the peak.
enum ActivityShade {
    /// 0 for an empty cell, 1–4 by share of the busiest cell.
    static func level(_ count: Int, max maxCount: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(4, Int((Double(count) / Double(max(maxCount, 1)) * 4).rounded(.up)))
    }

    static func fill(_ level: Int) -> Color {
        switch level {
        case 0: return Ink.primary.opacity(0.06)
        case 1: return Accent.solid.opacity(0.32)
        case 2: return Accent.solid.opacity(0.52)
        case 3: return Accent.solid.opacity(0.74)
        default: return Accent.solid
        }
    }
}

private struct ActivityGrid: View {
    let week: [TalkieDayActivity]
    let width: CGFloat

    private let labelWidth: CGFloat = 34
    private let gap: CGFloat = 3
    private let axisHeight: CGFloat = 24

    private var cell: CGFloat {
        min(22, max(6, ((width - labelWidth - gap * 23) / 24).rounded(.down)))
    }

    private var height: CGFloat {
        CGFloat(week.count) * cell + CGFloat(max(week.count - 1, 0)) * gap + axisHeight
    }

    private static func level(_ count: Int, max maxCount: Int) -> Int {
        ActivityShade.level(count, max: maxCount)
    }

    private static func fill(_ level: Int) -> Color {
        ActivityShade.fill(level)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Canvas { ctx, _ in
                let c = cell
                let maxCount = week.flatMap(\.hours).max() ?? 0
                for (row, day) in week.enumerated() {
                    let y = CGFloat(row) * (c + gap)
                    let isLast = row == week.count - 1
                    ctx.draw(
                        Text(Self.weekday(day.day))
                            .font(TypeScale.caption.weight(isLast ? .medium : .regular))
                            .foregroundStyle(isLast ? Ink.primary : Ink.faint),
                        at: CGPoint(x: 0, y: y + c / 2),
                        anchor: .leading
                    )
                    for hour in 0..<24 {
                        let x = labelWidth + CGFloat(hour) * (c + gap)
                        let rect = CGRect(x: x, y: y, width: c, height: c)
                        ctx.fill(
                            Path(roundedRect: rect, cornerRadius: min(3, c / 4), style: .continuous),
                            with: .color(Self.fill(Self.level(day.hours[hour], max: maxCount)))
                        )
                    }
                }
                let axisY = CGFloat(week.count) * (c + gap) + 6
                for hour in stride(from: 0, to: 24, by: 6) {
                    let x = labelWidth + CGFloat(hour) * (c + gap)
                    ctx.draw(
                        Text(String(format: "%02d", hour))
                            .font(TypeScale.chrome.monospacedDigit())
                            .foregroundStyle(Ink.subtle),
                        at: CGPoint(x: x, y: axisY),
                        anchor: .topLeading
                    )
                }
            }
            .frame(height: height)

            HStack(spacing: 4) {
                Spacer(minLength: 0)
                Text("less")
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Self.fill(level))
                        .frame(width: 9, height: 9)
                }
                Text("more")
            }
            .font(TypeScale.caption)
            .foregroundStyle(Ink.subtle)
        }
    }

    private static func weekday(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "EEE"
        return f.string(from: date)
    }
}

// MARK: - Capture thumbnail (real screenshot, async + cached)

private struct OverviewCaptureThumb: View {
    let media: CaptureMediaAsset
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Surface.canvasAlt)

            if let image {
                Image(nsImage: image)
                    .interpolation(.medium)
                    .resizable()
                    .scaledToFit()
                    .padding(5)
            } else {
                Image(systemName: media.isVideo ? "play.rectangle" : "photo")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Ink.subtle)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Stroke.normal, lineWidth: 0.6)
        )
        .overlay(alignment: .topTrailing) {
            if media.isVideo {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(radius: 1)
                    .padding(6)
            }
        }
        .shadow(color: Ink.primary.opacity(0.08), radius: 3, y: 1.5)
        .task(id: media.url.path) { await load() }
    }

    private func load() async {
        let key = media.url.path as NSString
        if let cached = overviewThumbCache.object(forKey: key) {
            image = cached; return
        }
        let loaded: NSImage?
        switch media {
        case .image(let url):
            loaded = await downsampleImage(url, maxPixel: 480)
        case .video(let url):
            loaded = await VideoFrameThumbnailer.thumbnailAsync(for: url, maxSize: 480)
        }
        guard !Task.isCancelled else { return }
        if let loaded { overviewThumbCache.setObject(loaded, forKey: key) }
        image = loaded
    }
}

private let overviewThumbCache: NSCache<NSString, NSImage> = {
    let c = NSCache<NSString, NSImage>()
    c.countLimit = 60
    return c
}()

private func downsampleImage(_ url: URL, maxPixel: Int) async -> NSImage? {
    await Task.detached(priority: .utility) { () -> NSImage? in
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }.value
}

// MARK: - Empty invite (true zero-state)

private struct EmptyInvite: View {
    let filter: RecordingTypeFilter

    private var noun: String {
        switch filter {
        case .all: return ""
        case .memos: return "memos"
        case .meetings: return "meetings"
        case .dictations: return "dictations"
        case .captures: return "captures"
        case .notes: return "notes"
        }
    }

    private var headline: String {
        noun.isEmpty ? "Nothing here yet." : "No \(noun) yet."
    }

    private var subtitle: String {
        switch filter {
        case .all: return "Your memos, dictations, notes, and captures will collect here as you go."
        case .captures: return "Screenshots and clips you take will collect here."
        case .notes: return "Notes you write or promote will collect here."
        default: return "Recordings you make will collect here."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Library")
                .font(TypeScale.eyebrow)
                .foregroundStyle(Ink.faint)

            // Tape at rest — the signature held quiet.
            ZStack {
                Rectangle()
                    .fill(Accent.solid.opacity(0.45))
                    .frame(width: 220, height: 1.5)
                Circle()
                    .fill(Surface.canvas)
                    .frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(Ink.dim, lineWidth: 1.5))
            }
            .frame(height: 30)
            .padding(.top, 26)
            .padding(.bottom, 30)

            Text(headline)
                .textRole(.title)
                .foregroundStyle(Ink.dim)

            Text(subtitle)
                .font(TypeScale.body)
                .foregroundStyle(Ink.faint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .padding(.top, 12)

            HStack(spacing: 12) {
                StartChip(glyph: "largecircle.fill.circle", label: "Record", hint: "⌘N", primary: true)
                StartChip(glyph: "square.dashed", label: "Capture", hint: "⇧⌘4", primary: false)
            }
            .padding(.top, 30)

            Text("Or press the Talkie pill anytime")
                .font(TypeScale.chrome)
                .foregroundStyle(Ink.subtle)
                .padding(.top, 40)
        }
        .frame(maxWidth: .infinity)
        .padding(40)
    }
}

private struct StartChip: View {
    let glyph: String
    let label: String
    let hint: String
    let primary: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: glyph)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(primary ? Ink.dim : Ink.faint)
            Text(label)
                .textRole(.rowTitle, weight: .medium)
                .foregroundStyle(Color.primary)
            Text(hint)
                .font(TypeScale.value)
                .foregroundStyle(Ink.subtle)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(primary ? Accent.wash : Surface.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(primary ? Accent.solid.opacity(0.28) : Stroke.normal, lineWidth: 0.6)
        )
    }
}

// MARK: - Shared formatters

private func plural(_ n: Int) -> String { n == 1 ? "" : "s" }

private func longDate(_ date: Date) -> String {
    let f = DateFormatter(); f.dateFormat = "EEEE, d MMMM"
    return f.string(from: date)
}

private func dayOfWeek(_ date: Date) -> String {
    let f = DateFormatter(); f.dateFormat = "EEEE"
    return f.string(from: date)
}

private func durationShort(_ seconds: Double) -> String {
    let total = max(Int(seconds.rounded()), 0)
    return String(format: "%d:%02d", total / 60, total % 60)
}

// Display font lookup centralized in TypeScale.display(size:weight:) — see TalkieKit/UI/DesignTokens.swift.
