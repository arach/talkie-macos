//
//  TOAgentTurn.swift
//  Talkie
//
//  The detail pane as a thread: the spoken take is the "You" turn, and
//  anything asked of it from the composer comes back as an action turn —
//  a proposed revision shown as a word diff, applied only on Use this.
//  Typed instructions go to an agent session on the runtime picked in the
//  composer.
//

import AppKit
import HudsonUI
import SwiftUI
import TalkieKit

// MARK: - Proposal

struct TOAgentProposal: Identifiable {
    let id = UUID()
    /// What was asked: "Clean", "Format", or the typed instruction.
    let title: String
    /// Who answered: "action", "Apple Intelligence", a model id.
    let answeredBy: String
    let original: String
    let proposed: String
    let diff: TextDiff
    var elapsedMs: Int? = nil
    /// Set when the picked runtime failed and something else answered:
    /// "Claude Code failed; answered on-device".
    var note: String? = nil

    init(title: String, answeredBy: String, original: String, proposed: String, elapsedMs: Int? = nil, note: String? = nil) {
        self.title = title
        self.note = note
        self.answeredBy = answeredBy
        self.original = original
        self.proposed = proposed
        self.diff = DiffEngine.diff(original: original, proposed: proposed)
        self.elapsedMs = elapsedMs
    }
}

// MARK: - Edits

@MainActor
enum TOTranscriptEdits {
    /// Conservative filler pass: strips um/uh/erm/ah/er tokens plus any
    /// comma glued to them, then repairs the whitespace and punctuation
    /// spacing the removal leaves behind. Anything unrecognized stays.
    static func strippingFillerWords(from text: String) -> String {
        var result = text.replacing(/(?i)\b(?:um+|uh+|erm+|ah+|er)\b[ \t]*,?[ \t]*/) { _ in " " }
        result = result.replacing(/[ \t]{2,}/, with: " ")
        result = result.replacing(/\ +([,.!?;:])/) { match in String(match.output.1) }
        result = result.replacing(/[ \t]+\n/, with: "\n")
        result = result.replacing(/\n[ \t]+/, with: "\n")
        return result
    }

    /// Sends a typed instruction to an agent session on the picked runtime and returns
    /// the revised transcript. Same prompt shape as the Drafts editor,
    /// scoped to the whole document.
    static func agentRevision(instruction: String, text: String, runtime: TOComposerRuntime) async throws -> TOAgentProposal {
        let prompt = """
            User instruction:
            \(instruction)

            Editing scope:
            Entire document.

            Current target text:
            \(text)

            Current full document:
            \(text)

            Return only the revised text for the current target text.
            """
        var options = GenerationOptions()
        options.systemPrompt = """
            You revise transcribed speech. Apply the user's instruction to the text \
            and return only the revised text, with no preamble, quotes or commentary.
            """
        let started = Date()
        let result = try await ScoutProvider().generate(
            prompt: prompt,
            harness: runtime.harness,
            model: runtime.model,
            effort: runtime.effort,
            options: options,
            kind: "compose"
        )
        let revised = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !revised.isEmpty else {
            throw LLMError.generationFailed("\(runtime.label) returned no text. Try again.")
        }
        return TOAgentProposal(
            title: instruction,
            answeredBy: result.routing.answeredBy ?? runtime.label,
            original: text,
            proposed: revised,
            elapsedMs: Int(Date().timeIntervalSince(started) * 1000),
            note: result.routing.note
        )
    }
}

// MARK: - Composer runtime

/// The agent runtime a composer instruction runs on: a harness plus, when
/// picked, a model and an effort. Nil model or effort leaves it to the harness.
struct TOComposerRuntime: Equatable {
    let harness: String
    let model: String?
    let effort: String?
    /// "Opus 5.5 · Claude Code", for the status line and the action turn.
    let label: String
}

/// The Agent's runtime catalog, read once per app run and shared by every
/// detail pane, so opening a recording does not ask the Agent again.
@MainActor
@Observable
final class TOScoutRuntimes {
    static let shared = TOScoutRuntimes()

    private(set) var catalog: ScoutRuntimeCatalog?
    private(set) var isLoading = false

    func loadIfNeeded() {
        guard catalog == nil, !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            catalog = try? await ScoutProvider().runtimeCatalog()
        }
    }

    /// Ready harnesses for the picker rail. Every harness leads with Auto,
    /// which is what an empty stored model id means.
    var harnesses: [HudRuntimeHarness] {
        (catalog?.harnesses ?? []).map { harness in
            let auto = HudRuntimeModel(id: "", label: "Auto", isDefault: true)
            let models = harness.models.map { model in
                // Hudson renders label + sublabel as one name, so the split
                // is family / version, never a free-form note.
                if let family = model.family, let version = model.version, model.label == "\(family) \(version)" {
                    return HudRuntimeModel(id: model.id, label: family, sublabel: version)
                }
                return HudRuntimeModel(id: model.id, label: model.label)
            }
            return HudRuntimeHarness(
                id: harness.id,
                label: harness.label,
                monogram: Self.monogram(for: harness.id),
                models: [auto] + models
            )
        }
    }

    /// Scout's rail glyphs for the harnesses that have one; the rest take
    /// Hudson's initial.
    private static func monogram(for harness: String) -> String? {
        switch harness {
        case "claude": "✳"
        case "codex": "◈"
        default: nil
        }
    }

    /// Auto first, then Scout's ladder, each rung limited to the harnesses
    /// that take it.
    var efforts: [HudRuntimeEffort] {
        guard let catalog, !catalog.efforts.isEmpty else { return [] }
        return [.auto] + catalog.efforts.map { effort in
            HudRuntimeEffort(id: effort.id, label: effort.label, harnesses: Set(effort.harnesses))
        }
    }

    /// The stored selection, made whole: an unknown or empty harness falls
    /// back to Scout's default (else the first ready one).
    func selection(harness: String, model: String, effort: String) -> HudRuntimeSelection {
        let ready = catalog?.harnesses ?? []
        let harnessId = ready.contains { $0.id == harness }
            ? harness
            : (ready.first { $0.id == catalog?.defaultHarness } ?? ready.first)?.id ?? harness
        return HudRuntimeSelection(
            harnessId: harnessId,
            modelId: harnessId == harness ? model : "",
            effortId: effort.isEmpty ? HudRuntimeEffort.autoId : effort
        )
    }

    /// What a send runs on. Auto model resolves to the harness default so the
    /// label names a real model; Auto effort is left to the harness.
    func runtime(for selection: HudRuntimeSelection) -> TOComposerRuntime? {
        guard let harness = catalog?.harnesses.first(where: { $0.id == selection.harnessId }) else { return nil }
        let model = selection.modelId.isEmpty ? nil : selection.modelId
        let effort = selection.effortId == HudRuntimeEffort.autoId || selection.effortId.isEmpty
            ? nil
            : selection.effortId
        let shownModel = model ?? harness.defaultModel
        let modelLabel = shownModel.map { id in harness.models.first { $0.id == id }?.label ?? id }
        let label = [modelLabel, harness.label].compactMap { $0 }.joined(separator: " · ")
        return TOComposerRuntime(harness: harness.id, model: model, effort: effort, label: label)
    }
}

// MARK: - Turn chrome

/// Avatar + speaker line shared by both kinds of turn.
struct TOTurnHeader: View {
    enum Kind {
        case you
        case action
    }

    let kind: Kind
    let title: String
    let detail: String?

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            avatar
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ThemedScopeInk.primary)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(TypeScale.mono(size: 10))
                    .foregroundStyle(ThemedScopeInk.faint)
                    .lineLimit(1)
            }
            ThemedScopeRule(.subtle)
                .frame(minWidth: 16)
        }
    }

    @ViewBuilder
    private var avatar: some View {
        switch kind {
        case .you:
            Text(Self.initials)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(ThemedScopeInk.primary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(ThemedScopeCanvas.canvasAlt))
                .overlay(Circle().strokeBorder(ThemedScopeEdge.normal))
        case .action:
            Text("✦")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.current.accent))
        }
    }

    private static let initials: String = {
        let parts = NSFullUserName().split(separator: " ").prefix(2)
        let letters = parts.compactMap(\.first).map { String($0).uppercased() }.joined()
        return letters.isEmpty ? "You" : letters
    }()
}

// MARK: - Action turn

struct TOAgentTurnView: View {
    let proposal: TOAgentProposal
    let onUse: () -> Void
    let onDiscard: () -> Void

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TOTurnHeader(kind: .action, title: proposal.title, detail: detailLine)
            if let note = proposal.note {
                HStack(spacing: 5) {
                    Image(systemName: "cpu")
                        .font(.system(size: 9, weight: .semibold))
                    Text(note)
                        .font(TypeScale.mono(size: 10))
                        .lineLimit(1)
                }
                .foregroundStyle(ThemedScopeInk.muted)
                .padding(.leading, 32)
                .help(note)
                .accessibilityElement(children: .combine)
            }
            card
                .padding(.leading, 32)
        }
    }

    private var detailLine: String {
        var parts = [proposal.answeredBy]
        if let ms = proposal.elapsedMs, ms > 0 { parts.append(TOParticularsCatalog.formatMs(ms)) }
        return parts.joined(separator: " · ")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(proposal.diff.hasChanges
                     ? "Diff · \(proposal.diff.changeCount) \(proposal.diff.changeCount == 1 ? "edit" : "edits")"
                     : "No changes")
                    .font(TypeScale.mono(size: 9, weight: .medium))
                    .foregroundStyle(ThemedScopeInk.muted)
                    .textCase(.uppercase)
                Spacer()
                if proposal.diff.hasChanges {
                    Text("ready")
                        .font(TypeScale.mono(size: 9))
                        .foregroundStyle(Theme.current.accent)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(ThemedScopeCanvas.canvasAlt)

            ThemedScopeRule(.subtle)

            diffText
                .font(TypeScale.display(size: 16))
                .lineSpacing(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)

            ThemedScopeRule(.subtle)

            HStack(spacing: 6) {
                if proposal.diff.hasChanges {
                    button("Use this", primary: true, action: onUse)
                }
                button(copied ? "Copied" : "Copy", primary: false) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(proposal.proposed, forType: .string)
                    copied = true
                }
                button("Discard", primary: false, action: onDiscard)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(ThemedScopeCanvas.canvas))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ThemedScopeEdge.faint))
    }

    /// The proposal as one run of text: deletions struck through in muted
    /// ink, insertions in the accent, everything else plain.
    private var diffText: Text {
        var result = Text("")
        var first = true
        for op in proposal.diff.operations {
            let word: String
            switch op {
            case .equal(let w), .delete(let w), .insert(let w): word = w
            }
            if DiffEngine.isNewline(word) {
                result = result + Text("\n")
                first = true
                continue
            }
            let lead = first ? "" : " "
            first = false
            switch op {
            case .equal:
                result = result + Text(lead + word).foregroundColor(ThemedScopeInk.primary)
            case .delete:
                result = result + Text(lead) + Text(word)
                    .strikethrough(true, color: ThemedScopeInk.faint)
                    .foregroundColor(ThemedScopeInk.faint)
            case .insert:
                result = result + Text(lead) + Text(word)
                    .foregroundColor(Theme.current.accent)
                    .underline(true, color: Theme.current.accent.opacity(0.35))
            }
        }
        return result
    }

    private func button(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(primary ? Color.white : ThemedScopeInk.primary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(primary ? Theme.current.accent : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(primary ? Color.clear : ThemedScopeEdge.normal)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Pane header

/// The document pane's top bar: a breadcrumb on the left, the record's
/// actions on the right. Owns the place the floating footer band used to.
struct TOPaneHeader<Actions: View>: View {
    let recording: TalkieObject
    @ViewBuilder let actions: () -> Actions

    static var height: CGFloat { 46 }

    var body: some View {
        HStack(spacing: 8) {
            Text("Library")
                .foregroundStyle(ThemedScopeInk.faint)
            Text("/").foregroundStyle(ThemedScopeInk.subtle)
            Text(sectionName)
                .foregroundStyle(ThemedScopeInk.faint)
            Text("/").foregroundStyle(ThemedScopeInk.subtle)
            Text(catalogNumber)
                .font(TypeScale.mono(size: 11, weight: .semibold))
                .foregroundStyle(ThemedScopeInk.primary)
            Spacer(minLength: 12)
            actions()
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .padding(.horizontal, 18)
        .frame(height: Self.height)
        .overlay(alignment: .bottom) { ThemedScopeRule(.subtle) }
    }

    private var sectionName: String {
        switch recording.type {
        case .memo: "Memos"
        case .dictation: "Dictations"
        case .note: "Notes"
        case .capture: "Captures"
        case .segment: "Segments"
        case .selection: "Selections"
        case .meeting: "Meetings"
        }
    }

    /// "D-5512" — type letter plus the first four hex characters of the id,
    /// the same catalog number the masthead and list print.
    private var catalogNumber: String {
        let prefix: String
        switch recording.type {
        case .memo: prefix = "M"
        case .dictation: prefix = "D"
        case .note: prefix = "N"
        case .capture: prefix = "C"
        case .segment: prefix = "S"
        case .selection: prefix = "X"
        case .meeting: prefix = "MT"
        }
        return "\(prefix)-\(recording.id.uuidString.prefix(4))"
    }
}

/// A pass that ran but had nothing to propose; its reason shows as the
/// composer status instead of an empty diff.
struct TOAgentSkip: Error {
    let reason: String
}
