//
//  TOSlipContainer.swift
//  Talkie
//
//  Small-object container for the Library detail pane. The pane is a
//  desk; the object is a slip sized to its content. One component
//  across both lengths: at length the slip outgrows itself into a
//  sheet and pulls particulars inside its own margin. Dictation is
//  first; other types opt in through SectionChrome.slip.
//

import SwiftUI
import TalkieKit

struct TOSlipContainer<Header: View, Document: View, Transport: View, Actions: View>: View {
    let recording: TalkieObject
    let paneWidth: CGFloat
    var isRetranscribing: Bool = false
    @ViewBuilder var header: () -> Header
    @ViewBuilder var bodyContent: () -> Document
    @ViewBuilder var transport: () -> Transport
    @ViewBuilder var actions: () -> Actions

    @State private var versoOpen = false

    private var isSheet: Bool {
        SlipLayout.isSheet(wordCount: recording.wordCount)
    }

    private var preferredWidth: CGFloat {
        SlipLayout.preferredMaxWidth(wordCount: recording.wordCount)
    }

    private var fillsPane: Bool {
        SlipLayout.fillsPane(paneWidth: paneWidth, preferred: preferredWidth)
    }

    private var outerInset: CGFloat {
        fillsPane ? SlipLayout.sheetInset : SlipLayout.deskInset
    }

    private var cardWidth: CGFloat {
        if fillsPane, paneWidth > 0 {
            return max(0, paneWidth - (2 * outerInset))
        }
        return preferredWidth
    }

    private var showInnerParticulars: Bool {
        isSheet && cardWidth >= SlipLayout.particularsInsideAbove
    }

    private var hasParticulars: Bool {
        !TOParticularsCatalog.rows(for: recording).isEmpty
            || !TOParticularsCatalog.files(for: recording).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            slipCard
        }
        .padding(.horizontal, outerInset)
        .padding(.top, Spacing.xxl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: recording.id) { versoOpen = false }
    }

    private var slipCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            header()
                .padding(.horizontal, SlipLayout.innerPadding)
                .padding(.top, Spacing.lg)

            if showInnerParticulars {
                sheetBody
                    .padding(.top, Spacing.md)
            } else {
                bodyContent()
                    .padding(.horizontal, SlipLayout.innerPadding)
                    .padding(.top, Spacing.md)
            }

            slipFoot
                .padding(.horizontal, SlipLayout.innerPadding)
                .padding(.top, Spacing.lg)
                .padding(.bottom, showInnerParticulars || versoOpen ? Spacing.sm : Spacing.md)

            if !showInnerParticulars, hasParticulars {
                TOSlipVerso(
                    recording: recording,
                    isRetranscribing: isRetranscribing,
                    isOpen: $versoOpen
                )
                .padding(.horizontal, SlipLayout.innerPadding)
                .padding(.bottom, Spacing.md)
            } else {
                Color.clear.frame(height: Spacing.xs)
            }
        }
        .frame(maxWidth: fillsPane ? .infinity : preferredWidth, alignment: .leading)
        .background(ThemedScopeCanvas.surface)
        .clipShape(RoundedRectangle(cornerRadius: SlipLayout.cornerRadius, style: .continuous))
        .cardBorder(
            cornerRadius: SlipLayout.cornerRadius,
            emphasis: .muted
        )
        .modifier(SlipLift(enabled: !fillsPane))
    }

    private var sheetBody: some View {
        HStack(alignment: .top, spacing: Spacing.md) {
            bodyContent()
                .frame(maxWidth: .infinity, alignment: .leading)

            ThemedScopeRule(.subtle, axis: .vertical)

            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("· Particulars")
                    .objectSectionEyebrow()
                TOSlipParticulars(
                    recording: recording,
                    isRetranscribing: isRetranscribing
                )
            }
            .frame(width: SlipLayout.particularsWidth, alignment: .leading)
        }
        .padding(.horizontal, SlipLayout.innerPadding)
    }

    private var slipFoot: some View {
        HStack(alignment: .center, spacing: Spacing.lg) {
            transport()
                .frame(maxWidth: .infinity, alignment: .leading)
            actions()
        }
        .padding(.top, Spacing.sm)
        .overlay(alignment: .top) { ThemedScopeRule(.subtle) }
    }
}

private struct SlipLift: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.cardLift(.floating)
        } else {
            content
        }
    }
}

// MARK: - Body

/// The text prints once. Short slips render at lead size; long sheets
/// step down. No timestamp gutter, no masthead lead, no end slug.
struct TOSlipBody: View {
    let text: String
    let isSheet: Bool

    private var paragraphs: [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let byDouble = trimmed
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if byDouble.count > 1 { return byDouble }
        let bySingle = trimmed
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return bySingle.isEmpty ? [trimmed] : bySingle
    }

    private var fontSize: CGFloat { isSheet ? 15 : 18 }
    private var lineSpacing: CGFloat { isSheet ? 7 : 8 }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph)
                    .font(TypeScale.display(size: fontSize))
                    .foregroundStyle(isSheet ? ThemedScopeInk.dim : ThemedScopeInk.primary)
                    .lineSpacing(lineSpacing)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Particulars

struct TOSlipParticulars: View {
    let recording: TalkieObject
    var isRetranscribing: Bool = false
    /// The opened verso has the card's full width, so it shows the fuller
    /// catalog in labelled groups across two columns. The inner-margin
    /// placement stays the compact single list.
    var grouped: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if grouped {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: Spacing.xl, alignment: .top),
                        GridItem(.flexible(), spacing: Spacing.xl, alignment: .top),
                    ],
                    alignment: .leading,
                    spacing: Spacing.md
                ) {
                    ForEach(TOParticularsCatalog.sections(for: recording), id: \.section) { group in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(group.section.title)
                                .font(TypeScale.mono(size: 8, weight: .semibold))
                                .foregroundStyle(ThemedScopeInk.subtle)
                                .padding(.bottom, 3)
                            ForEach(group.rows, id: \.key) { row in
                                particularRow(label: row.key.label, value: row.value, isModel: row.key == .model)
                            }
                        }
                    }
                }
            } else {
                ForEach(Array(TOParticularsCatalog.rows(for: recording).enumerated()), id: \.offset) { _, row in
                    particularRow(row)
                }
            }

            let files = TOParticularsCatalog.files(for: recording)
            if !files.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    ForEach(files) { file in
                        Text("\(file.label.lowercased()) · \(fileName(file))")
                            .font(TypeScale.mono(size: 9, weight: .regular))
                            .foregroundStyle(file.exists ? ThemedScopeInk.subtle : Danger.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(file.path)
                    }
                }
                .padding(.top, Spacing.sm)
            }
        }
    }

    private func particularRow(_ row: DocumentMetadataRow) -> some View {
        // The compact list is still the rail's shared string-labelled rows.
        particularRow(label: row.label, value: row.value, isModel: row.label.lowercased() == "model")
    }

    private func particularRow(label: String, value rawValue: String, isModel: Bool) -> some View {
        let value: String = {
            if isModel, isRetranscribing {
                return "\(rawValue) · running"
            }
            return rawValue
        }()
        let valueColor: Color = {
            if isModel, isRetranscribing { return Signal.text }
            return ThemedScopeInk.dim
        }()

        return HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
            Text(label.lowercased())
                .font(TypeScale.mono(size: 9, weight: .regular))
                .foregroundStyle(ThemedScopeInk.faint)
            Spacer(minLength: Spacing.xs)
            Text(value)
                .font(TypeScale.mono(size: 9, weight: .regular))
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 2.5)
    }

    private func fileName(_ file: TOFileReference) -> String {
        TOParticularsCatalog.shortPath(file.path)
    }
}

struct TOSlipVerso: View {
    let recording: TalkieObject
    var isRetranscribing: Bool = false
    @Binding var isOpen: Bool

    private var summary: String {
        var parts = TOParticularsCatalog.summaryParts(for: recording)
        if isRetranscribing {
            parts = parts.map { part in
                part.localizedStandardContains("parakeet") || part.localizedStandardContains("whisper")
                    ? "\(part) · running"
                    : part
            }
        }
        parts.append(isOpen ? "hide" : "details")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { isOpen.toggle() }
            } label: {
                HStack(spacing: Spacing.xs) {
                    Text(summary)
                        .font(TypeScale.mono(size: 8, weight: .regular))
                        .foregroundStyle(
                            isRetranscribing ? Signal.text : ThemedScopeInk.subtle
                        )
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .light))
                        .foregroundStyle(ThemedScopeInk.subtle)
                }
            }
            .buttonStyle(.plain)

            if isOpen {
                TOSlipParticulars(
                    recording: recording,
                    isRetranscribing: isRetranscribing,
                    grouped: true
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}
