//
//  TalkieView.swift
//  Talkie
//
//  The canonical view for rendering any TalkieObject.
//  Reads the type's recipe and renders sections via SectionRouter.
//  Owns all mutable state; sections receive bindings.
//

import SwiftUI
@preconcurrency import AVFoundation
import UniformTypeIdentifiers
import TalkieKit
import HudsonUI
import GRDB

private let log = Log(.ui)

struct TalkieView: View {
    let recording: TalkieObject
    var onDelete: (() -> Void)? = nil
    /// Override the type's default detail recipe (e.g. to promote media gallery to hero).
    var recipeOverride: [SectionSlot]? = nil

    private let settings = SettingsManager.shared
    private let repository = TalkieObjectRepository()

    // MARK: - State

    // Audio playback
    @State private var isPlaying = false
    @State private var currentTime: TimeInterval = 0
    @State private var duration: TimeInterval = 0
    @State private var audioPlayer: AVAudioPlayer?
    @State private var playbackTimer: Timer?

    // Notes
    @State private var editedNotes: String = ""
    @State private var notesSaveTimer: Timer?
    @State private var showNotesSaved = false
    @State private var notesInitialized = false

    // Edit mode
    @State private var isEditing = false
    @State private var editedTitle: String = ""
    @State private var editedTranscript: String = ""
    @State private var isDirty = false
    @FocusState private var titleFieldFocused: Bool
    @State private var autoSaveTimer: Timer?

    // Last-saved snapshot — compare against this, not recording.text
    @State private var lastSavedTitle: String = ""
    @State private var lastSavedTranscript: String = ""

    // Briefly surfaces "✓ Saved" near the title after a successful write.
    // Cleared by a fire-and-forget Task ~1.5s later so the eyebrow returns
    // to its neutral state.
    @State private var showSavedBadge = false
    @State private var exportError: String? = nil
    @State private var showExportError = false

    /// Notes are always editable — no read/edit mode split.
    private var isAlwaysEditable: Bool { recording.isNote }
    private var effectiveIsEditing: Bool { isAlwaysEditable || isEditing }

    // Retranscription
    @State private var isRetranscribing = false

    // Segments (continued memos)
    @State private var hasSegments = false

    // Refinement
    @State private var showOriginalText = false

    // Audio discovered or generated locally
    @State private var fetchedAudioURL: URL?

    // Transcript
    @State private var showJSON = false
    @State private var transcriptVersions: [TranscriptVersionModel] = []

    // Workflow
    private let workflowService = WorkflowService.shared
    private let workflowPrefsRepository = WorkflowPreferencesRepository()
    @State private var processingWorkflowIDs: Set<UUID> = []
    @State private var showingWorkflowPicker = false
    @State private var cachedWorkflowRuns: [WorkflowRunModel] = []
    @State private var pinnedWorkflows: [Workflow] = []
    @State private var creationSource: TalkieObject?

    // Delete confirmation
    @State private var showDeleteConfirmation = false

    // TTS / Readout
    @State private var isGeneratingTTS = false

    // Attachments
    @State private var isDropTargeted = false
    @State private var localAttachments: [RecordingAttachment] = []

    // Width of the scroll content area — drives the marginalia-rail
    // gate. Measured via a background GeometryReader so the VStack
    // itself stays intrinsic-height (essential for ScrollView to
    // know what to scroll past).
    @State private var scrollContentWidth: CGFloat = 0


    // Debug
    #if DEBUG
    @State private var showingPowerInspector = false
    #endif

    // Keep transcript/notes/attachments readable on wide inspector columns.
    // Body column width — a reading measure for the thread; the inspector
    // takes the side room, so the column no longer has to fill it.
    private let contentColumnMaxWidth: CGFloat = 792

    private var detailSlots: [SectionSlot] {
        recipeOverride ?? recording.type.detailRecipe
    }

    /// Width of the document pane, inspector included. Measured outside
    /// the scroll view; decides whether the inspector has room.
    @State private var paneWidth: CGFloat = 0

    // Composer + action turn state. A proposal is shown as a diff and
    // only touches the transcript on Use this.
    @State private var composerText: String = ""
    @State private var agentProposal: TOAgentProposal?
    @State private var agentTask: Task<Void, Never>?
    /// Identifies the run that owns `agentTask`. A cancelled run can still
    /// finish later; it only clears state while it is still the current one.
    @State private var agentRunID: UUID?
    @State private var agentWorkingLabel: String?
    @State private var agentError: String?
    /// Runtime the current run went to, for the status line; nil for local passes.
    @State private var agentRuntimeLabel: String?
    @State private var isComposerListening = false
    @FocusState private var composerFocused: Bool
    /// The agent runtime composer instructions run on; empty model is the
    /// harness default, and the effort id is Hudson's ("auto" = harness's).
    @AppStorage("talkie.composer.runtime.harness") private var runtimeHarness = ""
    @AppStorage("talkie.composer.runtime.model") private var runtimeModel = ""
    @AppStorage("talkie.composer.runtime.effort") private var runtimeEffort = HudRuntimeEffort.autoId
    @State private var isRuntimePickerPresented = false
    private var scoutRuntimes: TOScoutRuntimes { .shared }

    @MainActor
    private var inspectorVisible: Bool {
        paneWidth >= TOInspector.collapseBelow
    }

    /// The composer sits on the document floor for anything with words in
    /// it. Notes are their own editor; meetings have their own tooling.
    private var showsComposer: Bool {
        guard !isAlwaysEditable, recording.type != .meeting, !effectiveIsEditing else { return false }
        return !currentTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var currentTranscript: String {
        editedTranscript.isEmpty ? (recording.text ?? "") : editedTranscript
    }

    private var hasPlayableAudio: Bool {
        recording.hasAudio || fetchedAudioURL != nil
    }

    private var usesSlipContainer: Bool {
        detailSlots.usesSlipContainer
    }

    @MainActor
    private var bodyContent: AnyView {
        if usesSlipContainer {
            return AnyView(slipBodyContent)
        }
        return AnyView(articleBodyContent)
    }

    /// Harness layout: the pane header (breadcrumb + actions), the document
    /// as a thread, the composer on its floor, and the inspector beside it.
    @MainActor
    private var articleBodyContent: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                TOPaneHeader(recording: recording) {
                    TOActionBand(
                        recording: recording,
                        showJSON: $showJSON,
                        isRetranscribing: isRetranscribing,
                        onToggleEdit: { toggleEditMode() },
                        onShare: shareTranscript,
                        onExport: exportTranscriptAsMarkdown,
                        onOpenInCompose: openInComposeAction,
                        onRetranscribe: recording.hasAudio ? { retranscribe(modelId: $0) } : nil,
                        onContinueMemo: continueMemoAction,
                        onDelete: { showDeleteConfirmation = true },
                        compact: true
                    )
                }

                ScrollView(.vertical, showsIndicators: true) {
                    scrollContent
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showsComposer {
                    composerBar
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .hudRuntimePicker(
                isPresented: $isRuntimePickerPresented,
                harnesses: scoutRuntimes.harnesses,
                efforts: scoutRuntimes.efforts,
                selection: runtimeSelection
            )
            .hudTheme(.talkie)

            if inspectorVisible {
                TOInspector(
                    recording: recording,
                    workflowRuns: cachedWorkflowRuns,
                    transcriptVersions: transcriptVersions,
                    isPlaying: isPlaying,
                    onTogglePlayback: hasPlayableAudio ? { togglePlayback() } : nil,
                    onExport: exportTranscriptAsMarkdown,
                    onShowJSON: { showJSON.toggle() },
                    widthLimit: paneWidth - 520
                )
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
    }

    /// Slip types skip the article (content column + rail + docking
    /// footer). The pane is a desk; the object is a card on it. There
    /// is no hasContent / collapseBelow gate because there is no rail
    /// to gate.
    @MainActor
    private var slipBodyContent: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear
                    .frame(height: PageLayout.headerOverlayClearance)

                if let creationSource {
                    creationSourceLink(creationSource)
                        .padding(.horizontal, MastheadPadding.horizontal)
                        .padding(.bottom, Spacing.md)
                }

                TOSlipContainer(
                    recording: recording,
                    paneWidth: scrollContentWidth,
                    isRetranscribing: isRetranscribing,
                    header: {
                        headerSection(railVisible: false, presentation: .slip)
                    },
                    bodyContent: {
                        recipeSections
                    },
                    transport: {
                        slipTransport
                    },
                    actions: {
                        slipActions
                    }
                )
            }
            .padding(.bottom, PageLayout.bottomPadding)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .preference(key: ScrollContentWidthKey.self, value: proxy.size.width)
                }
            )
            .onPreferenceChange(ScrollContentWidthKey.self) { scrollContentWidth = $0 }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemedScopeCanvas.canvas)
    }

    @MainActor
    @ViewBuilder
    private var slipTransport: some View {
        if recording.hasAudio || fetchedAudioURL != nil {
            TOPlaybackSection(
                slot: SectionSlot(.playback, mode: .hero, chrome: .fullBleed),
                recording: recording,
                settings: settings,
                isPlaying: isPlaying,
                currentTime: currentTime,
                duration: duration,
                fetchedAudioURL: fetchedAudioURL,
                onTogglePlayback: { togglePlayback() },
                onSeek: { seekTo($0) },
                onVolumeChange: { _ in },
                onRevealAudio: { revealAudioInFinder() },
                bare: true,
                transportWeight: .auto
            )
        }
    }

    @MainActor
    private var slipActions: some View {
        TOActionBand(
            recording: recording,
            showJSON: $showJSON,
            isRetranscribing: isRetranscribing,
            onToggleEdit: { toggleEditMode() },
            onShare: shareTranscript,
            onExport: exportTranscriptAsMarkdown,
            onOpenInCompose: openInComposeAction,
            onRetranscribe: recording.hasAudio ? { retranscribe(modelId: $0) } : nil,
            onContinueMemo: continueMemoAction,
            onDelete: { showDeleteConfirmation = true },
            compact: true
        )
    }

    @MainActor
    private var scrollContent: AnyView {
        // CRITICAL: this layout must use intrinsic content height (a
        // regular VStack). Wrapping it in `GeometryReader` makes the
        // content sized to the proposed viewport, which makes the
        // enclosing ScrollView think there's nothing to scroll past
        // the viewport. Width is read via a transparent background
        // GeometryReader → PreferenceKey instead.
        AnyView(
            VStack(alignment: .leading, spacing: 0) {
                detailContent(railVisible: inspectorVisible)
                    .frame(maxWidth: contentColumnMaxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.bottom, PageLayout.bottomPadding)
            }
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .preference(key: ScrollContentWidthKey.self, value: proxy.size.width)
                }
            )
            .onPreferenceChange(ScrollContentWidthKey.self) { newValue in
                scrollContentWidth = newValue
            }
        )
    }

    @MainActor
    private func detailContent(railVisible: Bool) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: Spacing.lg) {
                headerSection(railVisible: railVisible)
                // The take's body: the rest of the words, then its audio,
                // indented under the You turn so the pane reads as a thread.
                VStack(alignment: .leading, spacing: Spacing.md) {
                    recipeSections
                    if hasPlayableAudio {
                        inlinePlayer
                    }
                }
                .padding(.leading, showsYouTurn ? TOHeaderSection.turnIndent : 0)
                .padding(.horizontal, MastheadPadding.horizontal)
                if let creationSource {
                    creationSourceLink(creationSource)
                        .padding(.horizontal, MastheadPadding.horizontal)
                }
                if let agentProposal {
                    TOAgentTurnView(
                        proposal: agentProposal,
                        onUse: { useProposal(agentProposal) },
                        onDiscard: { self.agentProposal = nil }
                    )
                    .id(agentProposal.id)
                    .padding(.horizontal, MastheadPadding.horizontal)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if let agentWorkingLabel {
                    TOTurnHeader(kind: .action, title: agentWorkingLabel, detail: "working…")
                        .padding(.horizontal, MastheadPadding.horizontal)
                }
            }
            .padding(.top, Spacing.sm)
            .padding(.bottom, Spacing.md)
        )
    }

    /// Spoken objects read as a turn: the take is what you said.
    private var showsYouTurn: Bool {
        (recording.type == .dictation || recording.type == .memo) && !effectiveIsEditing
    }

    private var youTurnDetail: String? {
        var parts: [String] = []
        if recording.duration > 0 {
            parts.append("spoke \(TOParticularsCatalog.formatDuration(recording.duration))")
        }
        if let model = recording.transcriptionModel, !model.isEmpty {
            parts.append(TOParticularsCatalog.prettyModel(model))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The take's audio, inline under its words instead of pinned to the
    /// window floor.
    @MainActor
    private var inlinePlayer: some View {
        TOPlaybackSection(
            slot: SectionSlot(.playback, mode: .hero, chrome: .fullBleed),
            recording: recording,
            settings: settings,
            isPlaying: isPlaying,
            currentTime: currentTime,
            duration: duration,
            fetchedAudioURL: fetchedAudioURL,
            onTogglePlayback: { togglePlayback() },
            onSeek: { seekTo($0) },
            onVolumeChange: { _ in },
            onRevealAudio: { revealAudioInFinder() },
            bare: true,
            transportWeight: .wave
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(ThemedScopeCanvas.canvasAlt))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ThemedScopeEdge.faint))
    }

    // MARK: - Composer

    @MainActor
    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            composerChips
                .padding(.leading, 2)

            HudComposer(
                text: $composerText,
                phase: agentTask != nil ? .streaming : .idle,
                style: .hairline(
                    placeholder: composerPlaceholder,
                    fontSize: 13,
                    face: .system,
                    lineLimit: 1...5
                ),
                layout: .stacked,
                focus: $composerFocused,
                trailingAccessory: { composerMicButton },
                onAction: handleComposerAction,
                model: composerModelInfo,
                onTapModel: scoutRuntimes.harnesses.isEmpty ? nil : { isRuntimePickerPresented.toggle() }
            )
            .hudRuntimeLane()
            .hudTheme(.talkie)
            .task { scoutRuntimes.loadIfNeeded() }

            if let line = composerStatusLine {
                Text(line.text)
                    .font(TypeScale.mono(size: 10))
                    .foregroundStyle(line.isError ? Danger.solid : ThemedScopeInk.muted)
                    .lineLimit(2)
                    .padding(.leading, 2)
            }
        }
        .frame(maxWidth: contentColumnMaxWidth - MastheadPadding.horizontal * 2)
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.md)
        .frame(maxWidth: .infinity)
    }

    /// Persisted harness/model/effort as Hudson's selection; writes go
    /// straight back to storage.
    private var runtimeSelection: Binding<HudRuntimeSelection> {
        Binding(
            get: { scoutRuntimes.selection(harness: runtimeHarness, model: runtimeModel, effort: runtimeEffort) },
            set: { picked in
                runtimeHarness = picked.harnessId
                runtimeModel = picked.modelId
                runtimeEffort = picked.effortId
            }
        )
    }

    /// The composer's runtime chip. "Agent" until the catalog answers.
    private var composerModelInfo: HudComposerModelInfo {
        let harnesses = scoutRuntimes.harnesses
        guard !harnesses.isEmpty else { return HudComposerModelInfo(model: "Agent", monogram: "A") }
        let selection = runtimeSelection.wrappedValue
        let info = HudComposerModelInfo(
            selection: selection,
            harnesses: harnesses,
            efforts: scoutRuntimes.efforts
        )
        // Auto model and Auto effort used to read "Auto AUTO". Name the model
        // a send would actually run on, and say nothing about an Auto effort.
        return HudComposerModelInfo(
            model: selection.modelId.isEmpty ? (composerRuntime?.label ?? info.model) : info.model,
            effort: selection.effortId == HudRuntimeEffort.autoId ? nil : info.effort,
            harness: info.harness,
            monogram: info.monogram
        )
    }

    private var composerRuntime: TOComposerRuntime? {
        scoutRuntimes.runtime(for: runtimeSelection.wrappedValue)
    }

    private var composerPlaceholder: String {
        if isComposerListening { return "Listening… click the mic again to send" }
        return "Ask for an edit to this \(recording.type.displayName.lowercased()), or speak it…"
    }

    @MainActor
    private var composerMicButton: some View {
        let dictation = DictationInput.shared
        let transcribing = dictation.isTranscribing && dictation.activePurpose == .composeCommand
        let busyElsewhere = !isComposerListening && (dictation.isRecording || dictation.isPreparing)
        return Button(action: toggleComposerVoice) {
            Group {
                if transcribing {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: isComposerListening ? "stop.fill" : "mic.fill")
                        .font(.system(size: 11, weight: .medium))
                }
            }
            .foregroundStyle(isComposerListening ? Color.white : Theme.current.accent)
            .frame(width: 28, height: 28)
            .background(Circle().fill(isComposerListening ? Danger.solid : Theme.current.accent.opacity(0.12)))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(transcribing || busyElsewhere || agentTask != nil)
        .help(isComposerListening ? "Stop and send the spoken instruction" : "Speak an instruction")
    }

    private func handleComposerAction(_ action: HudComposerAction) {
        switch action {
        case .submit, .steer:
            sendComposerInstruction()
        case .stop:
            cancelAgentTask()
        case .queue:
            break
        }
    }

    /// Speak an instruction: the take is transcribed into the field and
    /// sent, the same way the Drafts voice prompt works.
    private func toggleComposerVoice() {
        let dictation = DictationInput.shared
        if isComposerListening {
            isComposerListening = false
            Task { @MainActor in
                do {
                    let spoken = try await dictation.stopAndTranscribe()
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !spoken.isEmpty else { return }
                    let typed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
                    composerText = typed.isEmpty ? spoken : "\(typed) \(spoken)"
                    sendComposerInstruction()
                } catch {
                    agentError = error.localizedDescription
                }
            }
        } else {
            guard !dictation.isRecording, !dictation.isPreparing else { return }
            agentError = nil
            Task { @MainActor in
                do {
                    try await dictation.startCapture(purpose: .composeCommand)
                    isComposerListening = true
                } catch {
                    agentError = error.localizedDescription
                }
            }
        }
    }

    private var composerStatusLine: (text: String, isError: Bool)? {
        if isComposerListening { return ("listening · speak your edit", false) }
        if let agentWorkingLabel {
            let via = agentRuntimeLabel.map { " · \($0)" } ?? ""
            return ("working · \(agentWorkingLabel.lowercased())\(via)", false)
        }
        if let agentError { return (agentError, true) }
        return nil
    }

    @MainActor
    private var composerChips: some View {
        HStack(spacing: 6) {
            composerChip("Clean", icon: "text.badge.minus", action: proposeClean)
            composerChip("Format", icon: "text.alignleft", action: proposeFormat)
            ForEach(pinnedWorkflows, id: \.id) { workflow in
                composerChip(
                    workflow.name,
                    icon: processingWorkflowIDs.contains(workflow.id) ? "hourglass" : "bolt",
                    action: { executeWorkflow(workflow) }
                )
                .disabled(processingWorkflowIDs.contains(workflow.id))
            }
        }
    }

    private func composerChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .medium))
                Text(title)
                    .font(TypeScale.mono(size: 10))
                    .lineLimit(1)
            }
            .foregroundStyle(ThemedScopeInk.muted)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .overlay(Capsule().strokeBorder(ThemedScopeEdge.normal))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(agentTask != nil)
    }

    private func proposeClean() {
        let text = currentTranscript
        agentError = nil
        let cleaned = TOTranscriptEdits.strippingFillerWords(from: text)
        withAnimation(.easeOut(duration: 0.18)) {
            agentProposal = TOAgentProposal(title: "Clean", answeredBy: "action", original: text, proposed: cleaned)
        }
    }

    private func proposeFormat() {
        let text = currentTranscript
        runAgentWork(label: "Format") {
            let result = await TextFormattingService.shared.formatTranscriptIfUseful(text)
            guard result.didFormat else { throw TOAgentSkip(reason: result.stepSubtitle) }
            return TOAgentProposal(title: "Format", answeredBy: "Apple Intelligence", original: text, proposed: result.activeText)
        }
    }

    private func sendComposerInstruction() {
        let instruction = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return }
        guard let runtime = composerRuntime else {
            agentError = "No agent harness is installed. Install Claude Code, Codex or OpenCode."
            return
        }
        let text = currentTranscript
        composerText = ""
        runAgentWork(label: instruction, runtimeLabel: runtime.label) {
            try await TOTranscriptEdits.agentRevision(instruction: instruction, text: text, runtime: runtime)
        }
    }

    private func runAgentWork(
        label: String,
        runtimeLabel: String? = nil,
        _ work: @escaping @MainActor () async throws -> TOAgentProposal
    ) {
        guard agentTask == nil else { return }
        agentError = nil
        agentProposal = nil
        agentWorkingLabel = label
        agentRuntimeLabel = runtimeLabel
        let recordingID = recording.id
        let runID = UUID()
        agentRunID = runID
        agentTask = Task { @MainActor in
            defer {
                if agentRunID == runID {
                    agentRunID = nil
                    agentTask = nil
                    agentWorkingLabel = nil
                }
            }
            do {
                let proposal = try await work()
                guard !Task.isCancelled, recording.id == recordingID else { return }
                withAnimation(.easeOut(duration: 0.18)) { agentProposal = proposal }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, recording.id == recordingID else { return }
                agentError = (error as? TOAgentSkip)?.reason ?? error.localizedDescription
            }
        }
    }

    private func cancelAgentTask() {
        agentTask?.cancel()
        agentRunID = nil
        agentTask = nil
        agentWorkingLabel = nil
    }

    /// A proposal is a diff against the text it was made from; if the
    /// transcript changed since, applying it would silently undo that edit.
    private func useProposal(_ proposal: TOAgentProposal) {
        guard proposal.original == currentTranscript else {
            agentError = "The text changed since this was proposed. Ask again."
            withAnimation(.easeOut(duration: 0.18)) { agentProposal = nil }
            return
        }
        applyTranscriptRevision(proposal.proposed)
        withAnimation(.easeOut(duration: 0.18)) { agentProposal = nil }
    }

    private func resetAgentState() {
        cancelAgentTask()
        if isComposerListening {
            DictationInput.shared.cancel()
            isComposerListening = false
        }
        agentProposal = nil
        agentError = nil
        composerText = ""
    }

    /// Shared horizontal padding for body content (recipe sections).
    /// Top-tier studio sections (masthead, footer band) manage their own
    /// internal padding and may run edge-to-edge.
    private enum MastheadPadding {
        static let horizontal: CGFloat = 36
    }

    @MainActor
    private func headerSection(
        railVisible: Bool,
        presentation: HeaderPresentation = .article
    ) -> some View {
        TOHeaderSection(
            recording: recording,
            settings: settings,
            isEditing: effectiveIsEditing,
            isAlwaysEditable: isAlwaysEditable,
            editedTitle: $editedTitle,
            titleFieldFocused: $titleFieldFocused,
            showJSON: $showJSON,
            onToggleEdit: { toggleEditMode() },
            onCancelEdit: { cancelEditing() },
            onSaveEdit: { saveChanges() },
            onDelete: { showDeleteConfirmation = true },
            onOpenInCompose: openInComposeAction,
            onShare: shareTranscript,
            onExport: exportTranscriptAsMarkdown,
            onContinueMemo: continueMemoAction,
            pinnedWorkflows: pinnedWorkflows,
            processingWorkflowIDs: processingWorkflowIDs,
            onExecuteWorkflow: executeWorkflow,
            onShowWorkflowPicker: { showingWorkflowPicker = true },
            onApplyTranscript: { applyTranscriptRevision($0) },
            railVisible: railVisible,
            presentation: presentation,
            showsInlineActions: presentation != .article,
            turnHeader: presentation == .article && showsYouTurn
                ? AnyView(TOTurnHeader(kind: .you, title: "You", detail: youTurnDetail))
                : nil,
            isDirty: isDirty,
            showSavedBadge: showSavedBadge,
            onTitleChange: titleChangeAction
        )
    }

    @MainActor
    private func creationSourceLink(_ source: TalkieObject) -> some View {
        Button {
            NavigationState.shared.navigateToMemo(source.id)
        } label: {
            HStack(spacing: Spacing.sm) {
                Image(systemName: "waveform")
                    .foregroundStyle(ThemedScopeAccent.memo)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Source memo")
                        .font(TypeScale.eyebrow)
                        .foregroundStyle(ThemedScopeInk.muted)
                    Text(source.displayTitle)
                        .lineLimit(1)
                        .foregroundStyle(ThemedScopeInk.primary)
                }
                Spacer(minLength: Spacing.sm)
                Image(systemName: "arrow.up.right")
                    .foregroundStyle(ThemedScopeInk.muted)
            }
            .padding(Spacing.sm)
            .background(ThemedScopeCanvas.surface)
            .clipShape(.rect(cornerRadius: CornerRadius.sm))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open source memo, \(source.displayTitle)")
        .help("Open the memo this note was created from")
    }

    @MainActor
    private var continueMemoAction: (() -> Void)? {
        guard recording.isMemo && recording.hasAudio else { return nil }
        return { MemoRecordingController.shared.startContinuingMemo(memoId: recording.id) }
    }

    @MainActor
    private var openInComposeAction: (() -> Void)? {
        recording.isNote ? nil : { openInCompose() }
    }

    @MainActor
    private var titleChangeAction: (() -> Void)? {
        isAlwaysEditable ? { scheduleSave() } : nil
    }

    @MainActor
    private var recipeSections: AnyView {
        AnyView(
            ForEach(detailSlots.indices, id: \.self) { index in
                recipeSection(at: index)
            }
        )
    }

    @MainActor
    private func recipeSection(at index: Int) -> AnyView {
        AnyView(sectionRouter(for: detailSlots[index]))
    }

    // MARK: - Body

    var body: some View {
        bodyContent
        // Drop target overlay
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: CornerRadius.lg)
                    .strokeBorder(ThemedScopeAccent.amber, style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
                    .background(ThemedScopeAccent.tint)
                    .clipShape(RoundedRectangle(cornerRadius: CornerRadius.lg))
                    .padding(Spacing.sm)
                    .overlay {
                        VStack(spacing: Spacing.sm) {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 32, weight: .thin))
                            Text("Drop files to attach")
                                .font(TypeScale.eyebrow)
                        }
                        .foregroundStyle(ThemedScopeAccent.amber)
                    }
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image, .pdf], isTargeted: $isDropTargeted) { providers in
            guard !TalkieInternalDrag.isInternal(providers) else {
                isDropTargeted = false
                return false
            }
            handleDrop(providers)
            return true
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Editorial canvas resolved through the active theme. Scope maps
        // this to the 2026-05-21 cool-gray canon; dark themes get their
        // readable native background.
        .background(ThemedScopeCanvas.canvas)
        // Lifecycle
        .onAppear {
            let title = recording.title ?? ""
            let transcript = recording.text ?? ""
            editedTitle = title
            editedTranscript = transcript
            lastSavedTitle = title
            lastSavedTranscript = transcript
            editedNotes = recording.notes ?? ""
            localAttachments = recording.attachments
            scheduleNotesInitialization()
            // Probe for audio by recording ID (covers locally generated TTS audio)
            if !recording.hasAudio && AudioStorage.exists(forRecordingID: recording.id) {
                fetchedAudioURL = AudioStorage.url(forRecordingID: recording.id)
            }
            Task {
                async let runs: () = fetchWorkflowRuns()
                async let pinned: () = fetchPinnedWorkflows()
                async let versions: () = fetchTranscriptVersions()
                async let source: () = fetchCreationSource(for: recording.id)
                _ = await (runs, pinned, versions, source)
            }
        }
        .onChange(of: recording.id) { oldId, newId in
            // Save pending changes for the OLD note in background, then reset to the new one.
            let pendingSave = needsSave
            resetStateWithoutFlush()
            resetAgentState()
            Task { await fetchCreationSource(for: newId) }
            if pendingSave {
                Task { saveNow(forRecordingId: oldId) }
            }
        }
        .onDisappear {
            saveNow(forRecordingId: recording.id)
        }
        .onChange(of: recording.text) { _, newText in
            // Sync from DB only when we don't have unsaved local changes
            if !needsSave {
                editedTranscript = newText ?? ""
                lastSavedTranscript = newText ?? ""
            }
        }
        // Sheets
        .sheet(isPresented: $showingWorkflowPicker) {
            WorkflowPickerSheet(
                memo: recording.toMemoModel(),
                onSelect: { workflow in
                    showingWorkflowPicker = false
                    executeWorkflow(workflow)
                },
                onCancel: {
                    showingWorkflowPicker = false
                }
            )
        }
        .alert("Delete Recording", isPresented: $showDeleteConfirmation) {
            Button("Delete", role: .destructive) { deleteRecording() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This recording will be permanently deleted.")
        }
        #if DEBUG
        .sheet(isPresented: $showingPowerInspector) {
            RecordingPowerInspector(recording: recording)
        }
        .background {
            Button("") { showingPowerInspector = true }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .hidden()
        }
        #endif
        // Hidden keyboard shortcuts: space toggles playback, ⌘P exports
        // the transcript to a Markdown file. SwiftUI yields keyboardShortcut
        // to focused text inputs, so neither fires while the user is
        // editing the title or transcript.
        .background(keyboardShortcutLayer)
        .alert("Export failed", isPresented: $showExportError, presenting: exportError) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error)
        }
    }

    // MARK: - Keyboard Shortcuts

    @ViewBuilder
    private var keyboardShortcutLayer: some View {
        ZStack {
            Button("Toggle playback") { togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!(recording.hasAudio || fetchedAudioURL != nil))
                .hidden()

            Button("Export transcript") { exportTranscriptAsMarkdown() }
                .keyboardShortcut("p", modifiers: .command)
                .hidden()
        }
    }

    // MARK: - Export

    /// ⌘P export: writes the memo as a small Markdown document
    /// (`# Title` + transcript) via NSSavePanel so the document
    /// round-trips into editors that understand Markdown.
    private func exportTranscriptAsMarkdown() {
        let markdown = markdownDocument()

        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = defaultExportFilename()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try markdown.write(to: url, atomically: true, encoding: .utf8)
                log.info("Exported transcript to \(url.lastPathComponent)")
            } catch {
                Task { @MainActor in
                    exportError = "Export failed: \(error.localizedDescription)"
                    showExportError = true
                }
            }
        }
    }

    private func shareTranscript() {
        let markdown = markdownDocument()
        let picker = NSSharingServicePicker(items: [markdown])
        if let window = NSApp.keyWindow, let contentView = window.contentView {
            picker.show(relativeTo: .zero, of: contentView, preferredEdge: .minY)
        }
    }

    private func markdownDocument() -> String {
        let title = recording.displayTitle
        let text = recording.text ?? ""
        return "# \(title)\n\n\(text)\n"
    }

    private func defaultExportFilename() -> String {
        let kind = safeExportFilename(for: recording.type.displayName)
        let title = safeExportFilename(for: recording.displayTitle)
        let lowercasedTitle = title.localizedLowercase
        let lowercasedKind = kind.localizedLowercase

        if lowercasedTitle == lowercasedKind
            || lowercasedTitle == "untitled \(lowercasedKind)"
            || lowercasedTitle.hasPrefix("\(lowercasedKind) -") {
            return "\(title).md"
        }

        return "\(kind) - \(title).md"
    }

    private func safeExportFilename(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = trimmed.isEmpty ? "Untitled" : trimmed
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = fallback
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled" : cleaned
    }

    // MARK: - Section Router Factory

    private func sectionRouter(for slot: SectionSlot) -> SectionRouter {
        SectionRouter(
            slot: slot,
            recording: recording,
            settings: settings,
            isEditing: effectiveIsEditing,
            editedTranscript: $editedTranscript,
            showJSON: $showJSON,
            isRetranscribing: isRetranscribing,
            transcriptVersions: transcriptVersions,
            onTranscriptChange: {
                if isAlwaysEditable {
                    scheduleSave()
                } else {
                    isDirty = needsSave
                }
            },
            onImmediateSave: { saveNow(forRecordingId: recording.id) },
            onRetranscribe: { modelId in retranscribe(modelId: modelId) },
            isPlaying: isPlaying,
            currentTime: currentTime,
            duration: duration,
            fetchedAudioURL: fetchedAudioURL,
            onTogglePlayback: togglePlayback,
            onSeek: seekTo,
            onVolumeChange: { newVolume in audioPlayer?.volume = newVolume },
            onRevealAudio: revealAudioInFinder,
            editedNotes: $editedNotes,
            showNotesSaved: showNotesSaved,
            onNotesChange: { debouncedSaveNotes() },
            onContinueMemo: {
                MemoRecordingController.shared.startContinuingMemo(memoId: recording.id)
            },
            hasSegments: hasSegments,
            onSegmentsLoaded: { hasSegments = $0 },
            pinnedWorkflows: pinnedWorkflows,
            processingWorkflowIDs: processingWorkflowIDs,
            onCopy: copyTranscript,
            onExecuteWorkflow: executeWorkflow,
            onShowWorkflowPicker: { showingWorkflowPicker = true },
            onStartRecording: {
                MemoRecordingController.shared.startRecordingForNote(noteId: recording.id)
            },
            cachedWorkflowRuns: cachedWorkflowRuns,
            showOriginalText: $showOriginalText,
            isGeneratingTTS: $isGeneratingTTS,
            onGenerateTTS: generateCloudTTS,
            localAttachments: $localAttachments,
            onPickFiles: pickFiles,
            onRemoveAttachment: removeAttachment,
            onInsertProvenance: { segment in insertProvenance(segment) },
            onDismissProvenance: { segment in dismissProvenance(segment) },
            onRenameMeetingSpeakers: { labels, sources in
                try await renameMeetingSpeakers(labels, sources: sources)
            }
        )
    }

    // MARK: - Provenance Actions

    private func renameMeetingSpeakers(
        _ labels: [String: String],
        sources: [String: MeetingSpeakerCorrection.Source]
    ) async throws {
        guard var fresh = try await repository.fetchRecording(id: recording.id) else { return }
        var assets = fresh.assets ?? TalkieObjectAssets()
        guard MeetingSpeakerIdentity.applyRenames(
            labels,
            sourcesBySpeakerID: sources,
            to: &assets
        ) else { return }

        let transcript = MeetingMerger.formatTranscript(assets.speakerTurns ?? [])
        guard let assetsJSON = assets.toJSON() else { throw CocoaError(.coderInvalidValue) }
        fresh.text = transcript
        fresh.assetsJSON = assetsJSON
        fresh.lastModified = Date()
        try await repository.saveRecording(fresh)

        editedTranscript = transcript
        lastSavedTranscript = transcript
        isDirty = false
        ToastService.shared.showSuccess("Speaker names saved")

        // These consumers are revision-aware. Refresh serially so their
        // read-modify-save cycles cannot overwrite one another.
        Task { @MainActor in
            _ = await MeetingDigestService.shared.refreshDigest(for: fresh)
            await MeetingNotesService.shared.generateIfNeeded(objectID: fresh.id)
        }
    }

    /// Applies a formatting quick-action result from the header chips
    /// (paragraph pass, filler removal). Routes through the standard
    /// save gate so the change lands in content_history as an AI
    /// revision and the body re-renders from `editedTranscript`.
    private func applyTranscriptRevision(_ newText: String) {
        editedTranscript = newText
        saveNow(forRecordingId: recording.id, source: .aiRevision)
    }

    /// Append provenance text to canonical transcript, mark segment as applied.
    /// Canonical text is user-owned — this only runs on explicit user action.
    private func insertProvenance(_ segment: ProvenanceSegment) {
        let appendix = segment.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appendix.isEmpty else { return }

        if editedTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            editedTranscript = appendix
        } else {
            editedTranscript = editedTranscript + "\n\n" + appendix
        }
        saveNow(forRecordingId: recording.id, source: .typing)

        markProvenance(segment.id) { seg in
            seg.appliedAt = Date()
        }
    }

    private func dismissProvenance(_ segment: ProvenanceSegment) {
        Task {
            do {
                guard let fresh = try await repository.fetchRecording(id: recording.id) else { return }
                var assets = fresh.assets ?? TalkieObjectAssets()
                var list = assets.textProvenance ?? []
                list.removeAll { $0.id == segment.id }
                assets.textProvenance = list.isEmpty ? nil : list
                try await repository.updateAssets(id: recording.id, assetsJSON: assets.isEmpty ? nil : assets.toJSON())
            } catch {
                log.error("Failed to dismiss provenance: \(error.localizedDescription)")
            }
        }
    }

    private func markProvenance(_ id: UUID, mutate: @escaping (inout ProvenanceSegment) -> Void) {
        Task {
            do {
                guard let fresh = try await repository.fetchRecording(id: recording.id) else { return }
                var assets = fresh.assets ?? TalkieObjectAssets()
                guard var list = assets.textProvenance,
                      let idx = list.firstIndex(where: { $0.id == id }) else { return }
                mutate(&list[idx])
                assets.textProvenance = list
                try await repository.updateAssets(id: recording.id, assetsJSON: assets.toJSON())
            } catch {
                log.error("Failed to update provenance: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - State Reset

    /// Whether local edits differ from last-saved snapshot.
    private var needsSave: Bool {
        editedTitle != lastSavedTitle || editedTranscript != lastSavedTranscript
    }

    /// The single save gate. All triggers (debounce, dictation, navigation) call this.
    /// Writes to DB only if content changed since last save. Idempotent.
    /// Appends to content_history on every real change (append-only log).
    private func saveNow(forRecordingId id: UUID, source: ContentSnapshot.Source = .typing) {
        autoSaveTimer?.invalidate()
        autoSaveTimer = nil

        // Capture values before async — avoid reading stale state later
        let title = editedTitle
        let transcript = editedTranscript

        guard title != lastSavedTitle || transcript != lastSavedTranscript else { return }

        // Track whether transcript actually changed (for versioning)
        let transcriptChanged = transcript != lastSavedTranscript

        // Update snapshot immediately to prevent re-entrant saves
        lastSavedTitle = title
        lastSavedTranscript = transcript
        isDirty = false

        Task {
            do {
                try await repository.updateTitleAndText(
                    id: id,
                    title: title.isEmpty ? nil : title,
                    text: transcript
                )

                // Append-only content history
                if transcriptChanged {
                    try await repository.appendContentSnapshot(
                        recordingId: id,
                        title: title.isEmpty ? nil : title,
                        text: transcript,
                        source: source
                    )
                }

                log.info("Saved \(id.uuidString.prefix(8)) [\(source.rawValue), \(transcript.count) chars]")

                // Surface a brief "Saved" confirmation near the title.
                // Only flash when this save was for the currently-shown
                // recording (background flushes for an old id shouldn't
                // light up the new memo's header).
                await MainActor.run {
                    if id == recording.id {
                        showSavedBadge = true
                    }
                }
                try? await Task.sleep(for: .milliseconds(1500))
                await MainActor.run {
                    if id == recording.id {
                        showSavedBadge = false
                    }
                }
            } catch {
                log.error("Save failed for \(id.uuidString.prefix(8)): \(error.localizedDescription)")
                await MainActor.run {
                    ToastService.shared.showError("Couldn't save: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Schedule a debounced save (for typing). Resets on each call.
    private func scheduleSave() {
        autoSaveTimer?.invalidate()
        let recordingID = recording.id
        autoSaveTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { _ in
            Task { @MainActor in
                autoSaveTimer = nil
                saveNow(forRecordingId: recordingID)
            }
        }
    }

    /// Reset all editing state for a new recording (no flush — caller handles that).
    private func resetStateWithoutFlush() {
        autoSaveTimer?.invalidate()
        autoSaveTimer = nil
        isEditing = false
        isDirty = false
        let title = recording.title ?? ""
        let transcript = recording.text ?? ""
        editedTitle = title
        editedTranscript = transcript
        lastSavedTitle = title
        lastSavedTranscript = transcript
        editedNotes = recording.notes ?? ""
        localAttachments = recording.attachments
        notesInitialized = false
        creationSource = nil

        isPlaying = false
        audioPlayer?.stop()
        audioPlayer = nil
        currentTime = 0
        fetchedAudioURL = nil
        // Probe for audio by recording ID
        if !recording.hasAudio && AudioStorage.exists(forRecordingID: recording.id) {
            fetchedAudioURL = AudioStorage.url(forRecordingID: recording.id)
        }

        scheduleNotesInitialization()
    }

    // MARK: - Playback

    private func togglePlayback() {
        if isPlaying {
            audioPlayer?.pause()
            stopPlaybackTimer()
            isPlaying = false
        } else if audioPlayer != nil {
            audioPlayer?.play()
            startPlaybackTimer()
            isPlaying = true
        } else {
            guard let audioURL = fetchedAudioURL ?? recording.audioURL else {
                log.warning("No audio file for recording \(recording.id)")
                return
            }

            // Load audio data off main thread to avoid blocking UI on large files
            let playbackVolume = settings.playbackVolume
            Task.detached(priority: .userInitiated) {
                do {
                    let data = try Data(contentsOf: audioURL)
                    await MainActor.run {
                        do {
                            let player = try AVAudioPlayer(data: data)
                            audioPlayer = player
                            player.volume = playbackVolume
                            player.prepareToPlay()
                            duration = player.duration
                            player.play()
                            startPlaybackTimer()
                            isPlaying = true
                        } catch {
                            log.error("Failed to create audio player: \(error.localizedDescription)")
                        }
                    }
                } catch {
                    await MainActor.run {
                        log.error("Failed to play audio: \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    private func startPlaybackTimer() {
        playbackTimer?.invalidate()
        playbackTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            Task { @MainActor in
                guard let player = audioPlayer else { return }
                currentTime = player.currentTime
                if !player.isPlaying && currentTime >= duration - 0.1 {
                    stopPlaybackTimer()
                    isPlaying = false
                    currentTime = 0
                }
            }
        }
    }

    private func stopPlaybackTimer() {
        playbackTimer?.invalidate()
        playbackTimer = nil
    }

    private func seekTo(_ progress: Double) {
        if let player = audioPlayer {
            let time = progress * player.duration
            player.currentTime = time
            currentTime = time
            return
        }
        // No player yet (user clicked a paragraph timestamp before
        // pressing play). Lazy-init the player off-main, then seek
        // and start playback — mirrors how togglePlayback bootstraps
        // the AVAudioPlayer.
        guard let audioURL = fetchedAudioURL ?? recording.audioURL else { return }
        let playbackVolume = settings.playbackVolume
        Task.detached(priority: .userInitiated) {
            do {
                let data = try Data(contentsOf: audioURL)
                await MainActor.run {
                    do {
                        let player = try AVAudioPlayer(data: data)
                        audioPlayer = player
                        player.volume = playbackVolume
                        player.prepareToPlay()
                        duration = player.duration
                        let time = progress * player.duration
                        player.currentTime = time
                        currentTime = time
                        player.play()
                        startPlaybackTimer()
                        isPlaying = true
                    } catch {
                        log.error("Failed to init player on seek: \(error.localizedDescription)")
                    }
                }
            } catch {
                await MainActor.run {
                    log.error("Failed to load audio for seek: \(error.localizedDescription)")
                }
            }
        }
    }

    private func revealAudioInFinder() {
        if let audioURL = fetchedAudioURL ?? recording.audioURL {
            NSWorkspace.shared.activateFileViewerSelecting([audioURL])
        }
    }

    // MARK: - Cloud TTS Generation

    private func generateCloudTTS() {
        guard !isGeneratingTTS, let text = recording.text, !text.isEmpty else { return }

        isGeneratingTTS = true
        Task {
            defer { isGeneratingTTS = false }
            do {
                let settings = SettingsManager.shared
                // Try OpenAI TTS first (most common), then ElevenLabs
                let audioFileURL: URL
                if let openaiKey = settings.openaiApiKey, !openaiKey.isEmpty {
                    // selectedTTSVoiceId is prefixed (e.g. "openai:echo") — resolve to raw API voice name
                    let rawVoice: String
                    if let catalogVoice = OpenAITTSVoiceCatalog.voice(byId: settings.selectedTTSVoiceId) {
                        rawVoice = catalogVoice.voiceId
                    } else if settings.selectedTTSVoiceId.hasPrefix("openai:") {
                        rawVoice = String(settings.selectedTTSVoiceId.dropFirst("openai:".count))
                    } else {
                        rawVoice = "alloy"
                    }
                    audioFileURL = try await TTSService.synthesizeOpenAI(text: text, voice: rawVoice, apiKey: openaiKey)
                } else if let elevenKey = settings.fetchElevenLabsKey(), !elevenKey.isEmpty {
                    // Resolve ElevenLabs voice ID from catalog
                    let elVoiceId: String
                    if let catalogVoice = TTSVoiceCatalog.voice(byId: settings.selectedTTSVoiceId) {
                        elVoiceId = catalogVoice.voiceId
                    } else {
                        elVoiceId = "21m00Tcm4TlvDq8ikWAM" // Rachel default
                    }
                    audioFileURL = try await TTSService.synthesizeElevenLabs(text: text, voiceId: elVoiceId, apiKey: elevenKey)
                } else {
                    log.warning("No cloud TTS API key configured — using on-device voice")
                    return
                }

                // Copy generated audio to AudioStorage keyed by recording ID
                let audioData = try Data(contentsOf: audioFileURL)
                AudioStorage.save(audioData, forRecordingID: recording.id)
                let savedURL = AudioStorage.url(forRecordingID: recording.id)
                fetchedAudioURL = savedURL

                // Auto-play
                togglePlayback()

                log.info("Generated TTS audio for \(recording.id.uuidString.prefix(8))")
            } catch {
                log.error("Cloud TTS failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Notes

    private func debouncedSaveNotes() {
        guard notesInitialized else { return }
        notesSaveTimer?.invalidate()
        withAnimation { showNotesSaved = false }

        notesSaveTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { _ in
            Task { @MainActor in
                saveNotes()
            }
        }
    }

    private func saveNotes() {
        Task {
            do {
                try await repository.updateNotes(id: recording.id, notes: editedNotes)

                await MainActor.run {
                    withAnimation { showNotesSaved = true }
                }
                try? await Task.sleep(for: .seconds(2))
                await MainActor.run {
                    withAnimation { showNotesSaved = false }
                }
            } catch {
                log.error("Failed to save notes: \(error.localizedDescription)")
                await MainActor.run {
                    ToastService.shared.showError("Couldn't save notes: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Compose

    private func openInCompose() {
        let text = recording.text ?? ""
        guard !text.isEmpty else { return }
        NavigationState.shared.navigateToCompose(withText: text, sourceRecordingId: recording.id)
    }

    // MARK: - Edit Mode

    private func toggleEditMode() {
        if isEditing {
            saveNow(forRecordingId: recording.id)
            isEditing = false
            titleFieldFocused = false
        } else {
            editedTitle = recording.title ?? ""
            editedTranscript = recording.text ?? ""
            lastSavedTitle = editedTitle
            lastSavedTranscript = editedTranscript
            isEditing = true
            isDirty = false
        }
    }

    private func saveChanges() {
        saveNow(forRecordingId: recording.id)
        titleFieldFocused = false
    }

    private func cancelEditing() {
        autoSaveTimer?.invalidate()
        autoSaveTimer = nil
        editedTitle = lastSavedTitle
        editedTranscript = lastSavedTranscript
        isDirty = false
        titleFieldFocused = false
        isEditing = false
    }

    // MARK: - Retranscription

    private func retranscribe(modelId: String) {
        log.info("Retranscription selected: id=\(recording.id.uuidString), model=\(modelId)")
        isRetranscribing = true

        Task {
            do {
                let newTranscript = try await RecordingRetranscriptionService.shared.retranscribe(
                    recording,
                    modelId: modelId
                )

                await MainActor.run {
                    editedTranscript = newTranscript
                    lastSavedTranscript = newTranscript
                    isDirty = false
                    isRetranscribing = false
                }

                await fetchTranscriptVersions()
            } catch {
                log.error("Retranscription failed: \(error.localizedDescription)")
                await RecordingRetranscriptionService.shared.persistFailureState(
                    for: recording,
                    errorMessage: error.localizedDescription
                )
                await MainActor.run { isRetranscribing = false }
            }
        }
    }

    // MARK: - Quick Actions

    private func copyTranscript() {
        guard let text = recording.text else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Transcript Versions

    private func fetchTranscriptVersions() async {
        do {
            let versions = try await repository.fetchTranscriptVersions(for: recording.id)
            transcriptVersions = versions
            log.info("Loaded transcript versions: id=\(recording.id.uuidString), count=\(versions.count)")
        } catch {
            log.error("Failed to fetch transcript versions: \(error.localizedDescription)")
        }
    }

    // MARK: - Workflows

    private func fetchPinnedWorkflows() async {
        do {
            let pinnedIDs = try workflowPrefsRepository.fetchPinnedIDs()
            let workflows = pinnedIDs
                .compactMap { workflowService.workflow(byID: $0) }
                .filter { workflow in
                    workflow.isEnabled
                        && workflow.definition.inputs.accepts(recording.type)
                        && workflow.definition.inputs.surfaces.contains(.memoDetail)
                }
            pinnedWorkflows = workflows
        } catch {
            log.error("Failed to fetch pinned workflows: \(error.localizedDescription)")
        }
    }

    private func fetchCreationSource(for objectId: UUID) async {
        do {
            let source = try await repository.fetchCreationSource(for: objectId)
            guard recording.id == objectId else { return }
            creationSource = source
        } catch {
            log.error("Failed to fetch source memo: \(error.localizedDescription)")
        }
    }

    private func fetchWorkflowRuns() async {
        do {
            let db = try DatabaseManager.shared.database()
            let runs = try await db.read { db in
                try WorkflowRunModel
                    .filter(Column("memoId") == recording.id)
                    .order(Column("runDate").desc)
                    .limit(10)
                    .fetchAll(db)
            }
            cachedWorkflowRuns = runs
        } catch {
            log.error("Failed to fetch workflow runs: \(error.localizedDescription)")
        }
    }

    private func executeWorkflow(_ workflow: Workflow) {
        processingWorkflowIDs.insert(workflow.id)

        Task {
            do {
                _ = try await WorkflowExecutor.shared.executeWorkflow(
                    workflow.definition,
                    for: recording
                )
                await fetchWorkflowRuns()
            } catch {
                log.error("Workflow failed: \(workflow.name) - \(error.localizedDescription)")
            }

            await MainActor.run {
                _ = processingWorkflowIDs.remove(workflow.id)
            }
        }
    }

    private func scheduleNotesInitialization() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            notesInitialized = true
        }
    }

    // MARK: - Delete

    private func deleteRecording() {
        Task {
            if recording.type == .memo || recording.type == .note {
                try? await repository.softDeleteRecording(id: recording.id)
            } else {
                try? await repository.hardDeleteRecording(id: recording.id)
            }
            onDelete?()
        }
    }

    // MARK: - Attachments

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Choose files to attach"
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls {
                addAttachmentFromURL(url)
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        guard !TalkieInternalDrag.isInternal(providers) else { return }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier("public.file-url") {
                provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { data, _ in
                    guard let data = data as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in
                        addAttachmentFromURL(url)
                    }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                provider.loadObject(ofClass: NSImage.self) { object, _ in
                    guard let image = object as? NSImage,
                          let tiff = image.tiffRepresentation,
                          let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:]) else { return }
                    Task { @MainActor in
                        let name = "dropped_image_\(Int(Date().timeIntervalSince1970)).png"
                        guard let result = AttachmentStorage.save(data: png, originalName: name, recordingId: recording.id) else { return }
                        let attachment = RecordingAttachment(
                            filename: result.filename,
                            originalName: name,
                            kind: .image,
                            fileSizeBytes: result.size,
                            width: Int(image.size.width),
                            height: Int(image.size.height)
                        )
                        localAttachments.append(attachment)
                        saveAttachments()
                    }
                }
            }
        }
    }

    private func addAttachmentFromURL(_ url: URL) {
        guard let result = AttachmentStorage.save(from: url, recordingId: recording.id) else { return }
        let ext = url.pathExtension
        let kind = AttachmentKind.from(extension: ext)

        var width: Int?
        var height: Int?
        if kind == .image, let image = NSImage(contentsOf: url) {
            width = Int(image.size.width)
            height = Int(image.size.height)
        }

        let attachment = RecordingAttachment(
            filename: result.filename,
            originalName: url.lastPathComponent,
            kind: kind,
            fileSizeBytes: result.size,
            width: width,
            height: height
        )
        localAttachments.append(attachment)
        saveAttachments()
    }

    private func removeAttachment(_ attachment: RecordingAttachment) {
        AttachmentStorage.delete(filename: attachment.filename)
        localAttachments.removeAll { $0.filename == attachment.filename }
        saveAttachments()
    }

    private func saveAttachments() {
        Task {
            do {
                // Fetch fresh assets from DB to avoid overwriting other asset fields
                let fresh = try await repository.fetchRecording(id: recording.id)
                var assets = fresh?.assets ?? TalkieObjectAssets()
                assets.attachments = localAttachments
                try await repository.updateAssets(id: recording.id, assetsJSON: assets.toJSON())
            } catch {
                log.error("Failed to save attachments: \(error)")
                await MainActor.run {
                    ToastService.shared.showError("Couldn't save attachment: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Formatting

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

// Carries the scroll content width up so `TalkieView.scrollContent`
// can decide whether to render the marginalia rail without using a
// greedy GeometryReader (which would suppress vertical scrolling).
private struct ScrollContentWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
