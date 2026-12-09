//
//  LibraryList.swift
//  TalkieKit
//
//  Shared Scope-styled library presentation. Talkie's Library list and
//  companion surfaces (TalkieAgent's Library page) render TalkieObject
//  rows through the same components so the channel-tagged editorial
//  look stays a single source of truth:
//
//    LibraryRow          — leading mark, title, chrome line,
//                               time-ago + memo sparkline. Meetings
//                               drop the mark and meta line: title + clock.
//    LibraryDateBucket   — Today / Yesterday / This week / month
//    LibraryBucketHeader — eyebrow section header with count
//    LibraryList         — simple bucketed table for companion
//                               surfaces that don't carry Talkie's
//                               filters, pagination, or inspector
//

import SwiftUI
import AppKit
import ImageIO

// MARK: - Date bucket

/// Section-header buckets for library lists. Items are grouped into
/// these buckets in date-descending order; oldest items fall into a
/// month bucket so the list stays tractable for big archives.
public enum LibraryDateBucket: Hashable, Sendable {
    case today
    case yesterday
    case thisWeek
    case month(year: Int, month: Int)

    public var label: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .thisWeek: return "This week"
        case .month(let y, let m):
            var comps = DateComponents()
            comps.year = y
            comps.month = m
            comps.day = 1
            let date = Calendar.current.date(from: comps) ?? Date()
            return date.formatted(.dateTime.month(.wide).year())
        }
    }

    public static func bucket(for date: Date, now: Date = Date()) -> LibraryDateBucket {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return .today }
        if cal.isDateInYesterday(date) { return .yesterday }
        // "This week" = within the last 7 days, not in today / yesterday
        if let weekAgo = cal.date(byAdding: .day, value: -7, to: now), date >= weekAgo {
            return .thisWeek
        }
        let comps = cal.dateComponents([.year, .month], from: date)
        return .month(year: comps.year ?? 2026, month: comps.month ?? 1)
    }

    public struct Group: Sendable {
        public let bucket: LibraryDateBucket
        public let items: [TalkieObject]

        public init(bucket: LibraryDateBucket, items: [TalkieObject]) {
            self.bucket = bucket
            self.items = items
        }
    }

    /// Group `items` by bucket, preserving the incoming (date-descending)
    /// order both across buckets and within each bucket.
    public static func grouped(_ items: [TalkieObject], now: Date = Date()) -> [Group] {
        var order: [LibraryDateBucket] = []
        var map: [LibraryDateBucket: [TalkieObject]] = [:]
        for item in items {
            let bucket = Self.bucket(for: item.createdAt, now: now)
            if map[bucket] == nil {
                order.append(bucket)
                map[bucket] = []
            }
            map[bucket]?.append(item)
        }
        return order.map { Group(bucket: $0, items: map[$0] ?? []) }
    }
}

// MARK: - Bucket header

/// Section header for a date bucket: "Today" with the
/// bucket's item count on the trailing edge, faint divider underneath.
public struct LibraryBucketHeader: View {
    public let bucket: LibraryDateBucket
    public let count: Int

    public init(bucket: LibraryDateBucket, count: Int) {
        self.bucket = bucket
        self.count = count
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(bucket.label)
                .font(TypeScale.eyebrow)
                .foregroundStyle(Ink.primary)
            Spacer()
            Text(count.formatted())
                .font(TypeScale.chrome.monospacedDigit())
                .foregroundStyle(Ink.faint)
        }
        .padding(.horizontal, LibraryRow.gutter)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Separator(color: Stroke.faint).padding(.horizontal, LibraryRow.gutter)
        }
    }
}

// MARK: - Row

/// Compact channel-tagged signal row. The heart of the library: leading
/// thumbnail or channel label, title in sans, chrome metadata line,
/// and a right-side detail block (sparkline for memos w/ duration, else
/// word count / time). Meetings skip the mark and chrome line — title
/// plus a trailing clock — so they read as events, not as memos with
/// the waveform slot left empty.
public struct LibraryRow: View {
    public let recording: TalkieObject
    public let isSelected: Bool
    /// 1-9 while ⌘ is held and this row is in the first nine slots.
    /// Nil otherwise — no badge is rendered.
    public let shortcutNumber: Int?
    public let onSelect: () -> Void
    private let indexedMediaSnapshot: TalkieObjectMediaSnapshot?

    /// One row height for every kind, caption or no caption.
    public static let rowHeight: CGFloat = 40
    /// Side inset shared by rows, bucket headers and the list chrome.
    public static let gutter: CGFloat = 20

    @State private var isHovered = false
    @State private var fallbackMediaSnapshot: TalkieObjectMediaSnapshot?

    public init(
        recording: TalkieObject,
        isSelected: Bool,
        shortcutNumber: Int? = nil,
        mediaSnapshot: TalkieObjectMediaSnapshot? = nil,
        onSelect: @escaping () -> Void
    ) {
        self.recording = recording
        self.isSelected = isSelected
        self.shortcutNumber = shortcutNumber
        self.onSelect = onSelect
        self.indexedMediaSnapshot = mediaSnapshot
    }

    /// Compatibility callers resolve through the shared actor after the row
    /// appears. The synchronous body path always reads an in-memory value.
    private var mediaSnapshot: TalkieObjectMediaSnapshot {
        indexedMediaSnapshot ?? fallbackMediaSnapshot ?? Self.emptyMediaSnapshot
    }

    private static let emptyMediaSnapshot = TalkieObjectMediaSnapshot(
        assets: nil,
        metadata: nil,
        primaryMedia: nil,
        primaryAttachment: nil,
        primaryDraggableFileURL: nil
    )

    private struct MediaSnapshotRequest: Hashable {
        let id: UUID
        let assetsJSON: String?
        let metadataJSON: String?
    }


    private struct FallbackMediaTaskModifier: ViewModifier {
        let recording: TalkieObject
        let isEnabled: Bool
        @Binding var snapshot: TalkieObjectMediaSnapshot?

        private var request: MediaSnapshotRequest {
            MediaSnapshotRequest(
                id: recording.id,
                assetsJSON: recording.assetsJSON,
                metadataJSON: recording.metadataJSON
            )
        }

        @ViewBuilder
        func body(content: Content) -> some View {
            if isEnabled {
                content.task(id: request) {
                    snapshot = nil
                    let snapshots = await TalkieMediaIndex.shared.objectSnapshots(for: [recording])
                    guard !Task.isCancelled else { return }
                    snapshot = snapshots[recording.id]
                }
            } else {
                content
            }
        }
    }

    private var channelLetter: String {
        switch recording.type {
        case .memo: return "M"
        case .dictation: return "D"
        case .note: return "N"
        case .capture: return "C"
        case .selection: return "S"
        case .segment: return "·"
        case .meeting: return "MT"
        }
    }

    private var channelColor: Color {
        switch recording.type {
        case .memo: return KindColor.memo
        case .dictation: return KindColor.dict
        case .note: return KindColor.note
        case .capture, .selection: return KindColor.capture
        case .meeting: return KindColor.memo
        default: return Ink.subtle
        }
    }

    private var isMeeting: Bool { recording.type == .meeting }

    /// Only real media and file attachments earn a thumbnail. Every
    /// other row (voice, plain notes, meetings) carries the app it went
    /// to in one shared source slot, so their titles start on one line.
    private var showsLeadingMark: Bool {
        guard !isMeeting else { return false }
        switch leadingContent {
        case .media, .file: return true
        case .waveform, .channel: return false
        }
    }

    /// Stand-in for the source slot when no app is recorded.
    private var sourceGlyph: String {
        switch recording.type {
        case .meeting: return "person.2"
        case .note: return "doc.text"
        case .memo: return "mic"
        case .capture, .selection: return "viewfinder"
        default: return "waveform"
        }
    }

    private var isPlaceholderMeeting: Bool {
        isMeeting && MeetingCaptureDisplay.isPlaceholderTitle(recording.title)
    }

    private var rowTitle: String {
        if isPlaceholderMeeting {
            return MeetingCaptureDisplay.placeholderHeadline(duration: recording.duration)
        }
        if let title = recording.title, !title.isEmpty { return title }

        // Captures: name the source app or capture mode rather than
        // falling through to a generic "(untitled)".
        if recording.type == .capture {
            if let app = mediaSnapshot.metadata?.app?.name, !app.isEmpty {
                return "\(app) capture"
            }
            if let shot = mediaSnapshot.assets?.screenshots?.first {
                let mode = shot.captureMode.capitalized
                return "\(mode) capture"
            }
            if let clip = mediaSnapshot.assets?.clips?.first {
                if let app = clip.appName, !app.isEmpty {
                    return "\(app) capture"
                }
                let mode = (clip.captureMode ?? "video").capitalized
                return "\(mode) capture"
            }
            if let context = mediaSnapshot.assets?.visualContexts?.first {
                if let app = context.appName, !app.isEmpty {
                    return "\(app) capture"
                }
                return "\(context.captureMode.capitalized) capture"
            }
        }

        // Text-bearing items: first sentence reads better than the dumb
        // 80-char prefix from `transcriptPreview`.
        if let text = recording.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return Self.firstSentence(of: text, limit: 80)
        }

        // Recording without a transcript yet — type + duration is more
        // informative than the literal "(untitled)".
        if recording.duration > 0 {
            let kind = recording.type.rawValue.capitalized
            return "\(kind) · \(formatDuration(recording.duration))"
        }

        return "(untitled)"
    }

    /// Returns the first sentence of `text`, or a soft-truncated prefix
    /// when no sentence boundary lands within `limit` characters. A
    /// sentence ends at `.`, `!`, or `?` followed by whitespace.
    private static func firstSentence(of text: String, limit: Int) -> String {
        let cleaned = text
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let enders: Set<Character> = [".", "!", "?"]
        var end: String.Index? = nil
        for i in cleaned.indices {
            if enders.contains(cleaned[i]) {
                let next = cleaned.index(after: i)
                if next == cleaned.endIndex || cleaned[next].isWhitespace {
                    end = next
                    break
                }
            }
        }

        if let e = end {
            let s = String(cleaned[..<e]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty && s.count <= limit { return s }
        }

        if cleaned.count <= limit { return cleaned }
        let truncated = String(cleaned.prefix(limit))
        if let lastSpace = truncated.lastIndex(of: " ") {
            return String(truncated[..<lastSpace]) + "…"
        }
        return truncated + "…"
    }

    /// Chrome metadata — type · source · duration · word count.
    private var chromeLine: String {
        // App and length only: the leading mark and the filter already say
        // what kind of item it is, and a narrow column truncated the rest.
        var parts: [String] = []
        if let app = mediaSnapshot.metadata?.app?.name, !app.isEmpty {
            parts.append(app)
        } else {
            parts.append(recording.source.displayName)
        }
        if recording.duration > 0 {
            parts.append(formatDuration(recording.duration))
        } else if recording.wordCount > 0 {
            parts.append(recording.wordCount == 1 ? "1 word" : "\(recording.wordCount.formatted()) words")
        }
        return parts.joined(separator: " · ")
    }

    /// Whether the caption earns its line. A capture titled "Ghostty
    /// capture" over a caption reading `Capture · Ghostty` says the same
    /// thing twice in a two-line row — the caption stays only where it
    /// carries facts the title doesn't (a dictation's duration and word
    /// count). Every token already spoken by the title means drop it.
    private var showsChromeLine: Bool {
        let title = rowTitle.lowercased()
        return chromeLine
            .components(separatedBy: " · ")
            .contains { !title.contains($0.lowercased()) }
    }

    private func formatDuration(_ seconds: Double) -> String { TimeFormat.length(seconds) }

    /// Meetings borrow the Object Document list: the title is the row.
    /// A placeholder name stays a step quieter so it does not claim the
    /// authority of one somebody chose.
    /// One title color for every kind, a generated meeting headline included.
    private var titleInk: Color {
        isSelected ? Ink.primary : Ink.dim
    }

    /// Clock time, not "8m ago". A meeting is an event with a start;
    /// relative time fights the date buckets above the list.
    private var meetingClock: String {
        recording.createdAt.formatted(.dateTime.hour().minute())
    }

    public var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 12) {
                if !showsLeadingMark {
                    LibrarySourceMark(
                        bundleID: mediaSnapshot.metadata?.app?.bundleId,
                        appName: mediaSnapshot.metadata?.app?.name,
                        glyph: sourceGlyph
                    )
                } else {
                    LibraryLeadingMark(
                        channelLetter: channelLetter,
                        channelColor: isSelected ? Accent.solid : channelColor,
                        strokeColor: isSelected ? Accent.solid.opacity(0.5) : Stroke.normal,
                        content: leadingContent,
                        isSelected: isSelected
                    )
                }

                // Title + chrome. Meetings skip the meta line — type,
                // source, and duration already live in the title or the
                // inspector, and "MEETING · MAC · 8:30 · nW" was noise.
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(rowTitle)
                            .font(TypeScale.body)
                            .foregroundStyle(titleInk)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if mediaSnapshot.metadata?.refinement != nil {
                            Image(systemName: "sparkles")
                                .font(.system(size: 9))
                                .foregroundStyle(Accent.solid.opacity(0.7))
                        }
                        if recording.wasPromoted {
                            Image(systemName: "arrow.up.circle")
                                .font(.system(size: 9))
                                .foregroundStyle(Accent.solid.opacity(0.7))
                        }
                    }

                    if showsChromeLine {
                        Text(chromeLine)
                            .font(TypeScale.chrome.monospacedDigit())
                            .foregroundStyle(Ink.subtle)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isMeeting {
                    Text(meetingClock)
                        .font(TypeScale.caption.monospacedDigit())
                        .foregroundStyle(Ink.faint)
                        .lineLimit(1)
                } else {
                    // Trailing: time-ago, plus a fixed-height trace slot.
                    // The slot stays reserved (Color.clear) on non-memo
                    // rows so the row height is identical across Memos /
                    // Notes / Dictations. Meetings are a one-line row on
                    // purpose and do not reserve this slot.
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(timeAgo)
                            .font(TypeScale.caption.monospacedDigit())
                            .foregroundStyle(Ink.faint)
                        Group {
                            if recording.isMemo && recording.duration > 0 {
                                TraceSparkline(seed: recording.id.uuidString.hashValue)
                                    .opacity(isHovered || isSelected ? 1.0 : 0.65)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: 56, height: 10)
                    }
                    .frame(width: 72, alignment: .trailing)
                }
            }
            .padding(.horizontal, LibraryRow.gutter)
            // Fixed height, not vertical padding. Letting caption-less
            // rows collapse shorter is the ragged-row-height failure the
            // workflow pipeline strip was deleted for — a list whose rows
            // change height by content is unscannable.
            .frame(height: Self.rowHeight)
            .background {
                if isSelected {
                    Accent.wash
                } else if isHovered {
                    Surface.canvasOverlay
                }
            }
            .overlay(alignment: .trailing) {
                // ⌘-hold position badge. Lives in the right margin so
                // it doesn't fight the channel label on the left or
                // overlap the time-ago / sparkline in the trailing
                // slot. Fades with the caller's cmd-held animation.
                if let n = shortcutNumber {
                    CmdGlyphBadge(letter: "\(n)")
                        .padding(.trailing, 10)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contentShape(Rectangle())
        .modifier(CaptureRowDragModifier(fileURL: primaryDraggableFileURL))
        .modifier(FallbackMediaTaskModifier(
            recording: recording,
            isEnabled: indexedMediaSnapshot == nil,
            snapshot: $fallbackMediaSnapshot
        ))
    }

    private var timeAgo: String {
        LibraryRelativeTime.label(for: recording.createdAt)
    }

    /// First visual media file on disk, if any. Captures (and notes /
    /// memos with media attached) drag as the file URL so the receiver
    /// sees a real file, not bitmap data. nil for audio/text-only rows.
    private var primaryMedia: CaptureMediaAsset? {
        mediaSnapshot.primaryMedia
    }

    private var primaryAttachment: RecordingAttachment? {
        mediaSnapshot.primaryAttachment
    }

    private var primaryDraggableFileURL: URL? {
        mediaSnapshot.primaryDraggableFileURL
    }

    private var leadingContent: LibraryLeadingContent {
        if let media = primaryMedia {
            return .media(media)
        }

        if let attachment = primaryAttachment {
            if attachment.kind == .audio {
                return .waveform(seed: recording.id.uuidString.hashValue, color: channelColor)
            }
            return .file(
                icon: attachment.kind.icon,
                extensionLabel: Self.extensionLabel(for: attachment),
                color: color(for: attachment.kind)
            )
        }

        if recording.type == .dictation || recording.type == .segment || recording.hasAudio || recording.duration > 0 {
            return .waveform(seed: recording.id.uuidString.hashValue, color: channelColor)
        }

        return .channel
    }

    private static func extensionLabel(for attachment: RecordingAttachment) -> String? {
        let originalExtension = (attachment.originalName as NSString).pathExtension
        let storedExtension = (attachment.filename as NSString).pathExtension
        let ext = originalExtension.isEmpty ? storedExtension : originalExtension
        guard !ext.isEmpty else { return nil }
        return String(ext.uppercased().prefix(5))
    }

    private func color(for kind: AttachmentKind) -> Color {
        switch kind {
        case .image:
            return KindColor.capture
        case .video:
            return Accent.solid
        case .audio:
            return KindColor.dict
        case .pdf:
            return Accent.solid
        case .document:
            return KindColor.note
        case .other:
            return Ink.muted
        }
    }
}

private enum LibraryLeadingContent {
    case media(CaptureMediaAsset)
    case waveform(seed: Int, color: Color)
    case file(icon: String, extensionLabel: String?, color: Color)
    case channel
}

/// The app a row's words went to, in one fixed-width slot so every
/// text-first row starts its title on the same line.
private struct LibrarySourceMark: View {
    static let width: CGFloat = 20

    let bundleID: String?
    let appName: String?
    let glyph: String

    var body: some View {
        AppMark(bundleID: bundleID, appName: appName, glyph: glyph, size: 18)
            .frame(width: Self.width, height: Self.width)
    }
}

/// An app's real icon; a lettered tile when the app isn't installed
/// here; a quiet type glyph when no app was recorded at all.
public struct AppMark: View {
    let bundleID: String?
    let appName: String?
    let glyph: String
    let size: CGFloat

    public init(bundleID: String?, appName: String?, glyph: String, size: CGFloat) {
        self.bundleID = bundleID
        self.appName = appName
        self.glyph = glyph
        self.size = size
    }

    public var body: some View {
        if let bundleID, !bundleID.isEmpty, let icon = AppIconCache.icon(for: bundleID) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else if bundleID?.isEmpty == false, let letter = appName?.first {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Ink.primary.opacity(0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                        .strokeBorder(Stroke.subtle, lineWidth: 0.5)
                )
                .overlay(
                    Text(String(letter).uppercased())
                        .font(.system(size: size * 0.56, weight: .semibold))
                        .foregroundStyle(Ink.muted)
                )
                .frame(width: size * 0.9, height: size * 0.9)
                .frame(width: size, height: size)
        } else {
            Image(systemName: glyph)
                .font(.system(size: size * 0.6, weight: .medium))
                .foregroundStyle(Ink.faint)
                .frame(width: size, height: size)
        }
    }
}

/// Bundle id → app icon, resolved once per app. Missing apps cache a
/// miss so the lookup never repeats on scroll.
public enum AppIconCache {
    private static var icons: [String: NSImage] = [:]
    private static var misses: Set<String> = []
    private static let lock = NSLock()

    public static func icon(for bundleID: String) -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        if let hit = icons[bundleID] { return hit }
        if misses.contains(bundleID) { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            misses.insert(bundleID)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleID] = icon
        return icon
    }
}

private struct LibraryLeadingMark: View {
    static let width: CGFloat = 52

    let channelLetter: String
    let channelColor: Color
    let strokeColor: Color
    let content: LibraryLeadingContent
    let isSelected: Bool

    var body: some View {
        Group {
            switch content {
            case .media(let media):
                LibraryMediaThumbnail(
                    media: media,
                    isSelected: isSelected
                )
            case .waveform(let seed, let color):
                LibraryWaveformThumbnail(
                    seed: seed,
                    color: color,
                    isSelected: isSelected
                )
            case .file(let icon, let extensionLabel, let color):
                LibraryFileThumbnail(
                    icon: icon,
                    extensionLabel: extensionLabel,
                    color: color,
                    isSelected: isSelected
                )
            case .channel:
                ChannelLabel(
                    channelLetter,
                    color: channelColor,
                    strokeColor: strokeColor
                )
            }
        }
        .frame(width: Self.width, alignment: .leading)
    }
}

private struct LibraryWaveformThumbnail: View {
    private static let thumbnailSize = CGSize(width: 52, height: 34)

    let seed: Int
    let color: Color
    let isSelected: Bool

    var body: some View {
        LibraryThumbnailShell(
            isSelected: isSelected,
            topTrailing: {
                Image(systemName: "waveform")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(DarkPanel.ink.opacity(0.9))
                    .padding(3)
            }
        ) {
            Canvas { ctx, size in
                var rng = SplitMix(seed: UInt64(bitPattern: Int64(seed)))
                let barCount = 13
                let gap: CGFloat = 1.5
                let barWidth = (size.width - gap * CGFloat(barCount - 1)) / CGFloat(barCount)
                for index in 0..<barCount {
                    let x = CGFloat(index) * (barWidth + gap)
                    let unit = CGFloat(rng.nextUnit())
                    let height = max(4, size.height * (0.18 + unit * 0.72))
                    let y = (size.height - height) / 2
                    let rect = CGRect(x: x, y: y, width: barWidth, height: height)
                    let path = Path(roundedRect: rect, cornerRadius: barWidth / 2)
                    ctx.fill(path, with: .color(color.opacity(index % 3 == 0 ? 0.9 : 0.62)))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 7)
        }
        .frame(width: Self.thumbnailSize.width, height: Self.thumbnailSize.height)
    }

    private struct SplitMix {
        var state: UInt64

        init(seed: UInt64) {
            state = seed == 0 ? 0xDEADBEEF : seed
        }

        mutating func nextUnit() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z = z ^ (z >> 31)
            return Double(z >> 11) / Double(UInt64(1) << 53)
        }
    }
}

private struct LibraryFileThumbnail: View {
    private static let thumbnailSize = CGSize(width: 52, height: 34)

    let icon: String
    let extensionLabel: String?
    let color: Color
    let isSelected: Bool

    var body: some View {
        LibraryThumbnailShell(
            isSelected: isSelected,
            topTrailing: {
                if let extensionLabel {
                    Text(extensionLabel)
                        .font(.system(size: 7, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DarkPanel.ink.opacity(0.9))
                        .padding(.horizontal, 3)
                        .padding(.vertical, 2)
                }
            }
        ) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color.opacity(0.82))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: Self.thumbnailSize.width, height: Self.thumbnailSize.height)
    }
}

private struct LibraryThumbnailShell<Content: View, TopTrailing: View>: View {
    let isSelected: Bool
    @ViewBuilder var topTrailing: () -> TopTrailing
    @ViewBuilder var content: () -> Content

    private var thumbnailSize: CGSize {
        CGSize(width: 52, height: 34)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Surface.canvasAlt)

            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Surface.surface)
                .frame(width: thumbnailSize.width - 4, height: thumbnailSize.height - 4)

            content()

            LinearGradient(
                colors: [
                    .white.opacity(0.18),
                    .clear,
                    Ink.primary.opacity(0.06)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
        .frame(width: thumbnailSize.width, height: thumbnailSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(thumbnailBorder)
        .overlay(alignment: .topTrailing) { topTrailing() }
        .shadow(color: Ink.primary.opacity(isSelected ? 0.14 : 0.07), radius: 2.3, y: 1.1)
    }

    private var thumbnailBorder: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .strokeBorder(
                isSelected ? Accent.solid.opacity(0.7) : Stroke.strong,
                lineWidth: isSelected ? 0.9 : 0.65
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .inset(by: 2)
                    .strokeBorder(.white.opacity(0.42), lineWidth: 0.5)
            )
    }
}

private struct LibraryMediaThumbnail: View {
    private static let thumbnailSize = CGSize(width: 52, height: 34)
    private static let imageInset: CGFloat = 2
    private static let thumbnailMaxPixelSize = 180

    let media: CaptureMediaAsset
    let isSelected: Bool

    @State private var image: NSImage?

    private var taskID: String {
        media.url.path
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Surface.canvasAlt)

            if let image {
                Image(nsImage: image)
                    .interpolation(.medium)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(
                        width: Self.thumbnailSize.width - (Self.imageInset * 2),
                        height: Self.thumbnailSize.height - (Self.imageInset * 2)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .clipped()
            } else {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Surface.surface)
                    .frame(
                        width: Self.thumbnailSize.width - (Self.imageInset * 2),
                        height: Self.thumbnailSize.height - (Self.imageInset * 2)
                    )

                Image(systemName: media.isVideo ? "play.rectangle" : "photo")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Ink.subtle)
            }

            thumbnailSheen
        }
        .frame(width: Self.thumbnailSize.width, height: Self.thumbnailSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(thumbnailBorder)
        .overlay(alignment: .topTrailing) { videoBadge }
        .shadow(color: Ink.primary.opacity(isSelected ? 0.16 : 0.08), radius: 2.5, y: 1.2)
        .task(id: taskID) {
            await loadThumbnail()
        }
    }

    private func loadThumbnail() async {
        let cacheKey = media.url.path
        if let cached = LibraryThumbnailCache.image(for: cacheKey) {
            await MainActor.run { image = cached }
            return
        }

        let thumbnail: NSImage?
        switch media {
        case .image(let url):
            thumbnail = await LibraryImageThumbnailer.thumbnailAsync(
                for: url,
                maxPixelSize: Self.thumbnailMaxPixelSize
            )
        case .video(let url):
            thumbnail = await VideoFrameThumbnailer.thumbnailAsync(
                for: url,
                maxSize: CGFloat(Self.thumbnailMaxPixelSize)
            )
        }

        guard !Task.isCancelled else { return }
        if let thumbnail {
            LibraryThumbnailCache.set(thumbnail, for: cacheKey)
        }
        await MainActor.run {
            image = thumbnail
        }
    }

    private var thumbnailBorder: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .strokeBorder(
                isSelected ? Accent.solid.opacity(0.7) : Stroke.strong,
                lineWidth: isSelected ? 0.9 : 0.65
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .inset(by: Self.imageInset)
                    .strokeBorder(.white.opacity(0.55), lineWidth: 0.5)
            )
    }

    private var thumbnailSheen: some View {
        LinearGradient(
            colors: [
                .white.opacity(0.24),
                .clear,
                Ink.primary.opacity(0.07)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var videoBadge: some View {
        if media.isVideo {
            Circle()
                .fill(DarkPanel.bg.opacity(0.78))
                .frame(width: 15, height: 15)
                .overlay(
                    Image(systemName: "play.fill")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(DarkPanel.ink.opacity(0.95))
                        .offset(x: 0.5)
                )
                .overlay(
                    Circle()
                        .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
                )
                .padding(3)
        }
    }
}

@MainActor
private enum LibraryThumbnailCache {
    private static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 160
        return cache
    }()

    static func image(for key: String) -> NSImage? {
        images.object(forKey: key as NSString)
    }

    static func set(_ image: NSImage, for key: String) {
        images.setObject(image, forKey: key as NSString)
    }
}

private enum LibraryImageThumbnailer {
    static func thumbnailAsync(for url: URL, maxPixelSize: Int) async -> NSImage? {
        let box = await Task.detached(priority: .utility) {
            SendableCGImageBox(decodeThumbnail(for: url, maxPixelSize: maxPixelSize))
        }.value
        guard let cgImage = box.image else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private static func decodeThumbnail(for url: URL, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else {
            return nil
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }

        return cgImage
    }

    private final class SendableCGImageBox: @unchecked Sendable {
        let image: CGImage?

        init(_ image: CGImage?) {
            self.image = image
        }
    }
}

/// Conditionally adds `.onDrag` to a row when a file URL is available.
/// Avoids starting a drag gesture on rows that have no payload (audio-
/// only memos, dictations) — those drag visually but drop nothing,
/// which feels broken.
public struct CaptureRowDragModifier: ViewModifier {
    public let fileURL: URL?

    public init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    public func body(content: Content) -> some View {
        if let url = fileURL {
            content.onDrag {
                TalkieInternalDrag.mark(NSItemProvider(contentsOf: url) ?? NSItemProvider())
            }
        } else {
            content
        }
    }
}

// MARK: - Relative time

/// Compact time-ago for the row's trailing slot. Mirrors Talkie's
/// `RelativeTimeFormatter` output ("5m ago" / "Mon" / "Mar 4") so the
/// shared row reads identically in both apps.
private enum LibraryRelativeTime {
    static func label(for date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let interval = now.timeIntervalSince(date)

        if calendar.isDateInToday(date) {
            if interval < 3_600 {
                let minutes = max(1, Int(interval / 60))
                return "\(minutes)m ago"
            }
            return "\(Int(interval / 3_600))h ago"
        }

        if interval < 604_800 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }

        // FormatStyle shares Foundation's formatter cache. Allocating and
        // configuring DateFormatter per row appeared in navigation profiles.
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

// MARK: - TraceSparkline

/// Tiny deterministic sparkline drawn from a seed hash. Real audio
/// envelopes aren't reachable from the row context without an extra
/// async load, so this is a *signature* line — it's stable per memo
/// and looks like a trace, but doesn't claim to be the actual waveform.
private struct TraceSparkline: View {
    let seed: Int

    var body: some View {
        Canvas { ctx, size in
            let n = 18
            var rng = SplitMix(seed: UInt64(bitPattern: Int64(seed)))
            var path = Path()
            for i in 0..<n {
                let x = CGFloat(i) / CGFloat(n - 1) * size.width
                let amp = CGFloat(rng.nextUnit()) * 0.7 + 0.15  // 0.15…0.85
                let y = size.height * (1 - amp)
                if i == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
            ctx.stroke(path, with: .color(Accent.solid.opacity(0.55)), lineWidth: 0.8)
        }
        .allowsHitTesting(false)
    }

    /// Tiny inline deterministic PRNG so the sparkline is stable per recording.
    private struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { self.state = seed == 0 ? 0xDEADBEEF : seed }
        mutating func nextUnit() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z = z ^ (z >> 31)
            return Double(z >> 11) / Double(UInt64(1) << 53)
        }
    }
}

// MARK: - Cmd-hold glyph badge

/// Editorial cmd-hint chip rendered next to navigation targets while
/// the user holds ⌘. Reads as a small printer's tag on the Scope page:
/// cream substrate, ink letterform, amber ⌘ glyph as the accent dot.
/// Sits on top of whatever surface it's overlaid on; allowsHitTesting
/// is the caller's responsibility.
public struct CmdGlyphBadge: View {
    public let letter: String

    public init(letter: String) {
        self.letter = letter
    }

    public var body: some View {
        HStack(spacing: 1) {
            Text("⌘")
                .foregroundColor(Accent.solid)
            Text(letter)
                .foregroundColor(Ink.primary)
        }
        .font(.system(size: 9, weight: .medium, design: .monospaced))
        .padding(.horizontal, 4)
        .padding(.vertical, 1.5)
        .background(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Surface.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(Stroke.normal, lineWidth: 0.5)
        )
        .shadow(color: Ink.primary.opacity(0.10), radius: 2, y: 1)
    }
}

// MARK: - Simple bucketed list

/// Date-bucketed Scope library table for companion surfaces. Renders
/// the same bucket headers and channel-tagged rows as Talkie's Library
/// without the filters, pagination, ⌘-hold shortcuts, or inspector —
/// the "simple table" view of the shared recordings data.
public struct LibraryList: View {
    public let objects: [TalkieObject]
    public var selectedID: UUID?
    public var emptyTitle: String
    public var emptyDetail: String
    public var onSelect: ((TalkieObject) -> Void)?

    public init(
        objects: [TalkieObject],
        selectedID: UUID? = nil,
        emptyTitle: String = "No recordings",
        emptyDetail: String = "Memos, dictations, notes, captures, and selections appear here.",
        onSelect: ((TalkieObject) -> Void)? = nil
    ) {
        self.objects = objects
        self.selectedID = selectedID
        self.emptyTitle = emptyTitle
        self.emptyDetail = emptyDetail
        self.onSelect = onSelect
    }

    public var body: some View {
        if objects.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(LibraryDateBucket.grouped(objects), id: \.bucket) { group in
                            LibraryBucketHeader(bucket: group.bucket, count: group.items.count)
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { idx, object in
                                LibraryRow(
                                    recording: object,
                                    isSelected: selectedID == object.id,
                                    onSelect: { onSelect?(object) }
                                )
                                .id(object.id)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .overlay(alignment: .top) {
                                    if idx > 0 {
                                        SectionRule(.row)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear {
                    scrollToSelection(with: proxy, animated: false)
                }
                .onChange(of: selectedID) { _, _ in
                    scrollToSelection(with: proxy, animated: true)
                }
            }
            .frame(maxWidth: .infinity)
            .background(Surface.canvas)
        }
    }

    private func scrollToSelection(with proxy: ScrollViewProxy, animated: Bool) {
        guard let selectedID,
              objects.contains(where: { $0.id == selectedID }) else { return }

        let scroll = {
            proxy.scrollTo(selectedID, anchor: .center)
        }

        if animated {
            withAnimation(.easeOut(duration: 0.16)) {
                scroll()
            }
        } else {
            scroll()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .stroke(Stroke.normal, lineWidth: 0.5)
                    .frame(width: 48, height: 48)
                PhosphorDot(color: Accent.solid.opacity(0.7), size: 8)
            }
            Text(emptyTitle)
                .font(TypeScale.eyebrow)
                .foregroundStyle(Ink.faint)
            Text(emptyDetail)
                .font(.system(size: 12))
                .foregroundStyle(Ink.subtle)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Surface.canvas)
    }
}
