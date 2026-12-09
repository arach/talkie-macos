//
//  TOMeetingNotesSection.swift
//  Talkie
//
//  TLK-039 M5: generated meeting notes for `.meeting` objects.
//  Renders the selected `MeetingNotesRun` from assets — summary, decisions,
//  action items with owners — plus the full rendered markdown behind a
//  disclosure, a "Regenerate" affordance, and a STALE badge when the selected
//  annotation revision has moved past the revision the notes consumed.
//  Self-gates: renders nothing when the row has no notes run and no turns.
//
//  Named TOMeetingNotesSection because TONotesSection is already taken by the
//  user's scratchpad notes section (`SectionKind.notes`).
//

import SwiftUI
import TalkieKit

struct TOMeetingNotesSection: View {
    let slot: SectionSlot
    let recording: TalkieObject
    let settings: SettingsManager

    @State private var showMarkdown = false
    @State private var isRegenerating = false
    /// Run ID of a failure notice the user dismissed, so it does not come back
    /// every time the view re-renders.
    @State private var dismissedFailureRunID: String?

    private var run: MeetingNotesRun? {
        MeetingNotesSelection.selectedRun(in: recording.assets)
    }

    private var isStale: Bool {
        MeetingNotesSelection.isStale(assets: recording.assets)
    }

    /// The section appears once a meeting has something to make notes from,
    /// so the Generate affordance has a home before the first run exists.
    /// Matches the payload builder: turns OR a transcript is enough, so a
    /// meeting whose diarization failed can still be written up (review S2).
    private var hasSource: Bool {
        MeetingNotesSelection.hasSource(assets: recording.assets,
                                        transcriptText: recording.text)
    }

    /// A regeneration that failed while good notes stayed selected (review S1).
    /// Without this the failure is invisible: the selection stays on the last
    /// success and the body renders pixel-identical to before the attempt.
    private var unseenFailure: MeetingNotesRun? {
        guard let selected = run, selected.status == "success" else { return nil }
        guard let runs = recording.assets?.meetingNotesRuns else { return nil }
        guard let failure = runs
            .filter({ $0.status != "success" && $0.createdAt > selected.createdAt })
            .max(by: { $0.createdAt < $1.createdAt })
        else { return nil }
        return failure.id == dismissedFailureRunID ? nil : failure
    }

    private var accent: Color {
        ThemedScopeAccent.kind(for: .meeting)
    }

    /// Whether a successful run produced anything this card can show.
    ///
    /// The summary lives in the masthead, so a run that wrote only a summary
    /// leaves this card with nothing but its own chrome — worth saying out
    /// loud rather than rendering as a mystery gap.
    private func hasOutcomes(_ run: MeetingNotesRun) -> Bool {
        !(run.decisions ?? []).isEmpty || !(run.actionItems ?? []).isEmpty
    }

    var body: some View {
        if run != nil || hasSource {
            VStack(alignment: .leading, spacing: Spacing.md) {
                header

                if let failure = unseenFailure {
                    failureNotice(failure)
                }

                if let run, run.status == "success" {
                    successBody(run)
                } else if let run {
                    failureBody(run)
                } else {
                    placeholderBody
                }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: "sparkles")
                .font(.system(size: 10))
                .foregroundColor(accent)

            Text("Notes")
                .objectSectionEyebrow()

            // A failed run is failed, not stale — the failure card already says
            // so, and two badges on one state is noise (review N1).
            if isStale, run?.status == "success" {
                Text("Stale")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.12)))
                    .overlay(Capsule().stroke(Color.orange.opacity(0.25), lineWidth: 0.5))
                    .help("The conversation changed after these notes were written.")
            }

            Spacer()

            regenerateButton
        }
    }

    private var regenerateButton: some View {
        Button {
            regenerate()
        } label: {
            HStack(spacing: Spacing.xs) {
                if isRegenerating {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                        .frame(width: 10, height: 10)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 9, weight: .medium))
                }
                Text(run == nil ? "Generate notes" : "Regenerate notes")
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundColor(isRegenerating ? Theme.current.foregroundMuted : Theme.current.foregroundSecondary)
        }
        .buttonStyle(.plain)
        .disabled(isRegenerating || !hasSource)
        .help("Write a new set of notes from the current conversation. Previous notes are kept.")
    }

    // MARK: - Bodies

    @ViewBuilder
    private func successBody(_ run: MeetingNotesRun) -> some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            // The summary is not repeated here — it leads the page as the
            // masthead standfirst. This card carries what a paragraph cannot:
            // the outcomes, and where they came from.
            if let decisions = run.decisions, !decisions.isEmpty {
                listBlock(label: "Decisions", icon: "checkmark.seal") {
                    ForEach(Array(decisions.enumerated()), id: \.offset) { _, decision in
                        bulletRow(decision)
                    }
                }
            }

            if let items = run.actionItems, !items.isEmpty {
                listBlock(label: "Action items", icon: "checklist") {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        actionRow(item)
                    }
                }
            }

            if !hasOutcomes(run) {
                Text("These notes recorded no decisions or action items.")
                    .font(Theme.current.contentFontSM)
                    .foregroundColor(ThemedScopeInk.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }

            provenance(run)
            markdownDisclosure(run)
                .padding(.bottom, Spacing.sm)
        }
    }

    @ViewBuilder
    private func failureBody(_ run: MeetingNotesRun) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 10))
                    .foregroundColor(.orange)
                Text("Notes could not be generated")
                    .font(Theme.current.fontSMMedium)
                    .foregroundColor(Theme.current.foreground)
            }
            if let error = run.error, !error.isEmpty {
                Text(error)
                    .font(Theme.current.contentFontSM)
                    .foregroundColor(Theme.current.foregroundSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.sm)
                .fill(Color.orange.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.sm)
                .stroke(Color.orange.opacity(0.18), lineWidth: 0.5)
        )
    }

    /// One dismissible line: the notes below are the previous, good ones, and
    /// the attempt the user just made did not land.
    private func failureNotice(_ failure: MeetingNotesRun) -> some View {
        HStack(alignment: .top, spacing: Spacing.xs) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 10))
                .foregroundColor(.orange)
            Text("Regenerate failed — showing previous notes")
                .font(Theme.current.fontSM)
                .foregroundColor(Theme.current.foregroundSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: Spacing.xs)

            Button {
                dismissedFailureRunID = failure.id
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(ThemedScopeInk.faint)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss the failed regeneration notice")
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.sm)
                .fill(Color.orange.opacity(0.06))
        )
        .help(failure.error ?? "The model did not return usable notes.")
        .accessibilityElement(children: .combine)
        .accessibilityHint(failure.error ?? "")
    }

    private var placeholderBody: some View {
        Text("No notes yet for this meeting.")
            .font(.system(size: 11))
            .foregroundColor(ThemedScopeInk.faint)
    }

    // MARK: - Blocks

    private func listBlock<Content: View>(
        label: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.xs) {
                Image(systemName: icon)
                    .font(.system(size: 9))
                    .foregroundColor(accent)
                Text(label)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(Theme.current.foregroundSecondary)
            }

            VStack(alignment: .leading, spacing: Spacing.xs) {
                content()
            }
            .padding(Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.sm)
                    .fill(Theme.current.foreground.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.sm)
                    .stroke(Theme.current.foreground.opacity(0.06), lineWidth: 0.5)
            )
        }
    }

    private func bulletRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: Spacing.xs) {
            Text("•")
                .font(.system(size: 11))
                .foregroundColor(ThemedScopeInk.faint)
            Text(text)
                .font(Theme.current.contentFontBody)
                .foregroundColor(ThemedScopeInk.dim)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func actionRow(_ item: MeetingActionItem) -> some View {
        HStack(alignment: .top, spacing: Spacing.xs) {
            Image(systemName: "square")
                .font(.system(size: 10))
                .foregroundColor(ThemedScopeInk.faint)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.text)
                    .font(Theme.current.contentFontBody)
                    .foregroundColor(ThemedScopeInk.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if let owner = item.owner, !owner.isEmpty {
                    Text(owner)
                        .font(Theme.current.contentFontSMMedium)
                        .foregroundColor(accent)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func markdownDisclosure(_ run: MeetingNotesRun) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showMarkdown.toggle()
                }
            } label: {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: showMarkdown ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .medium))
                    Text("Show markdown")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundColor(Theme.current.foregroundSecondary)
            }
            .buttonStyle(.plain)

            if showMarkdown {
                Text(run.markdown)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Theme.current.foregroundSecondary)
                    .padding(Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.sm)
                            .fill(Theme.current.foreground.opacity(0.04))
                    )
                    .textSelection(.enabled)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func provenance(_ run: MeetingNotesRun) -> some View {
        HStack(spacing: Spacing.xs) {
            Text(run.model ?? run.provider)
            Text("·")
            Text("rev \(run.sourceRevision)")
                .help("Revision \(run.sourceRevision) of the conversation these notes were written from.")
            Text("·")
            // Date and time: two runs on the same day were indistinguishable
            // with a date alone (review N2).
            Text(run.createdAt.formatted(date: .abbreviated, time: .shortened))
        }
        .font(.techLabelSmall)
        .foregroundColor(ThemedScopeInk.faint)
    }

    // MARK: - Actions

    private func regenerate() {
        guard !isRegenerating else { return }
        isRegenerating = true
        let objectID = recording.id
        Task { @MainActor in
            await MeetingNotesService.shared.regenerate(objectID: objectID)
            isRegenerating = false
        }
    }
}
