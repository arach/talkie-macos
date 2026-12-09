import AppKit
import SwiftUI
import TalkieKit

/// Only this small subtree reads navigation state. Activating Home must not
/// invalidate its content layout merely to enable keyboard commands.
private struct HomeActivationObserver<Shortcuts: View>: View {
    @Binding var selectedSection: NavigationSection?
    @Binding var markupURL: URL?
    let shortcuts: Shortcuts
    let onChange: (Bool) -> Void
    let onMarkupChange: () -> Void

    var body: some View {
        Group {
            if selectedSection == .home && markupURL == nil { shortcuts }
        }
        .onChange(of: selectedSection) { _, section in onChange(section == .home) }
        .onChange(of: markupURL, onMarkupChange)
        .task(id: markupURL) {
            if selectedSection == .home && markupURL == nil {
                await Task.yield()
                #if DEBUG
                FrameRateMonitor.shared.markNavigationShellVisible(section: "Home", source: "Home.captureBack")
                #endif
            }
        }
    }
}

struct HomeView: View {
    @Environment(\.navigationState) private var navigation
    var presentation: HomeRowPresentation = .current
    @State private var actionError: String?

    @Binding var selectedSection: NavigationSection?
    var onStartRecording: () -> Void = {}

    @State private var homeData = HomeDataStore.shared
    @State private var screenshotTray = ScreenshotTray.shared
    @State private var workflowExecutor = WorkflowExecutor.shared
    /// Built explicitly by `refreshRecentCaptures()`; `body` never touches disk.
    @State private var recentCaptures: [HomeCapture] = []
    @State private var markupURL: URL?
    /// Sticky: set to the newest meeting on load, changed only by a click.
    @State private var selectedMeetingID: UUID?
    @State private var filter: HomeFilter = .all
    @State private var isCommandKeyHeld = false
    @State private var commandEventMonitor: Any?
    @AppStorage("home.inspectorWidth") private var storedInspectorWidth: Double = Double(HomeView.inspectorWidth)
    @State private var inspectorDragWidth: CGFloat?
    @State private var isInspectorEdgeHovered = false

    private var isActive: Bool { selectedSection == .home }
    private var snapshot: TalkieHomeSnapshot { homeData.snapshot }

    private static let meetingLimit = 4
    static let inspectorWidth: CGFloat = 340
    private static let inspectorRange: ClosedRange<CGFloat> = 260...520

    private var committedInspectorWidth: CGFloat {
        min(max(CGFloat(storedInspectorWidth), Self.inspectorRange.lowerBound), Self.inspectorRange.upperBound)
    }

    var body: some View {
        #if DEBUG
        let _ = FrameRateMonitor.shared.recordBodyAccess("HomeView")
        #endif
        let items = activityItems
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                activityPane(items)
                HomeInspector(
                    snapshot: snapshot,
                    meetings: homeData.meetings,
                    isLoaded: homeData.isLoaded,
                    workflowRuns: workflowExecutor.homeRecentSuccessfulRuns,
                    successfulWorkflowRunsToday: workflowExecutor.homeSuccessfulRunsTodayCount,
                    width: committedInspectorWidth,
                    selectedMeetingID: $selectedMeetingID
                )
                    .frame(width: committedInspectorWidth)
                    .overlay(alignment: .leading) { inspectorEdge }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Surface.canvas)
        .environment(\.isCommandKeyHeld, isCommandKeyHeld)
        .background {
            HomeActivationObserver(
                selectedSection: $selectedSection,
                markupURL: $markupURL,
                shortcuts: commandShortcutBindings(items),
                onChange: handleActivation,
                onMarkupChange: handleMarkupChange
            )
        }
        .onAppear { if isActive { startCommandMonitor() } }
        .onDisappear { stopCommandMonitor() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in resetCommandKeyHeld() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in resetCommandKeyHeld() }
        .captureMarkupHost(url: $markupURL)
        .alert("Couldn’t complete action", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .task {
            await homeData.start()
            await workflowExecutor.refreshHomeHistory()
        }
        .task(id: recentCaptureRefreshKey) { refreshRecentCaptures() }
        .onChange(of: homeData.meetings, initial: true) {
            let visible = homeData.meetings.prefix(Self.meetingLimit)
            if !visible.contains(where: { $0.id == selectedMeetingID }) {
                selectedMeetingID = visible.first?.id
            }
        }
    }

    private var actions: HomeActions {
        HomeActions(navigation: navigation, reportError: { actionError = $0 })
    }

    private var activityItems: [HomeActivityItem] {
        HomeActivityBuilder(actions: actions, presentation: presentation, openCapture: openRecentCapture)
            .items(snapshot: snapshot, meetings: homeData.meetings, captures: recentCaptures, filter: filter)
    }

    private func activityPane(_ items: [HomeActivityItem]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(HomeFilter.allCases) { option in
                    HomeFilterTab(label: option.rawValue, isOn: filter == option) { filter = option }
                }
                Spacer(minLength: 12)
                HomeLinkButton(link: HomeSectionLink(label: "Library", shortcut: "M") {
                    navigation.navigate(to: .recordings)
                })
            }
            // Tab labels carry 10pt of their own padding; the text lands on the gutter.
            .padding(.leading, Gutter.column - 10)
            .padding(.trailing, Gutter.column)
            .frame(height: 30)
            .background(Surface.canvasAlt)
            Hairline()

            if homeData.isLoaded && items.isEmpty {
                HomeActivityTable(items: [], presentation: presentation, starters: starters, emptyNote: emptyNote)
            } else {
                HomeActivityTable(items: items, presentation: presentation)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// What to offer when the current tab has nothing: the way to make one.
    private var starters: [HomeStarter] {
        let all = [
            HomeStarter(kind: .dictation, label: "Dictate into any app", keys: "⌃⇧⌘D", action: actions.triggerDictation),
            HomeStarter(kind: .memo, label: "Record a memo", keys: "⌃⇧⌘M", action: onStartRecording),
            HomeStarter(kind: .note, label: "Write a note", keys: "⌃⇧⌘N", action: actions.createNote),
            HomeStarter(kind: .capture, label: "Capture the screen", keys: "⌃⇧⌘S", action: actions.triggerCapture),
        ]
        return all.filter { filter.admits($0.kind) }
    }

    private var emptyNote: String {
        switch filter {
        case .all: "What you say, record and capture lands here, newest first."
        case .dictations: "No dictations yet. Hold the hotkey in any app and talk."
        case .meetings: "No meetings yet. Talkie records one when a call starts."
        case .memos: "No memos yet."
        case .notes: "No notes yet."
        case .captures: "No captures yet."
        }
    }

    /// Leading edge: hairline at rest, a drag handle on hover. Same ghost
    /// pattern as the dictation inspector: the line previews the new edge
    /// and the column takes the width once, on release.
    private var inspectorEdge: some View {
        let active = isInspectorEdgeHovered || inspectorDragWidth != nil
        return ZStack(alignment: .leading) {
            Hairline(color: active ? Stroke.normal : Stroke.subtle, axis: .vertical)
            if let inspectorDragWidth {
                Rectangle()
                    .fill(Accent.solid.opacity(0.55))
                    .frame(width: 2)
                    .offset(x: committedInspectorWidth - inspectorDragWidth - 1)
                    .allowsHitTesting(false)
            }
            Color.clear
                .frame(width: 7)
                .contentShape(Rectangle())
                .offset(x: -3)
                .onHover { hovering in
                    isInspectorEdgeHovered = hovering
                    if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in
                            let proposed = committedInspectorWidth - value.translation.width
                            inspectorDragWidth = min(max(proposed, Self.inspectorRange.lowerBound), Self.inspectorRange.upperBound)
                        }
                        .onEnded { _ in
                            if let inspectorDragWidth { storedInspectorWidth = Double(inspectorDragWidth) }
                            inspectorDragWidth = nil
                        }
                )
                .onTapGesture(count: 2) { storedInspectorWidth = Double(Self.inspectorWidth) }
        }
        .frame(maxHeight: .infinity)
    }

    private struct RecentCaptureRefreshKey: Hashable {
        let mediaSnapshotRevision: Int
        let trayIDs: [UUID]
    }

    private var recentCaptureRefreshKey: RecentCaptureRefreshKey {
        RecentCaptureRefreshKey(mediaSnapshotRevision: homeData.captureRevision, trayIDs: screenshotTray.items.map(\.id))
    }

    private func refreshRecentCaptures() {
        #if DEBUG
        let isSandboxed = SettingsManager.isSandboxMode
        #else
        let isSandboxed = false
        #endif
        let captures = HomeCaptureBuilder.captures(
            snapshot: snapshot,
            trayItems: screenshotTray.items,
            media: homeData.media,
            screenshotFiles: homeData.screenshotFiles,
            isSandboxed: isSandboxed
        )
        if captures != recentCaptures { recentCaptures = captures }
    }

    private func openRecentCapture(_ item: HomeCapture) {
        guard let url = item.fileURL else { return }
        #if DEBUG
        FrameRateMonitor.shared.beginNavigation(to: "Capture", source: "home-capture")
        #endif
        CaptureMarkupCoordinator.shared.pendingMode = .markup
        markupURL = url
    }

    // MARK: - ⌘ shortcuts

    /// Hidden buttons that do the work behind the badges.
    private func commandShortcutBindings(_ items: [HomeActivityItem]) -> some View {
        let opens = items.prefix(9).map(\.open)
        return Group {
            Button("") { navigation.navigate(to: .recordings) }
                .keyboardShortcut("m", modifiers: [.command])
            Button("") { navigation.navigate(to: .dictations) }
                .keyboardShortcut("d", modifiers: [.command])
            Button("") { navigation.navigate(to: .screenshots) }
                .keyboardShortcut("c", modifiers: [.command])
            Button("") { navigation.navigate(to: .notes) }
                .keyboardShortcut("n", modifiers: [.command])
            ForEach(Array(opens.enumerated()), id: \.offset) { index, open in
                Button("", action: open)
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command])
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }

    private func handleMarkupChange() {
        if isActive && markupURL == nil {
            startCommandMonitor()
            #if DEBUG
            FrameRateMonitor.shared.markNavigationDataVisible(section: "Home", source: "Home.captureBack", detail: "cached=true")
            #endif
        } else {
            stopCommandMonitor()
        }
    }

    private func handleActivation(_ active: Bool) {
        if active {
            if markupURL == nil { startCommandMonitor() }
            #if DEBUG
            if homeData.isLoaded {
                FrameRateMonitor.shared.markNavigationDataVisible(section: "Home", source: "Home.retained", detail: "cached=true")
            }
            #endif
        } else {
            stopCommandMonitor()
            markupURL = nil
        }
    }

    private func startCommandMonitor() {
        stopCommandMonitor()
        isCommandKeyHeld = NSEvent.modifierFlags.contains(.command)
        commandEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            let held = event.modifierFlags.contains(.command)
            if held != isCommandKeyHeld { withAnimation(.easeOut(duration: 0.12)) { isCommandKeyHeld = held } }
            return event
        }
    }

    private func stopCommandMonitor() {
        if let monitor = commandEventMonitor {
            NSEvent.removeMonitor(monitor)
            commandEventMonitor = nil
        }
        isCommandKeyHeld = false
    }

    private func resetCommandKeyHeld() {
        guard isCommandKeyHeld else { return }
        withAnimation(.easeOut(duration: 0.12)) { isCommandKeyHeld = false }
    }
}
