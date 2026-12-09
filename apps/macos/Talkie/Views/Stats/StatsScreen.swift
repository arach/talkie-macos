//
//  StatsScreen.swift
//  Talkie macOS
//
//  Dictation stats in the Home idiom: one raised overview pane (totals and
//  a 30-day trace), then flat hairline sections for activity, top apps and
//  recent dictations. Every number comes from `StatsCache`.
//

import SwiftUI
import TalkieKit

struct StatsScreen: View {
    /// Callback when user wants to navigate to all dictations
    var onSelectDictation: ((Dictation?) -> Void)?

    var onClose: (() -> Void)? = nil

    private let dictationStore = DictationStore.shared

    /// All numbers the screen renders live on `StatsCache.shared` —
    /// the cache pulls them in detached background tasks at most once
    /// per hour (or on demand). Reading the singleton's properties
    /// directly subscribes this view to updates via the Observation
    /// framework, so the numbers appear as soon as the first refresh
    /// lands without any local @State plumbing.
    @Bindable private var cache = StatsCache.shared

    private static let recentLimit = 6

    var body: some View {
        VStack(spacing: 0) {
            TopBand(title: "Stats", showsTitle: onClose != nil) {
                if let onClose {
                    Button("Done", action: onClose)
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Ink.muted)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    StatsOverviewPane(cache: cache)
                    HStack(alignment: .top, spacing: 32) {
                        activitySection
                        topAppsSection
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    recentSection
                    footer
                }
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Surface.canvas)
        .task {
            // Cache-first: paints instantly with whatever values the
            // shared cache already holds; triggers a background refresh
            // only if the data is stale (>1h old). All heavy work runs
            // detached.
            cache.refreshIfStale()
            dictationStore.refresh()
        }
    }

    // MARK: - Activity

    private var activitySection: some View {
        let weeks = (cache.activityData.count + 6) / 7
        return HomeSection(title: "Activity", detail: weeks > 0 ? "\(weeks) weeks" : nil) {
            if cache.activityData.isEmpty {
                StatsEmptyLine("No activity yet")
            } else {
                StatsHeatmap(days: cache.activityData)
                    .padding(.top, 14)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Top apps

    private var topAppsSection: some View {
        HomeSection(title: "Top apps", detail: "by dictations") {
            if cache.topApps.isEmpty {
                StatsEmptyLine("No apps logged yet")
            } else {
                let peak = cache.topApps.map(\.count).max() ?? 1
                ForEach(Array(cache.topApps.enumerated()), id: \.offset) { index, app in
                    StatsAppRow(app: app, peak: peak)
                    if index < cache.topApps.count - 1 { Hairline() }
                }
            }
        }
    }

    // MARK: - Recent

    private var recentSection: some View {
        let recent = Array(dictationStore.dictations.prefix(Self.recentLimit))
        return HomeSection(
            title: "Recent dictations",
            link: HomeSectionLink(label: "All dictations") { onSelectDictation?(nil) }
        ) {
            if recent.isEmpty {
                StatsEmptyLine("No dictations yet")
            } else {
                ForEach(Array(recent.enumerated()), id: \.offset) { index, dictation in
                    StatsDictationRow(dictation: dictation) { onSelectDictation?(dictation) }
                    if index < recent.count - 1 { Hairline() }
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        let bytes = ByteCountFormatter.string(fromByteCount: cache.deviceStorageBytes, countStyle: .file)
        return HStack(spacing: 6) {
            Image(systemName: "lock")
                .font(.system(size: 10))
            Text("\(bytes) of audio on this Mac · stats never leave it")
        }
        .font(.system(size: 12))
        .foregroundStyle(Ink.faint)
    }
}

// MARK: - Overview pane

/// The one raised component: lifetime totals, four recent numbers, and
/// dictations per day for the last 30 days.
private struct StatsOverviewPane: View {
    let cache: StatsCache

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            headline

            HStack(spacing: 0) {
                figure(cache.todayDictations.formatted(), "Today")
                divider
                figure(cache.weekDictations.formatted(), "Last 7 days")
                divider
                figure(cache.streak == 1 ? "1 day" : "\(cache.streak.formatted()) days", "Streak")
                divider
                figure(cache.workflowRunsCount.formatted(), "Workflow runs")
            }

            StatsTrace(values: cache.sparklineCounts)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .background(Surface.pane, in: RoundedRectangle(cornerRadius: 14))
        .overlay(HairlineBorder(cornerRadius: 14, color: Stroke.subtle))
        .cardLift(.raised)
    }

    private var headline: some View {
        let total = cache.totalDictations
        let count = total == 0 ? "No dictations yet"
            : total == 1 ? "1 dictation" : "\(total.formatted()) dictations"
        let words = cache.totalWords == 1 ? "1 word" : "\(cache.totalWords.formatted()) words"
        return (
            Text(count).foregroundStyle(Ink.primary)
            + Text(total > 0 ? " · \(words)" : "").fontWeight(.regular).foregroundStyle(Ink.faint)
        )
        .font(.system(size: 26, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 20, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Ink.primary)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Ink.faint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var divider: some View {
        Rectangle()
            .fill(Stroke.subtle)
            .frame(width: 1, height: 32)
            .padding(.trailing, 20)
    }
}

/// Dictations per day as a cobalt line over a soft fill, on one baseline.
private struct StatsTrace: View {
    let values: [Int]

    private let height: CGFloat = 72

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Canvas { context, size in
                context.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)),
                             with: .color(Stroke.subtle))
                guard values.count > 1 else { return }
                let peak = CGFloat(max(values.max() ?? 1, 1))
                let step = size.width / CGFloat(values.count - 1)
                let points = values.enumerated().map { index, value in
                    CGPoint(x: CGFloat(index) * step,
                            y: (size.height - 1) - CGFloat(value) / peak * (size.height - 4))
                }
                var line = Path()
                line.addLines(points)
                var area = line
                area.addLine(to: CGPoint(x: size.width, y: size.height - 1))
                area.addLine(to: CGPoint(x: 0, y: size.height - 1))
                area.closeSubpath()
                context.fill(area, with: .color(Accent.solid.opacity(0.08)))
                context.stroke(line, with: .color(Accent.solid),
                               style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
            .frame(height: height)
            .accessibilityLabel("\(values.reduce(0, +)) dictations over the last \(values.count) days")

            HStack {
                Text("\(values.count) days ago")
                Spacer()
                if let peak = values.max(), peak > 0 {
                    Text("Peak \(peak.formatted()) a day")
                    Spacer()
                }
                Text("Today")
            }
            .font(.system(size: 11))
            .foregroundStyle(Ink.faint)
        }
    }
}

// MARK: - Heatmap

private struct StatsHeatmap: View {
    let days: [DayActivity]

    private let cell: CGFloat = 12
    private let gap: CGFloat = 3

    var body: some View {
        let weeks = stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: gap) {
                ForEach(weeks.indices, id: \.self) { column in
                    VStack(spacing: gap) {
                        ForEach(weeks[column]) { day in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Self.fill(day.level))
                                .frame(width: cell, height: cell)
                                .help(Self.tooltip(day))
                        }
                    }
                }
            }
            HStack(spacing: 4) {
                Text("Less")
                ForEach(ActivityLevel.allLevels, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Self.fill(level))
                        .frame(width: 10, height: 10)
                }
                Text("More")
            }
            .font(.system(size: 11))
            .foregroundStyle(Ink.faint)
        }
    }

    static func fill(_ level: ActivityLevel) -> Color {
        switch level {
        case .none: return Ink.wash
        case .low: return Accent.solid.opacity(0.25)
        case .medium: return Accent.solid.opacity(0.5)
        case .high: return Accent.solid.opacity(0.75)
        case .max: return Accent.solid
        }
    }

    static func tooltip(_ day: DayActivity) -> String {
        let date = day.date.formatted(.dateTime.month(.abbreviated).day())
        switch day.count {
        case 0: return "\(date) · no dictations"
        case 1: return "\(date) · 1 dictation"
        default: return "\(date) · \(day.count) dictations"
        }
    }
}

private extension ActivityLevel {
    static let allLevels: [ActivityLevel] = [.none, .low, .medium, .high, .max]
}

// MARK: - Rows

private struct StatsAppRow: View {
    let app: TopApp
    let peak: Int

    var body: some View {
        HStack(spacing: 12) {
            HomeAppMark(context: AppContext(bundleId: app.bundleID, name: app.name), size: 18)
            VStack(alignment: .leading, spacing: 5) {
                Text(app.name.isEmpty ? "Unknown app" : app.name)
                    .font(.system(size: 13))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                GeometryReader { geo in
                    Capsule()
                        .fill(Accent.solid.opacity(0.35))
                        .frame(width: max(2, geo.size.width * CGFloat(app.count) / CGFloat(max(peak, 1))))
                }
                .frame(height: 2)
            }
            Text(app.count.formatted())
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Ink.faint)
        }
        .frame(height: 44)
    }
}

private struct StatsDictationRow: View {
    let dictation: Dictation
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                HomeAppMark(
                    context: AppContext(bundleId: dictation.metadata.activeAppBundleID,
                                        name: dictation.metadata.activeAppName),
                    size: 18
                )
                Text(dictation.text.isEmpty ? "Silent" : dictation.text)
                    .font(.system(size: 13))
                    .foregroundStyle(dictation.text.isEmpty ? Ink.faint : Ink.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let app = dictation.metadata.activeAppName, !app.isEmpty {
                    Text(app)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.faint)
                        .lineLimit(1)
                }
                Text(dictation.timestamp, format: .relative(presentation: .named))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Ink.faint)
            }
            .padding(.horizontal, 6)
            .frame(height: 40)
            .background(hovering ? Ink.washSubtle : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -6)
        .onHover { hovering = $0 }
    }
}

private struct StatsEmptyLine: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Ink.faint)
            .frame(height: 40)
    }
}
