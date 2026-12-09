//
//  LibraryView.swift
//  Talkie macOS
//
//  Scope Library — the user's primary list of voice content
//  (memos, dictations, notes, captures). Cool-gray document surface
//  with channel-tagged rows, date-bucketed section headers, and an
//  editorial inspector column.
//
//  Canonical Scope presentation in light and dark appearance.
//  Accepts the same initial type filter so it can
//  serve as Library for memos / dictations / notes / unified.
//

import SwiftUI
import TalkieKit
import AppKit

// MARK: - Scope display fonts

// (Removed local `AppFont` enum — unused, and Cormorant lookup is
// now centralized in `TypeScale.display(size:weight:)` (TalkieKit).
// Other Scope surfaces that still defined their own copies have been
// migrated to the same single source so resolution doesn't drift.)

// MARK: - LibraryView
//
// Date buckets, the channel-tagged row, the ⌘-badge chip, and the
// capture drag modifier all live in TalkieKit (LibraryList.swift)
// so companion surfaces (TalkieAgent's Library page) render the exact
// same presentation. This view keeps what's Talkie-only: semantic
// filters, search, pagination, ⌘-hold shortcuts, and the inspector.

struct LibraryView: View {
    @Environment(\.navigationState) private var navigationState
    private static let compactThreshold: CGFloat = 880

    /// Initial type filter — set by navigation to open with a specific tab.
    var initialTypeFilter: RecordingTypeFilter

    init(initialTypeFilter: RecordingTypeFilter = .all, initialRecording: TalkieObject? = nil) {
        self.initialTypeFilter = initialTypeFilter
        // A Home row already owns this value. Build the selected inspector in
        // the first layout instead of first constructing the empty-page digest.
        _navigationSeed = State(initialValue: initialRecording)
        _selectedRecordingIDs = State(initialValue: initialRecording.map { [$0.id] } ?? [])
        _typeFilter = State(initialValue: initialTypeFilter)
        _showingCompactInspector = State(initialValue: initialRecording != nil)
    }

    private var viewModel = RecordingsViewModel.shared
    private let liveState = ServiceManager.shared.live
    #if DEBUG
    @State private var navigationTraceSection: String?

    private func markLibraryDataVisible() {
        guard let section = navigationTraceSection,
              section == navigationState.selectedSection?.perfName,
              !viewModel.isLoading else { return }
        FrameRateMonitor.shared.markNavigationDataVisible(
            section: section,
            source: "Library.presentation",
            detail: "displayed=\(viewModel.recordings.count) total=\(viewModel.totalCount)"
        )
    }
    #endif

    @State private var detailStore = RecordingDetailStore()
    @State private var navigationSeed: TalkieObject?
    @State private var selectedRecordingIDs: Set<UUID> = []
    @State private var searchText: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var typeFilter: RecordingTypeFilter = .all
    @State private var suppressFilterReload = false
    @State private var pendingScrollID: UUID?
    @FocusState private var searchFieldFocused: Bool
    @State private var isCompactLayout = false
    @State private var showingCompactInspector = false

    /// Show the recording overlay (start a new memo).
    @State private var showingRecordingView = false
    @State private var markupURL: URL?
    @State private var pendingCaptureWorkflow: CaptureWorkflowSelection?
    @State private var retranscribingIDs: Set<UUID> = []

    /// User-resizable width of the list column. Drags on the divider
    /// between list + inspector persist this value so the chosen
    /// proportion survives navigation and relaunch.
    @AppStorage("scopeLibrary.listColumnWidth.v2")
    private var listColumnWidth: Double = 340

    // MARK: Cmd-hold shortcut overlay
    //
    // Holding ⌘ while the library is on screen fades in glyph badges on
    // the filter chips (⌘M / ⌘D / ⌘C / ⌘N) and on the first nine list
    // rows (⌘1-⌘9). The bindings themselves are always live — ⌘ is
    // purely the revealer. Releasing ⌘ hides the badges.

    /// True while the ⌘ key is held. Driven by a local NSEvent monitor
    /// installed on view appear.
    @State private var cmdHeld: Bool = false

    /// The NSEvent monitor token, retained so it can be torn down when
    /// the library is no longer on screen.
    @State private var cmdEventMonitor: Any?

    private var selectedRecording: TalkieObject? {
        guard selectedRecordingIDs.count == 1, let id = selectedRecordingIDs.first else { return nil }
        if detailStore.id == id { return detailStore.recording }
        return navigationSeed?.id == id ? navigationSeed : viewModel.recordings.first { $0.id == id }
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            // Immersive markup takeover: when a capture is opened, the Library
            // chrome hides so the markup host can fill the entire window. The
            // back button on the markup host sets markupURL = nil, restoring
            // the Library view.
            if markupURL == nil {
            GeometryReader { geo in
                let compact = geo.size.width < Self.compactThreshold

                ZStack {
                    if compact {
                        listColumn
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        LibrarySplitLayout(
                            committedListWidth: $listColumnWidth,
                            availableWidth: geo.size.width,
                            minListWidth: 300,
                            inspectorMinWidth: 280,
                            list: { listColumn },
                            inspector: { inspectorColumn }
                        )
                    }

                    if compact, showingCompactInspector {
                        CompactInspectorSlideSheet(
                            availableSize: geo.size,
                            onDismiss: { closeCompactInspector() },
                            content: { inspectorColumn }
                        )
                        .transition(
                            .asymmetric(
                                insertion: .move(edge: geo.size.width < 620 ? .bottom : .trailing)
                                    .combined(with: .opacity),
                                removal: .move(edge: geo.size.width < 620 ? .bottom : .trailing)
                                    .combined(with: .opacity)
                            )
                        )
                        .zIndex(5)
                    }
                }
                .animation(.easeInOut(duration: 0.22), value: showingCompactInspector)
                .onAppear { updateCompactLayout(compact) }
                .onChange(of: compact) { _, newValue in
                    updateCompactLayout(newValue)
                }
            }

            if showingRecordingView {
                RecordingOverlay(
                    controller: MemoRecordingController.shared,
                    onDismiss: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showingRecordingView = false
                        }
                        Task { await viewModel.loadRecordings() }
                    },
                    onMemoCreated: { memoId in
                        await viewModel.refresh()
                        selectRecording(memoId)
                    },
                    onNewRecording: { /* stay in overlay */ }
                )
                .transition(.opacity)
            }
        }
        }  // end markupURL == nil immersive gate
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Surface.canvas.overlay(Texture()))
        .sheet(item: $pendingCaptureWorkflow) { selection in
            CaptureWorkflowReviewSheet(workflow: selection.workflow, recording: selection.recording, screenshotFilename: selection.screenshotFilename)
        }
        .animation(.easeInOut(duration: 0.2), value: showingRecordingView)
        .task {
            #if DEBUG
            navigationTraceSection = navigationState.selectedSection?.perfName
            #endif
            // Plain Library routes should always open the unified ALL view.
            // Specific sidebars/deep links still pass an explicit filter.
            let desired = initialTypeFilter
            if typeFilter != desired {
                suppressFilterReload = true
                typeFilter = desired
            } else {
                suppressFilterReload = false
            }
            viewModel.filterState.select(desired.semanticFilter)
            await WorkflowService.shared.reloadFromDisk()
            await viewModel.loadWithSemanticFilters()
            #if DEBUG
            markLibraryDataVisible()
            #endif
            // Consume pending navigation params — when the home (or
            // anywhere else) navigates to .recordings with a target
            // item identifier, we select that recording so the
            // inspector opens straight to the detail surface instead
            // of dropping the user on the unfiltered list.
            consumePendingLibraryRoute()
        }
        .task(id: selectedRecordingIDs.count == 1 ? selectedRecordingIDs.first : nil) {
            let id = selectedRecordingIDs.count == 1 ? selectedRecordingIDs.first : nil
            let seed = navigationSeed?.id == id ? navigationSeed : viewModel.recordings.first { $0.id == id }
            await detailStore.select(id, seed: seed)
        }
        .onChange(of: navigationState.params) { _, _ in
            // A subsequent tap from elsewhere (e.g. the home Captures
            // section while we're already on the Library) needs to
            // re-select. `.task` only fires on first appearance.
            consumePendingLibraryRoute()
        }
        .onChange(of: typeFilter) { _, newValue in
            if suppressFilterReload {
                suppressFilterReload = false
                return
            }
            clearSelection()
            Task { await viewModel.toggleSemanticFilter(newValue.semanticFilter) }
        }
        .onChange(of: viewModel.recordings.map(\.id)) { _, _ in
            reconcileSelectionWithVisibleRecordings()
        }
        .onChange(of: selectedRecordingIDs) { _, newValue in
            if newValue.isEmpty || newValue.count > 1 {
                closeCompactInspector()
            }
        }
        .onChange(of: searchText) { _, newValue in
            clearSelection()
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled {
                    viewModel.filterState.searchQuery = newValue
                    await viewModel.loadWithSemanticFilters()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("ShowRecordingView"))) { _ in
            withAnimation(.easeInOut(duration: 0.2)) { showingRecordingView = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await viewModel.refreshMediaSnapshots() }
        }
        .background(cmdShortcutBindings)
        .libraryKeyboardNavigation(
            isEnabled: !viewModel.recordings.isEmpty,
            onMoveUp: { moveSelection(by: -1) },
            onMoveDown: { moveSelection(by: 1) }
        )
        .onAppear { startCmdMonitor() }
        #if DEBUG
        .onChange(of: viewModel.isLoading) { _, loading in
            if !loading { markLibraryDataVisible() }
        }
        #endif
        .onDisappear {
            #if DEBUG
            navigationTraceSection = nil
            #endif
            stopCmdMonitor()
            detailStore.stop()
        }
        .captureMarkupHost(url: $markupURL)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            resetCmdHeld()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            resetCmdHeld()
        }
    }

    // MARK: - Cmd-hold shortcuts

    /// Hidden ⌘+key buttons. The bindings are always live while the
    /// library is on screen; the `cmdHeld` overlay just makes them
    /// discoverable. Mirrors the pattern used by `deleteHotkey`.
    @ViewBuilder
    private var cmdShortcutBindings: some View {
        Group {
            Button("") { typeFilter = .memos }
                .keyboardShortcut("m", modifiers: [.command])
            Button("") { typeFilter = .dictations }
                .keyboardShortcut("d", modifiers: [.command])
            Button("") { typeFilter = .captures }
                .keyboardShortcut("c", modifiers: [.command])
            // ⌘N is now File > New Window globally; the Notes filter
            // loses its cmd-hold shortcut (it's still reachable via
            // the chip itself or the bare-letter N nav binding).
            ForEach(1...9, id: \.self) { n in
                Button("") { openItemAtPosition(n) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: [.command])
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }

    /// Map of recording id → 1-based position for the first nine items
    /// in the currently-displayed list. Used both for badge rendering
    /// (`shortcutBadge` on rows) and to resolve ⌘N → recording.
    private var firstNineShortcuts: [UUID: Int] {
        var map: [UUID: Int] = [:]
        for (idx, recording) in viewModel.recordings.prefix(9).enumerated() {
            map[recording.id] = idx + 1
        }
        return map
    }

    /// ⌘N action — selects the Nth visible item so the inspector opens
    /// straight to it.
    private func openItemAtPosition(_ n: Int) {
        let items = Array(viewModel.recordings.prefix(9))
        guard items.indices.contains(n - 1) else { return }
        let recording = items[n - 1]
        selectRecording(recording.id)
        pendingScrollID = recording.id
    }

    private func moveSelection(by offset: Int) {
        guard !viewModel.recordings.isEmpty else { return }

        let currentID = selectedRecordingIDs.count == 1 ? selectedRecordingIDs.first : nil
        let currentIndex = currentID.flatMap { id in
            viewModel.recordings.firstIndex { $0.id == id }
        }

        let targetIndex: Int
        if let currentIndex {
            targetIndex = min(
                max(currentIndex + offset, viewModel.recordings.startIndex),
                viewModel.recordings.index(before: viewModel.recordings.endIndex)
            )
        } else {
            targetIndex = offset < 0
                ? viewModel.recordings.index(before: viewModel.recordings.endIndex)
                : viewModel.recordings.startIndex
        }

        let recording = viewModel.recordings[targetIndex]
        selectRecording(recording.id, revealInspector: false)
        pendingScrollID = recording.id
    }

    private func updateCompactLayout(_ compact: Bool) {
        isCompactLayout = compact
        if !compact {
            closeCompactInspector()
        }
    }

    private func selectRecording(_ id: UUID, revealInspector: Bool = true) {
        selectedRecordingIDs = [id]
        guard revealInspector, isCompactLayout else { return }
        showingCompactInspector = true
    }

    private func clearSelection() {
        selectedRecordingIDs.removeAll()
        closeCompactInspector()
    }

    private func closeCompactInspector() {
        guard showingCompactInspector else { return }
        showingCompactInspector = false
    }

    private func startCmdMonitor() {
        stopCmdMonitor()
        cmdHeld = NSEvent.modifierFlags.contains(.command)
        // `addLocalMonitorForEvents` fires for events delivered to our
        // own app, so we don't track ⌘ presses while the user is in
        // another window. Lightweight enough to leave installed.
        cmdEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            let isHeld = event.modifierFlags.contains(.command)
            if isHeld != cmdHeld {
                withAnimation(.easeOut(duration: 0.12)) {
                    cmdHeld = isHeld
                }
            }
            return event
        }
    }

    private func stopCmdMonitor() {
        if let monitor = cmdEventMonitor {
            NSEvent.removeMonitor(monitor)
            cmdEventMonitor = nil
        }
        cmdHeld = false
    }

    private func resetCmdHeld() {
        guard cmdHeld else { return }
        withAnimation(.easeOut(duration: 0.12)) {
            cmdHeld = false
        }
    }

    // MARK: - List column

    private var listColumn: some View {
        VStack(spacing: 0) {
            topComponent
            if viewModel.isLoading && viewModel.recordings.isEmpty {
                loadingState
            } else if viewModel.recordings.isEmpty {
                emptyState
            } else {
                recordingsList
            }
            footerBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The list sits on the bay tone with the sidebar; the reading
        // pane keeps the page tone, so the window reads as two planes.
        .background(Surface.canvasAlt.overlay(Texture()))
        .background(deleteHotkey)
    }

    /// Invisible button bound to ⌘⌫. macOS expects Cmd+Backspace to
    /// delete the selected list item; everywhere else we lean on the
    /// rail/menu Delete, but for keyboard-driven users this is the
    /// missing affordance. Soft delete + undo toast is wired by
    /// RecordingsViewModel.deleteRecording.
    private var deleteHotkey: some View {
        Button {
            for id in selectedRecordingIDs {
                if let record = viewModel.recordings.first(where: { $0.id == id }) {
                    Task { await viewModel.deleteRecording(record) }
                }
            }
            clearSelection()
        } label: {
            EmptyView()
        }
        .keyboardShortcut(.delete, modifiers: .command)
        .disabled(selectedRecordingIDs.isEmpty)
        .hidden()
    }

    // MARK: - Filter ribbon
    //
    // The library's primary selector + at-a-glance count. Each pill
    // pairs the type label with its current count, so the user gets
    // both the filter affordance and the metric in one component —
    // no separate stat strip needed.

    private struct FilterCounts {
        let all: Int
        let memos: Int
        let meetings: Int
        let dictations: Int
        let captures: Int
        let notes: Int

        func count(for option: RecordingTypeFilter) -> Int {
            switch option {
            case .all:        return all
            case .memos:      return memos
            case .meetings:   return meetings
            case .dictations: return dictations
            case .captures:   return captures
            case .notes:      return notes
            }
        }
    }

    /// Read the navigation `params` and apply any target-item selection
    /// so the inspector opens to a specific recording instead of leaving
    /// the user on the bare list. Accepts both `recordingId` (the home
    /// convention) and `selectedID` (the legacy RecordingsScreen
    /// convention) so existing call sites keep working.
    private func consumePendingLibraryRoute() {
        let route = navigationState.consumeLibrarySelection()
        if let recording = route.recording { navigationSeed = recording }
        guard route.typeFilter != nil || route.recordingID != nil else { return }
        // The target is available now. Never defer selection until an async
        // list refresh finishes: a later click may already have selected another ID.
        if let id = route.recordingID { selectRecording(id) }
        if let requestedFilter = route.typeFilter {
            suppressFilterReload = true
            typeFilter = requestedFilter
            Task { await viewModel.selectSemanticFilter(requestedFilter.semanticFilter) }
        }
    }

    /// Keep the inspector attached to a visible row after async GRDB
    /// observation updates land. Filter/search changes install the
    /// observation first; the actual row list arrives later.
    private func reconcileSelectionWithVisibleRecordings() {
        guard !selectedRecordingIDs.isEmpty else { return }
        // A single detail owns its own subscription, including before the first
        // list result arrives. Pagination must never replace an explicit target.
        guard selectedRecordingIDs.count > 1 else { return }

        let visibleIds = Set(viewModel.recordings.map(\.id))
        let stillVisible = selectedRecordingIDs.intersection(visibleIds)

        if stillVisible.isEmpty, let first = viewModel.recordings.first {
            selectRecording(first.id, revealInspector: false)
        } else if stillVisible.count != selectedRecordingIDs.count {
            selectedRecordingIDs = stillVisible
        }
    }

    private func filterCounts() -> FilterCounts {
        var memos = 0, meetings = 0, dictations = 0, notes = 0, captures = 0
        for r in viewModel.recordings {
            switch r.type {
            case .memo:      memos += 1
            case .meeting:   meetings += 1
            case .dictation: dictations += 1
            case .note:      notes += 1
            case .capture:   captures += 1
            default: break
            }
        }
        return FilterCounts(
            all: memos + meetings + dictations + notes + captures,
            memos: memos,
            meetings: meetings,
            dictations: dictations,
            captures: captures,
            notes: notes
        )
    }

    /// Library list header — the universal `TopBand` (serif title
    /// baseline-locked to the sidebar wordmark, mono count chrome, and a
    /// trailing controls slot holding the search field + new-recording
    /// mic) with the full-width filter-pill row docked beneath it.
    ///
    /// This replaces the old bespoke masthead so the Dictations / Library
    /// screen matches every other Scope surface (Models, Screenshots).
    /// The filter pills stay as their own full-width row because they
    /// carry the ⌘-hold glyph badges and an underline-selected treatment
    /// that doesn't compress into the inline trailing slot — same call
    /// ScreenshotsScreen makes for controls that don't fit inline.
    @ViewBuilder
    private var topComponent: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Same field as the Settings and Workflows columns. The count
            // lives in the bucket header and the list footer.
            ColumnSearchField(
                prompt: "Filter library",
                query: $searchText,
                focus: $searchFieldFocused
            )
            .onReceive(NotificationCenter.default.publisher(for: .focusLibrarySearch)) { _ in
                searchFieldFocused = true
            }
            .padding(.horizontal, LibraryRow.gutter)
            filterRow
                .padding(.horizontal, LibraryRow.gutter)
        }
        .padding(.top, Spacing.sm)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) {
            SectionRule(.section)
        }
    }

    private var filterRow: some View {
        let counts = filterCounts()
        // The pills pin their labels with fixedSize, so the ribbon has a hard
        // minimum width that grows with every filter (and every digit in a
        // count). When that minimum exceeds the list column, SwiftUI doesn't
        // wrap or truncate — it overflows the column symmetrically, which is
        // how the library once bled 34pt under the nav rail. ViewThatFits
        // degrades honestly instead: counts go first, labels stay.
        // The last resort scrolls, so the strip can never set the column's
        // width: an overflowing ribbon used to widen the header too, pushing
        // the filter field and mic under the inspector divider.
        return ViewThatFits(in: .horizontal) {
            pillStrip(counts: counts, showCounts: true)
            pillStrip(counts: counts, showCounts: false)
            // Tighter pills before scrolling: a scrolled strip read as
            // clipped ("Capt…") in the default column width.
            pillStrip(counts: counts, showCounts: false, compact: true)
            ScrollView(.horizontal, showsIndicators: false) {
                pillStrip(counts: counts, showCounts: false, compact: true)
            }
        }
    }

    private func pillStrip(counts: FilterCounts, showCounts: Bool, compact: Bool = false) -> some View {
        HStack(spacing: 0) {
            ForEach(RecordingTypeFilter.allCases, id: \.self) { option in
                filterPill(option, count: showCounts ? counts.count(for: option) : nil, compact: compact)
            }
            Spacer(minLength: compact ? 0 : 8)
        }
    }

    private func filterPill(_ option: RecordingTypeFilter, count: Int?, compact: Bool = false) -> some View {
        let isSelected = typeFilter == option
        return Button {
            typeFilter = option
        } label: {
            HStack(spacing: 5) {
                Text(option.label)
                    .font(TextRole.rowTitle.font(weight: isSelected ? .semibold : .medium))
                    // Keep the label on one line at its intrinsic width — the
                    // HStack otherwise compresses the longest pill
                    // ("Dictations") until its trailing letter wraps.
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundColor(
                        isSelected
                            ? Ink.primary
                            : Ink.muted
                    )
                if let count {
                    Text(count.formatted())
                        .font(TextRole.caption.font().monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundColor(Ink.faint)
                }
            }
            .padding(.horizontal, compact ? 4 : 7)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Ink.wash : Color.clear)
            )
            .overlay(alignment: .topTrailing) {
                // ⌘-hold badge. `All` deliberately has no shortcut (⌘A
                // is the standard Select All binding); everywhere else
                // the chip gets a ⌘+letter glyph that fades in while
                // the user holds the command key.
                if cmdHeld, let letter = option.cmdShortcutLetter {
                    CmdGlyphBadge(letter: letter)
                        .offset(x: 8, y: -6)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Filter ribbon — Patch Bay (brass LED dots, no container)

    // MARK: - Recordings list

    private var recordingsList: some View {
        // Grouping is built on TalkieMediaIndex's actor when the database
        // snapshot arrives. Body evaluation only traverses stable sections.
        let groups = viewModel.libraryPresentation.groups
        let prefetchIDs = Set(viewModel.recordings.suffix(8).map(\.id))

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                    ForEach(groups, id: \.bucket) { group in
                        LibraryBucketHeader(bucket: group.bucket, count: group.items.count)
                        ForEach(group.items) { recording in
                            LibraryRow(
                                recording: recording,
                                isSelected: selectedRecordingIDs.contains(recording.id),
                                shortcutNumber: cmdHeld ? firstNineShortcuts[recording.id] : nil,
                                mediaSnapshot: viewModel.mediaSnapshots[recording.id],
                                onSelect: { rowTapped(recording) }
                            )
                            .id(recording.id)
                            .overlay(alignment: .top) {
                                if recording.id != group.items.first?.id {
                                    SectionRule(.row)
                                }
                            }
                            .onAppear {
                                if prefetchIDs.contains(recording.id) {
                                    Task { await viewModel.loadNextPage() }
                                }
                            }
                            .contextMenu {
                                rowContextMenu(for: recording)
                            }
                        }
                    }

                    paginationFooter
                }
            }
            .onChange(of: pendingScrollID) { _, id in
                guard let id else { return }
                pendingScrollID = nil
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private func rowContextMenu(for recording: TalkieObject) -> some View {
        if let screenshot = recording.screenshots.first {
            ForEach(WorkflowService.shared.workflowsAccepting(recording.type, assetKind: .screenshot, surface: .captureContextMenu)) { workflow in
                Button {
                    pendingCaptureWorkflow = CaptureWorkflowSelection(workflow: workflow, recording: recording, screenshotFilename: screenshot.filename)
                } label: {
                    Label(workflow.name, systemImage: workflow.icon)
                }
            }
            Divider()
        }

        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(recording.text ?? "", forType: .string)
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
        }

        if let text = recording.text, !text.isEmpty {
            Button {
                navigationState.navigateToCompose(withText: text, sourceRecordingId: recording.id)
            } label: {
                Label("Open in Compose", systemImage: "square.and.pencil")
            }
        }

        if recording.isMemo && recording.hasAudio {
            Button {
                MemoRecordingController.shared.startContinuingMemo(memoId: recording.id)
            } label: {
                Label("Continue Memo", systemImage: "mic.badge.plus")
            }
        }

        Divider()

        if recording.type == .dictation {
            Button {
                Task { await viewModel.promoteToMemo(recording) }
            } label: {
                Label("Promote to Memo", systemImage: "arrow.up.doc")
            }
        }

        Button {
            let text = recording.text ?? ""
            let picker = NSSharingServicePicker(items: [text])
            if let window = NSApp.keyWindow, let contentView = window.contentView {
                picker.show(relativeTo: .zero, of: contentView, preferredEdge: .minY)
            }
        } label: {
            Label("Share...", systemImage: "square.and.arrow.up")
        }

        if recording.hasAudio {
            Divider()

            Menu {
                Section("Parakeet") {
                    Button("V3 (25 languages, fast)") {
                        retranscribeRecording(recording, modelId: "parakeet:v3")
                    }
                    Button("V2 (English, most accurate)") {
                        retranscribeRecording(recording, modelId: "parakeet:v2")
                    }
                }
                Section("Whisper") {
                    Button("Small (balanced)") {
                        retranscribeRecording(recording, modelId: "whisper:openai_whisper-small")
                    }
                    Button("Large V3 (best quality)") {
                        retranscribeRecording(recording, modelId: "whisper:distil-whisper_distil-large-v3")
                    }
                }
            } label: {
                if retranscribingIDs.contains(recording.id) {
                    Label("Retranscribing...", systemImage: "waveform")
                } else {
                    Label("Retranscribe...", systemImage: "arrow.clockwise")
                }
            }
            .disabled(retranscribingIDs.contains(recording.id))
        }

        Divider()

        Button(role: .destructive) {
            Task {
                await viewModel.deleteRecording(recording)
                selectedRecordingIDs.remove(recording.id)
            }
        } label: {
            Label("Delete", systemImage: "trash")
        }

        if let imageURL = markupImageURL(for: recording) {
            Button {
                openMarkupImage(imageURL, for: recording)
            } label: {
                Label("Open in Markup", systemImage: "sparkles.rectangle.stack")
            }
        }
    }

    private func retranscribeRecording(_ recording: TalkieObject, modelId: String) {
        retranscribingIDs.insert(recording.id)

        Task {
            do {
                Log(.transcription).info("Retranscribe: Starting for \(recording.id.uuidString.prefix(8)) with model \(modelId)")

                let newTranscript = try await RecordingRetranscriptionService.shared.retranscribe(
                    recording,
                    modelId: modelId
                )

                Log(.transcription).info("Retranscribe: Got transcript (\(newTranscript.count) chars)")

                await viewModel.loadRecordings()
                Log(.database).info("Retranscribe: Reloaded recordings list")

                _ = await MainActor.run {
                    retranscribingIDs.remove(recording.id)
                }
            } catch {
                Log(.database).error("Retranscribe failed: \(error.localizedDescription)")
                await RecordingRetranscriptionService.shared.persistFailureState(
                    for: recording,
                    errorMessage: error.localizedDescription
                )
                _ = await MainActor.run {
                    retranscribingIDs.remove(recording.id)
                }
            }
        }
    }

    private func markupImageURL(for recording: TalkieObject) -> URL? {
        guard case .image(let url) = viewModel.mediaSnapshots[recording.id]?.primaryMedia else {
            return nil
        }
        return url
    }

    /// Row tap routing: a click selects into the inspector — for captures
    /// that's the native CaptureDetailView, which is fast to show and
    /// to step through. The immersive markup editor is an explicit step:
    /// double-click an image row (`rowDoubleTapped`), the context menu, or
    /// the viewer's Markup action.
    private func rowTapped(_ recording: TalkieObject) {
        let event = NSApp.currentEvent
        let modifiers = event?.modifierFlags ?? []
        if event?.clickCount == 2, !modifiers.contains(.command), !modifiers.contains(.shift) {
            // The row Button fires on each click; the second reports 2.
            rowDoubleTapped(recording)
        } else if modifiers.contains(.command) {
            if selectedRecordingIDs.contains(recording.id) {
                selectedRecordingIDs.remove(recording.id)
            } else {
                selectedRecordingIDs.insert(recording.id)
            }
        } else if modifiers.contains(.shift),
                  let anchor = viewModel.recordings.firstIndex(where: { selectedRecordingIDs.contains($0.id) }),
                  let target = viewModel.recordings.firstIndex(where: { $0.id == recording.id }) {
            selectedRecordingIDs.formUnion(viewModel.recordings[min(anchor, target)...max(anchor, target)].map(\.id))
        } else {
            selectRecording(recording.id)
        }
    }

    private func rowDoubleTapped(_ recording: TalkieObject) {
        guard let imageURL = markupImageURL(for: recording) else { return }
        openMarkupImage(imageURL, for: recording)
    }

    private func openMarkupImage(_ imageURL: URL, for recording: TalkieObject) {
        selectRecording(recording.id, revealInspector: false)
        CaptureMarkupCoordinator.shared.pendingMode = .markup
        markupURL = imageURL
    }

    @ViewBuilder
    private var paginationFooter: some View {
        if viewModel.isLoadingNextPage {
            HStack(spacing: 8) {
                BrailleSpinner(size: 10, speed: 0.10)
                    .foregroundStyle(Ink.faint)
                Text("Loading more")
                    .font(TypeScale.chrome)
                    .foregroundStyle(Ink.faint)
                Text("\(viewModel.displayedCount.formatted()) of \(viewModel.totalCount.formatted())")
                    .font(TypeScale.chromeValue)
                    .foregroundStyle(Ink.faint.opacity(0.7))
            }
            .padding(.vertical, 16)
            .padding(.horizontal, LibraryRow.gutter)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
        } else if viewModel.hasMorePages {
            Button {
                Task { await viewModel.loadNextPage() }
            } label: {
                HStack(spacing: 8) {
                    PhosphorDot(color: Ink.faint, size: 5)
                    Text("Load more")
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.faint)
                    Text("\(viewModel.displayedCount.formatted()) of \(viewModel.totalCount.formatted())")
                        .font(TypeScale.chromeValue)
                        .foregroundStyle(Ink.faint.opacity(0.7))
                }
                .padding(.vertical, 16)
                .padding(.horizontal, LibraryRow.gutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .transition(.opacity)
        }
    }

    // MARK: - States

    private var loadingState: some View {
        // Skeleton rows that mirror the real list layout (channel
        // letter, title slug, meta block). Reads as "library is
        // arriving" rather than the blank slate it used to be.
        VStack(spacing: 0) {
            ForEach(0..<8, id: \.self) { _ in
                LibraryRowSkeleton()
                ThemedScopeRule(.row)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading library")
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .stroke(Stroke.normal, lineWidth: 0.5)
                    .frame(width: 48, height: 48)
                PhosphorDot(color: Accent.solid.opacity(0.7), size: 8)
            }
            Text("No recordings")
                .font(TypeScale.eyebrow)
                .foregroundStyle(Ink.faint)
            Text(emptyStateSubtitle)
                .font(.system(size: 12))
                .foregroundStyle(Ink.subtle)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyStateSubtitle: String {
        if !searchText.isEmpty { return "No matches for \"\(searchText)\"." }
        return "No items in this view."
    }

    // MARK: - Footer bar

    private var footerBar: some View {
        HStack(spacing: 12) {
            Text("\(viewModel.displayedCount.formatted()) of \(viewModel.totalCount.formatted()) shown")
                .font(TypeScale.chrome)
                .foregroundStyle(Ink.subtle)
            Spacer()
            if selectedRecordingIDs.count > 0 {
                Text("\(selectedRecordingIDs.count.formatted()) selected")
                    .font(TypeScale.chrome)
                    .foregroundStyle(Accent.solid)
            }
        }
        .padding(.horizontal, LibraryRow.gutter)
        .frame(height: TalkieShellMetrics.footerHeight)
        .overlay(alignment: .top) {
            SectionRule(.section)
        }
    }

    // MARK: - Inspector column

    private var inspectorColumn: some View {
        // The readout "bay" (dashboard-style stats card with phosphor
        // chrome) has been removed — it competed with the editorial
        // document framing the studio mock established and the user
        // (rightly) called it "the stupid and ugly bay". The detail
        // pane now goes straight to the document: TalkieView when a
        // recording is selected, a quiet editorial empty state when
        // nothing's selected.
        Group {
            if selectedRecordingIDs.count > 1 {
                MultiSelectInspector(
                    count: selectedRecordingIDs.count,
                    itemName: "recordings",
                    onClearSelection: { clearSelection() }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let recording = selectedRecording {
                // Branch detail chrome on item kind so notes/captures
                // don't inherit the memo's audio readout + player rail
                // (the "bootleg composed view" the studio brief flagged).
                Group {
                    switch recording.type {
                    case .note:
                        NoteDetailView(
                            note: recording,
                            onDelete: {
                                selectedRecordingIDs.remove(recording.id)
                                closeCompactInspector()
                            }
                        )
                    case .capture, .selection:
                        // Selections are text-content captures (Quick
                        // Selection grabs a passage). Same chrome as a
                        // screenshot capture; the hero branches on
                        // content.
                        CaptureDetailView(
                            capture: recording,
                            onDelete: {
                                selectedRecordingIDs.remove(recording.id)
                                closeCompactInspector()
                            }
                        )
                    default:
                        TalkieView(recording: recording, onDelete: {
                            Task { await viewModel.deleteRecording(recording) }
                            selectedRecordingIDs.remove(recording.id)
                            closeCompactInspector()
                        })
                    }
                }
                .id(recording.id)
            } else {
                LibraryEmptyState(
                    items: viewModel.libraryPresentation.latestDayItems,
                    week: viewModel.libraryPresentation.weekActivity,
                    day: viewModel.libraryPresentation.latestDay,
                    libraryCount: viewModel.recordings.count,
                    mediaSnapshots: viewModel.mediaSnapshots,
                    filter: typeFilter,
                    onSelectRecording: { id in selectRecording(id) }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

// MARK: - Compact inspector sheet

private struct CompactInspectorSlideSheet<Content: View>: View {
    let availableSize: CGSize
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content

    private var usesBottomSheet: Bool {
        availableSize.width < 620
    }

    private var panelWidth: CGFloat {
        let maxAvailable = max(360, availableSize.width - 36)
        return min(760, min(maxAvailable, max(560, availableSize.width * 0.82)))
    }

    private var panelHeight: CGFloat {
        let maxAvailable = max(360, availableSize.height - 28)
        return min(maxAvailable, max(420, availableSize.height * 0.84))
    }

    var body: some View {
        ZStack {
            Button(action: onDismiss) {
                Color.black.opacity(0.12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close details")

            if usesBottomSheet {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    panel
                        .frame(height: panelHeight)
                }
            } else {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    panel
                        .frame(width: panelWidth)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand(perform: onDismiss)
    }

    private var panel: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ThemedScopeCanvas.canvas)
            .clipShape(RoundedRectangle(cornerRadius: usesBottomSheet ? 8 : 0))
            .overlay(edgeRule, alignment: usesBottomSheet ? .top : .leading)
            .overlay(closeButton, alignment: .topTrailing)
            .shadow(
                color: Color.black.opacity(usesBottomSheet ? 0.18 : 0.16),
                radius: usesBottomSheet ? 20 : 28,
                x: usesBottomSheet ? 0 : -10,
                y: usesBottomSheet ? -8 : 0
            )
    }

    @ViewBuilder
    private var edgeRule: some View {
        if usesBottomSheet {
            Rectangle()
                .fill(ThemedScopeEdge.normal)
                .frame(height: 1)
        } else {
            Rectangle()
                .fill(ThemedScopeEdge.normal)
                .frame(width: 1)
        }
    }

    private var closeButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ThemedScopeInk.subtle)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(ThemedScopeCanvas.surface.opacity(0.92))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(ThemedScopeEdge.faint, lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
        .help("Close details")
        .padding(12)
    }
}

// MARK: - Resizable split layout
//
// During an active drag the list keeps its committed width — the list,
// LazyVStack rows, and inspector never relayout per drag tick. A ghost
// indicator line floats at the drag position to preview where the
// boundary will land; on release the committed width snaps to the
// preview and the list redraws exactly once.
//
// Drag state lives in this dedicated subview so the parent
// `LibraryView.body` (and its captures) doesn't re-evaluate on
// every drag tick either — same isolation as the sidebar resize work.

private struct LibrarySplitLayout<List: View, Inspector: View>: View {
    @Binding var committedListWidth: Double
    let availableWidth: CGFloat
    let minListWidth: CGFloat
    let inspectorMinWidth: CGFloat
    @ViewBuilder let list: () -> List
    @ViewBuilder let inspector: () -> Inspector

    /// Cursor x-position during an active drag (measured from leading
    /// edge of the split). `nil` when not dragging. The ghost indicator
    /// reads this; the list/inspector frames intentionally do not.
    @State private var dragX: CGFloat?
    @State private var isHovering = false

    private var committedWidth: CGFloat {
        let maxList = max(minListWidth, availableWidth - inspectorMinWidth)
        return min(maxList, max(minListWidth, CGFloat(committedListWidth)))
    }

    private var clampedDragX: CGFloat? {
        guard let dragX else { return nil }
        let maxList = max(minListWidth, availableWidth - inspectorMinWidth)
        return min(maxList, max(minListWidth, dragX))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                list()
                    // Leading + clipped: content that cannot compress to the
                    // committed width loses its right edge inside the column
                    // instead of silently overflowing under the nav rail on
                    // one side and the inspector on the other.
                    .frame(width: committedWidth, alignment: .leading)
                    .clipped()
                divider
                inspector()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let ghostX = clampedDragX {
                Rectangle()
                    .fill(Accent.solid.opacity(0.55))
                    .frame(width: 2)
                    .offset(x: ghostX - 1)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
    }

    private var divider: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill(isHovering || dragX != nil ? Stroke.normal : Stroke.faint)
                .frame(width: 1)
                .animation(.easeOut(duration: 0.12), value: isHovering)
        }
        .frame(width: 6)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    dragX = committedWidth + value.translation.width
                }
                .onEnded { _ in
                    if let final = clampedDragX {
                        committedListWidth = Double(final)
                    }
                    dragX = nil
                }
        )
    }
}

// MARK: - Number helpers

private extension Int {
    /// "12345" → "12,345" using the user's locale. Used by Broadcast
    /// presentations where big word counts read better with a separator.
    var formattedWithSeparator: String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: self)) ?? "\(self)"
    }
}

// MARK: - Loading skeleton
//
// Single row mock that matches the real row layout so the
// transition from skeleton → real list is a fade rather than a
// reshuffle. Pulses subtly to read as "live".

private struct LibraryRowSkeleton: View {
    @State private var dimmed = false

    var body: some View {
        HStack(spacing: 14) {
            // Channel column (one letter wide)
            RoundedRectangle(cornerRadius: 2)
                .fill(Stroke.subtle)
                .frame(width: 14, height: 12)

            // Title + meta column
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Stroke.subtle)
                    .frame(width: titleWidth, height: 11)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Stroke.faint)
                    .frame(width: 110, height: 8)
            }

            Spacer(minLength: 12)

            // Right-side detail block (sparkline-or-meta width)
            RoundedRectangle(cornerRadius: 2)
                .fill(Stroke.faint)
                .frame(width: 48, height: 10)
        }
        .padding(.horizontal, 16)
        // Same fixed height as a real row, so the list doesn't jump as
        // skeletons are replaced by content.
        .frame(height: LibraryRow.rowHeight)
        .opacity(dimmed ? 0.6 : 0.85)
        // Scoped to this row: a repeating `withAnimation` in onAppear tags
        // the whole pass, so the list column settling around it pulses too.
        .animation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true), value: dimmed)
        .onAppear { dimmed = true }
    }

    /// Vary the title width subtly across rows so the skeleton block
    /// doesn't read as eight identical bars.
    private var titleWidth: CGFloat {
        let widths: [CGFloat] = [180, 220, 150, 240, 200, 130, 210, 170]
        return widths.randomElement() ?? 200
    }
}

// MARK: - RecordingTypeFilter cmd binding

private extension RecordingTypeFilter {
    /// Letter shown inside the ⌘-hold badge for this filter. `All` is
    /// intentionally nil — ⌘A is the standard Select All binding and
    /// we don't override it.
    var cmdShortcutLetter: String? {
        switch self {
        case .all: return nil
        case .memos: return "M"
        case .meetings: return "E"
        case .dictations: return "D"
        case .captures: return "C"
        // ⌘N is reserved for File > New Window globally.
        case .notes: return nil
        }
    }
}


private struct CaptureWorkflowSelection: Identifiable {
    let id = UUID()
    let workflow: Workflow
    let recording: TalkieObject
    let screenshotFilename: String
}

/// Shared invocation and review surface for Library and the capture inspector.
struct CaptureWorkflowReviewSheet: View {
    let workflow: Workflow
    let recording: TalkieObject
    let screenshotFilename: String?
    @Environment(\.dismiss) private var dismiss
    @State private var parameters: [String: String] = [:]
    @State private var result: String?
    @State private var errorMessage: String?
    @State private var isRunning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(workflow.name, systemImage: workflow.icon)
                    .font(Theme.current.typeSectionTitle)
                Spacer()
                Button("Done") { dismiss() }.disabled(isRunning)
            }
            Text(screenshotFilename ?? recording.displayTitle)
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
                .lineLimit(2)
                .textSelection(.enabled)
            if let result {
                Text("Review result").font(Theme.current.typeSectionTitle)
                ScrollView {
                    Text(result).font(Theme.current.typeBody)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("Back to inputs") { self.result = nil }
                    Spacer()
                    Button("Copy result") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result, forType: .string)
                    }
                }
            } else {
                ForEach(workflow.definition.inputs.parameters, id: \.key) { parameter in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(parameter.label).font(Theme.current.typeBody)
                        TextField(parameter.required ? "Required" : "Optional", text: Binding(
                            get: { parameters[parameter.key] ?? parameter.defaultValue ?? "" },
                            set: { parameters[parameter.key] = $0 }
                        ), axis: .vertical)
                        .lineLimit(3...8)
                        .textFieldStyle(.roundedBorder)
                    }
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Text("Runs are saved in workflow history. Review the result before copying.")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                HStack {
                    if isRunning { ProgressView().controlSize(.small); Text("Running…") }
                    Spacer()
                    Button("Run") { run() }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunning)
                }
            }
        }
        .padding(24)
        .frame(width: 680, height: 480)
        .background(Theme.current.background)
        .interactiveDismissDisabled(isRunning)
    }

    private func run() {
        isRunning = true
        errorMessage = nil
        Task { @MainActor in
            defer { isRunning = false }
            do {
                let response = try await WorkflowDomainAPI.run(id: workflow.id, request: .init(
                    recordingId: recording.id, runId: UUID(), parameters: parameters,
                    selectedScreenshotFilename: screenshotFilename
                ))
                result = response.outputs["result"]
                    ?? workflow.definition.steps.reversed().compactMap { response.outputs[$0.outputKey] }.first
                    ?? "Workflow completed without a text result."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
