//
//  TOInspector.swift
//  Talkie
//
//  The detail pane's right column: a full-height inspector beside the
//  document, in the harness idiom (Details / Files / History). Replaces
//  the 220pt margin rail on the article layout. Every block self-gates on
//  the record — nothing here is drawn for data the object doesn't carry.
//

import AppKit
import SwiftUI
import TalkieKit

struct TOInspector: View {
    enum Tab: String, CaseIterable {
        case details = "Details"
        case files = "Files"
        case history = "History"
    }

    let recording: TalkieObject
    var workflowRuns: [WorkflowRunModel] = []
    var transcriptVersions: [TranscriptVersionModel] = []
    var isPlaying: Bool = false
    var onTogglePlayback: (() -> Void)? = nil
    var onExport: (() -> Void)? = nil
    var onShowJSON: (() -> Void)? = nil

    static let width: CGFloat = 304
    static let minWidth: CGFloat = 260
    static let maxWidth: CGFloat = 560
    /// Widest the inspector may get in the current pane, so the document
    /// keeps a readable column. Set by the host from its own width.
    var widthLimit: CGFloat = maxWidth
    /// Below this pane width the inspector folds away and the document
    /// takes the whole pane.
    static let collapseBelow: CGFloat = 900

    @State private var tab: Tab = .details
    @AppStorage("talkieObject.inspectorWidth") private var storedWidth: Double = Double(TOInspector.width)
    /// Width under an active drag; the column only takes it on release.
    @State private var dragWidth: CGFloat?
    @State private var edgeHovering = false

    private var upperBound: CGFloat { max(Self.minWidth, min(Self.maxWidth, widthLimit)) }

    private func clamp(_ value: CGFloat) -> CGFloat {
        min(upperBound, max(Self.minWidth, value))
    }

    private var committedWidth: CGFloat { clamp(CGFloat(storedWidth)) }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            ThemedScopeRule(.subtle)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    switch tab {
                    case .details: detailsTab
                    case .files: filesTab
                    case .history: historyTab
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ThemedScopeRule(.subtle)
            footer
        }
        .frame(width: committedWidth)
        .frame(maxHeight: .infinity)
        .background(ThemedScopeCanvas.canvasAlt)
        .overlay(alignment: .leading) { resizeEdge }
        .onChange(of: recording.id) { _, _ in tab = .details }
    }

    // MARK: - Resize

    /// Leading edge: hairline at rest, a drag handle on hover. Same ghost
    /// pattern as the Library split: the line previews the new edge and
    /// the column takes the width once, on release.
    private var resizeEdge: some View {
        ZStack(alignment: .leading) {
            ThemedScopeRule(.subtle, axis: .vertical)
                .opacity(edgeHovering || dragWidth != nil ? 0 : 1)
            Rectangle()
                .fill(edgeHovering || dragWidth != nil ? ThemedScopeEdge.normal : Color.clear)
                .frame(width: 1)
            if let dragWidth {
                Rectangle()
                    .fill(Accent.solid.opacity(0.55))
                    .frame(width: 2)
                    .offset(x: committedWidth - dragWidth - 1)
                    .allowsHitTesting(false)
            }
            Color.clear
                .frame(width: 7)
                .contentShape(Rectangle())
                .offset(x: -3)
                .onHover { hovering in
                    edgeHovering = hovering
                    if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in
                            dragWidth = clamp(committedWidth - value.translation.width)
                        }
                        .onEnded { _ in
                            if let dragWidth { storedWidth = Double(dragWidth) }
                            dragWidth = nil
                        }
                )
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Tabs

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button {
                    tab = item
                } label: {
                    HStack(spacing: 5) {
                        Text(item.rawValue)
                            .font(.system(size: 12, weight: tab == item ? .semibold : .regular))
                        if let count = count(for: item), count > 0 {
                            Text("\(count)")
                                .font(TypeScale.mono(size: 9))
                                .foregroundStyle(ThemedScopeInk.faint)
                        }
                    }
                    .foregroundStyle(tab == item ? ThemedScopeInk.primary : ThemedScopeInk.muted)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(tab == item ? ThemedScopeCanvas.canvas : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(tab == item ? ThemedScopeEdge.faint : Color.clear, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        // 45 + the rule lands on the content column's header hairline.
        .frame(height: 45)
    }

    private func count(for tab: Tab) -> Int? {
        switch tab {
        case .details: return nil
        case .files: return files.count
        case .history: return historyEntries.count
        }
    }

    // MARK: - Details

    /// Inspector idiom: a short identity block, then hairline-separated
    /// sections of label/value rows. Each fact appears once.
    @ViewBuilder
    private var detailsTab: some View {
        if let app = destinationApp {
            hero(app)
        }
        if !stats.isEmpty {
            statsRow
        }
        if let trace {
            inspectorSection("Delivery", trailing: "\(trace.total) ms") { traceBlock(trace) }
        }
        if !contextRows.isEmpty {
            inspectorSection("Context") { rows(contextRows) }
        }
        inspectorSection("Transcript") { rows(transcriptRows) }
    }

    private var meta: RecordingMetadata? { recording.metadata }

    private struct DestinationApp {
        let name: String
        let bundleId: String?
    }

    /// Where the words ended up: the app at the end of the capture when it
    /// was recorded, otherwise the app the capture started in.
    private var destinationApp: DestinationApp? {
        for context in [meta?.endApp, meta?.app] {
            if let name = nonEmpty(context?.name) {
                return DestinationApp(name: TOParticularsCatalog.shortenAppName(name), bundleId: nonEmpty(context?.bundleId))
            }
        }
        return nil
    }

    private var wasPasted: Bool {
        meta?.routing?.mode?.lowercased() == "paste" && meta?.routing?.wasRouted != false
    }

    /// nil when the record carries no routing outcome.
    private var delivered: Bool? {
        guard let routing = meta?.routing, nonEmpty(routing.mode) != nil else { return nil }
        return routing.wasRouted != false
    }

    private func hero(_ app: DestinationApp) -> some View {
        HStack(alignment: .center, spacing: 10) {
            appIcon(name: app.name, bundleId: app.bundleId)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ThemedScopeInk.primary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if let delivered {
                        Circle()
                            .fill(delivered ? Color(red: 0.24, green: 0.62, blue: 0.38) : Danger.text)
                            .frame(width: 5, height: 5)
                    }
                    Text(heroCaption)
                        .font(.system(size: 11))
                        .foregroundStyle(ThemedScopeInk.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var heroCaption: String {
        let time = clock(recording.createdAt)
        switch delivered {
        case .some(false): return "Not delivered · \(time)"
        case .some(true) where wasPasted: return "Pasted at \(time)"
        case .some(true): return "Delivered at \(time)"
        case nil: return "Captured at \(time)"
        }
    }

    /// The installed app's icon, else a lettered tile like the Library list's.
    @ViewBuilder
    private func appIcon(name: String, bundleId: String?) -> some View {
        if let bundleId,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 32, height: 32)
        } else {
            RoundedRectangle(cornerRadius: 7)
                .fill(ThemedScopeCanvas.canvas)
                .overlay(
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ThemedScopeInk.muted)
                )
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(ThemedScopeEdge.faint))
                .frame(width: 32, height: 32)
        }
    }

    private var stats: [(value: String, label: String)] {
        var out: [(String, String)] = []
        if recording.duration > 0 {
            out.append((TOParticularsCatalog.formatDuration(recording.duration), "length"))
        }
        if recording.wordCount > 0 {
            out.append(("\(recording.wordCount)", recording.wordCount == 1 ? "word" : "words"))
        }
        if recording.wordCount > 0, recording.duration >= 3 {
            let wpm = Double(recording.wordCount) / (recording.duration / 60)
            out.append(("\(Int(wpm.rounded()))", "wpm"))
        }
        return out
    }

    private var statsRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(stats.enumerated()), id: \.offset) { index, stat in
                if index > 0 {
                    ThemedScopeRule(.subtle, axis: .vertical).frame(height: 26)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(stat.value)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(ThemedScopeInk.primary)
                        .monospacedDigit()
                    Text(stat.label)
                        .font(.system(size: 10))
                        .foregroundStyle(ThemedScopeInk.faint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, index > 0 ? 12 : 0)
            }
        }
    }

    // MARK: Delivery

    private struct Trace {
        let total: Int
        let engine: Int
        let app: Int
    }

    /// Stop-to-delivery time, split into the engine's share and Talkie's.
    /// Shown as a split, not a sequence: the record carries the totals,
    /// not the order the work ran in.
    private var trace: Trace? {
        guard let perf = meta?.performance, let engine = perf.engineMs, engine > 0 else { return nil }
        let app = perf.inAppMs ?? perf.endToEndMs.map { max(0, $0 - engine) } ?? 0
        let total = perf.endToEndMs ?? engine + app
        guard total > 0 else { return nil }
        return Trace(total: total, engine: engine, app: app)
    }

    private func traceBlock(_ trace: Trace) -> some View {
        let mode = nonEmpty(meta?.routing?.mode)?.lowercased()
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                let sum = max(1, trace.engine + trace.app)
                let engineWidth = proxy.size.width * CGFloat(trace.engine) / CGFloat(sum)
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.current.accent)
                        .frame(width: max(4, engineWidth - 1))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(ThemedScopeInk.faint.opacity(0.45))
                }
            }
            .frame(height: 5)
            VStack(alignment: .leading, spacing: 5) {
                timingRow("Transcribe", ms: trace.engine, tint: Theme.current.accent)
                if trace.app > 0 {
                    timingRow(mode.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Talkie", ms: trace.app, tint: ThemedScopeInk.faint)
                }
                if let source = nonEmpty(recording.source.displayName) {
                    kvRow("Via", source)
                }
            }
        }
    }

    private func timingRow(_ label: String, ms: Int, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            HStack(spacing: 5) {
                Circle().fill(tint).frame(width: 5, height: 5)
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(ThemedScopeInk.muted)
            }
            .frame(width: Self.labelWidth, alignment: .leading)
            Text("\(ms) ms")
                .font(TypeScale.mono(size: 10, weight: .regular))
                .foregroundStyle(ThemedScopeInk.primary)
                .monospacedDigit()
            Spacer(minLength: 0)
        }
    }

    // MARK: Context

    private var contextRows: [(String, String, Bool)] {
        var out: [(String, String, Bool)] = []
        if let window = nonEmpty(meta?.endApp?.windowTitle ?? meta?.app?.windowTitle) {
            out.append(("Window", window, false))
        }
        if let context = TOParticularsCatalog.primaryContext(for: recording) {
            out.append((context.label.prefix(1).uppercased() + context.label.dropFirst(), context.value, true))
        }
        if let bundleId = destinationApp?.bundleId {
            out.append(("Bundle", bundleId, true))
        }
        return out
    }

    // MARK: Transcript

    private static let onDeviceFamilies = ["parakeet", "whisper", "apple", "distil"]

    private var transcriptRows: [(String, String, Bool)] {
        var out: [(String, String, Bool)] = []
        if let model = nonEmpty(recording.transcriptionModel) {
            let onDevice = Self.onDeviceFamilies.contains { model.lowercased().contains($0) }
            out.append(("Model", TOParticularsCatalog.prettyModel(model) + (onDevice ? " · on-device" : ""), false))
        }
        out.append(("Captured", TOParticularsCatalog.formatStamp(recording.createdAt), false))
        out.append(("ID", String(recording.id.uuidString.prefix(8)).lowercased(), true))
        return out
    }

    // MARK: - Files

    private var files: [TOFileReference] {
        TOFileReferenceCatalog.references(for: recording)
    }

    @ViewBuilder
    private var filesTab: some View {
        if files.isEmpty {
            Text("No files on disk for this \(recording.type.displayName.lowercased()).")
                .font(.system(size: 12))
                .foregroundStyle(ThemedScopeInk.muted)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(files) { file in
                    fileCard(file)
                }
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            sectionHead("Export", trailing: nil)
            HStack(spacing: 6) {
                exportButton("Copy text") { copy(recording.text ?? "") }
                if let onExport { exportButton("Markdown", action: onExport) }
                if let onShowJSON { exportButton("JSON", action: onShowJSON) }
            }
        }
    }

    private func fileCard(_ file: TOFileReference) -> some View {
        let isAudio = file.kind.lowercased().contains("audio")
        return HStack(spacing: 10) {
            if isAudio, let onTogglePlayback, file.exists {
                Button(action: onTogglePlayback) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Theme.current.accent))
                }
                .buttonStyle(.plain)
                .help(isPlaying ? "Pause" : "Play")
            } else {
                Image(systemName: isAudio ? "waveform" : "doc")
                    .font(.system(size: 12))
                    .foregroundStyle(ThemedScopeInk.muted)
                    .frame(width: 26, height: 26)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(file.url.lastPathComponent)
                    .font(TypeScale.mono(size: 10, weight: .medium))
                    .foregroundStyle(file.exists ? ThemedScopeInk.primary : Danger.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(file.path)
                Text(file.exists ? file.label.lowercased() : "\(file.label.lowercased()) · missing")
                    .font(TypeScale.mono(size: 9))
                    .foregroundStyle(ThemedScopeInk.faint)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            let ext = file.url.pathExtension.lowercased()
            if !ext.isEmpty {
                Text(ext)
                    .font(TypeScale.mono(size: 9))
                    .foregroundStyle(ThemedScopeInk.muted)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(ThemedScopeEdge.faint))
            }
            iconButton("doc.on.doc", help: "Copy path") { copy(file.path) }
            iconButton("arrow.up.forward.square", help: "Reveal in Finder", disabled: !file.exists) {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(ThemedScopeCanvas.canvas))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ThemedScopeEdge.faint))
    }

    // MARK: - History

    private struct HistoryEntry: Identifiable {
        let id: String
        let date: Date?
        let title: String
        let detail: String?
        var accent: Bool = false
    }

    private var historyEntries: [HistoryEntry] {
        var out: [HistoryEntry] = []
        let perf = meta?.performance
        var recorded: [String] = []
        if recording.duration > 0 { recorded.append("\(TOParticularsCatalog.formatDuration(recording.duration)) of audio") }
        recorded.append("via \(recording.source.displayName)")
        out.append(.init(id: "recorded", date: recording.createdAt,
                         title: "Recorded at \(clock(recording.createdAt))",
                         detail: recorded.joined(separator: " · ")))

        if let engine = perf?.engineMs {
            var detail: [String] = []
            if let model = nonEmpty(recording.transcriptionModel) { detail.append(TOParticularsCatalog.prettyModel(model)) }
            if recording.wordCount > 0 { detail.append("\(recording.wordCount) words") }
            out.append(.init(id: "transcribed", date: nil, title: "Transcribed in \(TOParticularsCatalog.formatMs(engine))",
                             detail: detail.isEmpty ? nil : detail.joined(separator: " · ")))
        }

        if let routing = meta?.routing, let mode = nonEmpty(routing.mode) {
            let verb = mode.lowercased() == "paste" ? "Pasted" : mode.capitalized
            let at = perf?.endToEndMs.map { " at \(TOParticularsCatalog.formatMs($0))" } ?? ""
            var detail: [String] = []
            if let app = destinationApp?.name { detail.append(app) }
            if let window = nonEmpty(meta?.endApp?.windowTitle ?? meta?.app?.windowTitle) { detail.append(window) }
            out.append(.init(id: "routed", date: nil,
                             title: routing.wasRouted == false ? "\(verb) · not delivered" : "\(verb)\(at)",
                             detail: detail.isEmpty ? nil : detail.joined(separator: " · ")))
        }

        for version in transcriptVersions.sorted(by: { $0.createdAt < $1.createdAt }) where version.version > 1 {
            let source = version.sourceType == "user" ? "edited" : (version.engine ?? version.sourceType)
            out.append(.init(id: "v-\(version.id)", date: version.createdAt,
                             title: "Revision \(version.version)",
                             detail: "\(source) · \(TOParticularsCatalog.formatStamp(version.createdAt))"))
        }

        for run in workflowRuns.sorted(by: { $0.createdAt < $1.createdAt }) {
            var detail = [run.status.rawValue]
            if let ms = run.durationMs { detail.append(TOParticularsCatalog.formatMs(ms)) }
            detail.append(TOParticularsCatalog.formatStamp(run.createdAt))
            out.append(.init(id: "run-\(run.id)", date: run.createdAt,
                             title: run.workflowName,
                             detail: detail.joined(separator: " · "),
                             accent: true))
        }
        return out
    }

    private var historyTab: some View {
        let entries = historyEntries
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                HStack(alignment: .top, spacing: 10) {
                    VStack(spacing: 0) {
                        Circle()
                            .fill(entry.accent ? Theme.current.accent : ThemedScopeInk.faint)
                            .frame(width: 8, height: 8)
                            .padding(.top, 4)
                        if index < entries.count - 1 {
                            Rectangle()
                                .fill(ThemedScopeEdge.normal)
                                .frame(width: 1)
                                .frame(maxHeight: .infinity)
                        }
                    }
                    .frame(width: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ThemedScopeInk.primary)
                        if let detail = entry.detail {
                            Text(detail)
                                .font(TypeScale.mono(size: 10, weight: .regular))
                                .foregroundStyle(ThemedScopeInk.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 6) {
            if let onShowJSON {
                exportButton("View JSON", action: onShowJSON)
            }
            Spacer(minLength: 0)
            if let audio = files.first(where: { $0.exists }) {
                exportButton("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([audio.url])
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: TalkieShellMetrics.footerHeight)
    }

    // MARK: - Pieces

    private static let labelWidth: CGFloat = 76

    /// A hairline, a quiet title, then the section's rows.
    private func inspectorSection<Content: View>(_ title: String, trailing: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ThemedScopeRule(.subtle)
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ThemedScopeInk.primary)
                Spacer(minLength: 6)
                if let trailing {
                    Text(trailing)
                        .font(TypeScale.mono(size: 10, weight: .regular))
                        .foregroundStyle(ThemedScopeInk.faint)
                        .monospacedDigit()
                }
            }
            content()
        }
    }

    private func sectionHead(_ title: String, trailing: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ThemedScopeInk.primary)
            Spacer(minLength: 6)
            if let trailing {
                Text(trailing)
                    .font(TypeScale.mono(size: 10, weight: .regular))
                    .foregroundStyle(ThemedScopeInk.faint)
                    .monospacedDigit()
            }
        }
    }

    private func rows(_ items: [(String, String, Bool)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                kvRow(item.0, item.1, mono: item.2)
            }
        }
    }

    /// Label in a fixed gutter, value beside it, as in an Xcode inspector.
    private func kvRow(_ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(ThemedScopeInk.muted)
                .frame(width: Self.labelWidth, alignment: .leading)
            Text(value)
                .font(mono ? TypeScale.mono(size: 10, weight: .regular) : .system(size: 11))
                .foregroundStyle(ThemedScopeInk.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func exportButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(TypeScale.mono(size: 10, weight: .regular))
                .foregroundStyle(ThemedScopeInk.primary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(ThemedScopeCanvas.canvas))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(ThemedScopeEdge.faint))
        }
        .buttonStyle(.plain)
    }

    private func iconButton(_ systemName: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .medium))
                .frame(width: 20, height: 20)
                .foregroundStyle(disabled ? ThemedScopeInk.faint.opacity(0.4) : ThemedScopeInk.muted)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    private func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }
}
