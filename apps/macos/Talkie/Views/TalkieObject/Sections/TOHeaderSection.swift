//
//  TOHeaderSection.swift
//  Talkie
//
//  Editorial masthead for a TalkieObject detail pane.
//  Eyebrow row (· TYPE ····· DATE) → serif headline → mono byline
//  (provenance · duration). Replaces the dashboard-style metric pills
//  + four-column metadata grid the older detail header carried.
//
//  Deeper technical metadata (model, confidence, perf timings, audio
//  peaks, file paths) belongs in the right-margin metadata column —
//  see design/studio/components/studies/MacMemoDetail.tsx for the
//  canonical composition.
//

import SwiftUI
import TalkieKit

private let log = Log(.ui)

enum HeaderPresentation: Sendable {
    case article
    case slip
}

struct TOHeaderSection: View {
    let recording: TalkieObject
    let settings: SettingsManager

    var isEditing: Bool = false
    var isAlwaysEditable: Bool = false
    @Binding var editedTitle: String
    @FocusState.Binding var titleFieldFocused: Bool

    /// On-demand JSON inspector toggle. When the overflow menu's
    /// "View as JSON" item flips this to true the transcript section
    /// renders the JSON payload; otherwise the body reads as the normal
    /// editorial document. Replaces the persistent TEXT/JSON tab pair.
    var showJSON: Binding<Bool>? = nil

    var onToggleEdit: () -> Void = {}
    var onCancelEdit: () -> Void = {}
    var onSaveEdit: () -> Void = {}
    var onDelete: () -> Void = {}
    var onOpenInCompose: (() -> Void)? = nil
    var onShare: (() -> Void)? = nil
    var onExport: (() -> Void)? = nil
    /// Memo-only — when set, surfaces a "Continue" chip in the inline
    /// action row. Migrated out of the transcript-card's bottom overlay,
    /// which was clipping the label and leaving a stranded red dot.
    var onContinueMemo: (() -> Void)? = nil
    var pinnedWorkflows: [Workflow] = []
    var processingWorkflowIDs: Set<UUID> = []
    var onExecuteWorkflow: (Workflow) -> Void = { _ in }
    var onShowWorkflowPicker: () -> Void = {}
    /// Applies a rewritten transcript from the formatting quick actions
    /// (paragraph pass / filler removal). The parent routes it through
    /// its standard save gate so the change lands in content_history.
    var onApplyTranscript: ((String) -> Void)? = nil
    /// True when `TalkieView` is rendering the right-margin rail beside
    /// this document. The rail states provenance and runtime; when it is
    /// collapsed (narrow pane) the byline and the context row come back
    /// into the flow so those facts are never simply lost.
    var railVisible: Bool = false
    /// Article masthead (headline + standfirst) or slip head (eyebrow
    /// only). Slip types do not print a derived headline on the page.
    var presentation: HeaderPresentation = .article
    /// The memo Format / Clean / workflow row. Off where the composer
    /// carries the same actions.
    var showsInlineActions: Bool = true
    /// The "You" turn line. When set, it sits between the headline and the
    /// standfirst, and the standfirst indents under it as the turn's body.
    var turnHeader: AnyView? = nil
    var isDirty: Bool = false
    var showSavedBadge: Bool = false
    var onTitleChange: (() -> Void)? = nil

    /// Tracks which tool button (if any) is currently hovered. Drives the
    /// idle → ink contrast jump that the studio's `ToolButton` does on
    /// hover; the Swift port previously collapsed both states into a
    /// single dim foreground, which is why the buttons read as faint
    /// chrome instead of interactive controls.
    @State private var hoveredLabel: String? = nil

    /// Transient label text for the Format / Clean chips when the action
    /// was a no-op (e.g. "Already structured", "No fillers") so the
    /// chip itself reports why nothing changed.
    @State private var formatFlash: String? = nil
    @State private var cleanFlash: String? = nil

    /// True while the Apple Intelligence paragraph pass is running —
    /// swaps the Format chip's glyph for a spinner.
    @State private var isFormattingTranscript = false

    // MARK: - Body
    //
    // Composition (studio MacMemoDetail.tsx — one-to-one):
    //   Toolbar (printer's slug) — sequence · type ……… Star · Pin · Share · Export · ⋯
    //   Hairline
    //   Masthead — eyebrow row · serif headline 34pt · byline (provenance · duration)

    var body: some View {
        if isAlwaysEditable {
            // Notes: no title header — the NoteComposeCard first line IS the title.
            EmptyView()
        } else if presentation == .slip {
            VStack(alignment: .leading, spacing: 0) {
                if isEditing {
                    toolbarSlug
                    hairline
                }
                eyebrowRow
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                // The catalog number folded into the eyebrow. A whole
                // line of chrome plus a full-width rule to print six
                // characters was the page's first band, above the
                // headline, and it said less than the eyebrow beside it.
                // The slug band survives only in editing mode, where it
                // carries Cancel / Save.
                if isEditing {
                    toolbarSlug
                    hairline
                }
                masthead
                    .padding(.horizontal, MastheadLayout.horizontalPadding)
                    .padding(.top, MastheadLayout.topPadding)
                    .padding(.bottom, turnHeader == nil ? MastheadLayout.bottomPadding : 0)
            }
        }
    }

    // MARK: - Layout constants

    /// Avatar width plus its gap: where a turn's body text starts.
    static let turnIndent: CGFloat = 32

    // Mirrors design/studio/components/studies/MacMemoDetail.tsx but
    // with a touch more breathing room than the studio numbers. Extra
    // masthead bottom puts air between the byline and the body so the
    // title block reads as a distinct beat.
    private enum MastheadLayout {
        static let horizontalPadding: CGFloat = 36
        static let topPadding: CGFloat = 28
        static let bottomPadding: CGFloat = 36
        // Toolbar carries only the catalog number now (actions moved
        // inline beneath the byline) — its breathing budget can shrink.
        static let toolbarTopPadding: CGFloat = 16
        static let toolbarBottomPadding: CGFloat = 6
    }

    // MARK: - Toolbar slug

    @ViewBuilder
    private var toolbarSlug: some View {
        HStack(alignment: .center, spacing: 12) {
            // Catalog-number only at the top. Editorial actions
            // (Copy / Share / Export / ⋯) migrated to an inline row
            // beneath the byline so the document context owns them.
            Text(sequenceLabel)
                .font(ObjectChrome.slug)
                .foregroundStyle(sequenceTint)

            Spacer(minLength: 8)

            if isEditing {
                editingActions
            }
        }
        .padding(.horizontal, presentation == .slip ? 0 : MastheadLayout.horizontalPadding)
        .padding(.top, presentation == .slip ? 0 : MastheadLayout.toolbarTopPadding)
        .padding(.bottom, MastheadLayout.toolbarBottomPadding)
    }

    /// Sequence label tint by item type. Adds a quiet identifier color
    /// to the catalog number so M-/D-/N-/C- read distinctly without
    /// adding chrome. Matches the kind-letter tints used in the Library
    /// list rows.
    private var sequenceTint: Color {
        ThemedScopeAccent.kind(for: recording.type)
    }

    private var hairline: some View {
        ThemedScopeRule(.section)
    }

    /// "M-CB0B" / "D-3792" — type letter prefix + first four hex chars
    /// of the UUID. Reads like a catalog number without exposing the
    /// full UUID.
    private var sequenceLabel: String {
        let prefix: String
        switch recording.type {
        case .memo:      prefix = "M"
        case .dictation: prefix = "D"
        case .note:      prefix = "N"
        case .capture:   prefix = "C"
        case .segment:   prefix = "S"
        case .selection: prefix = "X"
        case .meeting:   prefix = "MT"
        }
        let head = String(recording.id.uuidString.prefix(4))
        return "\(prefix)-\(head)"
    }

    // MARK: - Masthead

    private var masthead: some View {
        VStack(alignment: .leading, spacing: 0) {
            eyebrowRow
                .padding(.bottom, turnHeader == nil ? 8 : 6)
            headlineView
            if !isEditing, let turnHeader {
                turnHeader
                    .padding(.top, 20)
            }
            if !isEditing, let lead = leadParagraph {
                standfirstView(lead)
                    .padding(.top, turnHeader == nil ? 12 : 10)
                    .padding(.bottom, 8)
            } else {
                Color.clear.frame(height: 12)
            }
            // Byline and context row are the rail's material. They
            // render here only when the rail can't — otherwise the
            // duration is on the page three times (byline, player, list
            // row) and the source app twice.
            if showsByline {
                bylineRow
            }
            captureNoticeLine
            if !isEditing, !railVisible, showsMetadataRow {
                TOMetadataRow(recording: recording)
                    .padding(.top, 10)
            }
            if !isEditing, recording.isMemo, showsInlineActions {
                inlineActionRow
                    .padding(.top, 14)
            }
        }
    }

    /// Editorial standfirst — the lead paragraph promoted out of the
    /// body and into the masthead area, so the page has a magazine deck
    /// reading between headline and byline. Studio mock's body lead
    /// becomes the masthead's standfirst here.
    ///
    /// For long memos (>400 words) the standfirst is skipped entirely:
    /// the body will chunk and render the full transcript with proper
    /// paragraph breaks, and we don't want the masthead to swallow the
    /// whole wall of text via the "no-newline → whole-blob" fallback.
    private var leadParagraph: String? {
        // Meetings: the transcript is diarized speaker lines separated by
        // single newlines — "first paragraph" is the whole conversation, and
        // the masthead would swallow it ahead of the notes + conversation
        // sections (which is exactly what happened on 2026-08-23). The
        // meeting's deck is the generated notes summary; with no notes yet,
        // the masthead stays quiet and the sections speak.
        if recording.type == .meeting {
            guard let assets = recording.assets,
                  let selected = assets.selectedNotesRunID,
                  let run = assets.meetingNotesRuns?.first(where: { $0.id == selected }),
                  run.status == "success",
                  let summary = run.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !summary.isEmpty else { return nil }
            return summary
        }
        guard recording.wordCount <= 400 else { return nil }
        guard let text = recording.text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // First paragraph by double-newline, falling back to first
        // newline-bounded chunk, then to the whole string.
        let byDouble = trimmed
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let first = byDouble.first { return first }
        let bySingle = trimmed
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return bySingle.first ?? trimmed
    }

    @ViewBuilder
    private func standfirstView(_ lead: String) -> some View {
        if turnHeader != nil {
            threadStandfirst(lead)
        } else {
            editorialStandfirst(lead)
        }
    }

    /// Thread layout: the take as a transcript line. Timecode sits in the
    /// turn's gutter under the avatar, the words in the body column.
    private func threadStandfirst(_ lead: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("0:00")
                .font(TypeScale.mono(size: 10))
                .foregroundStyle(Theme.current.accent)
                .monospacedDigit()
                .frame(width: Self.turnIndent, alignment: .leading)
            Text(lead)
                .font(.system(size: 15))
                .foregroundColor(Theme.current.foreground.opacity(0.88))
                .lineSpacing(6)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func editorialStandfirst(_ lead: String) -> some View {
        // Meetings lead with the notes summary, not transcript-at-0:00,
        // so the time cue would be a lie there.
        let cue = Text(recording.type == .meeting ? "" : "0:00 · ")
            .font(ObjectChrome.byline)
            .foregroundStyle(Theme.current.accent)

        // Softened from full foreground to 0.78 so the standfirst reads
        // as editorial prose, not bolded headline weight. Combined with
        // the slightly wider line spacing it breathes.
        let prose = Text(lead)
            .font(standfirstFont)
            .foregroundColor(Theme.current.foreground.opacity(0.78))

        return (cue + prose)
            .lineSpacing(9)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var standfirstFont: Font {
        TypeScale.display(size: 18)
    }

    // MARK: - Eyebrow

    private var eyebrowRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            // In the thread layout the pane header's breadcrumb already
            // names the type and catalog number; the eyebrow keeps the date.
            if turnHeader == nil {
                Text("· \(recording.type.displayName)")
                    .font(ObjectChrome.eyebrow)
                    .foregroundStyle(Theme.current.foregroundSecondary)

                Text(sequenceLabel)
                    .font(ObjectChrome.slug)
                    .foregroundStyle(sequenceTint)

                ThemedScopeRule(.subtle)
            }

            if turnHeader != nil {
                Text(specLine)
                    .font(TypeScale.mono(size: 10))
                    .foregroundStyle(ThemedScopeInk.faint)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if presentation == .slip {
                Text(slipClock(recording.createdAt))
                    .font(ObjectChrome.slug)
                    .foregroundStyle(ThemedScopeInk.subtle)
            } else {
                // Editorial italic instead of mono — adds magazine cadence
                // between the structural eyebrow and the serif headline below.
                Text(eyebrowDate(recording.createdAt))
                    .font(eyebrowItalicFont)
                    .foregroundColor(Theme.current.foregroundSecondary.opacity(0.70))
                    // The rule absorbs a narrow column; the stamp never wraps.
                    .lineLimit(1)
                    .fixedSize()
            }

            if turnHeader != nil {
                Spacer(minLength: 8)
            }

            saveStatusChip
                .animation(.easeInOut(duration: 0.2), value: isDirty)
                .animation(.easeInOut(duration: 0.2), value: showSavedBadge)
        }
    }

    /// Tiny save-state chip near the title. `Saving…` while there are
    /// unsaved local edits; flips to `✓ Saved` for ~1.5s after a write
    /// commits, then clears. Empty otherwise — so the eyebrow only grows
    /// in length when there's actual saving activity to surface.
    @ViewBuilder
    private var saveStatusChip: some View {
        if isDirty {
            HStack(spacing: 5) {
                Circle()
                    .fill(Theme.current.foregroundMuted)
                    .frame(width: 5, height: 5)
                Text("Saving…")
                    .font(ObjectChrome.chip)
                    .foregroundStyle(Theme.current.foregroundMuted)
            }
            .transition(.opacity)
        } else if showSavedBadge {
            HStack(spacing: 5) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .medium))
                Text("Saved")
                    .font(ObjectChrome.chip)
            }
            .foregroundStyle(Theme.current.accent)
            .transition(.opacity)
        } else {
            EmptyView()
        }
    }

    /// Italic Newsreader at the eyebrow size. Falls back to the system
    /// serif italic if Newsreader-Italic isn't loaded.
    private var eyebrowItalicFont: Font {
        TypeScale.displayItalic(size: 12)
    }

    // MARK: - Headline

    private var headlineView: some View {
        Group {
            if isEditing {
                TextField("Title", text: $editedTitle)
                    .font(serifHeadlineFont)
                    .foregroundColor(Theme.current.foreground)
                    .textFieldStyle(.plain)
                    .focused($titleFieldFocused)
                    .onChange(of: editedTitle) { _, _ in onTitleChange?() }
            } else {
                Text(headerTitle)
                    .font(serifHeadlineFont)
                    .foregroundColor(Theme.current.foreground)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            // ~ -0.018em at 34pt
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 4)
    }

    private var serifHeadlineFont: Font {
        turnHeader != nil
            ? .system(size: 22, weight: .semibold)
            : TypeScale.display(size: 34, weight: .semibold)
    }

    // MARK: - Byline

    private var bylineRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(recording.source.displayName)
                .font(ObjectChrome.byline)
                .foregroundStyle(Theme.current.foregroundSecondary)

            if recording.duration > 0 {
                bylineDot
                Text(formatDuration(recording.duration))
                    .font(ObjectChrome.byline)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .monospacedDigit()
            }

            // Word count — adds a useful piece of context to the byline
            // without expanding the line beyond mono caps. Falls back to
            // the duration-only byline for items with no text.
            if recording.wordCount > 0 {
                bylineDot
                Text("\(recording.wordCount) words")
                    .font(ObjectChrome.byline)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .monospacedDigit()
            }

            if recording.type == .meeting, captureNoticeText == nil, hasLostMeetingChannel {
                Spacer(minLength: 12)
                meetingChannelByline
            }
        }
        .padding(.top, 6)
    }

    /// Lost-feed pips only. Healthy channels stay off the byline so a
    /// clean capture doesn't grow a MIC/SYS cluster next to the duration.
    private var meetingChannelByline: some View {
        HStack(spacing: 8) {
            ForEach(lostMeetingChannels, id: \.code) { channel in
                HStack(spacing: 5) {
                    PhosphorDot(
                        color: ThemedScopeAccent.brass,
                        size: 5
                    )
                    Text(channel.code)
                        .font(ObjectChrome.byline)
                        .foregroundStyle(ThemedScopeAccent.brass)
                    Text(channel.statusLabel)
                        .font(ObjectChrome.byline)
                        .foregroundStyle(ThemedScopeAccent.brass)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(channel.code) \(channel.statusLabel)")
            }
        }
    }

    private var lostMeetingChannels: [MeetingCaptureDisplay.Channel] {
        MeetingCaptureDisplay.channels(in: recording.metadata?.meeting).filter(\.lost)
    }

    private var hasLostMeetingChannel: Bool {
        !lostMeetingChannels.isEmpty
    }

    private var bylineDot: some View {
        Text("·")
            .font(ObjectChrome.byline)
            .foregroundStyle(Theme.current.foregroundMuted)
    }

    // MARK: - Capture notice (TLK-039)

    /// One caption line for a `.meeting` whose capture did not end cleanly.
    /// A truncated meeting that looks exactly like a complete one is the
    /// failure mode the spec's durability ladder exists to avoid, so the row's
    /// `metadata.meeting.outcome` gets a plain-language sentence here. Renders
    /// nothing for a completed capture or for any other object type.
    @ViewBuilder
    private var captureNoticeLine: some View {
        if let notice = captureNoticeText {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 10, weight: .light))
                Text(notice)
                    .font(ObjectChrome.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(ThemedScopeAccent.brass)
            .padding(.top, 6)
            .accessibilityElement(children: .combine)
        }
    }

    private var captureNoticeText: String? {
        guard recording.type == .meeting,
              let meeting = recording.metadata?.meeting,
              let raw = meeting.outcome,
              let outcome = MeetingCaptureOutcome(rawValue: raw),
              outcome != .completed
        else { return nil }

        switch outcome {
        case .completed:
            return nil
        case .interrupted:
            return meeting.recovered == true
                ? "Recording interrupted — recovered on relaunch, the final moments may be missing."
                : "Recording interrupted — the final moments may be missing."
        case .oneFeedLost:
            // Which half survived is the most important fact about a degraded
            // meeting (review S3): mic lost means the remote side only, system
            // lost means your side only.
            return MeetingCaptureDisplay.oneFeedLostText(meeting)
        case .autoStopped:
            return "Recording stopped automatically when the meeting audio ended."
        case .discarded:
            return "This recording was discarded."
        }
    }

    /// Kept as a thin wrapper so existing call sites and tests keep compiling
    /// against the header type. The sentence lives in `MeetingCaptureDisplay`.
    static func oneFeedLostText(_ meeting: MeetingCaptureInfo) -> String {
        MeetingCaptureDisplay.oneFeedLostText(meeting)
    }

    // MARK: - Toolbar Actions

    @ViewBuilder
    private var editingActions: some View {
        HStack(spacing: 8) {
            Button("Cancel") { onCancelEdit() }
                .buttonStyle(.plain)
                .font(ObjectChrome.tool)
                .foregroundStyle(Theme.current.foregroundSecondary)

            Button("Save") { onSaveEdit() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!isDirty)
        }
    }

    @ViewBuilder
    private var readingActions: some View {
        // Legacy in-toolbar action group — kept here only so the
        // editing-actions branch can fall back to it if needed.
        // The reading-mode inline action row is `inlineActionRow`.
        HStack(spacing: 4) { EmptyView() }
    }

    /// Memo-only tool row. The editorial cluster (Copy / Share / Export /
    /// JSON / ⋯) moved to `TOActionBand`, which rides the transport at
    /// the foot of the document — one action band on the page instead of
    /// three stacked under the byline. What stays here is memo-specific
    /// *tooling*: the formatting pass and the pinned workflows. Those act
    /// on the document, so they belong beside it, not beside the delete.
    @ViewBuilder
    private var inlineActionRow: some View {
        HStack(spacing: 8) {
            if onApplyTranscript != nil {
                transcriptFormattingActions
            }
            memoWorkflowActions
            Spacer(minLength: 8)
        }
    }

    @ViewBuilder
    private var memoWorkflowActions: some View {
        ForEach(Array(pinnedWorkflows.prefix(2))) { workflow in
            workflowActionButton(workflow: workflow)
        }

        inlineActionButton(
            label: "Run",
            icon: "wand.and.stars",
            action: onShowWorkflowPicker
        )
    }

    private func workflowActionButton(workflow: Workflow) -> some View {
        let hoverKey = "workflow:\(workflow.id.uuidString)"
        let active = hoveredLabel == hoverKey
        let isProcessing = processingWorkflowIDs.contains(workflow.id)
        let fg = active ? Theme.current.foreground : Theme.current.foregroundSecondary
        let border = active ? Theme.current.foreground.opacity(0.16) : Theme.current.foreground.opacity(0.10)

        return Button {
            onExecuteWorkflow(workflow)
        } label: {
            HStack(spacing: 5) {
                if isProcessing {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 11, height: 11)
                } else {
                    Image(systemName: workflow.icon)
                        .font(.system(size: 11, weight: .regular))
                        .frame(width: 11, height: 11)
                }

                Text(workflow.name)
                    .font(ObjectChrome.chip)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 132, alignment: .leading)
            }
            .foregroundColor(fg)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(active ? Theme.current.foreground.opacity(0.06) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(border, lineWidth: 0.5)
                    )
            )
            .animation(.easeOut(duration: 0.12), value: active)
        }
        .buttonStyle(.plain)
        .disabled(isProcessing)
        .onHover { hovering in
            hoveredLabel = hovering ? hoverKey : (hoveredLabel == hoverKey ? nil : hoveredLabel)
        }
        .help(isProcessing ? "Running \(workflow.name)" : "Run \(workflow.name)")
    }

    // MARK: - Transcript Formatting Quick Actions

    /// Format + Clean chips. Format runs the conservative Apple
    /// Intelligence paragraph pass (`TextFormattingService`); Clean
    /// strips filler words deterministically. Both rewrite the
    /// transcript in place via `onApplyTranscript`.
    @ViewBuilder
    private var transcriptFormattingActions: some View {
        formatChip
        inlineActionButton(
            label: cleanFlash ?? "Clean",
            icon: "text.badge.minus",
            action: removeFillerWords
        )
    }

    /// Format chip — styled like the workflow chips so the spinner swap
    /// reads the same way a running workflow does. Label flashes the
    /// skip reason (e.g. "Already structured") when the pass is a no-op.
    @ViewBuilder
    private var formatChip: some View {
        let active = hoveredLabel == "Format"
        let fg = active ? Theme.current.foreground : Theme.current.foregroundSecondary
        let border = active ? Theme.current.foreground.opacity(0.16) : Theme.current.foreground.opacity(0.10)

        Button(action: runTranscriptFormat) {
            HStack(spacing: 5) {
                if isFormattingTranscript {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 11, height: 11)
                } else {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 11, weight: .regular))
                        .frame(width: 11, height: 11)
                }

                Text((formatFlash ?? "Format"))
                    .font(ObjectChrome.chip)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 160, alignment: .leading)
            }
            .foregroundColor(fg)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(active ? Theme.current.foreground.opacity(0.06) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(border, lineWidth: 0.5)
                    )
            )
            .animation(.easeOut(duration: 0.12), value: active)
        }
        .buttonStyle(.plain)
        .disabled(isFormattingTranscript)
        .onHover { hovering in
            hoveredLabel = hovering ? "Format" : (hoveredLabel == "Format" ? nil : hoveredLabel)
        }
        .help(isFormattingTranscript ? "Formatting transcript" : "Add paragraph breaks (Apple Intelligence)")
    }

    /// Apple Intelligence paragraph pass. Skips (with a flashed reason)
    /// when the service deems the text too short, already structured,
    /// or otherwise not worth rewriting.
    private func runTranscriptFormat() {
        guard let onApplyTranscript,
              let text = recording.text, !text.isEmpty,
              !isFormattingTranscript else { return }
        isFormattingTranscript = true
        Task { @MainActor in
            let result = await TextFormattingService.shared.formatTranscriptIfUseful(text)
            isFormattingTranscript = false
            if result.didFormat {
                onApplyTranscript(result.activeText)
            } else {
                flashFormat(result.stepSubtitle)
            }
        }
    }

    /// Deterministic filler-word removal — no model, instant.
    private func removeFillerWords() {
        guard let onApplyTranscript,
              let text = recording.text, !text.isEmpty else { return }
        let cleaned = strippingFillerWords(from: text)
        if cleaned == text {
            flashClean("No fillers")
        } else {
            onApplyTranscript(cleaned)
        }
    }

    /// Briefly swaps the Format chip label to `message`, then reverts.
    private func flashFormat(_ message: String) {
        withAnimation(.easeOut(duration: 0.12)) { formatFlash = message }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1600))
            withAnimation(.easeOut(duration: 0.18)) { formatFlash = nil }
        }
    }

    /// Briefly swaps the Clean chip label to `message`, then reverts.
    private func flashClean(_ message: String) {
        withAnimation(.easeOut(duration: 0.12)) { cleanFlash = message }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1600))
            withAnimation(.easeOut(duration: 0.18)) { cleanFlash = nil }
        }
    }

    /// Conservative filler pass: strips um/uh/erm/ah/er tokens plus any
    /// comma glued to them, then repairs the whitespace and punctuation
    /// spacing the removal leaves behind. Anything unrecognized stays.
    private func strippingFillerWords(from text: String) -> String {
        var result = text.replacing(/(?i)\b(?:um+|uh+|erm+|ah+|er)\b[ \t]*,?[ \t]*/) { _ in " " }
        result = result.replacing(/[ \t]{2,}/, with: " ")
        result = result.replacing(/\ +([,.!?;:])/) { match in String(match.output.1) }
        result = result.replacing(/[ \t]+\n/, with: "\n")
        result = result.replacing(/\n[ \t]+/, with: "\n")
        return result
    }

    /// Continue-memo chip — replaces the stranded red dot that used to
    /// float between sections. Red-tinted to stay recognizable as "this
    /// continues the recording" without mimicking the primary amber.
    @ViewBuilder
    private func continueChip(action: @escaping () -> Void) -> some View {
        let active = hoveredLabel == "Continue"
        Button(action: action) {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                Text("Continue")
                    .font(ObjectChrome.chip)
            }
            .foregroundColor(active ? Color.red : Color.red.opacity(0.85))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.red.opacity(active ? 0.14 : 0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(Color.red.opacity(active ? 0.45 : 0.28), lineWidth: 0.5)
                    )
            )
            .animation(.easeOut(duration: 0.12), value: active)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredLabel = hovering ? "Continue" : (hoveredLabel == "Continue" ? nil : hoveredLabel)
            NSCursor.pointingHand.set(); if !hovering { NSCursor.arrow.set() }
        }
        .help("Continue this memo")
    }

    /// View-as-JSON toggle — promoted out of the overflow menu so the
    /// state is visible at a glance and one click away. Becomes the
    /// active/lit state when JSON view is on, so the chip itself
    /// reflects which mode the body is in.
    @ViewBuilder
    private func inlineActionButton(
        label: String,
        icon: String,
        isPrimary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let active = hoveredLabel == label
        let signal = Theme.current.accent
        let fg: Color = {
            if isPrimary { return signal }
            return active ? Theme.current.foreground : Theme.current.foregroundSecondary
        }()
        let bg: Color = {
            if isPrimary { return signal.opacity(active ? 0.14 : 0.08) }
            return active ? Theme.current.foreground.opacity(0.06) : Color.clear
        }()
        let border: Color = {
            if isPrimary { return signal.opacity(active ? 0.55 : 0.32) }
            return active ? Theme.current.foreground.opacity(0.16) : Theme.current.foreground.opacity(0.10)
        }()

        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: isPrimary ? .semibold : .regular))
                Text(label)
                    .font(ObjectChrome.chip)
            }
            .foregroundColor(fg)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(bg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(border, lineWidth: 0.5)
                    )
            )
            .animation(.easeOut(duration: 0.12), value: active)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredLabel = hovering ? label : (hoveredLabel == label ? nil : hoveredLabel)
            if hovering {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .help(label)
    }

    // MARK: - Computed

    /// Meetings keep their byline unconditionally — it is where the
    /// lost-feed pips live, and a dropped channel is not metadata, it is
    /// a warning about the recording you are looking at.
    private var showsByline: Bool {
        recording.type == .meeting || !railVisible
    }

    /// Source, time, duration, words, and model already live in the
    /// byline or the margin rail. This row only appears when it would
    /// add something else (app, window, cwd/url, route).
    private var showsMetadataRow: Bool {
        TOMetadataRow.hasUniqueContent(for: recording)
    }

    private var headerTitle: String {
        // Dictations don't carry a user-set title. Derive a short
        // headline from the first sentence of the transcript so the
        // title doesn't repeat the eyebrow's "TODAY · 12:16 AM" stamp.
        // Falls back to the timestamp only when there's no text yet.
        if recording.isDictation {
            if let text = recording.text,
               let derived = deriveDictationHeadline(from: text) {
                return derived
            }
            return formatDateProminent(recording.createdAt)
        }

        if recording.type == .meeting,
           MeetingCaptureDisplay.isPlaceholderTitle(recording.title) {
            return MeetingCaptureDisplay.placeholderHeadline(duration: recording.duration)
        }

        if let title = recording.title, !title.isEmpty {
            return title
        }

        switch recording.type {
        case .note:
            return "Untitled Note"
        case .memo:
            return "Untitled Memo"
        case .segment:
            return "Untitled Segment"
        case .dictation:
            return formatDateProminent(recording.createdAt)
        case .selection:
            return formatDateProminent(recording.createdAt)
        case .capture:
            return "Untitled Capture"
        case .meeting:
            return MeetingCaptureDisplay.placeholderHeadline(duration: recording.duration)
        }
    }

    /// First-sentence headline derivation for dictations. Cuts at the
    /// first sentence terminator, capped at ~9 words, trims trailing
    /// punctuation. Returns nil if the transcript is empty / unusable.
    private func deriveDictationHeadline(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // First sentence: take up to the first . ! ? (excluding trailing
        // ellipses we'll trim later).
        let terminators: Set<Character> = [".", "!", "?"]
        var firstSentence = trimmed
        if let idx = trimmed.firstIndex(where: { terminators.contains($0) }) {
            firstSentence = String(trimmed[..<idx])
        }

        // Cap at 9 words so the headline fits one line at 34pt serif.
        let words = firstSentence.split(separator: " ").prefix(9)
        guard !words.isEmpty else { return nil }
        var headline = words.joined(separator: " ")

        // Trim hanging conjunctions / fragments at the end.
        let hanging: Set<String> = ["and", "but", "or", "so", "if", "when", "to", "of", "the", "a", "an"]
        while let last = headline.split(separator: " ").last,
              hanging.contains(last.lowercased()) {
            headline = headline
                .split(separator: " ")
                .dropLast()
                .joined(separator: " ")
        }

        // Add an ellipsis if we truncated the source.
        let originalWordCount = trimmed.split(separator: " ").count
        if originalWordCount > 9 && !headline.hasSuffix("…") {
            headline += "…"
        }

        return headline.isEmpty ? nil : headline
    }

    // MARK: - Actions

    // MARK: - Formatting

    /// Slip head clock — the study prints the time of day, not the
    /// TODAY · prefix the article eyebrow uses.
    private func slipClock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }

    /// Thread eyebrow: "DICTATION · 2026-10-09 23:22:06 → GHOSTTY". The
    /// pane header carries the catalog number, so it isn't repeated here.
    private var specLine: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var line = "\(recording.type.displayName.uppercased()) · \(formatter.string(from: recording.createdAt))"
        let meta = recording.metadata
        for context in [meta?.endApp, meta?.app] {
            if let name = context?.name?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                line += " → \(TOParticularsCatalog.shortenAppName(name).uppercased())"
                break
            }
        }
        return line
    }

    /// Eyebrow date — "TODAY · 10:58 AM", "YESTERDAY · 4:32 PM", "MAY 18 · 9:14 AM",
    /// uppercase to read as caps chrome rather than prose.
    private func eyebrowDate(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        let prefix: String
        if calendar.isDateInToday(date) {
            prefix = "TODAY"
        } else if calendar.isDateInYesterday(date) {
            prefix = "YESTERDAY"
        } else if calendar.isDate(date, equalTo: Date(), toGranularity: .weekOfYear) {
            formatter.dateFormat = "EEE"
            prefix = formatter.string(from: date)
        } else if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            formatter.dateFormat = "MMM d"
            prefix = formatter.string(from: date)
        } else {
            formatter.dateFormat = "MMM d, yyyy"
            prefix = formatter.string(from: date)
        }
        formatter.dateFormat = "h:mm a"
        return "\(prefix) · \(formatter.string(from: date))"
    }

    /// Headline / title fallback — same logic as before, used when the
    /// recording has no user-set title.
    private func formatDateProminent(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()

        if calendar.isDateInToday(date) {
            formatter.dateFormat = "'Today at' h:mm a"
        } else if calendar.isDateInYesterday(date) {
            formatter.dateFormat = "'Yesterday at' h:mm a"
        } else if calendar.isDate(date, equalTo: Date(), toGranularity: .weekOfYear) {
            formatter.dateFormat = "EEEE 'at' h:mm a"
        } else if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            formatter.dateFormat = "MMM d 'at' h:mm a"
        } else {
            formatter.dateFormat = "MMM d, yyyy 'at' h:mm a"
        }

        return formatter.string(from: date)
    }

    private func formatDuration(_ seconds: Double) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - Metadata Row

/// Compact "classic" metadata row. Keeps provenance/context in the
/// document flow so it remains visible even when the wide-window margin
/// rail collapses.
struct TOMetadataRow: View {
    let recording: TalkieObject

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.element.key) { index, item in
                    if index > 0 {
                        cellDivider
                    }
                    metadataCell(item)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 24)
    }

    // MARK: - Items

    private struct Item {
        let key: String
        let icon: String
        let label: String
        let value: String
        var accent: Bool = false
        var monospaced: Bool = false
        var help: String? = nil
        var maximumWidth: CGFloat? = nil
    }

    static func hasUniqueContent(for recording: TalkieObject) -> Bool {
        TOMetadataRow(recording: recording).hasUniqueItems
    }

    private var hasUniqueItems: Bool { !items.isEmpty }

    private var items: [Item] {
        var out: [Item] = []

        if let appName = firstNonEmpty(recording.metadata?.app?.name, flatMetadata["sourceApplicationName"]) {
            out.append(.init(
                key: "app",
                icon: "app",
                label: recording.isDictation || recording.isSelection ? "in" : "from",
                value: shortenAppName(appName),
                help: appName,
                maximumWidth: 150
            ))
        }

        if let windowTitle = recording.metadata?.app?.windowTitle,
           !windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append(.init(
                key: "window",
                icon: "macwindow",
                label: "window",
                value: windowTitle,
                help: windowTitle,
                maximumWidth: 210
            ))
        } else if let context = primaryContextValue {
            out.append(.init(
                key: "context",
                icon: context.icon,
                label: context.label,
                value: context.value,
                help: context.help,
                maximumWidth: 190
            ))
        }

        if let route = recording.metadata?.routing?.mode,
           !route.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append(.init(
                key: "route",
                icon: "arrow.turn.down.right",
                label: "route",
                value: route
            ))
        }

        return out
    }

    private var primaryContextValue: (icon: String, label: String, value: String, help: String?)? {
        if let cwd = recording.metadata?.context?.terminalWorkingDir,
           !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("terminal", "cwd", shortPath(cwd), cwd)
        }

        if let browserURL = recording.metadata?.context?.browserURL,
           !browserURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("globe", "url", displayURL(browserURL), browserURL)
        }

        if let documentURL = recording.metadata?.context?.documentURL,
           !documentURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("doc", "doc", displayURL(documentURL), documentURL)
        }

        if let sourceURL = flatMetadata["sourceURL"],
           !sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("link", "source", displayURL(sourceURL), sourceURL)
        }

        if let host = flatMetadata["bookmarkHost"],
           !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("globe", "site", host, nil)
        }

        if let fileCount = flatMetadata["fileCount"],
           !fileCount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("paperclip", "files", fileCount, nil)
        }

        return nil
    }

    private var flatMetadata: [String: String] {
        guard let json = recording.metadataJSON,
              let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }

        var out: [String: String] = [:]
        for (key, value) in dict {
            if let string = value as? String {
                out[key] = string
            } else if let number = value as? NSNumber {
                out[key] = number.stringValue
            }
        }
        return out
    }

    // MARK: - Cell Components

    private func metadataCell(_ item: Item) -> some View {
        HStack(spacing: 4) {
            Image(systemName: item.icon)
                .font(.system(size: 10, weight: .light))
                .foregroundStyle(item.accent ? Theme.current.accent : Theme.current.foregroundSecondary)
            Text(item.label)
                .font(ObjectChrome.chip)
                .foregroundStyle(Theme.current.foregroundSecondary)
            Text(item.value)
                .font(item.monospaced ? ObjectChrome.byline : ObjectChrome.caption)
                .monospacedDigit()
                .foregroundStyle(item.accent ? Theme.current.accent : Theme.current.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: item.maximumWidth, alignment: .leading)
        }
        .help(item.help ?? "\(item.label) \(item.value)")
    }

    private var cellDivider: some View {
        ThemedScopeRule(.subtle, axis: .vertical)
            .frame(height: 12)
    }

    // MARK: - Formatting

    private func firstNonEmpty(_ values: String?...) -> String? {
        values.compactMap { value in
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }.first
    }

    private func shortenAppName(_ name: String) -> String {
        let lookup: [String: String] = [
            "visual studio code": "VS Code",
            "google chrome": "Chrome",
            "microsoft edge": "Edge",
            "chatgpt desktop": "ChatGPT",
            "claude desktop": "Claude",
            "iterm2": "iTerm2",
            "warp terminal": "Warp",
        ]
        return lookup[name.lowercased()] ?? name
    }

    private func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        let collapsed = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
        if collapsed.count <= 28 { return String(collapsed) }
        return "…" + collapsed.suffix(26)
    }

    private func displayURL(_ raw: String) -> String {
        guard let url = URL(string: raw) else {
            return shortPath(raw)
        }
        if let host = url.host, !host.isEmpty {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return shortPath(url.path.isEmpty ? raw : url.path)
    }

}

// MARK: - Action Band

/// The document's one action band, rendered by `TalkieView` alongside the
/// transport at the foot of the page.
///
/// Previously three: the `COPY SHARE EXPORT JSON ⋯` slug under the byline,
/// a `RETRANSCRIBE` chip on the transcript card, and a lone `DELETE` at the
/// end of the document. Under a short dictation all three floated in dead
/// pane. Married to the player they have a floor to sit on, and the
/// overflow is permanently in reach rather than scrolled away with the
/// masthead — which is what let Delete go back into it.
struct TOActionBand: View {
    let recording: TalkieObject
    var showJSON: Binding<Bool>? = nil
    var isRetranscribing: Bool = false
    var onToggleEdit: () -> Void = {}
    var onShare: (() -> Void)? = nil
    var onExport: (() -> Void)? = nil
    var onOpenInCompose: (() -> Void)? = nil
    var onRetranscribe: ((String) -> Void)? = nil
    /// Memo-only. Demoted from a centered capsule pinned across the foot
    /// of the pane to one quiet chip in this band: it was the loudest
    /// thing on a page whose document had already ended, for an action
    /// almost nobody reaches for.
    var onContinueMemo: (() -> Void)? = nil
    var onDelete: () -> Void = {}
    /// Dictation / slip: COPY is the primary verb; Share / Export / JSON
    /// / Retranscribe / Change type / Delete live in the overflow.
    var compact: Bool = false

    @State private var hoveredLabel: String? = nil
    @State private var overflowHovered = false
    @State private var copied = false

    private let repository = TalkieObjectRepository()

    /// Copy / Share / Export / JSON need a document. A pending meeting
    /// has audio in the player, not text, so those chips would no-op.
    private var hasCopyableText: Bool {
        guard let text = recording.text?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !text.isEmpty
    }

    var body: some View {
        HStack(spacing: 8) {
            if isRetranscribing {
                retranscribingChip
            }
            if hasCopyableText {
                actionChip(label: copied ? "Copied" : "Copy",
                           icon: "doc.on.doc",
                           isPrimary: true,
                           action: copyTranscript)
                if !compact {
                    toolButton(label: "Share", action: onShare ?? shareRecording)
                    toolButton(label: "Export", action: onExport ?? exportRecording)
                    if let showJSON {
                        jsonToggleChip(showJSON: showJSON)
                    }
                }
            }
            if let onContinueMemo, !compact {
                toolButton(label: "Continue", action: onContinueMemo)
            }
            overflowMenu
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var retranscribingChip: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 11, weight: .regular))
            Text("Retranscribing")
                .font(ObjectChrome.chip)
        }
        .foregroundStyle(Signal.text)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 3)
                .fill(Signal.faint)
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(Signal.solid.opacity(0.33), lineWidth: BorderWidth.thin)
                )
        )
        .accessibilityLabel("Retranscribing")
    }

    // MARK: - Chips

    /// Primary chips render in the cobalt signal, not the user's accent.
    /// Cobalt is the family for the user acting on their own material;
    /// warm is the system acting. Copying a transcript is the former, and
    /// an ember COPY beside an ember `Parakeet v3` in the rail made the
    /// two read as the same kind of event.
    @ViewBuilder
    private func actionChip(
        label: String,
        icon: String,
        isPrimary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let active = hoveredLabel == label
        let signal = Accent.solid
        let fg: Color = isPrimary
            ? signal
            : (active ? Theme.current.foreground : Theme.current.foregroundSecondary)
        let bg: Color = isPrimary
            ? signal.opacity(active ? 0.14 : 0.08)
            : (active ? Theme.current.foreground.opacity(0.06) : Color.clear)
        let border: Color = isPrimary
            ? signal.opacity(active ? 0.55 : 0.32)
            : Theme.current.foreground.opacity(active ? 0.16 : 0.10)

        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: isPrimary ? .semibold : .regular))
                Text(label)
                    .font(ObjectChrome.chip)
            }
            .foregroundColor(fg)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(bg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(border, lineWidth: 0.5)
                    )
            )
            .animation(.easeOut(duration: 0.12), value: active)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredLabel = hovering ? label : (hoveredLabel == label ? nil : hoveredLabel)
            if hovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
        .help(label)
    }

    /// Mono-cased, no background. Idle = `foregroundSecondary`; hover =
    /// `foreground`. The contrast jump is the affordance.
    private func toolButton(label: String, action: @escaping () -> Void) -> some View {
        let active = hoveredLabel == label
        return Button(action: action) {
            Text(label)
                .font(ObjectChrome.tool)
                .foregroundColor(active ? Theme.current.foreground : Theme.current.foregroundSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .animation(.easeOut(duration: 0.12), value: active)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredLabel = hovering ? label : (hoveredLabel == label ? nil : hoveredLabel)
        }
        .help(label)
    }

    @ViewBuilder
    private func jsonToggleChip(showJSON: Binding<Bool>) -> some View {
        let on = showJSON.wrappedValue
        let active = hoveredLabel == "JSON"
        // Cobalt, not the user's accent — the payload is the user's own
        // material, same family as COPY.
        let signal = Accent.solid
        Button {
            showJSON.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "doc.text" : "curlybraces")
                    .font(.system(size: 11, weight: .regular))
                Text(on ? "Text" : "JSON")
                    .font(ObjectChrome.chip)
            }
            .foregroundStyle(
                on ? signal : (active ? Theme.current.foreground : Theme.current.foregroundSecondary)
            )
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(on
                        ? signal.opacity(0.10)
                        : (active ? Theme.current.foreground.opacity(0.06) : Color.clear))
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(
                                on
                                    ? signal.opacity(0.45)
                                    : Theme.current.foreground.opacity(active ? 0.16 : 0.10),
                                lineWidth: BorderWidth.thin
                            )
                    )
            )
            .animation(.easeOut(duration: 0.12), value: active)
            .animation(.easeOut(duration: 0.12), value: on)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredLabel = hovering ? "JSON" : (hoveredLabel == "JSON" ? nil : hoveredLabel)
            NSCursor.pointingHand.set(); if !hovering { NSCursor.arrow.set() }
        }
        .help(on ? "View as text" : "View as JSON")
    }

    // MARK: - Overflow

    private var overflowMenu: some View {
        Menu {
            if compact {
                if hasCopyableText {
                    Button(action: onShare ?? shareRecording) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    Button(action: onExport ?? exportRecording) {
                        Label("Export", systemImage: "square.and.arrow.down")
                    }
                    if let showJSON {
                        Button {
                            showJSON.wrappedValue.toggle()
                        } label: {
                            Label(
                                showJSON.wrappedValue ? "View as text" : "View as JSON",
                                systemImage: showJSON.wrappedValue ? "doc.text" : "curlybraces"
                            )
                        }
                    }
                }
                if let onContinueMemo {
                    Button(action: onContinueMemo) {
                        Label("Continue", systemImage: "plus.circle")
                    }
                }
                Divider()
            }

            Button(action: onToggleEdit) { Label("Edit", systemImage: "pencil") }

            if let onRetranscribe, recording.hasAudio {
                Menu(isRetranscribing ? "Retranscribing…" : "Retranscribe") {
                    Section("Parakeet") {
                        Button("V3 (25 languages, fast)") { onRetranscribe("parakeet:v3") }
                        Button("V2 (English, most accurate)") { onRetranscribe("parakeet:v2") }
                    }
                    Section("Whisper") {
                        Button("Small (balanced)") { onRetranscribe("whisper:openai_whisper-small") }
                        Button("Large V3 (best quality)") {
                            onRetranscribe("whisper:distil-whisper_distil-large-v3")
                        }
                    }
                }
                .disabled(isRetranscribing)
            }

            Menu("Change Type") {
                // Meetings are excluded: they're created by the meeting
                // capture pipeline (TLK-039), not by type conversion.
                ForEach(TalkieObjectType.allCases.filter { $0 != .meeting }, id: \.self) { newType in
                    Button {
                        changeType(to: newType)
                    } label: {
                        Label(newType.displayName, systemImage: newType.icon)
                    }
                    .disabled(recording.type == newType)
                }
            }

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(recording.id.uuidString, forType: .string)
            } label: {
                Label("Copy ID", systemImage: "number")
            }

            if let onOpenInCompose {
                Button(action: onOpenInCompose) {
                    Label("Open in Compose", systemImage: "square.and.pencil")
                }
            }

            Divider()

            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        } label: {
            Text("⋯")
                .font(.system(size: 13, weight: overflowHovered ? .medium : .regular))
                .foregroundColor(overflowHovered ? Theme.current.foreground : Theme.current.foregroundSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .animation(.easeOut(duration: 0.12), value: overflowHovered)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .onHover { overflowHovered = $0 }
        .fixedSize()
    }

    // MARK: - Actions

    private func copyTranscript() {
        guard let text = recording.text, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        withAnimation(.easeOut(duration: 0.12)) { copied = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1400))
            withAnimation(.easeOut(duration: 0.18)) { copied = false }
        }
    }

    /// Fallbacks only — `TalkieView` supplies the real share and export
    /// (markdown document, proper filename) through `onShare` / `onExport`.
    private func shareRecording() {
        guard let text = recording.text else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func exportRecording() {
        guard let text = recording.text, !text.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = (recording.title ?? recording.id.uuidString.prefix(8).description) + ".txt"
        if panel.runModal() == .OK, let url = panel.url {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func changeType(to newType: TalkieObjectType) {
        guard newType != recording.type else { return }
        Task {
            do {
                var updated = recording
                updated.type = newType
                updated.lastModified = Date()

                switch (recording.type, newType) {
                case (.note, .memo), (.dictation, .memo):
                    updated.promotedAt = Date()
                    updated.cloudSyncedAt = nil
                case (.memo, .note), (.memo, .dictation):
                    updated.cloudSyncedAt = nil
                default:
                    break
                }

                try await repository.saveRecording(updated)
                await RecordingsViewModel.shared.loadRecordings()
                log.info("Changed recording \(recording.id) type from \(recording.type.rawValue) to \(newType.rawValue)")
            } catch {
                log.error("Failed to change type: \(error.localizedDescription)")
            }
        }
    }
}
