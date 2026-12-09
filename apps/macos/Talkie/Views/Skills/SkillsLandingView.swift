//
//  SkillsLandingView.swift
//  Talkie
//
//  The Skills section landing — one tab, one surface, the whole loop.
//  Studio source of truth: design/studio/app/mac-skills/page.tsx.
//
//  Composition top-to-bottom:
//    1. Header      — "Workflows" + the loaded draft's name
//    2. Editor bay  — chat + generated markup
//    3. Status line — last draft / save / run, one line
//    4. Starters    — Talkie-shipped templates, compact cards
//
//  Saved workflows live in the list column beside this pane, so the landing
//  doesn't repeat them.
//
//  The editor bay stays in-place: prompts produce a generated draft in the
//  markup pane, SAVE persists it, and RUN remains scoped to runnable starters.
//

import SwiftUI
import TalkieKit
import WFKit

// Typography routed through TypeScale — see TalkieKit/UI/DesignTokens.swift.

private enum SkillsSpacing {
    static let sectionGap: CGFloat = 32
}

// MARK: - Skill mode (temporary inline classification — replaced by SkillKind from codex)

private enum SkillMode {
    case atomic
    case composed
    case workflow
}

// MARK: - Static starter content (shipped templates)

private struct Starter: Identifiable {
    let id = UUID()
    let code: String
    let category: String
    let name: String
    let byline: String
    let pipeline: [(kw: String, tag: String)]
    let mode: SkillMode
    let status: String
    let markupBody: [SkillMarkupLine]
    let savePrompt: String
    let icon: String
    let color: WorkflowColor
    // If set, the loader will pull a parsed WorkflowDefinition from
    // Resources/Starters/<skillFileName>.skill.md. When present, SAVE uses
    // that real composition instead of the inline savePrompt stub.
    var skillFileName: String? = nil
}

private enum SkillMarkupLine: Equatable {
    case keyword(kw: String, rest: String)
    case sub(text: String)
    case blank
}

private struct GeneratedSkillDraft: Equatable {
    let slug: String
    let name: String
    let byline: String
    let code: String
    let category: String
    let icon: String
    let color: WorkflowColor
    let markupBody: [SkillMarkupLine]
    let definition: WorkflowDefinition
}

private struct SkillAgentTurn: Identifiable, Equatable {
    enum Role: Equatable {
        case user
        case agent
    }

    let id = UUID()
    let role: Role
    let text: String
}

private let SHIPPED_STARTERS: [Starter] = [
    Starter(
        code: "S-0031",
        category: "Knowledge",
        name: "Research",
        byline: "Speak a topic; the agent digs through your memos and the web, then files the brief as a note.",
        pipeline: [("WHEN", "voice"), ("WITH", "dictation"), ("DO", "research"), ("THEN", "note")],
        mode: .atomic,
        status: "Draft",
        markupBody: [
            .keyword(kw: "WHEN", rest: "voice \"research\""),
            .blank,
            .keyword(kw: "WITH", rest: "dictation"),
            .sub(text: "topic"),
            .blank,
            .keyword(kw: "DO",   rest: "llm.research"),
            .sub(text: "depth: deep"),
            .sub(text: "sources: memos + web"),
            .blank,
            .keyword(kw: "THEN", rest: "library.note"),
        ],
        savePrompt: """
        You are a research assistant. Take the user's spoken topic and write a focused research brief: what we know, open questions, key sources to read next. Pull from any prior memos or notes about this topic if available. Keep it scannable — a brief, not an essay.

        Topic:
        {{TRANSCRIPT}}
        """,
        icon: "magnifyingglass.circle.fill",
        color: .blue,
        skillFileName: "research"
    ),
    Starter(
        code: "S-0032",
        category: "Context",
        name: "Prepare",
        byline: "Pull every memo, note, and capture about a topic; synthesize a brief — for a meeting, a doc, anything.",
        pipeline: [("WHEN", "voice"), ("WITH", "dictation"), ("DO", "search"), ("THEN", "note")],
        mode: .composed,
        status: "Draft",
        markupBody: [
            .keyword(kw: "WHEN", rest: "voice \"prepare\""),
            .blank,
            .keyword(kw: "WITH", rest: "dictation"),
            .sub(text: "for what"),
            .blank,
            .keyword(kw: "DO",   rest: "search.local"),
            .sub(text: "scope: memos, notes, captures"),
            .sub(text: "window: 14d"),
            .blank,
            .keyword(kw: "DO",   rest: "llm.synthesize"),
            .blank,
            .keyword(kw: "THEN", rest: "library.note"),
        ],
        savePrompt: """
        You are a prep assistant. The user said what they're preparing for — pull together everything relevant from their recent activity (memos, notes, captures from the last two weeks) and synthesize a brief that's ready to scan five minutes before the thing.

        Preparing for:
        {{TRANSCRIPT}}
        """,
        icon: "doc.text.magnifyingglass",
        color: .green,
        skillFileName: "prepare"
    ),
    Starter(
        code: "S-0033",
        category: "Capture",
        name: "Screenshot",
        byline: "Say \"screenshot\" to capture without lifting a finger — voice-first version of the Hyper+S chord.",
        pipeline: [("WHEN", "voice"), ("WITH", "context"), ("DO", "capture"), ("THEN", "ack")],
        mode: .atomic,
        status: "Draft",
        markupBody: [
            .keyword(kw: "WHEN", rest: "voice \"screenshot\""),
            .blank,
            .keyword(kw: "WITH", rest: "context"),
            .sub(text: "active window"),
            .blank,
            .keyword(kw: "DO",   rest: "screenshot.capture"),
            .sub(text: "mode: window"),
            .blank,
            .keyword(kw: "THEN", rest: "voice ack"),
        ],
        savePrompt: """
        Capture the active window via the screenshot service and file it in the Tray. Speak a short ack confirming the capture landed.

        Context:
        {{TRANSCRIPT}}
        """,
        icon: "camera.viewfinder",
        color: .orange,
        skillFileName: "screenshot"
    ),
    Starter(
        code: "S-0034",
        category: "Awareness",
        name: "Monitor",
        byline: "A passive watcher that pings you when a topic moves — new memo, new mention, new context.",
        pipeline: [("WHEN", "schedule"), ("WITH", "context"), ("DO", "watch"), ("THEN", "notify")],
        mode: .workflow,
        status: "Draft",
        markupBody: [
            .keyword(kw: "WHEN", rest: "schedule"),
            .sub(text: "every 30m"),
            .blank,
            .keyword(kw: "WITH", rest: "context"),
            .sub(text: "inbox + recent memos"),
            .blank,
            .keyword(kw: "DO",   rest: "llm.watch"),
            .sub(text: "condition: meaningful change"),
            .blank,
            .keyword(kw: "THEN", rest: "notification"),
        ],
        savePrompt: """
        You are a watcher. Look at recent activity (last 30 minutes of memos, notes, captures, and inbox). Detect any meaningful change related to the tracked topic. If there's a meaningful shift, write a one-sentence summary suitable for a system notification. If nothing notable, return an empty string.

        Tracked topic:
        {{TRANSCRIPT}}
        """,
        icon: "antenna.radiowaves.left.and.right",
        color: .purple,
        skillFileName: "monitor"
    ),
    Starter(
        code: "S-0041",
        category: "Product",
        name: "Productize Memo",
        byline: "Turn a chosen memo into a structured, source-linked product brief you can keep editing in Talkie.",
        pipeline: [("WITH", "memo"), ("DO", "product lens"), ("THEN", "note")],
        mode: .workflow,
        status: "Draft",
        markupBody: [
            .keyword(kw: "WITH", rest: "dictation"),
            .sub(text: "morning memo"),
            .blank,
            .keyword(kw: "DO", rest: "product.lens"),
            .sub(text: "structured product brief"),
            .blank,
            .keyword(kw: "THEN", rest: "library.note"),
            .sub(text: "source-linked + editable"),
        ],
        savePrompt: """
        Turn the memo into a concise Product Lens document. Separate source facts from inference, organize bets by horizon, and finish with open questions and concrete next moves.

        Memo:
        {{TRANSCRIPT}}
        """,
        icon: "lightbulb.max.fill",
        color: .orange,
        skillFileName: "morning-product-lens"
    ),
]

// MARK: - Main view

struct SkillsLandingView: View {
    private let workflowService = WorkflowService.shared
    private let onUseWorkflow: (Workflow) -> Void

    // Editor bay state
    @State private var selectedStarterID: UUID? = nil
    @State private var isSaving: Bool = false
    @State private var consoleState: ConsoleState = .idle
    @State private var draftMessage: String = ""
    @State private var agentTurns: [SkillAgentTurn] = []
    @State private var generatedDraft: GeneratedSkillDraft?
    @State private var isGeneratingDraft: Bool = false
    @State private var isRecording: Bool = false
    @State private var isTranscribing: Bool = false
    @State private var dictationError: String? = nil

    // Parsed .skill.md starters loaded from Resources/Starters on appear.
    // Keyed by file basename (e.g. "daily-standup"). When a Starter has a
    // matching entry, SAVE/RUN use the real composition; otherwise the
    // inline savePrompt stub is used.
    @State private var bundledStarters: [String: BundledStarter] = [:]
    @State private var isRunning: Bool = false

    init(onUseWorkflow: @escaping (Workflow) -> Void) {
        self.onUseWorkflow = onUseWorkflow
    }

    private enum ConsoleState: Equatable {
        case idle
        case drafting(line: String, at: Date)
        case draftReady(name: String, line: String, at: Date)
        case savedSkill(name: String, at: Date)
        case saveError(message: String)
        case running(name: String, line: String, at: Date)
        case ranSkill(name: String, summary: String, at: Date)
        case runError(name: String, message: String)
    }

    // The model the chat drafts with — the Coding role's pick.
    private var registry: LLMProviderRegistry { LLMProviderRegistry.shared }

    private var currentModel: LLMModel? {
        registry.model(for: .coding)
    }


    private var selectedStarter: Starter? {
        guard let id = selectedStarterID else { return nil }
        return SHIPPED_STARTERS.first { $0.id == id }
    }

    /// Nothing typed, drafted or loaded: the page is one question.
    private var isHero: Bool {
        agentTurns.isEmpty && generatedDraft == nil && selectedStarter == nil && !isGeneratingDraft
    }

    var body: some View {
        Group {
            if isHero {
                hero
            } else {
                workbench
            }
        }
        .background(Surface.canvas)
        .onAppear {
            if bundledStarters.isEmpty {
                bundledStarters = SkillStarterLoader.loadBundledStarters()
            }
        }
    }

    // MARK: - Hero

    @ViewBuilder
    private var hero: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 0)
            Text("What should Talkie do with your recordings?")
                .font(TextRole.title.font())
                .foregroundStyle(Ink.primary)
                .multilineTextAlignment(.center)
            composer(style: .pill, placeholder: "Describe a workflow…")
                .frame(maxWidth: 640)
            FlowLayout(spacing: 8) {
                ForEach(SHIPPED_STARTERS) { starter in
                    Button {
                        toggleStarterSelection(starter)
                    } label: {
                        starterPill(starter)
                    }
                    .buttonStyle(.plain)
                    .help(starter.byline)
                }
            }
            .frame(maxWidth: 640)
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func starterPill(_ starter: Starter) -> some View {
        HStack(spacing: 6) {
            // A fixed glyph box: taller symbols (lightbulb) would
            // otherwise make their pill taller than the rest of the row.
            Image(systemName: starter.icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Ink.faint)
                .frame(width: 14, height: 14)
            Text(starter.name)
                .font(TextRole.rowTitle.font())
                .foregroundStyle(Ink.muted)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(Surface.surface))
        .overlay(Capsule().strokeBorder(Stroke.subtle, lineWidth: 1))
        .contentShape(Capsule())
    }

    @ViewBuilder
    private var workbench: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    editorBay
                    statusLine
                    startersSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
                .padding(.bottom, SkillsSpacing.sectionGap)
            }
        }
    }

    private func bundledStarter(for starter: Starter) -> BundledStarter? {
        guard let fileName = starter.skillFileName else { return nil }
        return bundledStarters[fileName]
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        // The band names what's loaded; nothing loaded, nothing to say.
        TopBand(
            title: "Workflows",
            subtitle: generatedDraft?.name ?? selectedStarter?.name,
            trailing: { EmptyView() }
        )
    }

    // MARK: - Editor bay

    @ViewBuilder
    private var editorBay: some View {
        // The conversation leads. The markup is what it produces, so it
        // joins only once there is a draft or a starter to show.
        HStack(alignment: .top, spacing: 20) {
            chatPane
                .frame(maxWidth: .infinity)

            if generatedDraft != nil || selectedStarter != nil {
                markupPane
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 4)
    }

    @ViewBuilder
    private var chatPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            chatHeader
                .frame(minHeight: 24)
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if agentTurns.isEmpty {
                            agentMessageRow(text: chatGreeting)
                        } else {
                            ForEach(agentTurns) { turn in
                                skillAgentTurnRow(turn)
                            }
                        }
                        if isGeneratingDraft {
                            agentMessageRow(text: "Drafting the markup and workflow definition…")
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)

                composer(style: .plate, placeholder: "Describe what to make…")
                .padding(10)
            }
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Surface.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Stroke.subtle, lineWidth: 1)
                    )
            )
            .frame(height: 280)
        }
    }

    private func composer(style: Composer.Style, placeholder: String) -> some View {
        Composer(
            placeholder: placeholder,
            text: $draftMessage,
            model: ComposerModel(
                currentModelId: currentModel?.id,
                onPick: { picked in
                    registry.setModel(picked, for: .coding)
                }
            ),
            dictation: ComposerDictation(
                isRecording: isRecording,
                isTranscribing: isTranscribing,
                toggle: toggleMic
            ),
            status: composerStatus,
            isBusy: isGeneratingDraft,
            canSend: !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isGeneratingDraft,
            onSend: submitDraftMessage,
            lineLimit: 1...4,
            style: style
        )
    }

    /// Live state beside the composer controls — the last dictation error,
    /// otherwise the drafting run.
    private var composerStatus: ComposerStatus? {
        if let dictationError { return .error(dictationError) }
        if isGeneratingDraft { return .working("drafting") }
        return nil
    }

    @ViewBuilder
    private func skillAgentTurnRow(_ turn: SkillAgentTurn) -> some View {
        let label = turn.role == .user ? "· You" : "· Agent"
        let labelColor = turn.role == .user ? Accent.solid : Ink.muted
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(TextRole.label.font())
                .foregroundStyle(labelColor)
            Text(turn.text)
                .font(TextRole.reading.font())
                .foregroundStyle(Ink.primary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func agentMessageRow(text: String) -> some View {
        // The pane header already says AGENT; the message carries no label.
        VStack(alignment: .leading, spacing: 2) {
            Text(text)
                .font(TextRole.reading.font())
                .foregroundStyle(Ink.primary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var chatHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("· Agent")
                .font(TextRole.label.font())
                .foregroundStyle(Ink.faint)
            Spacer()
        }
    }

    private func submitDraftMessage() {
        let request = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !isGeneratingDraft else { return }
        let baseStarter = selectedStarter
        draftMessage = ""
        agentTurns.append(.init(role: .user, text: request))
        consoleState = .drafting(line: "reading request · planning workflow markup", at: Date())
        isGeneratingDraft = true

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            let draft = generatedSkillDraft(from: request, baseStarter: baseStarter)
            generatedDraft = draft
            selectedStarterID = nil
            agentTurns.append(.init(
                role: .agent,
                text: "I drafted \(draft.name). The markup is in the editor and it is ready to save."
            ))
            consoleState = .draftReady(name: draft.name, line: "markup generated · workflow definition ready", at: Date())
            isGeneratingDraft = false
        }
    }

    private func generatedSkillDraft(from request: String, baseStarter: Starter?) -> GeneratedSkillDraft {
        let name = skillTitle(from: request, baseStarter: baseStarter)
        let slug = workflowSlug(from: name)
        let shortRequest = shortened(normalizedWhitespace(request), limit: 128)
        let trigger = slug.replacing("-", with: " ")
        let bylinePrefix = baseStarter.map { "Based on \($0.name.lowercased()): " } ?? "Generated from: "
        let byline = shortened(bylinePrefix + shortRequest, limit: 150)
        var lines: [SkillMarkupLine] = [
            .keyword(kw: "WHEN", rest: "voice \"\(trigger)\""),
            .blank,
            .keyword(kw: "WITH", rest: "dictation"),
            .sub(text: "request: \(shortRequest)"),
            .blank,
            .keyword(kw: "DO", rest: "llm.generate"),
            .sub(text: "model: auto"),
            .sub(text: "intent: \(shortRequest)"),
            .blank,
            .keyword(kw: "THEN", rest: "output"),
        ]
        if let baseStarter {
            lines.insert(.sub(text: "base: \(baseStarter.name)"), at: 7)
        }

        let definition = WorkflowDefinition(
            name: name,
            description: byline,
            icon: baseStarter?.icon ?? "wand.and.stars",
            color: baseStarter?.color ?? .blue,
            inputs: .memoTranscript,
            steps: [
                WorkflowStep(
                    type: .trigger,
                    config: .trigger(TriggerStepConfig(
                        phrases: [trigger],
                        caseSensitive: false,
                        searchLocation: .anywhere,
                        contextWindowSize: 200,
                        stopIfNoMatch: true
                    )),
                    outputKey: "trigger"
                ),
                WorkflowStep(
                    type: .llm,
                    config: .llm(LLMStepConfig(
                        costTier: .balanced,
                        autoRoute: true,
                        prompt: workflowPrompt(name: name, request: request, baseStarter: baseStarter),
                        systemPrompt: "You are a Talkie workflow step. Convert the user's memo transcript into the requested output with concise, structured, action-oriented writing.",
                        temperature: 0.5,
                        maxTokens: 1200
                    )),
                    outputKey: "output"
                )
            ]
        )

        return GeneratedSkillDraft(
            slug: slug,
            name: name,
            byline: byline,
            code: "Draft",
            category: "Generated",
            icon: definition.icon,
            color: definition.color,
            markupBody: lines,
            definition: definition
        )
    }

    private func skillTitle(from request: String, baseStarter: Starter?) -> String {
        let cleaned = normalizedWhitespace(request)
        if let baseStarter, looksLikeStarterEdit(cleaned) {
            return "\(baseStarter.name) Draft"
        }

        let stopWords: Set<String> = [
            "a", "an", "and", "are", "as", "for", "from", "i", "it", "make", "me",
            "of", "on", "or", "please", "skill", "that", "the", "this", "to", "with",
            "workflow", "would", "you"
        ]
        let tokens = cleaned
            .split { character in
                !(character.isLetter || character.isNumber)
            }
            .map(String.init)
            .filter { token in
                let lower = token.lowercased()
                return lower.count > 2 && !stopWords.contains(lower)
            }
        let chosen = tokens.prefix(4).map(capitalizedWord)
        if !chosen.isEmpty {
            return shortened(chosen.joined(separator: " "), limit: 34)
        }
        if let baseStarter {
            return "\(baseStarter.name) Draft"
        }
        return "Custom Skill"
    }

    private func looksLikeStarterEdit(_ request: String) -> Bool {
        let lower = request.lowercased()
        return lower.localizedStandardContains("change")
            || lower.localizedStandardContains("edit")
            || lower.localizedStandardContains("make it")
            || lower.localizedStandardContains("base")
            || lower.localizedStandardContains("instead")
    }

    private func workflowSlug(from name: String) -> String {
        var slug = ""
        var previousWasDash = false
        for character in name.lowercased() {
            if character.isLetter || character.isNumber {
                slug.append(character)
                previousWasDash = false
            } else if !previousWasDash {
                slug.append("-")
                previousWasDash = true
            }
        }

        let trimmed = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let limited = String(trimmed.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return limited.isEmpty ? "custom-skill" : limited
    }

    private func workflowPrompt(name: String, request: String, baseStarter: Starter?) -> String {
        let starterLine = baseStarter.map { "Starter inspiration: \($0.name) — \($0.byline)" } ?? "Starter inspiration: none"
        return """
        You are running the Talkie workflow "\(name)".

        User intent:
        \(request)

        \(starterLine)

        Input transcript:
        {{TRANSCRIPT}}

        Produce the workflow output that best satisfies the intent. Be concise, structured, and action-oriented.
        """
    }

    private func normalizedWhitespace(_ value: String) -> String {
        value
            .split { $0.isWhitespace || $0.isNewline }
            .joined(separator: " ")
    }

    private func shortened(_ value: String, limit: Int) -> String {
        guard value.count > limit else { return value }
        return String(value.prefix(limit - 1)) + "…"
    }

    private func capitalizedWord(_ value: String) -> String {
        guard let first = value.first else { return value }
        return first.uppercased() + value.dropFirst().lowercased()
    }

    private func toggleMic() {
        if isRecording {
            Task { await stopAndTranscribe() }
        } else if !isTranscribing {
            startDictation()
        }
    }

    private func startDictation() {
        guard !DictationInput.shared.isPreparing else { return }

        // Optimistic: flip the visual immediately so the user gets feedback
        // before the AVAudioEngine spool-up completes. Revert on failure.
        isRecording = true
        dictationError = nil
        Task {
            do {
                try await DictationInput.shared.startCapture(purpose: .skillsChatDictation)
            } catch {
                isRecording = false
                dictationError = error.localizedDescription
            }
        }
    }

    private func stopAndTranscribe() async {
        guard isRecording else { return }
        isRecording = false
        isTranscribing = true
        do {
            let text = try await DictationInput.shared.stopAndTranscribe()
            isTranscribing = false
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            // Append to existing draft (if any) so dictation augments rather than overwrites.
            if draftMessage.isEmpty {
                draftMessage = cleaned
            } else {
                draftMessage = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines) + " " + cleaned
            }
        } catch {
            isTranscribing = false
            dictationError = error.localizedDescription
        }
    }

    private var chatGreeting: String {
        if let draft = generatedDraft {
            return "\(draft.name) is ready. Save it, or tell me what to change."
        }
        if let s = selectedStarter {
            return "\(s.name) loaded. \(s.byline) Save to add it to your workflows, or tell me what to change."
        }
        return "Describe a workflow and I'll draft it, or load a starter below."
    }

    @ViewBuilder
    private var markupPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("· Markup · \(markupFilename)")
                    .font(TextRole.label.font())
                    .foregroundStyle(Ink.faint)
                    .lineLimit(1)
                Spacer()
                Button(action: runSelectedStarter) {
                    chip(label: isRunning ? "Running…" : "⌘↵ Run",
                         tone: runChipTone)
                }
                .buttonStyle(.plain)
                .disabled(!canRunSelectedStarter)
                .help(runTooltip)
                Button(action: saveActiveDraft) {
                    chip(label: isSaving ? "Saving…" : "⌘S Save",
                         tone: canSaveActiveDraft ? .amber : .ink)
                }
                .buttonStyle(.plain)
                .disabled(!canSaveActiveDraft)
            }
            .frame(minHeight: 24)
            markupBody
        }
    }

    private var canSaveActiveDraft: Bool {
        !isSaving && !isGeneratingDraft && (generatedDraft != nil || selectedStarter != nil)
    }

    private var canRunSelectedStarter: Bool {
        if generatedDraft != nil { return false }
        guard let starter = selectedStarter, !isRunning else { return false }
        // Only starters with a parsed .skill.md (real composition) are runnable.
        guard let bundled = bundledStarter(for: starter) else { return false }
        // A source-linked note must run from an actual memo. The Skills runner
        // uses a transient memo, so it cannot satisfy create-note provenance.
        guard !bundled.definition.steps.contains(where: { $0.type == .createNote }) else { return false }
        // Skills surface RUN runs against the chat input as the transcript.
        // Without text the .transcribe step would try to record against a
        // transient memo with no audio path — codex flagged that as unsafe.
        return !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var runChipTone: ChipTone {
        if !canRunSelectedStarter { return .ink }
        return .amber
    }

    private var runTooltip: String {
        if generatedDraft != nil {
            return "Save the draft first, then run it from the Workflows list"
        }
        guard let starter = selectedStarter else { return "Select a starter to run" }
        if bundledStarter(for: starter) == nil {
            return "This starter doesn't have a runnable composition yet"
        }
        if bundledStarter(for: starter)?.definition.steps.contains(where: { $0.type == .createNote }) == true {
            return "Save this skill, then run it from a memo to preserve its source link"
        }
        if isRunning { return "Running…" }
        if draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Type or dictate input first, then run"
        }
        return "Run skill end-to-end on your input"
    }

    private var markupFilename: String {
        if let draft = generatedDraft {
            return "\(draft.slug).skill.md"
        }
        if let s = selectedStarter {
            return "\(s.name.lowercased().replacingOccurrences(of: " ", with: "-")).skill.md"
        }
        return "new-skill.skill.md"
    }

    @ViewBuilder
    private var markupBody: some View {
        if let draft = generatedDraft {
            markupEditor(lines: draft.markupBody, headerName: draft.name, headerDescription: draft.byline)
        } else if let starter = selectedStarter {
            // When a .skill.md ships with this starter, render the actual
            // file body — keeps the editor honest with what SAVE persists.
            // Falls back to the inline markup array for starters without
            // a bundled file.
            if let bundled = bundledStarter(for: starter) {
                markupEditor(lines: markupLines(fromRawBody: bundled.rawBody))
            } else {
                markupEditor(lines: starter.markupBody)
            }
        } else {
            markupPlaceholder
        }
    }

    private func markupLines(fromRawBody body: String) -> [SkillMarkupLine] {
        var lines: [SkillMarkupLine] = []
        let keywordsPrefix: Set<String> = ["WHEN", "WITH", "DO", "THEN"]
        for raw in body.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                lines.append(.blank)
                continue
            }
            if trimmed.hasPrefix("↳") {
                let rest = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                lines.append(.sub(text: rest))
                continue
            }
            let firstToken = trimmed.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            if keywordsPrefix.contains(firstToken) {
                let rest = trimmed.dropFirst(firstToken.count).trimmingCharacters(in: .whitespaces)
                lines.append(.keyword(kw: firstToken, rest: rest))
            } else {
                lines.append(.keyword(kw: "", rest: trimmed))
            }
        }
        return lines
    }

    @ViewBuilder
    private func markupEditor(
        lines: [SkillMarkupLine],
        headerName: String? = nil,
        headerDescription: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Description header — the frontmatter rendered as a spec written by the agent.
            if let headerName, let headerDescription {
                descriptionHeader(name: headerName, description: headerDescription)
            } else if let starter = selectedStarter {
                descriptionHeader(name: starter.name, description: starter.byline)
            }
            // Body — WHEN/WITH/DO/THEN with gutter.
            ScrollView {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .trailing, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { idx, _ in
                            Text("\(idx + 1)")
                                .font(TypeScale.mono(size: 10, weight: .regular))
                                .foregroundStyle(Ink.subtle)
                                .frame(height: 20)
                                .padding(.trailing, 8)
                        }
                    }
                    .padding(.top, 12)
                    .frame(width: 32)
                    .background(
                        Color(red: 42/255, green: 38/255, blue: 32/255).opacity(0.02)
                            .overlay(
                                SectionRule(.subtle, axis: .vertical)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            )
                    )

                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            renderMarkupLine(line)
                        }
                    }
                    .padding(.top, 12)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.bottom, 12)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 280)
        .background(Surface.surface)
        .clipShape(.rect(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .stroke(Stroke.subtle, lineWidth: 1)
        }
    }

    @ViewBuilder
    private func descriptionHeader(name: String, description: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(TextRole.section.font())
                .foregroundStyle(Ink.primary)
            Text(description)
                .font(TextRole.caption.font())
                .foregroundStyle(Ink.faint)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            SectionRule(.subtle),
            alignment: .bottom
        )
    }

    @ViewBuilder
    private func renderMarkupLine(_ line: SkillMarkupLine) -> some View {
        switch line {
        case .blank:
            Spacer().frame(height: 20)
        case .keyword(let kw, let rest):
            HStack(spacing: 0) {
                Text(kw.padding(toLength: 5, withPad: " ", startingAt: 0))
                    .font(TypeScale.mono(size: 12, weight: .semibold))
                    .foregroundStyle(Accent.solid)
                Text(rest)
                    .font(TypeScale.mono(size: 12, weight: .regular))
                    .foregroundStyle(Ink.primary)
            }
            .frame(height: 20, alignment: .leading)
        case .sub(let text):
            HStack(spacing: 0) {
                Text("      \u{21B3} ")
                    .font(TypeScale.mono(size: 12, weight: .regular))
                    .foregroundStyle(Ink.subtle)
                Text(text)
                    .font(TypeScale.mono(size: 12, weight: .regular))
                    .foregroundStyle(Ink.primary)
            }
            .frame(height: 20, alignment: .leading)
        }
    }

    // MARK: - Save action

    private func saveActiveDraft() {
        if let draft = generatedDraft {
            saveGeneratedDraft(draft)
            return
        }
        saveSelectedStarter()
    }

    private func saveGeneratedDraft(_ draft: GeneratedSkillDraft) {
        guard !isSaving else { return }
        isSaving = true
        Task { @MainActor in
            do {
                try await workflowService.save(draft.definition, slug: draft.slug)
                consoleState = .savedSkill(name: draft.name, at: Date())
                agentTurns.append(.init(role: .agent, text: "\(draft.name) saved to your workflows."))
            } catch {
                consoleState = .saveError(message: error.localizedDescription)
            }
            isSaving = false
        }
    }

    private func saveSelectedStarter() {
        guard let starter = selectedStarter, !isSaving else { return }
        isSaving = true
        Task { @MainActor in
            do {
                let definition = definitionForSave(starter: starter)
                try await workflowService.save(definition)
                consoleState = .savedSkill(name: starter.name, at: Date())
                selectedStarterID = nil
            } catch {
                consoleState = .saveError(message: error.localizedDescription)
            }
            isSaving = false
        }
    }

    private func runSelectedStarter() {
        guard let starter = selectedStarter, !isRunning else { return }
        guard let bundled = bundledStarter(for: starter) else {
            consoleState = .runError(name: starter.name, message: "This starter doesn't have a runnable composition yet.")
            return
        }
        guard !bundled.definition.steps.contains(where: { $0.type == .createNote }) else {
            consoleState = .runError(
                name: starter.name,
                message: "Save this skill, then run it from a memo to preserve its source link."
            )
            return
        }
        isRunning = true
        let runTime = Date()
        let definition = bundled.definition
        let dictation = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        consoleState = .running(name: definition.name, line: "preparing run…", at: runTime)

        Task { @MainActor in
            // Transient memo — not persisted. The Skills surface is a
            // standalone runner; saved runs against ad-hoc input are a
            // future phase. The synthetic memo lets the executor's step
            // functions resolve {{TRANSCRIPT}} etc. via WorkflowContext.
            let memo = MemoModel(
                id: UUID(),
                createdAt: runTime,
                title: "Skill run · \(definition.name)",
                transcription: dictation
            )
            var ctx = WorkflowContext(
                transcript: dictation,
                title: memo.title ?? "Skill run",
                date: memo.createdAt,
                memo: memo
            )

            // RUN-from-button bypasses voice trigger and uses the chat
            // input as the transcript. Always strip .trigger and
            // .transcribe — the transient memo has no audio path and the
            // .transcribe step's saveAsVersion would fail against a
            // non-persisted memo (codex Subtask F finding).
            let runnableSteps = definition.steps.filter { step in
                step.type != .trigger && step.type != .transcribe
            }

            guard !runnableSteps.isEmpty else {
                isRunning = false
                consoleState = .runError(name: definition.name, message: "No runnable steps after stripping trigger.")
                return
            }

            do {
                for (idx, step) in runnableSteps.enumerated() {
                    consoleState = .running(
                        name: definition.name,
                        line: "[\(idx + 1)/\(runnableSteps.count)] \(step.type.displayName)…",
                        at: runTime
                    )
                    let output = try await WorkflowExecutor.shared.executeHostedStep(step, context: &ctx)
                    if !step.outputKey.isEmpty {
                        ctx.outputs[step.outputKey] = output
                        ctx.outputOrder.append(step.outputKey)
                    }
                }
                let lastOutput = ctx.outputOrder.last.flatMap { ctx.outputs[$0] } ?? ""
                let trimmed = lastOutput.replacingOccurrences(of: "\n", with: " ")
                let truncated = trimmed.count > 120 ? String(trimmed.prefix(120)) + "…" : trimmed
                let summary = truncated.isEmpty ? "ran \(runnableSteps.count) steps" : truncated
                consoleState = .ranSkill(name: definition.name, summary: summary, at: Date())
            } catch {
                consoleState = .runError(name: definition.name, message: error.localizedDescription)
            }
            isRunning = false
        }
    }

    private func definitionForSave(starter: Starter) -> WorkflowDefinition {
        // Prefer the parsed .skill.md when one ships with this starter.
        // The parser keeps the real WHEN/WITH/DO/THEN composition; the
        // inline savePrompt is only a fallback for starters that don't
        // have a bundled file yet.
        if let bundled = bundledStarter(for: starter) {
            return WorkflowDefinition(
                id: UUID(),
                name: bundled.definition.name,
                description: bundled.definition.description,
                icon: bundled.definition.icon,
                color: bundled.definition.color,
                maintainer: bundled.definition.maintainer,
                inputs: bundled.definition.inputs,
                steps: bundled.definition.steps,
                isEnabled: bundled.definition.isEnabled,
                isPinned: bundled.definition.isPinned,
                autoRun: bundled.definition.autoRun,
                autoRunOrder: bundled.definition.autoRunOrder,
                source: .user,
                createdAt: Date(),
                modifiedAt: Date()
            )
        }
        let modelId = LLMConfig.shared.defaultModel(for: "gemini") ?? "gemini-3.8-flash"
        return WorkflowDefinition(
            name: starter.name,
            description: starter.byline,
            icon: starter.icon,
            color: starter.color,
            steps: [
                WorkflowStep(
                    type: .llm,
                    config: .llm(LLMStepConfig(
                        provider: .gemini,
                        modelId: modelId,
                        prompt: starter.savePrompt,
                        temperature: 0.7,
                        maxTokens: 1024
                    )),
                    outputKey: "output"
                )
            ]
        )
    }

    @ViewBuilder
    private var markupPlaceholder: some View {
        ZStack(alignment: .topLeading) {
            Surface.surface
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Stroke.subtle, lineWidth: 1)
                )
            HStack(alignment: .top, spacing: 0) {
                // Gutter
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(1...10, id: \.self) { i in
                        Text("\(i)")
                            .font(TypeScale.mono(size: 10, weight: .regular))
                            .foregroundStyle(Ink.subtle)
                            .frame(height: 20)
                            .padding(.trailing, 8)
                    }
                }
                .padding(.top, 14)
                .frame(width: 32)
                .background(
                    Color(red: 42/255, green: 38/255, blue: 32/255).opacity(0.02)
                        .overlay(
                            SectionRule(.subtle, axis: .vertical)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        )
                )

                VStack(alignment: .leading, spacing: 0) {
                    markupLine(kw: "WHEN", rest: "voice \"\u{2026}\"")
                    Spacer().frame(height: 20)
                    markupLine(kw: "WITH", rest: "\u{2026}")
                    Spacer().frame(height: 20)
                    markupLine(kw: "DO",   rest: "\u{2026}")
                    Spacer().frame(height: 20)
                    markupLine(kw: "THEN", rest: "\u{2026}")
                    Spacer()
                }
                .padding(.top, 14)
                .padding(.horizontal, 14)
            }
        }
        .frame(height: 280)
    }

    @ViewBuilder
    private func markupLine(kw: String, rest: String) -> some View {
        HStack(spacing: 0) {
            Text(kw.padding(toLength: 5, withPad: " ", startingAt: 0))
                .font(TypeScale.mono(size: 12, weight: .semibold))
                .foregroundStyle(Accent.solid)
            Text(rest)
                .font(TypeScale.mono(size: 12, weight: .regular))
                .foregroundStyle(Ink.primary)
        }
        .frame(height: 20, alignment: .leading)
    }

    // MARK: - Status line

    /// One quiet line under the editor — the last draft, save, or run. The
    /// workbench's only feedback surface; it replaces the old console panel.
    @ViewBuilder
    private var statusLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(statusGlyph)
                .font(TypeScale.code)
                .foregroundStyle(statusGlyphColor)
            Text(statusText)
                .font(TypeScale.code)
                .foregroundStyle(statusIsIdle ? Ink.faint : Ink.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            if let at = statusTime {
                Text(at, format: .dateTime.hour().minute().second())
                    .font(TypeScale.value)
                    .foregroundStyle(Ink.subtle)
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 10)
    }

    private var statusIsIdle: Bool { consoleState == .idle }

    private var statusGlyph: String {
        switch consoleState {
        case .idle: return selectedStarter == nil ? " " : "›"
        case .drafting, .running: return "›"
        case .draftReady, .savedSkill, .ranSkill: return "✓"
        case .saveError, .runError: return "✗"
        }
    }

    private var statusGlyphColor: Color {
        switch consoleState {
        case .saveError, .runError: return Danger.solid
        case .idle: return Ink.subtle
        default: return Signal.solid
        }
    }

    private var statusText: String {
        switch consoleState {
        case .idle:
            if let starter = selectedStarter { return "⌘S saves \(starter.name) to your workflows" }
            return " "  // the chat greeting already says it
        case .drafting(let line, _): return line
        case .draftReady(let name, _, _): return "\(name) drafted — review, then ⌘S to save"
        case .savedSkill(let name, _): return "\(name) saved — it's in the Workflows list"
        case .saveError(let message): return "Save failed · \(message)"
        case .running(let name, let line, _): return "\(name) · \(line)"
        case .ranSkill(_, let summary, _): return summary
        case .runError(let name, let message): return "\(name) · \(message)"
        }
    }

    private var statusTime: Date? {
        switch consoleState {
        case .drafting(_, let at), .draftReady(_, _, let at), .savedSkill(_, let at),
             .running(_, _, let at), .ranSkill(_, _, let at):
            return at
        case .idle, .saveError, .runError:
            return nil
        }
    }

    // MARK: - Starters

    @ViewBuilder
    private var startersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start from")
                .font(TextRole.label.font())
                .foregroundStyle(Ink.faint)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 200), spacing: 12, alignment: .top)],
                alignment: .leading,
                spacing: 12
            ) {
                ForEach(SHIPPED_STARTERS) { starter in
                    Button {
                        toggleStarterSelection(starter)
                    } label: {
                        starterCard(starter)
                    }
                    .buttonStyle(.plain)
                    .help(selectedStarterID == starter.id ? "Unload \(starter.name)" : "Load \(starter.name) into the editor")
                }
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 28)
    }

    private func toggleStarterSelection(_ starter: Starter) {
        generatedDraft = nil
        if selectedStarterID == starter.id {
            selectedStarterID = nil
        } else {
            selectedStarterID = starter.id
        }
    }

    /// Name + one-line byline, fixed height. Selection is a cobalt edge —
    /// the loaded starter is the user's material.
    @ViewBuilder
    private func starterCard(_ starter: Starter) -> some View {
        let isActive = selectedStarterID == starter.id
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: starter.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isActive ? Accent.solid : Ink.faint)
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(starter.name)
                    .font(TypeScale.title)
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                Text(starter.byline)
                    .font(TypeScale.caption)
                    .foregroundStyle(Ink.faint)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 72, maxHeight: 72, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(isActive ? Accent.wash : Surface.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(isActive ? Accent.solid.opacity(0.45) : Stroke.subtle, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    // MARK: - Chip primitive


    private enum ChipTone { case amber, brass, ink }

    @ViewBuilder
    private func chip(label: String, tone: ChipTone) -> some View {
        let color: Color = {
            switch tone { case .amber: return Accent.solid
                          case .brass: return Ink.muted
                          case .ink:   return Ink.faint }
        }()
        let border: Color = {
            switch tone { case .amber: return Accent.solid
                          case .brass: return Ink.muted
                          case .ink:   return Stroke.faint }
        }()
        let bg: Color = {
            switch tone { case .amber: return Accent.wash
                          case .brass: return Ink.muted.opacity(0.08)
                          case .ink:   return Color.clear }
        }()
        Text(label)
            .font(TextRole.label.font())
            .lineLimit(1)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 2).fill(bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 2).stroke(border, lineWidth: 1)
            )
    }
}
