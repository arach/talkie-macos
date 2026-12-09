//
//  TOMarginRail.swift
//  Talkie
//
//  Right-margin metadata aside for the memo detail surface. Rendered
//  as a peer of `detailContent` at the `TalkieView.scrollContent` level,
//  not buried inside `DocumentBody` — so the rail is present even when
//  the body has nothing to say (short single-paragraph memos, notes
//  with no transcript yet).
//
//  The rail is the structural particulars of the document — Filed,
//  Runtime, Source. Technical particulars (model, peak, timings,
//  cwd / captured-in app) deliberately stay out for now; they'll
//  migrate over once this rail proves itself.
//
//  Mirrors the existing `metadataAside` typography in
//  `TOSharedComponents.swift` so the two registers feel cut from the
//  same paper.
//

import AppKit
import SwiftUI
import TalkieKit

/// One fact in the slip's grouped particulars. Keyed, not labelled, so
/// callers match rows by case (e.g. the retranscribe badge on `.model`)
/// and the display label lives in one place.
struct TOParticular: Hashable {
    enum Key: Hashable, CaseIterable {
        case when, source, app, window, cwd, url, document, endedIn
        case model, runtime, engine, words, level
        case route, rule, refinedBy, services, tokens
        case endToEnd, inApp, edited, recordID, session

        var label: String {
            switch self {
            case .when: "when"
            case .source: "source"
            case .app: "app"
            case .window: "window"
            case .cwd: "cwd"
            case .url: "url"
            case .document: "doc"
            case .endedIn: "ended in"
            case .model: "model"
            case .runtime: "runtime"
            case .engine: "engine"
            case .words: "words"
            case .level: "level"
            case .route: "route"
            case .rule: "rule"
            case .refinedBy: "refined by"
            case .services: "services"
            case .tokens: "tokens"
            case .endToEnd: "e2e"
            case .inApp: "in-app"
            case .edited: "edited"
            case .recordID: "id"
            case .session: "session"
            }
        }
    }

    let key: Key
    let value: String

    init(_ key: Key, _ value: String) {
        self.key = key
        self.value = value
    }
}

struct TOParticularGroup: Hashable {
    enum Section: Hashable, CaseIterable {
        case captured, transcription, delivery, timing

        var title: String {
            switch self {
            case .captured: "Captured"
            case .transcription: "Transcription"
            case .delivery: "Delivery"
            case .timing: "Timing"
            }
        }
    }

    let section: Section
    let rows: [TOParticular]
}

/// Shared particulars for the article rail and the slip verso / inner
/// margin. One catalog so a later opt-in type does not grow a second
/// list of facts.
@MainActor
enum TOParticularsCatalog {
    static func rows(for recording: TalkieObject) -> [DocumentMetadataRow] {
        var rows: [DocumentMetadataRow] = []

        rows.append(.init(label: "source", value: recording.source.displayName))

        if let appName = recording.metadata?.app?.name,
           !appName.isEmpty,
           appName.caseInsensitiveCompare(recording.source.displayName) != .orderedSame {
            rows.append(.init(label: "app", value: shortenAppName(appName)))
        }

        if let windowTitle = recording.metadata?.app?.windowTitle,
           !windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rows.append(.init(label: "window", value: windowTitle))
        } else if let context = primaryContext(for: recording) {
            rows.append(.init(label: context.label, value: context.value))
        }

        if let route = recording.metadata?.routing?.mode,
           !route.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rows.append(.init(label: "route", value: route))
        }

        if recording.duration > 0 {
            rows.append(.init(label: "runtime", value: formatDuration(recording.duration)))
        }
        if recording.wordCount > 0 {
            rows.append(.init(label: "words", value: "\(recording.wordCount)"))
        }

        if let model = recording.transcriptionModel, !model.isEmpty {
            rows.append(.init(label: "model", value: prettyModel(model)))
        }
        if let peak = recording.metadata?.audio?.peakAmplitude {
            rows.append(.init(label: "peak", value: formatAmplitude(peak)))
        }

        if let endToEnd = recording.metadata?.performance?.endToEndMs {
            rows.append(.init(label: "e2e", value: formatMs(endToEnd)))
        }
        if let inApp = recording.metadata?.performance?.inAppMs {
            rows.append(.init(label: "in-app", value: formatMs(inApp)))
        }

        if let modified = recording.lastModified,
           !Calendar.current.isDate(modified, inSameDayAs: recording.createdAt) {
            rows.append(.init(label: "edited", value: formatRelative(modified)))
        }

        return rows
    }

    /// The fuller particulars for the slip's opened verso, where the card
    /// has room for labelled groups. Same facts as `rows`, plus what the
    /// record already carries but the 220pt rail leaves out: the exact
    /// capture time, every context field (not just the first), engine
    /// speed, pace, delivery and post-processing. Empty groups drop out.
    static func sections(for recording: TalkieObject) -> [TOParticularGroup] {
        let meta = recording.metadata
        func nonEmpty(_ s: String?) -> String? {
            guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return s
        }
        var groups: [TOParticularGroup] = []
        func add(_ section: TOParticularGroup.Section, _ rows: [TOParticular]) {
            if !rows.isEmpty { groups.append(.init(section: section, rows: rows)) }
        }

        // Captured — when and where.
        var captured: [TOParticular] = [
            .init(.when, formatStamp(recording.createdAt)),
            .init(.source, recording.source.displayName),
        ]
        if let app = nonEmpty(meta?.app?.name),
           app.caseInsensitiveCompare(recording.source.displayName) != .orderedSame {
            captured.append(.init(.app, shortenAppName(app)))
        }
        if let window = nonEmpty(meta?.app?.windowTitle) { captured.append(.init(.window, window)) }
        if let cwd = nonEmpty(meta?.context?.terminalWorkingDir) { captured.append(.init(.cwd, shortPath(cwd))) }
        if let url = nonEmpty(meta?.context?.browserURL) { captured.append(.init(.url, url)) }
        if let doc = nonEmpty(meta?.context?.documentURL) { captured.append(.init(.document, shortPath(doc))) }
        if let endApp = nonEmpty(meta?.endApp?.name),
           endApp.caseInsensitiveCompare(meta?.app?.name ?? "") != .orderedSame {
            captured.append(.init(.endedIn, shortenAppName(endApp)))
        }
        add(.captured, captured)

        // Transcription — model, speed, pace, level.
        var transcription: [TOParticular] = []
        if let model = nonEmpty(recording.transcriptionModel) {
            transcription.append(.init(.model, prettyModel(model)))
        }
        if recording.duration > 0 {
            transcription.append(.init(.runtime, formatDuration(recording.duration)))
        }
        if let engine = meta?.performance?.engineMs {
            var value = formatMs(engine)
            if engine > 0, recording.duration > 0 {
                let factor = recording.duration * 1000 / Double(engine)
                value += factor >= 10 ? String(format: " · %.0f×", factor) : String(format: " · %.1f×", factor)
            }
            transcription.append(.init(.engine, value))
        }
        if recording.wordCount > 0 {
            var value = "\(recording.wordCount)"
            if recording.duration >= 3 {
                let wpm = Double(recording.wordCount) / (recording.duration / 60)
                value += " · \(Int(wpm.rounded())) wpm"
            }
            transcription.append(.init(.words, value))
        }
        if let peak = meta?.audio?.peakAmplitude {
            var value = "peak " + formatAmplitude(peak)
            if let avg = meta?.audio?.averageAmplitude { value += " · avg " + formatAmplitude(avg) }
            transcription.append(.init(.level, value))
        }
        add(.transcription, transcription)

        // Delivery — where the text went and what touched it on the way.
        var delivery: [TOParticular] = []
        if let route = nonEmpty(meta?.routing?.mode) {
            let delivered = meta?.routing?.wasRouted != false
            delivery.append(.init(.route, delivered ? route : "\(route) · not delivered"))
        }
        if let rule = nonEmpty(meta?.refinement?.ruleName) { delivery.append(.init(.rule, rule)) }
        if let refineModel = nonEmpty(meta?.refinement?.model) { delivery.append(.init(.refinedBy, refineModel)) }
        if let calls = meta?.serviceCalls, !calls.isEmpty {
            let failed = calls.filter { $0.status != "success" }.count
            var value = calls.count == 1 ? "1 call" : "\(calls.count) calls"
            let latency = calls.compactMap(\.latencyMs).reduce(0, +)
            if latency > 0 { value += " · " + formatMs(latency) }
            if failed > 0 { value += " · \(failed) failed" }
            delivery.append(.init(.services, value))
            let tokens = calls.compactMap(\.inputTokens).reduce(0, +) + calls.compactMap(\.outputTokens).reduce(0, +)
            if tokens > 0 { delivery.append(.init(.tokens, "\(tokens)")) }
        }
        add(.delivery, delivery)

        // Timing + record.
        var timing: [TOParticular] = []
        if let e2e = meta?.performance?.endToEndMs { timing.append(.init(.endToEnd, formatMs(e2e))) }
        if let inApp = meta?.performance?.inAppMs { timing.append(.init(.inApp, formatMs(inApp))) }
        if let modified = recording.lastModified,
           !Calendar.current.isDate(modified, inSameDayAs: recording.createdAt) {
            timing.append(.init(.edited, formatRelative(modified)))
        }
        timing.append(.init(.recordID, String(recording.id.uuidString.prefix(8)).lowercased()))
        if let session = nonEmpty(meta?.performance?.sessionId) {
            timing.append(.init(.session, String(session.prefix(8)).lowercased()))
        }
        add(.timing, timing)

        return groups
    }

    static func formatStamp(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute().second())
    }

    static func files(for recording: TalkieObject) -> [TOFileReference] {
        TOFileReferenceCatalog.references(for: recording)
    }

    /// One-line verso: `chatgpt · pasted · parakeet v3 · 51 w`.
    static func summaryParts(for recording: TalkieObject) -> [String] {
        var parts: [String] = []
        if let appName = recording.metadata?.app?.name,
           !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(shortenAppName(appName).lowercased())
        }
        if let route = recording.metadata?.routing?.mode,
           !route.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(route.lowercased())
        }
        if let model = recording.transcriptionModel, !model.isEmpty {
            parts.append(prettyModel(model).lowercased())
        }
        if recording.wordCount > 0 {
            parts.append("\(recording.wordCount) w")
        }
        return parts
    }

    static func prettyModel(_ raw: String) -> String {
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return raw }
        let family = parts[0].prefix(1).uppercased() + parts[0].dropFirst()
        let variant = parts[1]
            .replacing("openai_whisper-", with: "")
            .replacing("distil-whisper_distil-", with: "")
            .replacing("_", with: " ")
        return "\(family) \(variant)"
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = max(Int(seconds.rounded()), 0)
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    static func formatMs(_ ms: Int) -> String {
        if ms < 1000 { return "\(ms) ms" }
        return String(format: "%.2f s", Double(ms) / 1000.0)
    }

    static func formatAmplitude(_ value: Float) -> String {
        String(format: "%.2f", value)
    }

    static func formatRelative(_ date: Date) -> String {
        let interval = Date().timeIntervalSince(date)
        if interval < 60 { return "just now" }
        if interval < 3600 {
            let m = Int(interval / 60)
            return "\(m)m ago"
        }
        if interval < 86_400 {
            let h = Int(interval / 3600)
            return "\(h)h ago"
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "d MMM"
        return fmt.string(from: date)
    }

    static func shortenAppName(_ name: String) -> String {
        let lookup: [String: String] = [
            "visual studio code": "VS Code",
            "google chrome": "Chrome",
            "microsoft edge": "Edge",
            "chatgpt desktop": "ChatGPT",
            "claude desktop": "Claude",
            "iterm2": "iTerm2",
            "warp terminal": "Warp",
        ]
        if let mapped = lookup[name.lowercased()] { return mapped }
        return name
    }

    static func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        let collapsed = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
        if collapsed.count <= 28 { return collapsed }
        return "…" + collapsed.suffix(26)
    }

    static func primaryContext(for recording: TalkieObject) -> (label: String, value: String)? {
        if let cwd = recording.metadata?.context?.terminalWorkingDir,
           !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("cwd", shortPath(cwd))
        }
        if let browserURL = recording.metadata?.context?.browserURL,
           !browserURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("url", browserURL)
        }
        if let documentURL = recording.metadata?.context?.documentURL,
           !documentURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("doc", documentURL)
        }
        return nil
    }
}

struct TOMarginRail: View {
    let recording: TalkieObject
    @State private var showFiles = true

    /// Standard rail width. 220pt mirrors the existing `metadataAside`
    /// fixed-width column.
    static let preferredWidth: CGFloat = 220

    /// Width below which the rail collapses entirely. Tracking the
    /// gate here so `TalkieView.scrollContent` can read it and decide
    /// whether to render the rail. Lowered from 920 → 720 so the
    /// technical rail surfaces on more window sizes (the data is the
    /// whole point of the rail; collapsing too eagerly hides it).
    static let collapseBelow: CGFloat = 720

    var body: some View {
        let metadataGroups = groups
        let files = fileReferences

        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(metadataGroups.enumerated()), id: \.offset) { gi, group in
                groupView(group: group, isLast: gi == metadataGroups.count - 1 && files.isEmpty)
            }

            if !files.isEmpty {
                filesGroupView(files: files)
            }
        }
        .padding(.top, Self.eyebrowAlignmentInset)
        .onChange(of: recording.id) { _, _ in
            showFiles = true
        }
    }

    /// Drop the rail so its first `· SOURCE` kicker lines up with the
    /// masthead eyebrow (`· DICTATION`) rather than the catalog slug at
    /// the very top of the content column — the two `· LABEL` mono
    /// kickers share a baseline and read as one register. Derived from
    /// TOHeaderSection.MastheadLayout: toolbarTop(16) + slug line(~13) +
    /// toolbarBottom(6) + hairline(1) + masthead top(28).
    static let eyebrowAlignmentInset: CGFloat = 64

    /// Whether the rail has any groups to render for this recording.
    /// `TalkieView.scrollContent` reads this to skip reserving the
    /// 220pt column (and its 40pt gap + hairline rule) when the rail
    /// would otherwise render empty — single-paragraph memos with no
    /// technical metadata don't need the side gutter.
    static func hasContent(for recording: TalkieObject) -> Bool {
        let rail = TOMarginRail(recording: recording)
        return !rail.groups.isEmpty || !rail.fileReferences.isEmpty
    }

    // MARK: - Groups
    //
    // One block, not four. `Filed / Source / Transcription / Timing` was
    // four `· SECTION` eyebrows over seven facts in a 220pt column — more
    // chrome than content. They are all the same kind of thing (the
    // particulars of this document) so they read as one list.
    //
    // The rail is also now the single home for provenance and runtime.
    // Source, duration and word count used to be in the masthead byline
    // as well; duration additionally in the player and in the list row.
    // Stated once, here — and only while the rail is actually on screen
    // (`TalkieView` restores the byline and `TOMetadataRow` below the
    // collapse width).

    private var groups: [DocumentMetadataGroup] {
        let rows = TOParticularsCatalog.rows(for: recording)
        guard !rows.isEmpty else { return [] }
        return [.init(title: "Details", rows: rows)]
    }

    private var fileReferences: [TOFileReference] {
        TOFileReferenceCatalog.references(for: recording)
    }

    private func fileDisplayName(_ file: TOFileReference) -> String {
        if file.kind == "canonicalAudio", recording.type == .meeting {
            if recording.duration > 0 {
                return "\(TOParticularsCatalog.formatDuration(recording.duration)) mix"
            }
            return "Captured mix"
        }
        return TOParticularsCatalog.shortPath(file.path)
    }

    // MARK: - Group rendering (mirrors `metadataAside` in TOSharedComponents)

    @ViewBuilder
    private func groupView(group: DocumentMetadataGroup, isLast: Bool) -> some View {
        // Group title leads the eye (semibold, slightly darker); row
        // labels read as secondary captions softer than the title.
        // Spacing tightened — was loose given 10/11pt mono.
        VStack(alignment: .leading, spacing: 7) {
            Text("· \(group.title)")
                .objectSectionEyebrow()

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(group.rows.enumerated()), id: \.offset) { _, row in
                    rowView(row: row)
                }
            }

            // Inter-group hairline dropped — relying on the 18pt
            // group spacing alone reads cleaner than a near-invisible
            // 0.08-opacity rule that mostly added noise. The `isLast`
            // gate stays in the signature so callers can opt back in.
            if !isLast {
                Color.clear.frame(height: 0)
            }
        }
    }

    /// One row in a group. Long values (cwd paths, multi-word model
    /// names) shift to a stacked layout so middle-truncation never
    /// eats meaningful content; short values stay on the same line as
    /// the label for scanability.
    @ViewBuilder
    private func rowView(row: DocumentMetadataRow) -> some View {
        if shouldStack(row: row) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.label.lowercased())
                    .font(TypeScale.mono(size: 10, weight: .regular))
                    .foregroundStyle(Theme.current.foregroundMuted)
                Text(row.value)
                    .font(TypeScale.mono(size: 11, weight: .regular))
                    .foregroundStyle(
                        row.accent
                            ? Theme.current.accent
                            : Theme.current.foreground
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(row.label.lowercased())
                    .font(TypeScale.mono(size: 10, weight: .regular))
                    .foregroundStyle(Theme.current.foregroundMuted)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 10)
                Text(row.value)
                    .font(TypeScale.mono(size: 11, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(
                        row.accent
                            ? Theme.current.accent
                            : Theme.current.foreground
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    /// Heuristic: stack the label + value vertically when the value is
    /// too long to fit comfortably alongside its label at 220pt rail
    /// width. Paths (`cwd`) and long model strings benefit; short
    /// numerics stay inline.
    private func shouldStack(row: DocumentMetadataRow) -> Bool {
        if row.label.lowercased() == "cwd" { return true }
        return row.value.count > 16
    }

    // MARK: - File rendering

    private func filesGroupView(files: [TOFileReference]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("· Files")
                    .objectSectionEyebrow()

                Spacer(minLength: 8)
            }

            if files.count > 1 {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showFiles.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(showFiles ? "Hide files" : "Show files")
                            .font(TypeScale.mono(size: 10, weight: .regular))
                        Image(systemName: showFiles ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .light))
                    }
                    .foregroundStyle(Theme.current.foregroundSecondary)
                }
                .buttonStyle(.plain)
                .help(showFiles ? "Hide files" : "Show files")
            }

            if showFiles || files.count <= 1 {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(files) { file in
                        fileRow(file)
                    }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func fileRow(_ file: TOFileReference) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(file.label.lowercased())
                    .font(TypeScale.mono(size: 10, weight: .regular))
                    .foregroundStyle(Theme.current.foregroundMuted)
                    .lineLimit(1)

                Spacer(minLength: 6)

                fileActionButton(
                    systemName: "doc.on.doc",
                    help: "Copy path"
                ) {
                    copyPath(file)
                }

                fileActionButton(
                    systemName: "arrow.up.forward.square",
                    help: file.exists ? "Reveal in Finder" : "File not found",
                    disabled: !file.exists
                ) {
                    reveal(file)
                }
            }

            // A row only survives to here missing if it is a file we
            // actually wrote and can no longer find — real loss, so the
            // path itself carries the danger ink. No badge: the row is
            // three words wide and a capsule beside it was the loudest
            // thing in the rail.
            Text(fileDisplayName(file))
                .font(TypeScale.mono(size: 10, weight: .regular))
                .foregroundStyle(file.exists ? Theme.current.foreground : Danger.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(file.path)
        }
    }

    private func fileActionButton(
        systemName: String,
        help: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .medium))
                .frame(width: 18, height: 18)
                .foregroundColor(
                    disabled
                        ? Theme.current.foregroundSecondary.opacity(0.28)
                        : Theme.current.foregroundSecondary.opacity(0.70)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    private func copyPath(_ file: TOFileReference) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(file.path, forType: .string)
    }

    private func reveal(_ file: TOFileReference) {
        guard file.exists else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file.url])
    }

}
