//
//  DraftsScreen.swift
//  Talkie macOS
//
//  Compose — a plain page you type on, with one box floating over it:
//
//    top bar  — 30 pt. Source link and word count on the left; the
//               document's verbs on the right (history · new · clear ·
//               focus · focus options · Copy · Save).
//    page     — the writing column itself. The web editor centers a
//               ~70-character measure and sets the first line as the
//               title. Review marks and dictation in flight show in the
//               page.
//    cluster  — handle · wand · mic · ⌘K · …, floating over the page
//               (bottom centre by default; six spots, or following the
//               caret). One mic, and the selection decides: nothing
//               selected writes at the caret (ember), a selection is
//               changed by what you say (violet). The wand (⌥⇧⌘D) is a
//               spoken edit whatever is selected; ⌘K opens the command
//               menu, where a typed edit goes. One quiet line by the
//               cluster reports the last edit and offers Undo.
//

import SwiftUI
import TalkieKit

private let log = Log(.ui)

extension Notification.Name {
    /// View ▸ Focus Mode (⌥⌘F). The key window's shell handles it.
    static let toggleComposeFocusMode = Notification.Name("toggleComposeFocusMode")
    /// View ▸ Dictate (⇧⌘D): the mic. With nothing selected it writes at
    /// the caret; with a selection it changes the selection.
    static let composeDictate = Notification.Name("composeDictate")
    /// View ▸ Quick Edit (⌥⇧⌘D): start or stop a spoken edit, whatever
    /// is selected.
    static let composeSpeakEdit = Notification.Name("composeSpeakEdit")
    /// Ask Compose for a typed edit from outside the screen, e.g. a command
    /// menu query that matched nothing. userInfo["text"] is the request; it
    /// acts on the selection, or else the whole draft.
    static let composeRequestEdit = Notification.Name("composeRequestEdit")
    /// Copy the draft's Markdown source to the clipboard.
    static let composeCopyMarkdown = Notification.Name("composeCopyMarkdown")
}

/// The one literal color on this screen — the recording/error red has no
/// Scope token. Everything else comes from the design system.
private let recordingRed = Color(red: 0.72, green: 0.32, blue: 0.18)

// MARK: - DraftsScreen

struct DraftsScreen: View {
    @Environment(\.navigationState) private var navigationState
    @State private var showHistory = false
    @Environment(SettingsManager.self) private var settings
    @State private var editorState = VoiceEditorState()
    @State private var markdownEditorBridge = TalkieMarkdownWebEditorBridge()

    // Dictation state (DictationInput → TalkieEngine)
    @State private var dictationPillState: DictationPillState = .idle
    @State private var dictationDuration: TimeInterval = 0
    @State private var dictationTimerRef: Task<Void, Never>?
    /// When the live capture (dictation or spoken edit) began.
    @State private var captureStartedAt: Date?
    /// A space goes in front of the dictated words when the caret sits
    /// right after text.
    @State private var dictationPrefix = ""

    // Voice prompt (LLM instruction capture)
    @State private var isRecordingInstruction: Bool = false
    @State private var isTranscribingInstruction: Bool = false
    @State private var pendingInstruction: String?

    // Typed instruction (from the command menu)
    @State private var instructionDraft: String = ""

    // Source memo/dictation (when navigated from a recording)
    @State private var sourceRecordingId: UUID?

    // Review: inline marks on the page by default; side by side on request.
    @State private var showsSideBySide = false
    @State private var reviewMarkupTask: Task<Void, Never>?

    // Focus mode: the top bar comes back while the pointer is near the
    // top; the box, near the bottom.
    @State private var isTopBarRevealed = false
    @Environment(\.controlActiveState) private var controlActiveState

    /// The revision accepted most recently from this page, for the status
    /// line's Undo. It drops away once the text moves on.
    @State private var justAcceptedID: UUID?

    // Where the cluster rests: per window (scene storage), falling back to
    // the place last chosen in any window. A ComposeDockSpot raw value, or
    // "caret" to follow the caret. The old four-spot box stored its spot
    // under "composeDockSpot"; that key is dropped, so it starts at bottom
    // centre.
    @SceneStorage("composeClusterPlace") private var scenePlace: String = ""
    @AppStorage("composeClusterPlace") private var lastPlace: String = ComposeDockSpot.default.rawValue
    @State private var clusterDrag: CGSize = .zero
    @State private var isDraggingCluster = false
    @State private var restingClusterFrame: CGRect = .zero
    @State private var clusterHovered = false
    @State private var showsPlacementMenu = false
    /// Debug captures: show the handle and "…" without a pointer.
    @State private var forcesClusterHover = false
    @State private var isOptionHeld = false
    @State private var optionMonitor: Any?
    @State private var isTypingQuiet = false
    @State private var typingQuietTask: Task<Void, Never>?
    @State private var revisingStartedAt: Date?
    // Focus mode hides chrome. These two go further, and are off unless
    // chosen in the toolbar's options.
    @AppStorage("composeFocusDim") private var focusDimsOtherParagraphs = false
    @AppStorage("composeFocusTypewriter") private var focusTypewriterScrolling = false
    @State private var showsFocusOptions = false
    @State private var pageSize: CGSize = .zero

    private var isFocusMode: Bool {
        navigationState.isComposeFocusMode
    }

    private var dictationOwnsCapture: Bool {
        dictationPillState == .recording || dictationPillState == .transcribing
    }

    private var instructionOwnsCapture: Bool {
        isRecordingInstruction || isTranscribingInstruction
    }

    private var dictationPillDisabled: Bool {
        !dictationOwnsCapture && instructionOwnsCapture
    }

    private var voicePromptDisabled: Bool {
        if isRecordingInstruction { return false }
        if isTranscribingInstruction { return true }
        return editorState.isProcessing || editorState.text.isEmpty || dictationOwnsCapture
    }

    private var wordCount: Int {
        editorState.text.split(whereSeparator: { $0.isWhitespace }).count
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            if !isFocusMode {
                topBar
            }
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) { dockLayer }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if isFocusMode {
                focusTopEdge
            }
        }
        .background(Surface.pane)
        .onAppear {
            // The old four-spot box's stored spot: dropped, so the cluster
            // starts at bottom centre.
            UserDefaults.standard.removeObject(forKey: "composeDockSpot")
            markdownEditorBridge.onCommand = handleEditorCommand
            markdownEditorBridge.setFocusMode(isFocusMode)
            markdownEditorBridge.setDockAtTop(dockAtTop)
            // Caret reports drive "Follow cursor" and dropping the
            // cluster near the caret.
            markdownEditorBridge.setFollowCaret(true)
            startWatchingOption()
            syncFocusOptions()
            consumeNavigationParams()
            consumeComposeActions()
            focusMarkdownEditorSoon()
            if DictationInput.shared.pendingRecovery != nil {
                editorState.error = DictationInput.shared.recoveryNotice
            }
        }
        .onChange(of: focusDimsOtherParagraphs) { _, _ in syncFocusOptions() }
        .onChange(of: focusTypewriterScrolling) { _, _ in syncFocusOptions() }
        .onChange(of: dockAtTop) { _, atTop in
            markdownEditorBridge.setDockAtTop(atTop)
        }
        .onChange(of: navigationState.params["composeActionsNonce"] as? String) { _, nonce in
            if nonce != nil { consumeComposeActions() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .composeDictate)) { _ in
            guard controlActiveState == .key else { return }
            micTapped(quickEdit: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .composeSpeakEdit)) { _ in
            guard controlActiveState == .key else { return }
            micTapped(quickEdit: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .composeRequestEdit)) { note in
            guard controlActiveState == .key,
                  let text = note.userInfo?["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            instructionDraft = text
            sendTypedInstruction()
        }
        .onReceive(NotificationCenter.default.publisher(for: .composeCopyMarkdown)) { _ in
            guard controlActiveState == .key else { return }
            copyToClipboard()
        }
        .onChange(of: DictationInput.shared.error) { _, message in
            if dictationOwnsCapture || isRecordingInstruction { editorState.error = message }
        }
        .onChange(of: LiveTranscriptMonitor.shared.transcript) { _, heard in
            if dictationOwnsCapture {
                markdownEditorBridge.setDictationPreview(dictationPrefix + heard)
            }
        }
        .onDisappear {
            if isFocusMode { navigationState.isComposeFocusMode = false }
            stopWatchingOption()
        }
        .onChange(of: editorState.isProcessing) { _, isOn in
            if !isOn {
                revisingStartedAt = nil
            } else if revisingStartedAt == nil {
                revisingStartedAt = Date()
            }
        }
        .onChange(of: navigationState.params["initialText"] as? String) { _, newValue in
            if newValue != nil {
                consumeNavigationParams()
            }
        }
        .onChange(of: isFocusMode) { _, isOn in
            isTopBarRevealed = false
            markdownEditorBridge.setFocusMode(isOn)
            focusMarkdownEditorSoon()
        }
        .onChange(of: editorState.isReviewing) { _, _ in
            scheduleReviewMarkup()
        }
        .onChange(of: editorState.text) { _, _ in
            if editorState.isReviewing { scheduleReviewMarkup() }
            noteTyping()
        }
    }

    // MARK: - Focus mode
    //
    // The shell hides the rail, page header and status bar (AppNavigation);
    // the page hides its own bars. That is all it does by default: the page
    // and the floating box stay as they are. Dimming the paragraphs away
    // from the caret, and keeping the caret line at mid-screen, are opt-in
    // (the toolbar's options). The top bar returns while the pointer rests
    // along the top edge.

    private func syncFocusOptions() {
        markdownEditorBridge.setFocusOptions(
            dimsOtherParagraphs: focusDimsOtherParagraphs,
            typewriterScrolling: focusTypewriterScrolling
        )
    }

    private var focusOptionsButton: some View {
        BarIconButton(symbol: "ellipsis", help: "Focus mode options", isActive: showsFocusOptions) {
            showsFocusOptions.toggle()
        }
        .popover(isPresented: $showsFocusOptions, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("In focus mode")
                    .font(TypeScale.chrome)
                    .foregroundStyle(Ink.faint)
                Toggle(isOn: $focusDimsOtherParagraphs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dim other paragraphs")
                            .font(TypeScale.title)
                            .foregroundStyle(Ink.primary)
                        Text("Only the paragraph you're in keeps full ink.")
                            .font(TypeScale.chrome)
                            .foregroundStyle(Ink.muted)
                    }
                }
                Toggle(isOn: $focusTypewriterScrolling) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Typewriter scrolling")
                            .font(TypeScale.title)
                            .foregroundStyle(Ink.primary)
                        Text("The line you're on stays at mid-screen.")
                            .font(TypeScale.chrome)
                            .foregroundStyle(Ink.muted)
                    }
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(14)
            .frame(width: 280, alignment: .leading)
        }
    }

    @ViewBuilder
    private var focusTopEdge: some View {
        if isTopBarRevealed {
            topBar
                // Clear the window's traffic lights; the page header that
                // usually sits under them is hidden.
                .padding(.leading, 40)
                .background(Surface.pane)
                .overlay(alignment: .bottom) { SectionRule(.section) }
                .onHover { inside in
                    if !inside { withAnimation(.easeOut(duration: 0.15)) { isTopBarRevealed = false } }
                }
                .transition(.opacity)
        } else {
            Color.clear
                .frame(height: 24)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { withAnimation(.easeOut(duration: 0.15)) { isTopBarRevealed = true } }
                }
        }
    }

    private func toggleFocusMode() {
        withAnimation(.easeInOut(duration: 0.2)) {
            navigationState.isComposeFocusMode.toggle()
        }
    }

    /// Escape and ⌘↩ typed in the page come back here: the editor owns the
    /// keyboard, so SwiftUI shortcuts never see them.
    private func handleEditorCommand(_ name: String) {
        switch name {
        case "accept":
            if editorState.isReviewing { acceptReview() }
        case "escape":
            if editorState.isReviewing {
                editorState.rejectRevision()
            } else if dictationOwnsCapture || instructionOwnsCapture {
                cancelCapture()
            } else if editorState.isProcessing {
                editorState.cancelGeneration()
            } else if isFocusMode {
                toggleFocusMode()
            }
        default:
            break
        }
    }

    // MARK: - Top bar
    //
    // 30 pt, on the page's own paper, 40 pt page gutter. Left: where the
    // draft came from and how long it is. Right: what you can do with the
    // document as a whole. Nothing here is about the sentence you're on.

    private static let pageGutter: CGFloat = 40
    private static let barHeight: CGFloat = 30

    private var topBar: some View {
        let empty = editorState.text.isEmpty
        return HStack(spacing: 14) {
            if let sourceId = sourceRecordingId {
                Button {
                    navigationState.navigateToMemo(sourceId)
                } label: {
                    Label("Source", systemImage: "arrow.left")
                        .labelStyle(.titleAndIcon)
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.muted)
                }
                .buttonStyle(.plain)
                .help("Open source recording")
                .accessibilityLabel("Open source recording \(sourceId.uuidString.prefix(8))")
            }

            Text(headerChrome)
                .font(TypeScale.chrome)
                .monospacedDigit()
                .foregroundStyle(Ink.faint)
                .lineLimit(1)

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                if !editorState.revisions.isEmpty {
                    historyButton
                }

                BarIconButton(symbol: "square.and.pencil", help: "New draft", action: startNewNote)
                    .disabled(empty && editorState.currentNoteId == nil)

                BarIconButton(symbol: "eraser", help: "Clear text") { editorState.text = "" }
                    .disabled(empty || editorState.isReviewing)

                BarIconButton(
                    symbol: isFocusMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: isFocusMode ? "Leave focus mode (⌥⌘F)" : "Focus mode (⌥⌘F)",
                    isActive: isFocusMode,
                    action: toggleFocusMode
                )

                focusOptionsButton
            }

            SectionRule(.section, axis: .vertical)
                .frame(height: 14)

            HStack(spacing: 16) {
                BarTextButton(title: "Copy", help: "Copy to clipboard", action: copyToClipboard)
                    .disabled(empty)
                BarTextButton(title: "Save", help: "Save as memo", action: saveToMemo)
                    .disabled(empty)
            }
        }
        .padding(.horizontal, Self.pageGutter)
        .frame(height: Self.barHeight)
    }

    private var historyButton: some View {
        BarIconButton(
            symbol: "clock.arrow.circlepath",
            help: "Edit history (\(editorState.revisions.count) edits)",
            badge: "\(editorState.revisions.count)",
            isActive: showHistory
        ) {
            showHistory.toggle()
        }
        .popover(isPresented: $showHistory) {
            historyPopover
        }
    }

    private var historyPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text("Edit history")
                    .font(Theme.current.fontXSBold)
                    .foregroundStyle(Theme.current.foregroundMuted)
                Spacer()
                Text("\(editorState.revisions.count) edits")
                    .font(Theme.current.fontXS)
                    .foregroundStyle(Theme.current.foregroundMuted)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)

            Divider()

            // Timeline or Preview
            if let previewing = editorState.previewingRevision {
                revisionPreview(previewing)
            } else {
                // Timeline list
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(editorState.revisions.reversed()) { revision in
                            historyRow(revision)
                        }
                    }
                    .padding(Spacing.sm)
                }
                .frame(maxHeight: 200)
            }
        }
        .frame(width: 320)
        .background(Theme.current.background)
    }

    private func historyRow(_ revision: Revision) -> some View {
        Button(action: {
            editorState.previewRevision(revision)
        }) {
            HStack(spacing: Spacing.sm) {
                // Timeline dot
                Circle()
                    .fill(settings.resolvedAccentColor)
                    .frame(width: 6, height: 6)

                VStack(alignment: .leading, spacing: 2) {
                    Text(revision.shortInstruction)
                        .font(Theme.current.fontSM)
                        .foregroundStyle(Theme.current.foreground)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text("\(revision.changeCount) changes")
                            .font(Theme.current.fontXS)
                            .foregroundStyle(Theme.current.foregroundMuted)
                        Text("•")
                            .foregroundStyle(Theme.current.foregroundMuted)
                        Text(revision.timeAgo)
                            .font(Theme.current.fontXS)
                            .foregroundStyle(Theme.current.foregroundMuted)
                    }
                }

                Spacer()

                Image(systemName: "eye")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.current.foregroundMuted)
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xs + 2)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.sm)
                    .fill(Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func revisionPreview(_ revision: Revision) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            // Back button + title
            HStack {
                Button(action: { editorState.dismissPreview() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .medium))
                        Text("Back")
                            .font(Theme.current.fontXS)
                    }
                    .foregroundStyle(settings.resolvedAccentColor)
                }
                .buttonStyle(.plain)

                Spacer()

                Text(revision.timeAgo)
                    .font(Theme.current.fontXS)
                    .foregroundStyle(Theme.current.foregroundMuted)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.top, Spacing.sm)

            // Instruction
            Text(revision.instruction)
                .font(Theme.current.fontSM)
                .foregroundStyle(Theme.current.foreground)
                .padding(.horizontal, Spacing.md)

            // Text preview
            ScrollView {
                Text(revision.textAfter)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 120)
            .padding(Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.sm)
                    .fill(Theme.current.surface2)
            )
            .padding(.horizontal, Spacing.md)

            // Actions
            HStack(spacing: Spacing.sm) {
                Button(action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(revision.textAfter, forType: .string)
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                        Text("Copy")
                            .font(Theme.current.fontXSMedium)
                    }
                    .foregroundStyle(Theme.current.foregroundMuted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.sm)
                            .fill(Theme.current.surface2)
                    )
                }
                .buttonStyle(.plain)

                Spacer()

                Button(action: {
                    editorState.restoreFromRevision(revision)
                    showHistory = false
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10))
                        Text("Use This Version")
                            .font(Theme.current.fontXSMedium)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.sm)
                            .fill(settings.resolvedAccentColor)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.bottom, Spacing.sm)
        }
    }

    private var headerChrome: String {
        if editorState.text.isEmpty { return "" }
        if editorState.isReviewing { return "Reviewing" }
        return wordCount == 1 ? "1 word" : "\(wordCount) words"
    }

    // MARK: - Page
    //
    // No sheet, no border, no marginal rule: the editor fills the pane and
    // its own CSS centers the writing column (ComposeWebEditor/index.html),
    // so the scrollbar sits at the window edge and a click in the margin
    // still lands in the text. Editing and reviewing share the page.

    // The editor stays mounted through a review: the proposal is already
    // the document, marked in place. Side by side covers it on request.
    private var page: some View {
        TalkieMarkdownWebEditor(
            text: $editorState.text,
            selectedRange: $editorState.selectedRange,
            placeholder: "Type, paste, or dictate.",
            appearance: markdownEditorAppearance,
            bridge: markdownEditorBridge
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            markdownEditorBridge.focus()
        }
        .overlay {
            if showsSideBySide, editorState.isReviewing, let diff = editorState.currentDiff {
                reviewingContent(diff: diff)
                    .background(Surface.pane)
            }
        }
    }

    // MARK: - Reviewing diff

    private func reviewingContent(diff: TextDiff) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                diffPane(
                    title: "Original",
                    pin: "A",
                    content: diff.attributedOriginal(
                        baseColor: Ink.primary,
                        deleteColor: recordingRed
                    )
                )

                Rectangle()
                    .fill(Stroke.normal)
                    .frame(width: 1)

                diffPane(
                    title: "Proposed",
                    pin: "B",
                    content: diff.attributedProposed(
                        baseColor: Ink.primary,
                        insertColor: Color(red: 0.20, green: 0.48, blue: 0.28)
                    )
                )
            }
            .frame(maxHeight: .infinity)
        }
        .overlay(alignment: .top) { SectionRule(.section) }
    }

    private func diffPane(title: String, pin: String, content: AttributedString) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ChannelLabel(pin, color: Accent.solid, strokeColor: Stroke.normal)
                Text(title)
                    .font(TypeScale.channel)
                    .foregroundStyle(Ink.muted)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Surface.canvasAlt.opacity(0.5))
            .overlay(alignment: .bottom) {
                Rectangle().fill(Stroke.faint).frame(height: 1)
            }

            ScrollView {
                Text(content)
                    .font(.system(size: 13))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private static func firstLine(of instruction: String) -> String {
        instruction
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? instruction
    }

    /// Pushes the inline marks for the pending revision into the page, or
    /// clears them. Deferred a beat so the editor has the proposal first.
    private func scheduleReviewMarkup() {
        reviewMarkupTask?.cancel()
        reviewMarkupTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            if editorState.isReviewing, let diff = editorState.currentDiff {
                let markup = Self.inlineReviewMarkup(diff, in: editorState.text)
                markdownEditorBridge.setReviewMarkup(insertions: markup.insertions, deletions: markup.deletions)
            } else {
                showsSideBySide = false
                markdownEditorBridge.clearReviewMarkup()
            }
        }
    }

    /// Maps a word diff onto the proposal as it sits in the editor: ranges
    /// of inserted words (UTF-16, merged across spaces) and the removed
    /// words, anchored before the word that follows them.
    static func inlineReviewMarkup(
        _ diff: TextDiff,
        in text: String
    ) -> (insertions: [NSRange], deletions: [(at: Int, text: String)]) {
        let ns = text as NSString
        var cursor = 0
        var insertions: [NSRange] = []
        var deletions: [(at: Int, text: String)] = []
        var removed: [String] = []

        func locate(_ token: String) -> NSRange? {
            let needle = DiffEngine.isNewline(token) ? "\n" : token
            guard cursor <= ns.length else { return nil }
            let found = ns.range(of: needle, range: NSRange(location: cursor, length: ns.length - cursor))
            return found.location == NSNotFound ? nil : found
        }

        func onlySpaces(_ range: NSRange) -> Bool {
            guard range.length > 0 else { return true }
            return ns.substring(with: range).allSatisfy { $0 == " " || $0 == "\t" }
        }

        for op in diff.operations {
            switch op {
            case .delete(let word):
                if !DiffEngine.isNewline(word) { removed.append(word) }
            case .equal(let word), .insert(let word):
                guard let found = locate(word) else { continue }
                if !removed.isEmpty {
                    deletions.append((at: found.location, text: removed.joined(separator: " ")))
                    removed.removeAll()
                }
                if case .insert = op, !DiffEngine.isNewline(word) {
                    if let last = insertions.last,
                       onlySpaces(NSRange(location: NSMaxRange(last), length: found.location - NSMaxRange(last))) {
                        insertions[insertions.count - 1] = NSRange(
                            location: last.location,
                            length: NSMaxRange(found) - last.location
                        )
                    } else {
                        insertions.append(found)
                    }
                }
                cursor = NSMaxRange(found)
            }
        }
        if !removed.isEmpty {
            deletions.append((at: ns.length, text: removed.joined(separator: " ")))
        }
        return (insertions, deletions)
    }

    // MARK: - Cluster
    //
    // A small cluster floats over the page: handle · wand · mic · ⌘K · …,
    // symmetric around the mic. At rest only the wand, the mic and ⌘K
    // show; the handle and "…" keep their slots (so the mic never moves)
    // and come up on hover, while dragging, or while their menu is open.
    //
    // The mic speaks in one of two voices, and the selection decides:
    //
    //   Write  (ember)  — nothing selected. Speaking writes at the caret.
    //   Change (violet) — text selected, or ⌥ held. Speaking asks for an
    //                     edit, shown in a bubble beside the cluster with
    //                     its scope, and the result lands in the page for
    //                     review.
    //
    // The wand (⌥⇧⌘D) is a spoken edit whatever is selected; ⌘K opens the
    // command menu. While a capture, a change or a review is live, the mic
    // slot carries it (stop and level, "Changing", Accept) and the right
    // glyph is the way out; the wand's slot stays empty.
    //
    // It rests at one of six spots, 4 pt in from the edge: bottom centre
    // (default), top centre, the bottom corners, or the middle of the left
    // or right edge, where it stands upright. Or it follows the caret,
    // hanging under the line being written. Drag the handle to move it;
    // double-click it to switch between following and bottom centre.

    // Geometry: a 40 pt capsule with a 5 pt rim around 30 pt hit targets.
    // The mic is an ember disc with its label and shortcut beside it;
    // recording, the disc turns to stop and the meter and clock follow.
    // A hairline rule sets the way-out glyph apart.
    private static let dockInset: CGFloat = 4
    private static let edgeLength: CGFloat = 24
    private static let glyphSize: CGFloat = 32
    private static let pairPadding: CGFloat = 6
    private static let pairGap: CGFloat = 2
    /// Thickness of the capsule: lying flat its height, upright its width.
    static let clusterThickness: CGFloat = 44
    static let uprightThickness: CGFloat = 48
    /// The cluster lying flat and standing up, for snapping a drag. Flat
    /// is its widest state (recording: disc, 104 pt meter, clock, rule, ×).
    private static let flatSize = CGSize(width: 330, height: clusterThickness)
    private static let uprightSize = CGSize(width: uprightThickness, height: 170)

    /// Capsule ends. The glyph washes nest inside them as circles.
    static var plateRadius: CGFloat { clusterThickness / 2 }
    static var segmentRadius: CGFloat { glyphSize / 2 }

    private enum ClusterPlace: Equatable {
        case caret
        case spot(ComposeDockSpot)

        init?(stored: String) {
            if stored == "caret" {
                self = .caret
            } else if let spot = ComposeDockSpot(rawValue: stored) {
                self = .spot(spot)
            } else {
                return nil
            }
        }

        var stored: String {
            switch self {
            case .caret: return "caret"
            case .spot(let spot): return spot.rawValue
            }
        }
    }

    private var clusterPlace: ClusterPlace {
        ClusterPlace(stored: scenePlace) ?? ClusterPlace(stored: lastPlace) ?? .spot(.default)
    }

    private func setClusterPlace(_ place: ClusterPlace) {
        scenePlace = place.stored
        lastPlace = place.stored
    }

    /// The spot the cluster rests at: its own, or bottom centre while it
    /// follows a caret that is scrolled away.
    private var restingSpot: ComposeDockSpot {
        if case .spot(let spot) = clusterPlace { return spot }
        return .bottomCenter
    }

    private var dockAtTop: Bool { clusterPlace == .spot(.topCenter) }

    private enum ClusterPhase: Equatable {
        case idle, dictating, instructing, revising, reviewing
    }

    private var clusterPhase: ClusterPhase {
        if dictationOwnsCapture { return .dictating }
        if instructionOwnsCapture { return .instructing }
        if editorState.isReviewing { return .reviewing }
        if editorState.isProcessing { return .revising }
        return .idle
    }

    private var isBusy: Bool { clusterPhase != .idle }

    private var voice: ComposeVoice {
        switch clusterPhase {
        case .dictating: return .write
        case .instructing, .revising, .reviewing: return .change
        case .idle: return hasSelection || isOptionHeld ? .change : .write
        }
    }

    private var isClusterRevealed: Bool {
        clusterHovered || isDraggingCluster || showsPlacementMenu || forcesClusterHover
    }

    // MARK: Layer

    /// Where the caret's line sits, when the cluster follows it and the
    /// line is on screen.
    private func caretAnchor(in size: CGSize) -> TalkieMarkdownCaret? {
        guard clusterPlace == .caret,
              let caret = markdownEditorBridge.caret,
              caret.isVisible,
              caret.bottom > 4,
              caret.top < size.height - 12 else { return nil }
        return caret
    }

    private var dockLayer: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Group {
                if let caret = caretAnchor(in: size) {
                    caretCluster(caret, in: size)
                } else {
                    dockedCluster(restingSpot)
                }
            }
            .frame(width: size.width, height: size.height)
            .onAppear { pageSize = size }
            .onChange(of: size) { _, next in pageSize = next }
        }
        .coordinateSpace(.named(Self.pageSpace))
    }

    private static let pageSpace = "composePage"

    private func dockedCluster(_ spot: ComposeDockSpot) -> some View {
        let upright = spot.isUpright
        let alignment: Alignment
        let stackAlignment: HorizontalAlignment
        switch spot {
        case .bottomCenter: alignment = .bottom; stackAlignment = .center
        case .topCenter: alignment = .top; stackAlignment = .center
        case .bottomLeading: alignment = .bottomLeading; stackAlignment = .leading
        case .bottomTrailing: alignment = .bottomTrailing; stackAlignment = .trailing
        case .leftCenter: alignment = .leading; stackAlignment = .leading
        case .rightCenter: alignment = .trailing; stackAlignment = .trailing
        }
        return Group {
            if upright {
                // Beside an upright cluster, the bubble and note open inward.
                HStack(alignment: .center, spacing: 6) {
                    if spot == .rightCenter { clusterTail(alignment: .trailing) }
                    clusterBody(upright: true)
                    if spot == .leftCenter { clusterTail(alignment: .leading) }
                }
            } else {
                VStack(alignment: stackAlignment, spacing: 6) {
                    if spot.isBottom { clusterTail(alignment: stackAlignment, reversed: true) }
                    clusterBody(upright: false)
                    if !spot.isBottom { clusterTail(alignment: stackAlignment) }
                }
            }
        }
        .offset(clusterDrag)
        .padding(Self.dockInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .animation(.easeOut(duration: 0.14), value: clusterPhase)
    }

    /// Following the caret: under its line, 8 pt right of it, kept 12 pt
    /// from the sides. Near the bottom it flips above the line. It fades
    /// while you type and comes back when you stop.
    private func caretCluster(_ caret: TalkieMarkdownCaret, in size: CGSize) -> some View {
        let tail: CGFloat = clusterPhase == .instructing || clusterPhase == .revising || clusterPhase == .reviewing ? Self.clusterThickness + 6 : 0
        let height = Self.flatSize.height + tail
        let flip = caret.bottom + 6 + height > size.height - 12 && caret.top - 6 - height > 0
        let left = max(12, min(caret.x + 8, size.width - Self.flatSize.width - 12))
        let hidden = isTypingQuiet && !isBusy && !isClusterRevealed
        return VStack(alignment: .leading, spacing: 6) {
            if flip { clusterTail(alignment: .leading, reversed: true) }
            clusterBody(upright: false)
            if !flip { clusterTail(alignment: .leading) }
        }
        .offset(clusterDrag)
        .offset(x: left, y: flip ? caret.top - 6 - size.height : caret.bottom + 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: flip ? .bottomLeading : .topLeading)
        .opacity(hidden ? 0 : 1)
        .allowsHitTesting(!hidden)
        .animation(.easeOut(duration: 0.11), value: caret)
        .animation(.easeOut(duration: 0.16), value: hidden)
    }

    /// The bubble (the edit asked for) and the note (the last edit or an
    /// error). `reversed` stacks them upward, for a cluster near the bottom.
    @ViewBuilder
    private func clusterTail(alignment: HorizontalAlignment, reversed: Bool = false) -> some View {
        let bubble = editBubble
        let note = dockStatus
        if bubble != nil || note != nil {
            VStack(alignment: alignment, spacing: 6) {
                if reversed, let note { statusLine(note) }
                if let bubble { bubble }
                if !reversed, let note { statusLine(note) }
            }
            .transition(.opacity)
        }
    }

    // MARK: Body

    private func clusterBody(upright: Bool) -> some View {
        let radius = Self.plateRadius
        let revealed = isClusterRevealed
        return ClusterStack(upright: upright) {
            clusterEdge(upright: upright) { grip(upright: upright) }
            ClusterStack(upright: upright, spacing: Self.pairGap) {
                sideGlyph(leftGlyph)
                micButton(upright: upright)
                ClusterRule(upright: upright)
                sideGlyph(rightGlyph)
            }
            .padding(Self.pairPadding)
            .background {
                if !revealed { clusterPlate(radius: radius) }
            }
            clusterEdge(upright: upright) { moreButton(upright: upright) }
        }
        .background {
            if revealed { clusterPlate(radius: radius) }
        }
        .frame(width: upright ? Self.uprightThickness : nil, height: upright ? nil : Self.clusterThickness)
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.14)) { clusterHovered = inside }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.pageSpace)) } action: { frame in
            if !isDraggingCluster { restingClusterFrame = frame }
        }
        .animation(.easeOut(duration: 0.14), value: revealed)
        .animation(.easeOut(duration: 0.14), value: voice)
    }

    /// Frosted paper: the pane at 94 % over a blur, a half-point hairline,
    /// a lit top edge, and a soft lift. Holding ⌥ tints the hairline violet.
    private func clusterPlate(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return shape
            .fill(Surface.pane.opacity(0.94))
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(isOptionHeld && !isBusy ? voice.dim : Ink.primary.opacity(0.16), lineWidth: 0.5))
            .overlay(
                shape.inset(by: 0.5)
                    .trim(from: 0, to: 1)
                    .stroke(Color.white.opacity(0.9), lineWidth: 0.5)
                    .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .center))
            )
            .shadow(color: Ink.primary.opacity(0.05), radius: 1, y: 1)
            .shadow(color: Ink.primary.opacity(isDraggingCluster ? 0.3 : 0.2), radius: isDraggingCluster ? 18 : 12, y: isDraggingCluster ? 14 : 9)
    }

    /// One of the two end slots (handle, "…"): always there, shown only
    /// while the cluster is revealed.
    private func clusterEdge<Content: View>(upright: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(
                width: upright ? Self.glyphSize : Self.edgeLength,
                height: upright ? Self.edgeLength : Self.glyphSize
            )
            .opacity(isClusterRevealed ? 1 : 0)
    }

    private func grip(upright: Bool) -> some View {
        ClusterGrip(across: upright)
            .gesture(clusterDragGesture(upright: upright))
            .onTapGesture(count: 2) {
                withAnimation(.spring(duration: 0.24, bounce: 0.12)) {
                    setClusterPlace(clusterPlace == .caret ? .spot(.bottomCenter) : .caret)
                    clusterDrag = .zero
                }
            }
            .pointerStyle(.grabIdle)
            .help(clusterPlace == .caret
                ? "Drag to dock it. Double-click to dock at bottom centre."
                : "Drag to move. Double-click to follow the cursor.")
            .accessibilityLabel("Move the controls")
    }

    private func moreButton(upright: Bool) -> some View {
        Button {
            showsPlacementMenu.toggle()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .rotationEffect(upright ? .degrees(90) : .zero)
                .foregroundStyle(Ink.muted)
                .frame(
                    width: upright ? Self.glyphSize : Self.edgeLength,
                    height: upright ? Self.edgeLength : Self.glyphSize
                )
                .background(
                    RoundedRectangle(cornerRadius: Self.segmentRadius, style: .continuous)
                        .fill(showsPlacementMenu ? Ink.wash : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Options")
        .accessibilityLabel("Options")
        .popover(isPresented: $showsPlacementMenu, arrowEdge: placementMenuEdge) {
            placementMenu
        }
    }

    private var placementMenuEdge: Edge {
        switch clusterPlace {
        case .caret, .spot(.topCenter): return .bottom
        case .spot(.leftCenter): return .trailing
        case .spot(.rightCenter): return .leading
        case .spot: return .top
        }
    }

    /// "…": where the cluster lives, and focus mode.
    private var placementMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            ClusterMenuRow(title: "Follow cursor", symbol: "character.cursor.ibeam", isOn: clusterPlace == .caret) {
                place(.caret)
            }
            ClusterMenuRow(title: "Bottom centre", symbol: "dock.rectangle", isOn: clusterPlace == .spot(.bottomCenter)) {
                place(.spot(.bottomCenter))
            }
            ClusterMenuRow(title: "Left edge", symbol: "sidebar.left", isOn: clusterPlace == .spot(.leftCenter)) {
                place(.spot(.leftCenter))
            }
            ClusterMenuRow(title: "Right edge", symbol: "sidebar.right", isOn: clusterPlace == .spot(.rightCenter)) {
                place(.spot(.rightCenter))
            }
            Rectangle()
                .fill(Stroke.subtle)
                .frame(height: 1)
                .padding(.vertical, 4)
            ClusterMenuRow(
                title: isFocusMode ? "Leave focus mode" : "Focus mode",
                symbol: "arrow.up.left.and.arrow.down.right",
                isOn: false
            ) {
                showsPlacementMenu = false
                toggleFocusMode()
            }
        }
        .padding(4)
        .frame(width: 200)
    }

    private func place(_ next: ClusterPlace) {
        showsPlacementMenu = false
        withAnimation(.spring(duration: 0.24, bounce: 0.12)) {
            setClusterPlace(next)
            clusterDrag = .zero
        }
    }

    /// Drag by the handle. Let go within 120 pt of the caret to follow it;
    /// anywhere else, the cluster snaps to the nearest of the six spots.
    private func clusterDragGesture(upright: Bool) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.pageSpace))
            .onChanged { value in
                isDraggingCluster = true
                clusterDrag = value.translation
            }
            .onEnded { value in
                let frame = restingClusterFrame.offsetBy(dx: value.translation.width, dy: value.translation.height)
                let handle = upright
                    ? CGPoint(x: frame.midX, y: frame.minY + 9)
                    : CGPoint(x: frame.minX + 9, y: frame.midY)
                var landed: ClusterPlace
                if let caret = markdownEditorBridge.caret, caret.isVisible,
                   hypot(handle.x - caret.x, handle.y - caret.bottom) < 120 {
                    landed = .caret
                } else {
                    landed = .spot(ComposeDockSpot.nearest(
                        to: CGPoint(x: frame.midX, y: frame.midY),
                        page: pageSize,
                        box: Self.flatSize,
                        upright: Self.uprightSize,
                        margin: Self.dockInset
                    ))
                }
                withAnimation(.spring(duration: 0.24, bounce: 0.12)) {
                    setClusterPlace(landed)
                    clusterDrag = .zero
                    isDraggingCluster = false
                }
            }
    }

    // MARK: Glyphs and mic

    private struct GlyphSpec {
        let symbol: String
        let help: String
        var isEnabled = true
        var shortcut: KeyboardShortcut?
        let action: () -> Void
    }

    private var leftGlyph: GlyphSpec? {
        guard clusterPhase == .idle else { return nil }
        let scope = hasSelection ? "selection" : "document"
        return GlyphSpec(
            symbol: "wand.and.stars",
            help: "Ask for an edit: speak a change to the \(scope) (\(Self.quickEditShortcut))",
            isEnabled: !voicePromptDisabled
        ) { micTapped(quickEdit: true) }
    }

    private var rightGlyph: GlyphSpec? {
        switch clusterPhase {
        case .idle:
            return GlyphSpec(symbol: "command", help: "Commands (⌘K)") {
                NotificationCenter.default.post(name: .toggleCommandPalette, object: nil)
            }
        case .dictating:
            return GlyphSpec(symbol: "xmark", help: "Discard (Esc)", isEnabled: dictationPillState == .recording, action: cancelCapture)
        case .instructing:
            return GlyphSpec(symbol: "xmark", help: "Discard (Esc)", isEnabled: isRecordingInstruction, action: cancelCapture)
        case .revising:
            return GlyphSpec(symbol: "xmark", help: "Cancel (Esc)") { editorState.cancelGeneration() }
        case .reviewing:
            let changes = editorState.currentDiff?.changeCount ?? 0
            return GlyphSpec(
                symbol: "arrow.uturn.backward",
                help: "Undo (Esc) · \(changes == 1 ? "1 change" : "\(changes) changes")",
                shortcut: KeyboardShortcut(.escape, modifiers: [])
            ) { editorState.rejectRevision() }
        }
    }

    @ViewBuilder
    private func sideGlyph(_ spec: GlyphSpec?) -> some View {
        if let spec {
            ClusterGlyphButton(symbol: spec.symbol, help: spec.help, isEnabled: spec.isEnabled, action: spec.action)
                .keyboardShortcut(spec.shortcut)
        }
    }

    private static let micShortcut = "⇧⌘D"
    private static let quickEditShortcut = "⌥⇧⌘D"

    private var hasSelection: Bool { editorState.isTransformingSelection }

    /// The mic: the selection decides. `quickEdit` (the wand, ⌥⇧⌘D, or a
    /// modified click) is an edit whatever is selected.
    private func micTapped(quickEdit: Bool = false) {
        if dictationOwnsCapture {
            handleDictationPillTap()
            return
        }
        if instructionOwnsCapture {
            toggleVoicePrompt()
            return
        }
        let modified = !NSEvent.modifierFlags.intersection([.option, .shift]).isEmpty
        if quickEdit || modified || hasSelection {
            if !voicePromptDisabled { toggleVoicePrompt() }
        } else if !dictationPillDisabled {
            handleDictationPillTap()
        }
    }

    private func micButton(upright: Bool) -> some View {
        let phase = clusterPhase
        let help: String
        let action: (() -> Void)?
        switch phase {
        case .idle:
            help = voice == .write
                ? "Write: dictate at the caret (\(Self.micShortcut)) · ⌥-click to speak an edit"
                : "Change: speak an edit to the \(hasSelection ? "selection" : "document") (\(Self.micShortcut))"
            action = { micTapped() }
        case .dictating:
            help = "Stop writing (\(Self.micShortcut))"
            action = dictationPillState == .recording ? { handleDictationPillTap() } : nil
        case .instructing:
            help = "Stop and apply the change (\(Self.micShortcut))"
            action = isRecordingInstruction ? { toggleVoicePrompt() } : nil
        case .revising:
            help = "Changing"
            action = nil
        case .reviewing:
            help = "Accept (⌘↩)"
            action = acceptReview
        }
        return ClusterMicButton(
            voice: voice,
            upright: upright,
            help: help,
            action: action
        ) {
            micContent(upright: upright)
        }
        .keyboardShortcut(phase == .reviewing ? KeyboardShortcut(.return, modifiers: .command) : nil)
    }

    @ViewBuilder
    private func micContent(upright: Bool) -> some View {
        switch clusterPhase {
        case .idle:
            ClusterDisc(tone: voice == .write ? .write : .change) {
                Image(systemName: "mic.fill").font(.system(size: 13, weight: .semibold))
            }
            ClusterLabel(text: voice.label, upright: upright)
            if !upright { ClusterKey(text: voice == .write ? Self.micShortcut : Self.quickEditShortcut) }
        case .dictating, .instructing:
            let finishing = (clusterPhase == .dictating && dictationPillState != .recording)
                || (clusterPhase == .instructing && !isRecordingInstruction)
            let tone: ClusterTone = clusterPhase == .dictating ? .write : .change
            let level = finishing ? 0 : CGFloat(min(1, max(0, DictationInput.shared.audioLevel.isFinite ? DictationInput.shared.audioLevel : 0)))
            ClusterDisc(tone: tone, level: finishing ? nil : level) {
                if finishing {
                    AnyView(ClusterSpinner(color: .white))
                } else {
                    AnyView(Image(systemName: "stop.fill").font(.system(size: 11, weight: .semibold)))
                }
            }
            if upright {
                captureClock(since: captureStartedAt, upright: true, tone: tone)
            } else {
                ClusterWell(tone: tone) {
                    ComposeInputMeter(
                        audioLevel: DictationInput.shared.audioLevel,
                        isRecording: !finishing,
                        color: tone == .write ? Signal.solid : changeViolet
                    )
                    .frame(width: 96, height: 16)
                    captureClock(since: captureStartedAt, upright: false, tone: tone)
                }
            }
        case .revising:
            ClusterDisc(tone: .change) { ClusterSpinner(color: .white) }
            if upright {
                captureClock(since: revisingStartedAt, upright: true)
            } else {
                ClusterLabel(text: "Changing…", upright: false)
                    .frame(minWidth: 104, alignment: .leading)
            }
        case .reviewing:
            ClusterDisc(tone: .accept) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
            }
            ClusterLabel(text: "Accept", upright: upright)
            if !upright { ClusterKey(text: "⌘↩") }
        }
    }

    /// Elapsed capture time to the tenth: 0:08.7.
    private func captureClock(since start: Date?, upright: Bool, tone: ClusterTone? = nil) -> some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            let elapsed = start.map { context.date.timeIntervalSince($0) } ?? 0
            Text(Self.clock(elapsed))
                .font(TypeScale.mono(size: upright ? 10 : 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tone.map { ClusterDisc<EmptyView>.ink($0) } ?? Ink.faint)
                .frame(minWidth: upright ? nil : 46, alignment: .trailing)
                .fixedSize()
        }
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let tenths = max(0, Int(seconds * 10))
        let whole = tenths / 10
        return String(format: "%d:%02d.%d", whole / 60, whole % 60, tenths % 10)
    }

    // MARK: Bubble

    /// The edit asked for, in quotes, with what it touches. Shown while it
    /// is spoken, applied and reviewed.
    private var editBubble: AnyView? {
        let phase = clusterPhase
        guard phase == .instructing || phase == .revising || phase == .reviewing else { return nil }
        let text: String
        let ink: Color
        switch phase {
        case .instructing:
            let heard = LiveTranscriptMonitor.shared.transcript
            text = heard.isEmpty ? (isTranscribingInstruction ? "Finishing…" : "Listening…") : heard
            ink = heard.isEmpty ? Ink.faint : Ink.primary
        case .revising:
            text = Self.firstLine(of: editorState.currentInstruction ?? pendingInstruction ?? "Changing")
            ink = Ink.primary
        default:
            text = Self.firstLine(of: editorState.currentInstruction ?? "Proposed edit")
            ink = Ink.dim
        }
        return AnyView(
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    Text("“\(text)")
                        .lineLimit(1)
                        .truncationMode(phase == .instructing ? .head : .tail)
                    if phase == .instructing {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(voice.solid)
                            .frame(width: 2, height: 14)
                            .padding(.leading, 2)
                    }
                    Text("”")
                }
                .font(TypeScale.title)
                .foregroundStyle(ink)
                .frame(maxWidth: .infinity, alignment: .leading)

                if phase == .reviewing {
                    Button(showsSideBySide ? "Inline" : "Side by side") { showsSideBySide.toggle() }
                        .buttonStyle(.plain)
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.faint)
                        .help(showsSideBySide ? "Show changes in the page" : "Compare original and proposal side by side")
                        .fixedSize()
                }

                VoiceScopeChip(isSelection: hasSelection || editorState.isTransformingSelection)
            }
            .padding(.leading, 12)
            .padding(.trailing, 5)
            .frame(height: Self.clusterThickness)
            .frame(maxWidth: 420)
            .fixedSize(horizontal: true, vertical: false)
            .background(
                RoundedRectangle(cornerRadius: Self.plateRadius, style: .continuous).fill(Surface.pane)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Self.plateRadius, style: .continuous).strokeBorder(voice.dim, lineWidth: 1)
            )
            .cardLift(.raised)
        )
    }

    private func acceptReview() {
        editorState.acceptRevision()
        justAcceptedID = editorState.revisions.last?.id
    }

    // MARK: Status line
    //
    // At most one quiet line by the cluster: the last accepted edit with
    // its Undo, what went wrong, or who answered when the first choice
    // failed. No transcript of past requests.

    private enum DockStatus {
        case accepted(Revision)
        case failed(String)
        case notice(String)
        case previewUnavailable(String)

        var isPreviewUnavailable: Bool {
            if case .previewUnavailable = self { return true }
            return false
        }
    }

    private var dockStatus: DockStatus? {
        if dictationPillState == .recording, LiveTranscriptMonitor.shared.lastError != nil {
            return .previewUnavailable("Live preview unavailable. Audio is still recording; final transcription will follow.")
        }
        if clusterPhase == .reviewing, let note = editorState.fallbackNote {
            return .notice(note)
        }
        guard clusterPhase == .idle else { return nil }
        if let error = editorState.error {
            return .failed(error)
        }
        if let id = justAcceptedID,
           let last = editorState.revisions.last,
           last.id == id,
           last.textAfter == editorState.text {
            return .accepted(last)
        }
        if let note = editorState.fallbackNote {
            return .notice(note)
        }
        return nil
    }

    private func statusLine(_ status: DockStatus) -> some View {
        Group {
            switch status {
            case .accepted(let revision):
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Ink.faint)
                    Text(revision.shortInstruction)
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("·")
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.subtle)
                    BarTextButton(title: "Undo", help: "Put the text back as it was before this edit") {
                        if editorState.undoLastRevision() { justAcceptedID = nil }
                    }
                }
            case .failed(let message):
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(recordingRed)
                    Text(message)
                        .help(message)
                        .font(TypeScale.chrome)
                        .foregroundStyle(recordingRed)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("·")
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.subtle)
                    if let recovery = DictationInput.shared.pendingRecovery {
                        BarTextButton(title: "Retry", help: "Retry retained audio with the selected final model") {
                            dictationDuration = recovery.duration
                            stopDictationRecording(retrying: true)
                        }
                        BarTextButton(title: "Keep preview", help: "Insert Apple's provisional text, not a final model transcript") {
                            keepRecoveredPreview(recovery)
                        }
                        .disabled(recovery.preview.isEmpty)
                        BarTextButton(title: "Discard", help: "Delete retained audio and provisional preview") {
                            DictationInput.shared.discardRecovery()
                            markdownEditorBridge.setDictationPreview(nil)
                            editorState.error = nil
                        }
                    } else {
                        BarTextButton(title: "Dismiss", help: "Clear this message") { editorState.error = nil }
                    }
                }
            case .previewUnavailable(let message):
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Ink.faint)
                    Text(message)
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.muted)
                        .lineLimit(3)
                        .frame(maxWidth: 380, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(message + "\n" + (LiveTranscriptMonitor.shared.lastError ?? ""))
                }
                .padding(.vertical, 6)
            case .notice(let message):
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Ink.faint)
                    Text(message)
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("·")
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.subtle)
                    BarTextButton(title: "Dismiss", help: "Clear this message") { editorState.fallbackNote = nil }
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: status.isPreviewUnavailable ? nil : 24)
        .frame(maxWidth: 420)
        .fixedSize(horizontal: true, vertical: false)
        .background(RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous).fill(Surface.pane.opacity(0.92)))
    }

    private var trimmedInstruction: String {
        instructionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSendInstruction: Bool {
        !trimmedInstruction.isEmpty
            && !editorState.text.isEmpty
            && !editorState.isProcessing
            && !isRecordingInstruction
            && !isTranscribingInstruction
    }

    /// A typed edit (from the command menu) → the same `requestRevision`
    /// the voice path uses.
    private func sendTypedInstruction() {
        guard canSendInstruction else { return }
        let typed = trimmedInstruction
        instructionDraft = ""

        let instruction = Composer.message(text: typed, attachments: [])
        log.info("Compose typed instruction: \(typed.count) chars")

        Task {
            pendingInstruction = instruction
            await editorState.requestRevision(instruction: instruction)
            pendingInstruction = nil
        }
    }

    // MARK: Typing and ⌥

    /// Following the caret, the cluster steps out of the way while you
    /// type and comes back a moment after you stop.
    private func noteTyping() {
        guard clusterPlace == .caret, !isBusy else { return }
        isTypingQuiet = true
        typingQuietTask?.cancel()
        typingQuietTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            isTypingQuiet = false
        }
    }

    /// ⌥ held turns the mic to Change. Local to this window's events.
    private func startWatchingOption() {
        guard optionMonitor == nil else { return }
        optionMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            let held = event.modifierFlags.contains(.option)
            if held != isOptionHeld { isOptionHeld = held }
            return event
        }
    }

    private func stopWatchingOption() {
        if let optionMonitor { NSEvent.removeMonitor(optionMonitor) }
        optionMonitor = nil
        isOptionHeld = false
    }

    // MARK: - Editor appearance

    private var markdownEditorAppearance: TalkieMarkdownWebEditorAppearance {
        TalkieMarkdownWebEditorAppearance(
            // A reading size, not a UI size: 16 pt at the default content
            // scale, whole points at every scale.
            fontSize: (16 * settings.contentFontSize.scale).rounded(),
            lineHeight: 1.7,
            textColor: "#232423",
            mutedTextColor: "rgba(35,36,35,0.46)",
            accentColor: "#\(Signal.lightHex)",
            selectionColor: "rgba(47,99,216,0.18)",
            insertionColor: "rgba(44,128,72,0.16)",
            insertionBorderColor: "rgba(44,128,72,0.42)",
            deletionColor: "rgba(196,58,28,0.16)",
            deletionBorderColor: "rgba(196,58,28,0.42)",
            widgetBackgroundColor: "rgba(248,248,247,0.97)"
        )
    }

    // MARK: - Lifecycle / navigation params

    private func consumeNavigationParams() {
        guard let initialText = navigationState.params["initialText"] as? String,
              !initialText.isEmpty else { return }

        editorState.reset()
        editorState.text = initialText
        sourceRecordingId = navigationState.params["sourceRecordingId"] as? UUID
        navigationState.params.removeValue(forKey: "initialText")
        navigationState.params.removeValue(forKey: "sourceRecordingId")
        log.info("Compose (scope) opened with \(initialText.count) chars\(sourceRecordingId != nil ? " from recording \(sourceRecordingId!.uuidString.prefix(8))" : "")")
        focusMarkdownEditorSoon()

        // An edit asked for alongside the text (compose?text=…&edit=…).
        if let instruction = navigationState.params["initialInstruction"] as? String,
           !instruction.isEmpty {
            navigationState.params.removeValue(forKey: "initialInstruction")
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                await editorState.requestRevision(instruction: instruction)
            }
        }
    }

    /// Page actions from talkie-dev://compose (see SystemRoutes): select a
    /// range, fill the field, start or stop a capture, or (debug builds)
    /// put a given proposal up for review. Waits a beat so the editor has
    /// the text first.
    private func consumeComposeActions() {
        guard let actions = navigationState.params["composeActions"] as? [String: String] else { return }
        navigationState.params.removeValue(forKey: "composeActions")
        navigationState.params.removeValue(forKey: "composeActionsNonce")

        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if let select = actions["select"] {
                let bounds = select.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                if bounds.count == 2 {
                    editorState.selectedRange = NSRange(location: bounds[0], length: max(0, bounds[1] - bounds[0]))
                    markdownEditorBridge.setSelection(anchor: bounds[0], head: bounds[1])
                }
            }
            #if DEBUG
            if let proposal = actions["proposal"], !proposal.isEmpty {
                let asked = actions["edit"].flatMap { $0.isEmpty ? nil : $0 } ?? "Proposed edit"
                editorState.presentProposal(proposal, instruction: asked)
            }
            #endif
            if let options = actions["options"] {
                showsFocusOptions = options == "1" || options == "true"
            }
            if let place = actions["dock"].flatMap(ClusterPlace.init(stored:)) {
                setClusterPlace(place)
            }
            #if DEBUG
            // Captures only: `hover=1` shows the handle and "…" as if the
            // pointer were over the cluster.
            if let hover = actions["hover"] {
                forcesClusterHover = hover == "1" || hover == "true"
            }
            // Captures only: `stage=dictate|edit|revise&heard=…` shows a
            // capture (or a change being applied) in flight with a scripted
            // transcript, no microphone and no model, so room speech never
            // lands in a screenshot. `dictate=cancel` ends a capture.
            if let stage = actions["stage"] {
                let heard = actions["heard"] ?? ""
                captureStartedAt = Date().addingTimeInterval(-6)
                if stage == "revise" {
                    editorState.currentInstruction = heard.isEmpty ? "Make this shorter" : heard
                    editorState.isProcessing = true
                    revisingStartedAt = Date().addingTimeInterval(-3)
                    return
                }
                if stage == "dictate" {
                    dictationPrefix = dictationNeedsSpace ? " " : ""
                    dictationPillState = .recording
                    markdownEditorBridge.setDictationPreview(dictationPrefix + heard)
                } else {
                    isRecordingInstruction = true
                }
                LiveTranscriptMonitor.shared.stage(heard)
                return
            }
            #endif
            if actions["dictate"] == "cancel" || actions["instruct"] == "cancel" {
                cancelCapture()
            } else if actions["mic"] != nil || actions["quick"] != nil {
                micTapped(quickEdit: actions["quick"] != nil)
            } else if let dictate = actions["dictate"] {
                let wantsOn = dictate == "1" || dictate == "true"
                if wantsOn == (dictationPillState == .idle) { handleDictationPillTap() }
            }
            if let instruct = actions["instruct"], instruct != "cancel" {
                let wantsOn = instruct == "1" || instruct == "true"
                if wantsOn != isRecordingInstruction { toggleVoicePrompt() }
            }
        }
    }

    private func startNewNote() {
        editorState.reset()
        sourceRecordingId = nil
        instructionDraft = ""
        focusMarkdownEditorSoon()
    }

    private func focusMarkdownEditorSoon() {
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            markdownEditorBridge.focus()
        }
    }

    // MARK: - Dictation (Talkie → Engine)

    private func handleDictationPillTap() {
        switch dictationPillState {
        case .idle:
            guard !instructionOwnsCapture else { return }
            startDictationRecording()
        case .recording:
            stopDictationRecording()
        case .transcribing, .success:
            break
        }
    }

    private func startDictationRecording() {
        guard !DictationInput.shared.isPreparing else { return }
        guard DictationInput.shared.pendingRecovery == nil else {
            editorState.error = "Resolve the retained provisional preview first: retry, keep preview, or discard."
            return
        }

        Task {
            do {
                try await DictationInput.shared.startCapture(purpose: .draftsDictation, livePreview: true)
                dictationPillState = .recording
                dictationDuration = 0
                captureStartedAt = Date()
                dictationPrefix = dictationNeedsSpace ? " " : ""
                markdownEditorBridge.setDictationPreview(dictationPrefix)

                dictationTimerRef = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(100))
                        dictationDuration += 0.1
                    }
                }
            } catch {
                log.error("Dictation start failed: \(error)")
                editorState.error = error.localizedDescription
            }
        }
    }

    private func stopDictationRecording(retrying: Bool = false) {
        markdownEditorBridge.finishDictationPreview()
        dictationTimerRef?.cancel()
        dictationTimerRef = nil
        dictationPillState = .transcribing

        Task {
            do {
                let result: (text: String, audioURL: URL)
                if retrying {
                    result = try await DictationInput.shared.retryRecovery()
                } else {
                    result = try await DictationInput.shared.stopAndTranscribePersistent(
                        recoveryPreview: { LiveTranscriptMonitor.shared.transcript })
                }
                captureStartedAt = nil

                try await persistDictationResult(text: result.text, audioURL: result.audioURL, duration: dictationDuration)

                // Only retire the provisional overlay/checkpoint after audio and
                // database persistence have both completed successfully.
                markdownEditorBridge.setDictationPreview(nil)
                DictationInput.shared.discardRecovery()
                try? FileManager.default.removeItem(at: result.audioURL)
                editorState.error = nil
                dictationPillState = .success
                try? await Task.sleep(for: .milliseconds(800))
                dictationPillState = .idle
            } catch {
                log.error("Dictation transcribe failed: \(error)")
                captureStartedAt = nil
                if let recovery = DictationInput.shared.pendingRecovery {
                    markdownEditorBridge.setDictationPreview(dictationPrefix + recovery.preview)
                    editorState.error = DictationInput.shared.recoveryNotice + " " + error.localizedDescription
                } else {
                    // Keep the visible preview even if recovery storage failed.
                    editorState.error = error.localizedDescription
                }
                dictationPillState = .idle
            }
        }
    }

    /// Both final output and explicitly accepted provisional text use the same
    /// audio/DB commit seam. A failed commit leaves checkpoint and overlay intact.
    private func persistDictationResult(text: String, audioURL: URL?, duration: TimeInterval) async throws {
        let noteId = editorState.currentNoteId ?? UUID()
        if editorState.currentNoteId == nil { editorState.currentNoteId = noteId }
        let repo = TalkieObjectRepository()
        let existingCount = try await repo.countSegments(forNoteId: noteId)
        let audioFilename = audioURL.map { _ in "\(UUID().uuidString).m4a" }
        let segment = TalkieObject.newSegment(parentId: noteId, segmentIndex: existingCount,
            text: text, duration: duration, audioFilename: audioFilename, transcriptionModel: nil)
        if let audioURL, let audioFilename {
            let destination = AudioStorage.audioDirectory.appendingPathComponent(audioFilename)
            try await DictationAudioPersistence.persist(source: audioURL, destination: destination) {
                try await repo.saveRecording(segment)
            }
        } else {
            try await repo.saveRecording(segment)
        }
        insertDictationTranscript(text)
    }

    private func keepRecoveredPreview(_ recovery: DictationRecovery) {
        dictationPillState = .transcribing
        Task {
            do {
                let audio = DictationInput.shared.recoveryAudioURL
                let text = "[Provisional Apple speech preview — not final transcription]\n" + recovery.preview
                // Metadata-only recovery can still preserve its available text.
                try await persistDictationResult(text: text,
                    audioURL: FileManager.default.fileExists(atPath: audio.path) ? audio : nil,
                    duration: recovery.duration)
                DictationInput.shared.discardRecovery()
                markdownEditorBridge.setDictationPreview(nil)
                editorState.error = nil
            } catch {
                editorState.error = DictationInput.shared.recoveryNotice + " " + error.localizedDescription
            }
            dictationPillState = .idle
        }
    }

    /// True when the caret sits right after a word, so dictated words need
    /// a space in front.
    private var dictationNeedsSpace: Bool {
        let ns = editorState.text as NSString
        guard ns.length > 0 else { return false }
        let caret: Int
        if let range = editorState.selectedRange {
            guard range.length == 0 else { return false }
            caret = min(range.location, ns.length)
        } else {
            caret = min(markdownEditorBridge.caretOffset, ns.length)
        }
        guard caret > 0 else { return false }
        let before = ns.substring(with: NSRange(location: caret - 1, length: 1))
        return before != " " && before != "\n" && before != "\t"
    }

    private func insertDictationTranscript(_ transcript: String) {
        let insertedText = dictationPrefix + transcript

        if markdownEditorBridge.isReady {
            markdownEditorBridge.insertTextAtCursor(insertedText)
        } else {
            editorState.text += insertedText
        }
    }

    // MARK: - Voice prompt (LLM instruction)

    private func toggleVoicePrompt() {
        if isRecordingInstruction {
            Task { await stopVoicePrompt() }
        } else {
            guard !dictationOwnsCapture else { return }
            startVoicePrompt()
        }
    }

    private func startVoicePrompt() {
        guard !isRecordingInstruction, !DictationInput.shared.isPreparing else { return }

        Task {
            do {
                try await DictationInput.shared.startCapture(purpose: .draftsCommand, livePreview: true)
                isRecordingInstruction = true
                captureStartedAt = Date()
            } catch {
                log.error("Voice prompt capture failed: \(error)")
                editorState.error = error.localizedDescription
            }
        }
    }

    private func stopVoicePrompt() async {
        guard isRecordingInstruction else { return }
        isRecordingInstruction = false
        isTranscribingInstruction = true

        do {
            let instruction = try await DictationInput.shared.stopAndTranscribe()
            isTranscribingInstruction = false
            captureStartedAt = nil

            if !instruction.isEmpty {
                pendingInstruction = instruction
                await editorState.requestRevision(instruction: instruction)
                pendingInstruction = nil
            }
        } catch {
            log.error("Voice prompt transcribe failed: \(error)")
            isTranscribingInstruction = false
            captureStartedAt = nil
            pendingInstruction = nil
            editorState.error = error.localizedDescription
        }
    }

    /// Drops a dictation or spoken edit without using it.
    private func cancelCapture() {
        dictationTimerRef?.cancel()
        dictationTimerRef = nil
        DictationInput.shared.cancel()
        markdownEditorBridge.setDictationPreview(nil)
        captureStartedAt = nil
        dictationPillState = .idle
        isRecordingInstruction = false
        isTranscribingInstruction = false
    }

    private func copyToClipboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(editorState.text, forType: .string)
    }

    private func saveToMemo() {
        guard !editorState.text.isEmpty else { return }
        Task {
            await editorState.promoteNoteToMemo()
        }
    }
}

// MARK: - Bar controls

/// Icon button for the top and edit bars: faint glyph, a wash on hover,
/// cobalt while its popover or capture is live. Optional count beside the
/// glyph (history edits, attachments).
private struct BarIconButton: View {
    let symbol: String
    let help: String
    var badge: String? = nil
    var isActive: Bool = false
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 12))
                if let badge {
                    Text(badge)
                        .font(TypeScale.chromeValue)
                }
            }
            .foregroundStyle(foreground)
            .frame(minWidth: 26, minHeight: 26)
            .padding(.horizontal, badge == nil ? 0 : 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(hovered && isEnabled ? Ink.washSubtle : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }

    private var foreground: Color {
        if !isEnabled { return Ink.faint.opacity(0.5) }
        if isActive { return Accent.solid }
        return hovered ? Ink.primary : Ink.muted
    }
}

/// Text verb for the top bar — Copy, Save. Chrome type, muted until
/// hovered, dim while there is nothing to take.
private struct BarTextButton: View {
    let title: String
    let help: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(TypeScale.chrome)
                .foregroundStyle(!isEnabled ? Ink.faint : (hovered ? Ink.primary : Ink.muted))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

// MARK: - Cluster controls

/// The Change voice's violet has no Scope token yet; the studio's
/// treatment C/E defines it. Write uses the ember Signal tokens.
private let changeViolet = Color(red: 0x60 / 255, green: 0x56 / 255, blue: 0xB0 / 255)
private let changeVioletText = Color(red: 0x4A / 255, green: 0x41 / 255, blue: 0x8F / 255)

/// What the mic does right now: write at the caret, or change the text.
private enum ComposeVoice: Equatable {
    case write
    case change

    var label: String { self == .write ? "Write" : "Change" }

    var solid: Color { self == .write ? Signal.solid : changeViolet }
    var dim: Color { self == .write ? Signal.dim : changeViolet.opacity(0.38) }
    /// The cluster's plate while this voice is live: the pane, barely tinted.
    var surface: Color {
        self == .write
            ? Color(red: 1, green: 0xFD / 255, blue: 0xF9 / 255)
            : Color(red: 0xFB / 255, green: 0xFA / 255, blue: 0xFE / 255)
    }
}

/// A row when flat, a column when the cluster stands upright.
private struct ClusterStack<Content: View>: View {
    let upright: Bool
    var spacing: CGFloat = 0
    @ViewBuilder let content: Content

    init(upright: Bool, spacing: CGFloat = 0, @ViewBuilder content: () -> Content) {
        self.upright = upright
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        let layout = upright
            ? AnyLayout(VStackLayout(alignment: .center, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: .center, spacing: spacing))
        layout { content }
    }
}

/// The mic: an ember disc with its label (or, recording, the meter and
/// clock) beside it, one hit target. Hover lays a faint wash behind it.
private struct ClusterMicButton<Content: View>: View {
    let voice: ComposeVoice
    let upright: Bool
    let help: String
    let action: (() -> Void)?
    @ViewBuilder let content: () -> Content

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let lifted = hovered && action != nil
        Button {
            action?()
        } label: {
            ClusterStack(upright: upright, spacing: upright ? 4 : 8) {
                content()
            }
            .lineLimit(1)
            .padding(.trailing, upright ? 0 : 4)
            .padding(.bottom, upright ? 6 : 0)
            .frame(width: upright ? 36 : nil)
            .padding(.trailing, upright ? 0 : 6)
            .frame(minHeight: upright ? nil : 32)
            .background(shape.fill(lifted ? Ink.wash : Color.clear))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(action != nil)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
        .animation(.easeOut(duration: 0.14), value: hovered)
    }
}

/// The 30 pt disc at the head of the mic: ember to write, violet to
/// change, green to accept. While recording a ring breathes with the
/// input level.
private enum ClusterTone { case write, change, accept }

private struct ClusterDisc<Content: View>: View {
    let tone: ClusterTone
    var level: CGFloat? = nil
    @ViewBuilder let content: () -> Content

    init(tone: ClusterTone, level: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.tone = tone
        self.level = level
        self.content = content
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var colors: (top: Color, bottom: Color, edge: Color) {
        switch tone {
        case .write:
            return (Color(red: 0xDC / 255, green: 0x9D / 255, blue: 0x44 / 255),
                    Color(red: 0xCC / 255, green: 0x8A / 255, blue: 0x2E / 255),
                    Color(red: 0x8F / 255, green: 0x5D / 255, blue: 0x12 / 255))
        case .change:
            return (Color(red: 0x6E / 255, green: 0x64 / 255, blue: 0xC0 / 255), changeViolet, changeVioletText)
        case .accept:
            return (Color(red: 0x3A / 255, green: 0xAD / 255, blue: 0x72 / 255),
                    Color(red: 0x2E / 255, green: 0x9E / 255, blue: 0x64 / 255),
                    Color(red: 0x1D / 255, green: 0x6B / 255, blue: 0x43 / 255))
        }
    }

    var body: some View {
        let c = colors
        ZStack {
            if let level {
                Circle()
                    .fill(c.bottom)
                    .frame(width: 32, height: 32)
                    .blur(radius: 4 + level * 4)
                    .scaleEffect(reduceMotion ? 1 : 0.9 + level * 0.25)
                    .opacity(0.25 + Double(level) * 0.4)
                    .animation(.easeOut(duration: 0.08), value: level)
            }
            Circle()
                .fill(LinearGradient(colors: [c.top, c.bottom], startPoint: .top, endPoint: .bottom))
                .overlay(Circle().strokeBorder(c.edge.opacity(0.45), lineWidth: 0.5))
                .overlay(
                    Circle().inset(by: 0.5).stroke(Color.white.opacity(0.4), lineWidth: 0.5)
                        .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .center))
                )
                .shadow(color: c.edge.opacity(0.3), radius: 1, y: 1)
                .frame(width: 32, height: 32)
            content()
                .foregroundStyle(Color.white)
        }
        .frame(width: 32, height: 32)
    }

    /// Text colour for the tone: a darker ink of the disc.
    static func ink(_ tone: ClusterTone) -> Color {
        switch tone {
        case .write: return Color(red: 0xA8 / 255, green: 0x6C / 255, blue: 0x1C / 255)
        case .change: return changeVioletText
        case .accept: return Color(red: 0x1D / 255, green: 0x6B / 255, blue: 0x43 / 255)
        }
    }
}

/// The live well beside the disc while recording: the meter and clock in
/// a capsule tinted with the tone, so the take reads as one object.
private struct ClusterWell<Content: View>: View {
    let tone: ClusterTone
    @ViewBuilder let content: () -> Content

    var body: some View {
        let tint: Color = tone == .write ? Signal.solid : changeViolet
        HStack(spacing: 10) { content() }
            .padding(.leading, 12)
            .padding(.trailing, 12)
            .frame(height: 28)
            .background(Capsule(style: .continuous).fill(tint.opacity(0.08)))
            .overlay(Capsule(style: .continuous).strokeBorder(tint.opacity(0.16), lineWidth: 0.5))
    }
}

private struct ClusterLabel: View {
    let text: String
    let upright: Bool

    var body: some View {
        Text(text)
            .font(.system(size: upright ? 10 : 13, weight: .semibold))
            .foregroundStyle(Ink.primary)
    }
}

/// A shortcut, set as a quiet key chip.
private struct ClusterKey: View {
    let text: String

    var body: some View {
        Text(text)
            .font(TypeScale.mono(size: 11, weight: .medium))
            .foregroundStyle(Ink.subtle)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Ink.primary.opacity(0.05)))
            .fixedSize()
    }
}

/// The hairline between the mic and the way-out glyph.
private struct ClusterRule: View {
    let upright: Bool

    var body: some View {
        Rectangle()
            .fill(Ink.primary.opacity(0.1))
            .frame(width: upright ? 20 : 1, height: upright ? 1 : 20)
            .padding(upright ? .vertical : .horizontal, 2)
    }
}

/// Wand, ⌘K and the way-out glyphs: a plain glyph, no chrome at rest, a
/// faint wash on hover.
private struct ClusterGlyphButton: View {
    let symbol: String
    let help: String
    let isEnabled: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(!isEnabled ? Ink.subtle : (hovered ? Ink.primary : Ink.muted))
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: DraftsScreen.segmentRadius, style: .continuous)
                        .fill(hovered && isEnabled ? Ink.wash : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(isEnabled)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The handle: two columns of three dots, or three across when upright.
private struct ClusterGrip: View {
    let across: Bool

    var body: some View {
        let columns = across ? 3 : 2
        let rows = across ? 2 : 3
        Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            ForEach(0..<rows, id: \.self) { _ in
                GridRow {
                    ForEach(0..<columns, id: \.self) { _ in
                        Circle().frame(width: 2, height: 2)
                    }
                }
            }
        }
        .foregroundStyle(Ink.subtle)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}

/// A turning arc for work in flight.
private struct ClusterSpinner: View {
    let color: Color
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.75)
            .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 12, height: 12)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.8).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
    }
}

/// A row in the "…" menu, with a check on the current choice.
private struct ClusterMenuRow: View {
    let title: String
    let symbol: String
    let isOn: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.muted)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(Ink.dim)
                Spacer(minLength: 8)
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Ink.dim)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous)
                    .fill(hovered ? Ink.wash : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: - Scope chip

/// What an edit will touch: the selected text, or the whole document.
/// Violet, the Change voice.
private struct VoiceScopeChip: View {
    let isSelection: Bool

    var body: some View {
        Label(isSelection ? "Selection" : "Document", systemImage: isSelection ? "text.cursor" : "doc.text")
            .labelStyle(.titleAndIcon)
            .font(TypeScale.chrome)
            .foregroundStyle(changeVioletText)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous)
                    .fill(changeViolet.opacity(0.10))
            )
            .fixedSize()
            .help(isSelection ? "The edit applies to the selected text" : "The edit applies to the whole document")
    }
}

#Preview {
    DraftsScreen()
        .frame(width: 1000, height: 800)
}
