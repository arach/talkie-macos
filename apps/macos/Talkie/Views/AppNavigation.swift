//
//  AppNavigation.swift
//  Talkie macOS
//
//  Main app navigation with a custom self-sized sidebar rail.
//
//  Sidebar has 3 display states:
//    State 0 — Hidden: custom sidebar removed from the leading column
//    State 1 — Compact: fixed icon rail, accent bar + fixed-position icons
//    State 2 — Expanded: icon rail + independent label column, wordmark + section headers
//
//  Design principle: Icons stay at the SAME X position between State 1 and State 2.
//  Only the label text area appears/disappears. The Talkie logo fills the accent+icon
//  zone, and the wordmark aligns with section label text.
//

import AppKit
import SwiftUI
import HudsonShell
import HudsonUI
import UniformTypeIdentifiers
import TalkieKit

private let appNavigationLog = Log(.ui)

extension NSNotification.Name {
    static let navigateToSettings = NSNotification.Name("navigateToSettings")
    static let navigateToAgentSettings = NSNotification.Name("navigateToAgentSettings")
    static let navigateToEngineMonitor = NSNotification.Name("navigateToEngineMonitor")
    static let navigateToAgentMonitor = NSNotification.Name("navigateToAgentMonitor")

    @available(*, deprecated, renamed: "navigateToAgentSettings")
    static let navigateToLiveSettings = navigateToAgentSettings

    @available(*, deprecated, renamed: "navigateToAgentMonitor")
    static let navigateToLiveMonitor = navigateToAgentMonitor

    #if DEBUG
    static let debugNavigate = NSNotification.Name("debugNavigate")
    #endif
}

enum NavigationSection: Hashable {
    case home           // Main Talkie home/dashboard
    case drafts         // Quick text editing with voice dictation and AI polish (was scratchPad)
    case markdownStudio // Talkie Markdown — embedded markdown dictation editor (shared TalkieKit surface)
    case notes          // Standalone notes (screenshots, text snippets)
    case allMemos       // All Memos view (unified components)
    case recordings     // Unified recordings view (memos + dictations from recordings table)
    case liveDashboard  // Live home/insights view
    case dictations     // Dictations list (unified recordings UI, dictation filter)
    case aiResults
    case workflows
    case activityLog
    case contextRules   // Style: cleanup, per-app behavior, after-recording buttons
    case dictionary     // Dictionary: word and phrase replacements
    case systemConsole
    case screenshots
    case pendingActions
    case recentlyDeleted  // Restore or permanently delete soft-deleted memos / notes
    case talkieService  // Accessible via engine icon click, not in sidebar
    case talkieLiveMonitor  // Accessible via live icon click, not in sidebar
    case models
    case allowedCommands
    case smartFolder(String)

    case settings       // Settings with 3-column layout (sidebar + subsections + content)

    #if DEBUG
    // Design God Mode sections (only visible when DesignModeManager.shared.isEnabled)
    case designHome       // Design system token reference
    case designAudit      // Design system compliance audit
    case designComponents // Component library showcase
    #endif
}

extension NavigationSection {
    var perfName: String {
        switch self {
        case .home: return "Home"
        case .drafts: return "Compose"
        case .markdownStudio: return "Editor"
        case .notes: return "Notes"
        case .allMemos: return "AllMemos"
        case .recordings: return "Library"
        case .liveDashboard: return "LiveDashboard"
        case .dictations: return "Dictations"
        case .aiResults: return "AIResults"
        case .workflows: return "Workflows"
        case .activityLog: return "ActivityLog"
        case .systemConsole: return "Terminals"
        case .screenshots: return "Markup"
        case .pendingActions: return "PendingActions"
        case .recentlyDeleted: return "RecentlyDeleted"
        case .talkieService: return "TalkieService"
        case .talkieLiveMonitor: return "TalkieAgentMonitor"
        case .models: return "Models"
        case .allowedCommands: return "AllowedCommands"
        case .contextRules: return "Dictionary"
        case .dictionary: return "Dictionary"
        case .smartFolder(let name): return "SmartFolder:\(name)"
        case .settings: return "Settings"
        #if DEBUG
        case .designHome: return "DesignHome"
        case .designAudit: return "DesignAudit"
        case .designComponents: return "DesignComponents"
        #endif
        }
    }
}

struct AppNavigation: View {
    @Environment(\.navigationState) private var nav
    @Environment(\.controlActiveState) private var controlActiveState

    // GRDB-backed ViewModel for memo data
    private var memosVM: MemosViewModel { MemosViewModel.shared }

    // Singletons - observe remote data
    private let settings = SettingsManager.shared
    private let pendingActionsManager = PendingActionsManager.shared
    private let workflowService = WorkflowService.shared

    // The window's NavigationState owns selection. Bindings route writes through
    // its history in the same event that changes the destination.
    private var selectedSection: NavigationSection? {
        get { nav.selectedSection }
        nonmutating set {
            guard newValue != nav.selectedSection else { return }
            if let newValue { nav.navigateFromUI(to: newValue) }
            else { nav.selectedSection = nil }
        }
    }

    private var sectionSelection: Binding<NavigationSection?> {
        Binding(get: { selectedSection }, set: { selectedSection = $0 })
    }

    private var selectedSettingsSection: SettingsSection {
        get { nav.settingsSection }
        nonmutating set { nav.settingsSection = newValue }
    }

    private var settingsSelection: Binding<SettingsSection> {
        Binding(get: { selectedSettingsSection }, set: { selectedSettingsSection = $0 })
    }

    private let initialSection: NavigationSection?
    private let initialSettingsSection: SettingsSection?
    @State private var didApplyInitialSelection = false

    // Local presentation and editor selection.
    @State private var selectedMemo: VoiceMemo?
    @State private var selectedWorkflowID: UUID?
    @State private var editingWorkflow: WorkflowDefinition?
    /// The open settings pane's own name, handed up by the pane.
    @State private var pagePaneTitle: String?
    @State private var searchText = ""

    /// Code workspace metadata remains canonical in WorkflowService. Keeping
    /// only the selected identity in local state lets file/API edits refresh
    /// the active native and web surfaces even though definitions compare by ID.
    private var selectedCodeWorkflow: WorkflowDefinition? {
        guard let selectedWorkflowID,
              let definition = workflowService.workflow(byID: selectedWorkflowID)?.definition,
              definition.codeWorkspace != nil else { return nil }
        return definition
    }

    // Cached counts for badge display
    @State private var cachedErrorCount: Int = 0
    @State private var cachedWorkflowCount: Int = 0

    // Shared visibility state for the content column and its existing controls.
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @AppStorage("contentColumn.workflows.width") private var workflowsWidth = 300.0
    @AppStorage("contentColumn.library.width") private var libraryWidth = 320.0
    @AppStorage("contentColumn.settings.width") private var settingsWidth = 160.0

    // Sidebar display mode
    @AppStorage("app.sidebar.iconsOnly") private var appSidebarIconsOnly = true
    @State private var didPrepareConsoleRegistry = false
    @State private var sidebarTooltipState = SidebarTooltipState()
    @AppStorage("sidebar.expandedLabelWidth") private var storedExpandedLabelWidth: Double = Double(SidebarLayout.labelWidth)
    @State private var expandedLabelWidth: Double
    @AppStorage(SidebarStyleStorage.surfaceKey) private var surfaceStyleRaw = SidebarSurfaceStyle.default.rawValue
    @AppStorage(SidebarStyleStorage.indicatorKey) private var indicatorStyleRaw = SidebarIndicatorStyle.default.rawValue
    @AppStorage(SidebarStyleStorage.iconKey) private var iconStyleRaw = SidebarIconStyle.default.rawValue
    @AppStorage(SidebarStyleStorage.motionKey) private var motionStyleRaw = SidebarMotionStyle.default.rawValue
    @Environment(\.talkieTrafficLightTrailingEdge) private var trafficLightTrailingEdge
    /// Stage-card preview: the card's leading edge, for the header above it.
    @State private var stageLeadingEdge: CGFloat = 0
    @AppStorage(SidebarStyleStorage.effectKey) private var effectStyleRaw = SidebarEffectStyle.inset.rawValue
    private static let sidebarMinLabelWidth: Double = 80
    private static let sidebarMaxLabelWidth: Double = 220
    private static let sidebarResizeActivationDistance: CGFloat = 6
    private static let sidebarCollapseLabelWidth: Double = 44

    private static func clampedSidebarLabelWidth(_ width: Double) -> Double {
        min(sidebarMaxLabelWidth, max(sidebarMinLabelWidth, width))
    }

    private var sidebarOverlay: ThemeOverlay.Sidebar? {
        ThemeOverlayStore.shared.overlay?.sidebar
    }

    private var sidebarStyle: SidebarStyle {
        SidebarStyle(
            surface: SidebarSurfaceStyle(rawValue: surfaceStyleRaw) ?? .default,
            // Scope selects edge to edge with a flat leading bar; the
            // stored indicator style is the other themes' choice.
            indicator: .edge,
            icon: SidebarIconStyle(rawValue: iconStyleRaw) ?? .default,
            motion: SidebarMotionStyle(rawValue: motionStyleRaw) ?? .default,
            effect: SidebarEffectStyle(rawValue: effectStyleRaw) ?? .inset,
            surfaceOpacity: sidebarOverlay?.opacity ?? SidebarStyle.default.surfaceOpacity,
            translucency: sidebarOverlay?.translucency ?? SidebarStyle.default.translucency,
            blur: sidebarOverlay?.blur ?? SidebarStyle.default.blur,
            material: sidebarOverlay?.resolvedMaterial ?? SidebarStyle.default.material,
            tint: sidebarOverlay?.resolvedTint,
            tintOpacity: sidebarOverlay?.tintOpacity ?? SidebarStyle.default.tintOpacity,
            borderOpacity: sidebarOverlay?.borderOpacity ?? SidebarStyle.default.borderOpacity,
            borderWidth: sidebarOverlay?.borderWidth ?? SidebarStyle.default.borderWidth,
            labelWeight: .regular
        )
    }

    private var sidebarAccent: Color {
        Accent.solid
    }

    // Responsive 3-column layout - when window is too narrow, middle column becomes a sheet
    @State private var isNarrowForThreeColumns = false
    @State private var showContentSheet = false
    private static let threeColumnThreshold: CGFloat = 700  // Below this, 3-column becomes 2-column + sheet

    // Debug: Show legacy Memos/Dictations screens (hidden by default, enable via DebugToolbar)
    #if DEBUG
    @AppStorage("debug.showLegacyScreens") private var showLegacyScreens = false
    #endif

    // App-wide drop zone state
    @State private var isDropTargeted = false
    private var workflowEditorOwnsDrops: Bool { selectedSection == .workflows && selectedCodeWorkflow != nil }
    @State private var dropProgress: AudioDropService.DropProgress?
    @State private var dropError: String?
    @State private var dropTask: Task<Void, Never>?

    // Optional initializer for screenshot capture with specific navigation state
    init(initialSection: NavigationSection? = nil, initialSettingsSection: SettingsSection? = nil) {
        self.initialSection = Self.resolveInitialSection(initialSection)
        self.initialSettingsSection = initialSettingsSection
        let defaults = UserDefaults.standard
        let storedWidth = defaults.object(forKey: "sidebar.expandedLabelWidth") == nil
            ? Double(SidebarLayout.labelWidth)
            : defaults.double(forKey: "sidebar.expandedLabelWidth")
        _expandedLabelWidth = State(initialValue: Self.clampedSidebarLabelWidth(storedWidth))
    }

    private static func resolveInitialSection(_ initialSection: NavigationSection?) -> NavigationSection? {
        guard EmbeddedTerminalCapability.isEnabled else {
            return initialSection == .systemConsole ? .home : initialSection
        }
        let env = ProcessInfo.processInfo.environment

        if env["TALKIE_START_IN_CONSOLE"] == "1" {
            return .systemConsole
        }

        return initialSection
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sidebarAnimation: Animation? {
        reduceMotion ? nil : SidebarMotion.defaultAnimation
    }

    private func toggleSidebarRenderMode() {
        let next = !appSidebarIconsOnly
        appNavigationLog.info(
            "[Sidebar] toggleRenderMode",
            detail: "iconsOnly=\(appSidebarIconsOnly) → \(next)",
            section: "SidebarState"
        )
        withAnimation(sidebarAnimation) {
            appSidebarIconsOnly.toggle()
        }
    }

    private func toggleSidebar() {
        toggleSidebarRenderMode()
    }

    private func sectionName(for section: NavigationSection) -> String {
        section.perfName
    }

    private func navigateFromLearn(to section: NavigationSection) {
        if section == .workflows || section == .settings {
            columnVisibility = .all
        }
        selectedSection = section
    }

    private func openSettingsFromLearn(_ section: SettingsSection) {
        columnVisibility = .all
        nav.navigateToSettings(section)
    }

    private var sidebarWidthExpanded: (min: CGFloat, ideal: CGFloat, max: CGFloat) {
        let total = SidebarLayout.railWidth + CGFloat(expandedLabelWidth)
        return (total, total, total)
    }

    private static let sidebarWidthCompact: (min: CGFloat, ideal: CGFloat, max: CGFloat) = (
        SidebarLayout.railWidth,
        SidebarLayout.railWidth,
        SidebarLayout.railWidth
    )
    private static let workflowsColumnWidth: (min: CGFloat, ideal: CGFloat, max: CGFloat) = (200, 240, 360)
    private static let libraryColumnWidth: (min: CGFloat, ideal: CGFloat, max: CGFloat) = (280, 320, 440)
    private var contentColumnWidth: (min: CGFloat, ideal: CGFloat, max: CGFloat) {
        if selectedSection == .workflows { return Self.workflowsColumnWidth }
        if selectedSection == .recordings { return Self.libraryColumnWidth }
        return (selectedSection == .settings && settings.settingsSidebarIconsOnly)
            ? SettingsSidebarState.compactColumnWidth
            : SettingsSidebarState.expandedColumnWidth
    }

    private var sidebarIconsOnly: Bool {
        appSidebarIconsOnly
    }

    private var sidebarTransition: SidebarTransition {
        let animation: Animation = (edgeHandleDragging || reduceMotion) ? .linear(duration: 0) : SidebarMotion.defaultAnimation
        return SidebarTransition.resolve(
            isCompact: sidebarIconsOnly,
            scrubOverride: nil,
            expanded: SidebarTransition.WidthSpec(
                min: sidebarWidthExpanded.min,
                ideal: sidebarWidthExpanded.ideal,
                max: sidebarWidthExpanded.max
            ),
            compact: SidebarTransition.WidthSpec(
                min: Self.sidebarWidthCompact.min,
                ideal: Self.sidebarWidthCompact.ideal,
                max: Self.sidebarWidthCompact.max
            ),
            animation: animation
        )
    }

    // Track if body has been accessed (for profiling)
    @State private var didLogBodyAccess = false

    private func logBodyAccessIfNeeded() {
        if !didLogBodyAccess {
            StartupProfiler.shared.mark("nav.body.start")
            DispatchQueue.main.async { didLogBodyAccess = true }
        }
    }

    var body: some View {
        #if DEBUG
        let _ = FrameRateMonitor.shared.recordBodyAccess("AppNavigation")
        #endif
        let _ = logBodyAccessIfNeeded()
        mainLayout
            .environment(\.sidebarTransition, sidebarTransition)
            .environment(\.sidebarStyle, sidebarStyle)
            .environment(\.sidebarShowMeasurements, false)
            .transaction { transaction in
                if edgeHandleDragging {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .onAppear {
                if !didApplyInitialSelection {
                    didApplyInitialSelection = true
                    // Capture tools may provide an initial destination. The normal
                    // window keeps its existing scene-owned selection and history.
                    if let initialSettingsSection { nav.settingsSection = initialSettingsSection }
                    if let initialSection { nav.selectedSection = initialSection }
                }
                #if DEBUG
                FrameRateMonitor.shared.setSection(sectionName(for: selectedSection ?? .home))
                FrameRateMonitor.shared.setSidebarMode(sidebarIconsOnly ? "compact" : "expanded")
                #endif
            }
            .onChange(of: storedExpandedLabelWidth) { _, newValue in
                guard !edgeHandleDragging else { return }
                let clamped = Self.clampedSidebarLabelWidth(newValue)
                if expandedLabelWidth != clamped {
                    expandedLabelWidth = clamped
                }
            }
            #if DEBUG
            .onChange(of: selectedSection) { _, new in
                if let new {
                    FrameRateMonitor.shared.setSection(sectionName(for: new))
                }
            }
            .onChange(of: sidebarIconsOnly) { _, new in
                FrameRateMonitor.shared.setSidebarMode(new ? "compact" : "expanded")
            }
            .onChange(of: edgeHandleDragging) { _, dragging in
                FrameRateMonitor.shared.setInteraction(dragging ? "handle-drag" : "")
            }
            #endif
    }

    @ViewBuilder
    private var mainLayout: some View {
        // The header and status bar span the full window; the rail sits between them.
        GeometryReader { proxy in
            VStack(spacing: 0) {
            // Stage-card preview: the header row stays on the window chrome,
            // above the card, beside the traffic lights.
            if usesStageCard {
                pageHeader(stageLeading: stageLeadingEdge)
            }
            HudAppShell(
                statusBarSpan: usesStageCard ? .besideLeading : .fullWidth,
                stage: usesStageCard ? .roundedCard(radius: TalkieShellMetrics.stageRadius) : .flush,
                stageInsets: usesStageCard
                    ? EdgeInsets(top: 0, leading: 0, bottom: TalkieShellMetrics.stageInset, trailing: TalkieShellMetrics.stageInset)
                    : EdgeInsets()
            ) {
                if !isComposeFocused {
                sidebarView
                .environment(\.hudsonSidebarStyle, HudSidebarStyle(surface: .editorial, indicator: .editorial, icon: .editorial, hover: .flat))
                // Hudson reserves a brand-mark band atop the rail. The page header
                // now owns that role, so lift the rail into the band and clip it.
                // The logo takes the rail's first band; the rows follow it.
                .padding(.top, -(HudSidebarLayout.headerTopPadding + HudSidebarLayout.headerHeight + HudSidebarLayout.headerBottomPadding - (HudSidebarLayout.edgeBandHeight - HudSidebarLayout.rowHeight) / 2) + SidebarBrandMark.bandHeight)
                .clipped()
                .overlay(alignment: .topLeading) {
                    SidebarBrandMark(isCompact: sidebarIconsOnly, onToggle: toggleSidebarRenderMode)
                }
                // One knob for the space on each side of the rail glyphs; Hudson
                // sizes the collapsed rail as inset + rail + inset.
                .hudsonSidebarRailInset(SidebarBrandMark.railInset)
                // The rail and the Library list share the bay tone; a hairline keeps them apart.
                .overlay(alignment: .trailing) {
                    // The card draws its own edge in the stage-card preview.
                    if !usesStageCard {
                        SectionRule(.section, axis: .vertical)
                    }
                }
                .padding(.bottom, usesStageCard ? TalkieShellMetrics.stageInset : 0)
                .transition(.move(edge: .leading).combined(with: .opacity))
                }
            } trailing: {
                EmptyView()
            } topDrawer: {
                if !isComposeFocused && !usesStageCard {
                pageHeader(stageLeading: nil)
                // Column surfaces reach up under the titlebar; the header
                // draws above them.
                .zIndex(1)
                }
            } bottomDrawer: {
                // Keep the terminal mounted as it collapses, so its session
                // survives navigation.
                if EmbeddedTerminalCapability.isEnabled {
                    TerminalDrawer()
                }
            } content: {
                navigationSplitContent
                    .onPreferenceChange(TalkiePageTitleKey.self) { pagePaneTitle = $0 }
                    // Only the stage-card preview reads this. Writing it on
                    // every page re-rendered the shell from inside the page's
                    // layout pass and tripped AppKit's constraint-pass limit.
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX.rounded() } action: { minX in
                        guard usesStageCard, minX != stageLeadingEdge else { return }
                        stageLeadingEdge = minX
                    }
            } statusBar: {
                if !isComposeFocused {
                    // Inside the card's foot in the stage-card preview, where
                    // the shell already rules it off.
                    TalkieShellStatusBar()
                        .overlay(alignment: .top) { if !usesStageCard { Hairline() } }
                }
            }
            }
            .animation(TerminalDrawer.slideSpring, value: nav.isTerminalDrawerOpen)
            .coordinateSpace(name: "mainLayout")
            .overlay(alignment: .center) {
                // Big-screen recording companion, on the stage while a memo
                // recording is active.
                RecordingCompanionSurface(windowID: nav.id)
                    .padding(.top, PageLayout.headerHeight)
            }
            .overlay(alignment: .bottomTrailing) {
                AgentHealthBanner()
                    .padding(.trailing, Spacing.md + HudSpacing.sm)
                    .padding(.bottom, Spacing.xl + TalkieShellMetrics.statusBarHeight)
            }
            // The page header sits inside the stage now; pages start at its
            // bottom hairline with no titlebar clearance of their own.
            .environment(\.sidebarTopContentInset, 0)
            .ignoresSafeArea(.container, edges: .top)
            .background(Surface.canvasAlt)
            .onGeometryChange(for: Bool.self) { geometry in
                geometry.size.width < Self.threeColumnThreshold
            } action: { narrow in
                isNarrowForThreeColumns = narrow
                if !narrow { showContentSheet = false }
            }
        }
        .environment(\.hudTheme, .talkie)
        .hudsonAppManifest(HudAppManifest(name: "Talkie", accent: Accent.solid, targetLabel: "Mac"))
    }

    /// The rounded stage card, previewed behind `TALKIE_DEBUG_STAGE_CARD=1`.
    /// Compose's focus mode keeps the flush page.
    private var usesStageCard: Bool {
        TalkieShellMetrics.usesStageCard && !isComposeFocused
    }

    private func pageHeader(stageLeading: CGFloat?) -> some View {
        TalkiePageHeader(
            title: pageTitle,
            nav: nav,
            isSidebarCompact: sidebarIconsOnly,
            onToggleSidebar: toggleSidebarRenderMode,
            stageLeading: stageLeading
        )
    }

    /// Compose's focus mode: the shell steps back to the page alone.
    private var isComposeFocused: Bool {
        nav.isComposeFocusMode && selectedSection == .drafts
    }

    private var pageTitle: String {
        return (selectedSection ?? .home).shellTitle
    }

    @ViewBuilder
    private var navigationSplitContent: some View {
        navigationSplitViewCore
            .onChange(of: workflowEditorOwnsDrops) { _, ownsDrops in
                if ownsDrops { isDropTargeted = false }
            }
            .modifier(AudioDropModifier(
                acceptsImports: !workflowEditorOwnsDrops,
                isDropTargeted: $isDropTargeted,
                dropProgress: dropProgress,
                dropError: dropError,
                audioDropOverlay: { audioDropOverlay },
                handleAudioDrop: handleAudioDrop
            ))
            .modifier(DebugOverlaysModifier())
            .modifier(NavigationLayoutChangeModifier(
                columnVisibility: $columnVisibility,
                nav: nav,
                sectionName: sectionName,
                usesTwoColumns: usesTwoColumns
            ))
            .modifier(MouseBackNavigationModifier {
                nav.goBack()
            })
            .alertObservers()
            .onAppear {
                StartupProfiler.shared.mark("nav.onAppear")
                if EmbeddedTerminalCapability.isEnabled && !didPrepareConsoleRegistry {
                    didPrepareConsoleRegistry = true
                    TabDefinitionRegistry.shared.prepareForAppLaunch()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleAppSidebar)) { _ in
                toggleSidebar()
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleComposeFocusMode)) { _ in
                // Per-window state: only the key window answers.
                guard controlActiveState == .key else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    if selectedSection != .drafts {
                        nav.navigateToCompose()
                        nav.isComposeFocusMode = true
                    } else {
                        nav.isComposeFocusMode.toggle()
                    }
                }
            }
            .onChange(of: selectedSection) { _, section in
                if section != .drafts, nav.isComposeFocusMode {
                    nav.isComposeFocusMode = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleTerminalDrawer)) { _ in
                guard EmbeddedTerminalCapability.isEnabled else { return }
                // The notification is process-wide but drawer state is
                // per-window: only the key window responds, so ⌃` doesn't
                // toggle every open window's drawer (they'd contend for
                // the single pooled session).
                guard controlActiveState == .key else { return }
                withAnimation(TerminalDrawer.slideSpring) {
                    nav.isTerminalDrawerOpen.toggle()
                }
            }
    }

    private var navigationSplitViewCore: some View {
        SidebarColumns(isHidden: usesTwoColumns || isNarrowForThreeColumns || columnVisibility == .detailOnly) {
            ResizableContentColumn(
                width: contentWidthBinding,
                widthRange: contentColumnWidth.min...contentColumnWidth.max,
                surface: Surface.canvas,
                divider: Stroke.subtle,
                dividerWidth: 1,
                accessibilityLabel: "Resize \(contentSheetTitle.lowercased()) column"
            ) {
                contentView
            }
        } trailing: {
            // Page content fills a viewport; it must not participate in the
            // outer stacks' minimum/ideal/maximum size negotiation. In
            // particular, inactive pages must not drive their size proposals.
            GeometryReader { page in
                persistentDetailContent
                    .frame(width: page.size.width, height: page.size.height)
            }
        }
    }

    private var persistentDetailContent: some View {
        NativeNavigationPageHost(selection: selectedSection) {
            RetainedHomePage(windowID: nav.id, selectedSection: sectionSelection)
                .equatable()
        } destination: {
            Group {
                if isNarrowForThreeColumns && !usesTwoColumns {
                    narrowThreeColumnContent
                } else {
                    mainContentView
                }
            }
            .modifier(NativeColumnContentInset())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var contentWidthBinding: Binding<Double> {
        if selectedSection == .workflows { return $workflowsWidth }
        if selectedSection == .recordings { return $libraryWidth }
        return $settingsWidth
    }

    /// Content for 3-column sections when in narrow layout mode
    @ViewBuilder
    private var narrowThreeColumnContent: some View {
        mainContentView
            .overlay(alignment: .topLeading) {
                // Navigation button to show content column as sheet
                Button(action: { showContentSheet = true }) {
                    HStack(spacing: 4) {
                        Image(systemName: contentSheetIcon)
                            .font(.system(size: 11, weight: .medium))
                        Text(contentSheetTitle)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(Theme.current.foregroundSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(.ultraThinMaterial)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Theme.current.border.opacity(0.2), lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
                .help("Show \(contentSheetTitle.lowercased()) menu")
                .padding(.top, 8)
                .padding(.leading, 12)
            }
            .sheet(isPresented: $showContentSheet) {
                contentColumnSheet
            }
    }

    /// Icon for the content sheet navigation button
    private var contentSheetIcon: String {
        switch selectedSection {
        case .settings: return "gear"
        case .workflows: return "wand.and.stars"
        default: return "list.bullet"
        }
    }

    /// Title for the content sheet navigation button
    private var contentSheetTitle: String {
        switch selectedSection {
        case .settings: return "Settings"
        case .workflows: return "Workflows"
        default: return "Menu"
        }
    }

    /// Sheet presentation of the content column for narrow layouts
    private var contentColumnSheet: some View {
        NavigationStack {
            contentView
                .frame(minWidth: 280, idealWidth: 320, maxWidth: 400)
                .frame(minHeight: 400, idealHeight: 500, maxHeight: .infinity)
                .onChange(of: selectedSettingsSection) { _, _ in
                    // Dismiss sheet when a settings section is selected
                    showContentSheet = false
                }
                .onChange(of: selectedWorkflowID) { _, _ in
                    // Dismiss sheet when a workflow is selected
                    showContentSheet = false
                }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Column Logic

    private var usesTwoColumns: Bool {
        switch selectedSection {
        case .home, .drafts, .markdownStudio, .notes, .models, .allowedCommands, .aiResults, .allMemos,
             .recordings, .liveDashboard, .dictations, .systemConsole, .pendingActions,
             .recentlyDeleted, .activityLog, .contextRules, .dictionary, .screenshots:
            return true
        #if DEBUG
        case .designHome, .designAudit, .designComponents:
            return true
        #endif
        default:
            return false  // Settings and Workflows use a three-column layout.
        }
    }

    // MARK: - Drop Zone

    /// Handle dropped content and create Talkie records.
    private func handleAudioDrop(_ providers: [NSItemProvider]) -> Bool {
        guard AudioDropService.shouldAcceptDrop(providers: providers) else {
            isDropTargeted = false
            dropProgress = nil
            dropError = nil
            return true
        }

        dropTask?.cancel()
        dropTask = Task { @MainActor in
            // Defensive cleanup: regardless of how the task ends, the
            // drop-target flag should not survive past the work. Without
            // this, performDrop's `isDropTargeted = false` could be
            // overridden by a late dropUpdated event during navigation,
            // leaving the overlay stuck on the "Drop to import" empty
            // state after a successful import.
            defer {
                isDropTargeted = false
            }
            do {
                let result = try await AudioDropService.shared.processDroppedItems(
                    providers: providers,
                    onProgress: { progress in
                        self.dropProgress = progress
                        if progress.isComplete {
                            // Clear after short delay
                            Task {
                                try? await Task.sleep(for: .milliseconds(500))
                                if !Task.isCancelled {
                                    self.dropProgress = nil
                                }
                            }
                        }
                    }
                )

                guard !Task.isCancelled else { return }

                switch result {
                case .memo(let memo):
                    selectedSection = .allMemos
                    NotificationCenter.default.post(
                        name: .init("SelectMemo"),
                        object: memo.id
                    )
                case .recording(let recordingID):
                    nav.navigate(
                        to: .recordings,
                        params: ["recordingId": recordingID.uuidString]
                    )
                case .noop:
                    break
                }
            } catch is CancellationError {
                dropProgress = nil
                dropError = nil
            } catch {
                dropError = error.localizedDescription
                // Clear error after delay
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled {
                        dropError = nil
                    }
                }
            }

            if !Task.isCancelled {
                dropTask = nil
            }
        }
        return true
    }

    private func cancelDrop() {
        dropTask?.cancel()
        dropTask = nil
        isDropTargeted = false
        dropProgress = nil
        dropError = nil
    }

    /// Visual overlay for app-wide drop zone
    private var audioDropOverlay: some View {
        ZStack {
            // Semi-transparent background. Clicking it dismisses the overlay
            // when no import is in flight — the escape hatch for the case
            // where a phantom drag leaves the "Drop to import" state stuck
            // (see handleAudioDrop's note). Mid-import, the Cancel button is
            // the deliberate exit, so a stray backdrop click won't abort it.
            Color.black.opacity(0.7)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    if dropProgress == nil { cancelDrop() }
                }

            // Center content
            VStack(spacing: Spacing.md) {
                if let error = dropError {
                    // Error state
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.red)
                    Text(error)
                        .font(.headline)
                        .foregroundStyle(.white)
                } else if let progress = dropProgress {
                    // Progress states
                    switch progress {
                    case .validating:
                        BrailleSpinner(size: 18)
                            .foregroundColor(.white)
                        Text("Checking drop...")
                            .font(.headline)
                            .foregroundStyle(.white)
                    case .copying:
                        BrailleSpinner(size: 18)
                            .foregroundColor(.white)
                        Text("Copying...")
                            .font(.headline)
                            .foregroundStyle(.white)
                    case .extractingMetadata:
                        BrailleSpinner(size: 18)
                            .foregroundColor(.white)
                        Text("Reading metadata...")
                            .font(.headline)
                            .foregroundStyle(.white)
                    case .importingURL(let url):
                        BrailleSpinner(size: 18)
                            .foregroundColor(.white)
                        Text("Saving link...")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(url)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    case .importingText:
                        BrailleSpinner(size: 18)
                            .foregroundColor(.white)
                        Text("Saving text...")
                            .font(.headline)
                            .foregroundStyle(.white)
                    case .saving(let filename, let kind):
                        BrailleSpinner(size: 18)
                            .foregroundColor(.white)
                        Text("Importing \(kind)...")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(filename)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    case .transcribing(let filename, let size):
                        BrailleSpinner(size: 18)
                            .foregroundColor(.white)
                        Text("Transcribing \(size)...")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(filename)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                    case .complete:
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 48))
                            .foregroundStyle(.green)
                        Text("Imported!")
                            .font(.headline)
                            .foregroundStyle(.white)
                    }

                    if !progress.isComplete {
                        Button("Cancel", systemImage: "xmark.circle") {
                            cancelDrop()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.top, Spacing.xs)
                    }
                } else {
                    // Drag target state
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.white)
                    Text("Drop to import")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("URLs, audio, video, images, PDFs, text, code")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                    // Explicit exit — covers the case where the overlay
                    // gets stuck without an active drag to drop or escape.
                    Button("Cancel", systemImage: "xmark.circle") {
                        cancelDrop()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.top, Spacing.xs)
                    Text("press esc or click outside")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .padding(Spacing.xxl)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.lg)
                    .stroke(Color.white.opacity(0.3), style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.lg)
                            .fill(Color.black.opacity(0.5))
                    )
            )
        }
        .animation(.easeInOut(duration: 0.2), value: isDropTargeted)
        .animation(.easeInOut(duration: 0.2), value: dropProgress)
        // Esc always exits — dismisses the idle/stuck overlay or cancels an
        // in-flight import.
        .onExitCommand { cancelDrop() }
    }

    // MARK: - Sidebar

    private var sidebarLabelWidthBinding: Binding<CGFloat> {
        Binding(
            get: { CGFloat(expandedLabelWidth) },
            set: {
                let clamped = Self.clampedSidebarLabelWidth(Double($0))
                expandedLabelWidth = clamped
                storedExpandedLabelWidth = clamped
            }
        )
    }

    private var sidebarView: some View {
        HudNavigationSidebar(
            selection: sidebarSelectionBinding,
            entries: sidebarEntries.map(\.hud),
            progress: sidebarIconsOnly ? 1 : 0,
            accent: Ink.primary,
            labelWidth: CGFloat(expandedLabelWidth),
            onHeaderTap: nil
        ) {
            // The page header owns the traffic lights above the rail. The brand
            // mark is drawn over the rail's first band in `mainLayout`.
            Color.clear.frame(height: Spacing.sm)
        } labelHeader: {
            Color.clear.frame(height: Spacing.sm)
        } footer: {
            // Settings floats at the foot of the rail (overlay below), so
            // Hudson's footer slot and its hairline stay out.
            EmptyView()
        }
        .resizable(
            isCompact: $appSidebarIconsOnly,
            labelWidth: sidebarLabelWidthBinding,
            minLabelWidth: CGFloat(Self.sidebarMinLabelWidth),
            maxLabelWidth: CGFloat(Self.sidebarMaxLabelWidth),
            collapseLabelWidth: CGFloat(Self.sidebarCollapseLabelWidth),
            onResizePhaseChange: { edgeHandleDragging = $0 }
        )
        .overlay(alignment: .bottomLeading) {
            // Learn and Settings are the rail's utility group. The last row sits
            // centered in the edge band above the status bar, mirroring the first.
            VStack(spacing: 0) {
                learnFooterButton
                settingsFooterButton
            }
            .padding(.bottom, (HudSidebarLayout.edgeBandHeight - HudSidebarLayout.rowHeight) / 2)
        }
    }

    private var learnFooterButton: some View {
        TalkieSidebarFooterButton(
            icon: "lightbulb",
            label: "Learn",
            isActive: selectedSection == .liveDashboard,
            isCompact: sidebarIconsOnly,
            labelWidth: CGFloat(expandedLabelWidth)
        ) {
            selectedSection = .liveDashboard
        }
    }

    private var settingsFooterButton: some View {
        let pendingUpdate = UpdateChecker.shared.availableUpdate
        return TalkieSidebarFooterButton(
            icon: "gearshape",
            label: "Settings",
            isActive: selectedSection == .settings,
            isCompact: sidebarIconsOnly,
            labelWidth: CGFloat(expandedLabelWidth),
            badge: pendingUpdate != nil,
            help: pendingUpdate.map { "Talkie \($0.version) is available" }
        ) {
            #if DEBUG
            FrameRateMonitor.shared.beginNavigation(to: sectionName(for: .settings), source: "sidebar-footer")
            #endif
            if pendingUpdate != nil {
                nav.navigateToSettings(.about)
            }
            selectedSection = .settings
        }
    }

    @State private var edgeHandleDragging = false

    private var sidebarSelectionBinding: Binding<NavigationSection?> {
        Binding(
            get: { selectedSection },
            set: { newValue in
                #if DEBUG
                if let newValue {
                    FrameRateMonitor.shared.beginNavigation(to: sectionName(for: newValue), source: "sidebar")
                }
                #endif
                selectedSection = newValue
            }
        )
    }

    private var sidebarEntries: [SidebarEntry<NavigationSection>] {
        var entries: [SidebarEntry<NavigationSection>] = []

        // One outline glyph per item, the same when selected; the label and bar carry selection.
        entries.append(.item(SidebarItem(id: .home, title: "Home", icon: "house")))
        entries.append(.item(SidebarItem(id: .recordings, title: "Library", icon: "rectangle.stack")))
        entries.append(.item(SidebarItem(id: .drafts, title: "Compose", icon: "square.and.pencil")))
        entries.append(.item(SidebarItem(id: .markdownStudio, title: "Editor", icon: "doc.text")))
        #if DEBUG
        if showLegacyScreens {
            entries.append(.item(SidebarItem(id: .allMemos, title: "Memos", icon: "square.stack", selectedIcon: "square.stack.fill")))
            entries.append(.item(SidebarItem(id: .dictations, title: "Dictations", icon: "waveform.badge.mic", selectedIcon: "mic.circle.fill")))
        }
        #endif
        entries.append(.item(SidebarItem(id: .dictionary, title: "Dictionary", icon: "character.book.closed")))
        // Logs and Models live in Settings (About, Models) and the command palette.
        if pendingActionsManager.hasActiveActions {
            entries.append(.item(SidebarItem(id: .pendingActions, title: "Pending", icon: "clock.arrow.circlepath", selectedIcon: "clock.fill")))
        }

        // An untitled section is a plain gap between what you make and what runs on it.
        entries.append(.section(id: "automation", title: ""))
        entries.append(.item(SidebarItem(id: .workflows, title: "Workflows", icon: "point.3.connected.trianglepath.dotted")))
        entries.append(.item(SidebarItem(id: .aiResults, title: "Actions", icon: "bolt")))
        if EmbeddedTerminalCapability.isEnabled {
            entries.append(.item(SidebarItem(id: .systemConsole, title: "Terminals", icon: "terminal")))
        }

        #if DEBUG
        if DesignModeManager.shared.isEnabled {
            entries.append(.item(SidebarItem(id: .designHome, title: "Design Home", icon: "paintbrush", selectedIcon: "paintbrush.fill")))
            entries.append(.item(SidebarItem(id: .designAudit, title: "Audit", icon: "checkmark.seal", selectedIcon: "checkmark.seal.fill")))
            entries.append(.item(SidebarItem(id: .designComponents, title: "Components", icon: "square.grid.2x2", selectedIcon: "square.grid.2x2.fill")))
        }
        #endif

        return entries
    }

    // MARK: - Content (Middle Column)

    @ViewBuilder
    private var contentView: some View {
        switch selectedSection {
        case .workflows:
            WorkflowListColumn(
                selectedWorkflowID: $selectedWorkflowID,
                editingWorkflow: $editingWorkflow,
                columnVisibility: $columnVisibility
            )
        case .contextRules, .dictionary:
            EmptyView()
        case .settings:
            SettingsSidebarColumn(
                selectedSection: settingsSelection,
                showsColumnBorders: false,
                tooltipState: sidebarTooltipState
            )
        default:
            Text("Content Column")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.current.surface1)
        }
    }

    // MARK: - Detail (Main Content)

    @ViewBuilder
    private var mainContentView: some View {
        Group {
            switch selectedSection {
                // Two-column sections
                case .home:
                    EmptyView()
                case .drafts:
                    DraftsScreen()
                case .markdownStudio:
                    MarkdownStudioWorkspaceView(
                        dictation: StudioDictationProvider(),
                        palette: .current
                    )
                case .notes:
                    // Scope ships Notes as its own surface — a two-
                    // column Sheaf of editorial cards on cream paper.
                    // See design/studio/app/mac-notes (Variant II).
                    NotesScreen()
                case .models:
                    ModelsContentView()
                case .allowedCommands:
                    AllowedCommandsView()
                        .wrapInTalkieSection("AllowedCommands")
                case .aiResults:
                    ActionWorkbenchView()
                        .wrapInTalkieSection("Actions")
                case .activityLog:
                    LogsScreen()
                case .allMemos:
                    LibraryView(initialTypeFilter: .memos, initialRecording: nav.libraryRoute.recording)
                case .recordings:
                    LibraryView(initialRecording: nav.libraryRoute.recording)
                case .liveDashboard:
                    LearnScreen(
                        onNavigate: navigateFromLearn,
                        onOpenSettings: openSettingsFromLearn
                    )
                case .dictations:
                    LibraryView(initialTypeFilter: .dictations, initialRecording: nav.libraryRoute.recording)
                case .systemConsole:
                    // Scope console: rail owns the top-left identity
                    // (PhosphorDot + CONSOLE eyebrow), so we drop the
                    // universal header bar so the rail can bleed to the top.
                    if EmbeddedTerminalCapability.isEnabled {
                        ConsoleScreen()
                    } else {
                        Color.clear.onAppear { nav.navigate(to: .home) }
                    }
                case .screenshots:
                    // The standalone Markup gallery was retired: captures now
                    // live in the Library, and clicking one drops straight into
                    // the markup editor. Any straggling navigation (URL route,
                    // shortcut, etc.) lands here for safety.
                    Color.clear.onAppear { NavigationState.shared.navigate(to: .recordings) }
                case .pendingActions:
                    PendingActionsScreen()
                        .wrapInTalkieSection("PendingActions")
                case .recentlyDeleted:
                    RecentlyDeletedView()
                        .wrapInTalkieSection("RecentlyDeleted")

                // Three-column sections
                case .settings:
                    SettingsContentColumn(selectedSection: settingsSelection)

                // Debug sections
                #if DEBUG
                case .designHome:
                    DesignHomeView()
                        .wrapInTalkieSection("DesignHome")
                case .designAudit:
                    DesignAuditView()
                        .wrapInTalkieSection("DesignAudit")
                case .designComponents:
                    DesignComponentsView()
                        .wrapInTalkieSection("DesignComponents")
                #endif

                // Three-column sections
                case .contextRules, .dictionary:
                    ContextView()
                        .wrapInTalkieSection("Dictionary")

                case .workflows:
                    if let workflow = selectedCodeWorkflow {
                        WorkflowCodeWorkspaceView(
                            workflow: workflow,
                            domainRevision: workflowService.domainRevision,
                            onSelectWorkflow: { selected in
                                selectedWorkflowID = selected.id
                                editingWorkflow = selected.definition
                            },
                            onDeleteWorkflow: {
                                selectedWorkflowID = nil
                                editingWorkflow = nil
                            }
                        )
                            .wrapInTalkieSection("Workflows")
                    } else {
                        WorkflowDetailColumn(
                            editingWorkflow: $editingWorkflow,
                            selectedWorkflowID: $selectedWorkflowID
                        )
                        .wrapInTalkieSection("Workflows")
                    }

                default:
                    Text("Select an item")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.current.surface1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if DEBUG
        .background(
            NavigationShellTimingProbe(sectionName: selectedSection.map(sectionName(for:)) ?? "?")
        )
        #endif
    }
}

/// The Home binding and owner are stable for this window. Parent route
/// changes must not construct a fresh HomeScreen (and its stored service
/// objects) before SwiftUI can compare the unchanged page. Its children still
/// observe the binding, data owners and environment directly.
private struct RetainedHomePage: View, Equatable {
    let windowID: UUID
    @Binding var selectedSection: NavigationSection?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.windowID == rhs.windowID }

    var body: some View {
        HomeScreen(selectedSection: $selectedSection)
            .modifier(NativeColumnContentInset())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if DEBUG
            .background(HomeNavigationTimingProbe(selectedSection: $selectedSection))
            #endif
    }
}

#if DEBUG
private struct HomeNavigationTimingProbe: View {
    @Binding var selectedSection: NavigationSection?

    var body: some View {
        Group {
            if selectedSection == .home {
                NavigationShellTimingProbe(sectionName: "Home")
            }
        }
    }
}
#endif

private extension NavigationSection {
    /// Only the finite set of sidebar destinations has window lifetime.
    /// Parameterized routes must not grow the cache with every visited item.
    var retainsNavigationPage: Bool {
        switch self {
        case .recordings, .drafts, .markdownStudio, .contextRules, .dictionary,
             .activityLog, .liveDashboard, .models, .aiResults,
             .workflows, .systemConsole, .settings:
            true
        default:
            false
        }
    }
}

/// Give pages a concrete AppKit viewport, rather than asking the complete
/// page tree for ideal sizes during sidebar/column layout. Visited sidebar
/// pages retain their state; only the active page participates in layout.
private struct NativeNavigationPageHost<Home: View, Destination: View>: NSViewRepresentable {
    let selection: NavigationSection?
    @ViewBuilder var home: () -> Home
    @ViewBuilder var destination: () -> Destination

    func makeNSView(context: Context) -> NavigationPageContainer {
        let container = NavigationPageContainer()
        container.clipsToBounds = true
        return container
    }

    func updateNSView(_ container: NavigationPageContainer, context: Context) {
        container.update(
            selection: selection,
            home: AnyView(home().environment(\.self, context.environment)),
            destination: AnyView(destination().environment(\.self, context.environment))
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NavigationPageContainer, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}

private final class NavigationPageContainer: NSView {
    private var homeHost: NavigationHostingView?
    private var destinationHosts: [NavigationSection: NavigationHostingView] = [:]
    private weak var activeHost: NavigationHostingView?
    private var activeSection: NavigationSection?

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    func update(selection: NavigationSection?, home: AnyView, destination: AnyView) {
        if let homeHost {
            homeHost.rootView = home
        } else {
            homeHost = makeHost(home, section: .home)
        }

        let nextHost: NavigationHostingView
        if selection == .home, let homeHost {
            nextHost = homeHost
        } else if activeSection == selection, let activeHost {
            activeHost.rootView = destination
            nextHost = activeHost
        } else if let selection, let host = destinationHosts[selection] {
            host.rootView = destination
            nextHost = host
        } else {
            let host = makeHost(destination, section: selection)
            if let selection, selection.retainsNavigationPage {
                destinationHosts[selection] = host
            }
            nextHost = host
        }
        if activeHost !== nextHost {
            if activeHost === homeHost {
                // Home already has an explicit activation observer. Keep its
                // graph mounted so returning does not rerun startup tasks.
                activeHost?.isHidden = true
            } else {
                // Other pages use SwiftUI appearance for keyboard monitors,
                // observations and task cancellation. Detach to honor that
                // lifecycle, retaining the host's state for its next visit.
                activeHost?.removeFromSuperview()
            }
            nextHost.frame = bounds
            if nextHost.superview == nil { addSubview(nextHost) }
            nextHost.isHidden = false
            if activeHost != nil { Self.enter(nextHost) }
            activeHost = nextHost
        }
        activeSection = selection
        needsLayout = true
    }

    override func layout() {
        super.layout()
        activeHost?.frame = bounds
    }

    /// The incoming page settles in: a short fade with a 4 pt rise, quick
    /// enough to read as the click landing rather than as a wait.
    private static func enter(_ host: NSView) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        host.wantsLayer = true
        guard let layer = host.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = -4.0
        rise.toValue = 0.0
        let group = CAAnimationGroup()
        group.animations = [fade, rise]
        group.duration = 0.14
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        layer.add(group, forKey: "pageEnter")
    }

    private func makeHost(_ root: AnyView, section: NavigationSection?) -> NavigationHostingView {
        let host = NavigationHostingView(rootView: root)
        host.sectionName = section?.perfName ?? "?"
        host.sizingOptions = []
        // Pages start below the shell's page header. Left alone, the host
        // reads the window's titlebar+toolbar safe area and pads every page
        // down by the part of it that overlaps the header.
        host.safeAreaRegions = []
        host.frame = bounds
        return host
    }
}

/// A host-owned marker runs after SwiftUI's native layout, without forcing
/// an extra synchronous layout from the parent just to take a measurement.
private final class NavigationHostingView: NSHostingView<AnyView> {
    var sectionName = "?"

    override func layout() {
        super.layout()
        #if DEBUG
        if window != nil, !isHiddenOrHasHiddenAncestor, bounds.width > 0, bounds.height > 0 {
            FrameRateMonitor.shared.markNavigationPageLaidOut(section: sectionName)
        }
        #endif
    }
}

#if DEBUG
private struct NavigationShellTimingProbe: View {
    let sectionName: String

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .task(id: sectionName) {
                await Task.yield()
                await MainActor.run {
                    FrameRateMonitor.shared.markNavigationShellVisible(
                        section: sectionName,
                        source: "mainContent"
                    )
                }
            }
    }
}
#endif

/// Surface-only controls: row labels and icons retain their contrast.
/// Same editor as Settings → Appearance → Sidebar.
private struct SidebarAppearanceControls: View {
    @Environment(SettingsManager.self) private var settingsManager

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text("Sidebar appearance").font(.headline)
            SidebarSurfaceControls(accent: settingsManager.resolvedAccentColor)
            Text("Window transparency lives in Settings → Appearance.")
                .font(.caption)
                .foregroundStyle(Theme.current.foregroundMuted)
        }
        .padding(20)
        .frame(width: 380)
    }
}

/// Reserves the root chrome band without shortening a column's background.
private struct NativeColumnContentInset: ViewModifier {
    @Environment(\.sidebarTopContentInset) private var topInset

    func body(content: Content) -> some View {
        content
            .environment(\.sidebarTopContentInset, 0)
            .padding(.top, topInset)
            .background(Theme.current.surfaceBase)
    }
}

// MARK: - View Extensions

extension View {
    func wrapInTalkieSection(_ name: String) -> some View {
        TalkieSection(name) {
            self
        }
    }
}

// MARK: - Notification Observers

extension View {
    func setupNotificationObservers(
        selectedSection: Binding<NavigationSection?>,
        previousSection: Binding<NavigationSection?>,
        settingsSection: Binding<SettingsSection>,
        memoCount: Int
    ) -> some View {
        self
            .navigationObservers(selectedSection: selectedSection, settingsSection: settingsSection)
            .itemNavigationObservers(selectedSection: selectedSection)
            .alertObservers()
    }

    // MARK: - Navigation Observers (Group 1)

    private func navigationObservers(
        selectedSection: Binding<NavigationSection?>,
        settingsSection: Binding<SettingsSection>
    ) -> some View {
        self
            .onReceive(NotificationCenter.default.publisher(for: .init("browseWorkflows"))) { _ in
                selectedSection.wrappedValue = .workflows
            }
            .onReceive(NotificationCenter.default.publisher(for: .init("NavigateToWorkflows"))) { _ in
                selectedSection.wrappedValue = .workflows
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateAgent)) { _ in
                selectedSection.wrappedValue = .liveDashboard
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateLive)) { _ in
                selectedSection.wrappedValue = .liveDashboard
            }
            .onReceive(NotificationCenter.default.publisher(for: .init("NavigateToDictations"))) { _ in
                selectedSection.wrappedValue = .dictations
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToSettings)) { notification in
                selectedSection.wrappedValue = .settings
                if let sectionName = notification.object as? String {
                    switch sectionName {
                    case "context": settingsSection.wrappedValue = .context
                    case "apiKeys": settingsSection.wrappedValue = .aiProviders
                    case "appearance": settingsSection.wrappedValue = .appearance
                    case "voiceIO", "voice-io": settingsSection.wrappedValue = .voiceIO
                    case "helpers": settingsSection.wrappedValue = .helpers
                    default: break
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .init("NavigateToHelpers"))) { _ in
                selectedSection.wrappedValue = .settings
                settingsSection.wrappedValue = .helpers
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToSection)) { notification in
                if let section = notification.object as? NavigationSection {
                    selectedSection.wrappedValue = section
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToAgentSettings)) { _ in
                selectedSection.wrappedValue = .settings
                settingsSection.wrappedValue = .voiceIO
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToLiveSettings)) { _ in
                selectedSection.wrappedValue = .settings
                settingsSection.wrappedValue = .voiceIO
            }
    }

    // MARK: - Item Navigation Observers (Group 2)

    private func itemNavigationObservers(
        selectedSection: Binding<NavigationSection?>
    ) -> some View {
        self
            .onReceive(NotificationCenter.default.publisher(for: .init("NavigateToAllMemos"))) { _ in
                selectedSection.wrappedValue = .allMemos
            }
            .onReceive(NotificationCenter.default.publisher(for: .init("NavigateToMemo"))) { notification in
                selectedSection.wrappedValue = .allMemos
                if let memoID = notification.object as? UUID {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        NotificationCenter.default.post(name: .init("SelectMemo"), object: memoID)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .init("NavigateToDictation"))) { notification in
                selectedSection.wrappedValue = .dictations
                if let dictationID = notification.object as? UUID {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        NotificationCenter.default.post(name: .init("SelectDictation"), object: dictationID)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .init("NavigateToDictationsPending"))) { _ in
                selectedSection.wrappedValue = .dictations
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    NotificationCenter.default.post(name: .init("FilterDictationsPending"), object: nil)
                }
            }
    }

    // MARK: - Alert Observers (Group 3)

    func alertObservers() -> some View {
        self
            .onReceive(NotificationCenter.default.publisher(for: .showMicrophonePermissionRequired)) { _ in
                let alert = NSAlert()
                alert.messageText = "Microphone Access Required"
                alert.informativeText = "Talkie needs microphone access to record audio. Please enable it in System Settings."
                alert.alertStyle = .warning
                alert.addButton(withTitle: "Open Settings")
                alert.addButton(withTitle: "Cancel")

                if alert.runModal() == .alertFirstButtonReturn {
                    PermissionsManager.shared.openMicrophoneSettings()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .showEngineRequiredToast)) { _ in
                let alert = NSAlert()
                alert.messageText = "Talkie Agent Required"
                alert.informativeText = "TalkieAgent hosts the embedded transcription engine. Would you like to launch it now?"
                alert.alertStyle = .warning
                alert.addButton(withTitle: "Launch Agent")
                alert.addButton(withTitle: "Cancel")

                if alert.runModal() == .alertFirstButtonReturn {
                    ServiceManager.shared.launchEngine()
                }
            }
    }
}

// MARK: - View Modifiers for Body Decomposition

/// App-wide drop zone modifier
struct AudioDropModifier<DropOverlay: View>: ViewModifier {
    let acceptsImports: Bool
    @Binding var isDropTargeted: Bool
    let dropProgress: AudioDropService.DropProgress?
    let dropError: String?
    @ViewBuilder let audioDropOverlay: () -> DropOverlay
    let handleAudioDrop: ([NSItemProvider]) -> Bool

    func body(content: Content) -> some View {
        content
            .onDrop(of: acceptsImports ? AudioDropService.supportedUTTypes : [], delegate: AppWideDropDelegate(
                isDropTargeted: $isDropTargeted,
                handleAudioDrop: handleAudioDrop
            ))
            .overlay {
                if isDropTargeted || dropProgress != nil || dropError != nil {
                    audioDropOverlay()
                }
            }
    }
}

private struct AppWideDropDelegate: DropDelegate {
    @Binding var isDropTargeted: Bool
    let handleAudioDrop: ([NSItemProvider]) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        shouldAcceptDrop(info)
    }

    func dropEntered(info: DropInfo) {
        isDropTargeted = shouldAcceptDrop(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let shouldAccept = shouldAcceptDrop(info)
        isDropTargeted = shouldAccept
        return DropProposal(operation: shouldAccept ? .copy : .cancel)
    }

    func dropExited(info: DropInfo) {
        isDropTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isDropTargeted = false
        guard let itemProviders = acceptableProviders(from: info) else {
            return true
        }
        return handleAudioDrop(itemProviders)
    }

    private func shouldAcceptDrop(_ info: DropInfo) -> Bool {
        guard let itemProviders = acceptableProviders(from: info) else {
            return false
        }
        return AudioDropService.shouldAcceptDrop(providers: itemProviders)
    }

    private func acceptableProviders(from info: DropInfo) -> [NSItemProvider]? {
        let itemProviders = providers(from: info)
        guard !itemProviders.isEmpty else { return nil }
        guard !TalkieInternalDrag.isInternal(itemProviders) else { return nil }
        return itemProviders
    }

    private func providers(from info: DropInfo) -> [NSItemProvider] {
        info.itemProviders(for: AudioDropService.supportedUTTypes + [TalkieInternalDrag.utType])
    }
}

/// The Talkie logo at the top of the rail. The t sits on the rail's icon axis in
/// both states and never moves; expanding only reveals "alkie" to its right.
/// The mark is also the sidebar toggle.
private struct SidebarBrandMark: View {
    static let bandHeight: CGFloat = 36

    let isCompact: Bool
    let onToggle: () -> Void

    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    // TalkieSidebarWordmark draws on a 28-unit grid and centres the t at
    // x = 14 (12pt of its 24pt frame); `progress` only clips the letters after
    // it. One fixed leading puts that centre on the rail's icon axis.
    /// Space on each side of the rail glyphs. Hudson's default (10) centres
    /// them under the close button; smaller makes the collapsed rail narrower.
    static let railInset: CGFloat = 6

    private static let leading = (railInset
        + (HudSidebarLayout.railWidth - TalkieSidebarWordmark.height) / 2).rounded()

    var body: some View {
        Button(action: onToggle) {
            // The brand slate is drawn for light surfaces; the dark rail
            // takes the label ink instead.
            TalkieSidebarWordmark(
                progress: isCompact ? 1 : 0,
                color: colorScheme == .dark ? Ink.muted : TalkieBrandStyle.foreground
            )
                .opacity(hovering ? 1 : 0.9)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .padding(.leading, Self.leading)
        .frame(height: Self.bandHeight)
        .accessibilityLabel("Talkie")
        .accessibilityHint(isCompact ? "Shows sidebar labels" : "Hides sidebar labels")
        .help(isCompact ? "Show sidebar labels" : "Hide sidebar labels")
    }
}

/// Sidebar toggle in the window title bar, shown only while the
/// sidebar is collapsed. Lives in the standard macOS toolbar leading
/// slot — no floating chip overlay. When the sidebar is open the
/// wordmark itself is the toggle, so the title-bar button hides.
struct SidebarButtonOverlayModifier: ViewModifier {
    @Binding var columnVisibility: NavigationSplitViewVisibility

    func body(content: Content) -> some View {
        content
            .toolbar {
                if columnVisibility == .detailOnly {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                columnVisibility = .all
                            }
                        } label: {
                            Image(systemName: "sidebar.left")
                        }
                        .help("Show sidebar")
                    }
                }
            }
    }
}

private struct MouseBackNavigationModifier: ViewModifier {
    private static let backButtonNumber = 3

    let navigateBack: () -> Bool
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                installMonitorIfNeeded()
            }
            .onDisappear {
                removeMonitor()
            }
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }

        monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { event in
            guard event.buttonNumber == Self.backButtonNumber else {
                return event
            }

            return navigateBack() ? nil : event
        }
    }

    private func removeMonitor() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }
}

/// Debug overlays (only in DEBUG builds)
struct DebugOverlaysModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        content
            .coordinateSpace(name: "designGuides")
            .overlay(alignment: .bottomTrailing) {
                // Debug toolbar only visible when Design Mode is active (⌘⇧D)
                if DesignModeManager.shared.isEnabled {
                    TalkieDebugToolbar {
                        ListViewDebugContent()
                    }
                    .padding(.trailing, Spacing.sm)
                    .padding(.bottom, Spacing.sm)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)))
                }
            }
            .overlay {
                DesignToolsOverlay()
            }
            .animation(.easeInOut(duration: 0.15), value: DesignModeManager.shared.isEnabled)
        #else
        content
        #endif
    }
}

#if DEBUG
// MARK: - Design Guide Frame Measurement

/// Preference key for collecting named element frames for design guides
struct DesignGuideFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

extension View {
    /// Measure this view's frame in the "designGuides" coordinate space and report it
    func measureFrame(name: String) -> some View {
        self.background(GeometryReader { geo in
            Color.clear.preference(
                key: DesignGuideFrameKey.self,
                value: [name: geo.frame(in: .named("designGuides"))]
            )
        })
    }
}
#endif

/// Layout reacts to canonical selection; it never mirrors or rewrites routes.
private struct NavigationLayoutChangeModifier: ViewModifier {
    @Binding var columnVisibility: NavigationSplitViewVisibility
    let nav: NavigationState
    let sectionName: (NavigationSection) -> String
    let usesTwoColumns: Bool

    func body(content: Content) -> some View {
        content
            .onAppear {
                columnVisibility = nav.selectedSection == .systemConsole ? .detailOnly : .all
            }
            .onChange(of: nav.selectedSection) { previous, newSection in
                #if DEBUG
                if let newSection {
                    FrameRateMonitor.shared.beginNavigation(to: sectionName(newSection), source: "navigation-state")
                }
                #endif
                if newSection == .systemConsole {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        columnVisibility = .detailOnly
                    }
                } else if previous == .systemConsole {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        columnVisibility = .all
                    }
                } else if newSection == .workflows || !usesTwoColumns {
                    columnVisibility = .all
                }
            }
    }
}

// MARK: - Sidebar Tooltip Overlay

// `SidebarTooltipState` now lives in TalkieKit (alongside the shared Sidebar
// primitives that drive it). The overlay below stays here — it's app chrome.

/// Window-level tooltip — rendered above the sidebar column so it's never clipped.
/// Row anchors are in .global coordinate space. The overlay converts to local.
// `SidebarTooltipOverlay` + `SidebarTooltipArrow` now live in TalkieKit
// (alongside the shared Sidebar + SidebarTooltipState), color-parameterized so
// both Talkie and TalkieAgent render the same component. Mounted above at
// `sidebarView`'s overlay with `Theme` colors.

// MARK: - Toolbar Background Visibility (macOS 15+)

/// Applies toolbarBackgroundVisibility only on macOS 15+
struct ToolbarBackgroundVisibilityModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .toolbarBackgroundVisibility(
                    .automatic,
                    for: .windowToolbar
                )
        } else {
            content
        }
    }
}

// MARK: - Global Action Bar

/// Centered top bar with three elements: dictate (left), record (center), create (right).
/// Always visible. Record button expands to show elapsed time during recording.
/// Designed to feel native to the midnight aesthetic — no material blur, just surface + border.
private struct GlobalActionBar: View {
    @Environment(\.navigationState) private var nav

    private let controller = MemoRecordingController.shared
    private let screenRecorder = ScreenRecordingController.shared
    @State private var dictateHovered = false
    @State private var createHovered = false

    private var isPreparing: Bool { controller.state.isPreparing }
    private var isRecording: Bool { controller.state.isRecording }
    private var isProcessing: Bool { controller.state.isProcessing }
    private var captureStatusMessage: String? { controller.captureStatusMessage }
    private var isScreenRecording: Bool { screenRecorder.state == .recording }
    private var isScreenSelecting: Bool { screenRecorder.state == .selecting }
    private var isActive: Bool { isPreparing || isRecording || isScreenRecording || isScreenSelecting }

    var body: some View {
        HStack(spacing: 0) {
            // Left: Dictate
            actionButton(
                icon: "waveform",
                isHovered: $dictateHovered,
                help: "Dictations (D)"
            ) {
                nav.navigate(to: .dictations)
            }

            // Center: Record
            recordSection

            // Right: Create menu
            createMenuButton
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 1)
        .background(
            Capsule()
                .fill(Color(white: 0.06))
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.07), Color.white.opacity(0.03)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
        )
        .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        .shadow(color: .black.opacity(0.1), radius: 1, y: 1)
        .fixedSize(horizontal: true, vertical: true)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isActive)
        .animation(.easeInOut(duration: 0.2), value: isProcessing)
    }

    @State private var recordHovered = false

    // MARK: - Record Section

    private var recordSection: some View {
        Button(action: toggleRecording) {
            HStack(spacing: 5) {
                if isPreparing {
                    HStack(spacing: 4) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(.red.opacity(0.8))
                        Text("Preparing…")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.9)),
                            removal: .opacity
                    ))
                } else if isScreenRecording {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.dashed.badge.record")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.red.opacity(0.95))
                        Text("Screen")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.82))
                    }
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .leading)),
                        removal: .opacity.combined(with: .move(edge: .leading))
                    ))
                } else if isScreenSelecting {
                    HStack(spacing: 4) {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(.red.opacity(0.8))
                        Text("Selecting")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.9)),
                        removal: .opacity
                    ))
                } else if isRecording {
                    HStack(spacing: 4) {
                        Text(formatElapsed(controller.elapsedTime))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.9))

                        if captureStatusMessage != nil {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundColor(.orange.opacity(0.9))
                            Text("Mic reconnecting")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.orange.opacity(0.85))
                        }
                    }
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .leading)),
                        removal: .opacity.combined(with: .move(edge: .leading))
                    ))
                }

                RecordButtonContent(isRecording: isActive, isHovered: recordHovered)

                if isProcessing && !isRecording && !isPreparing {
                    HStack(spacing: 4) {
                        Image(systemName: "gearshape.2")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                        Text("Processing")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.5))
                    }
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
            }
            .padding(.horizontal, isActive || isProcessing ? 8 : 2)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(isActive ? Color.red.opacity(0.12) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { recordHovered = $0 }
        .disabled(isScreenSelecting)
        .help(isScreenRecording ? "Stop screen recording" : (isActive ? "Stop recording (R)" : "Record memo (R)"))
    }

    // MARK: - Action Button

    private func actionButton(
        icon: String,
        isHovered: Binding<Bool>,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(isHovered.wrappedValue ? 0.9 : 0.45))
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(Color.white.opacity(isHovered.wrappedValue ? 0.08 : 0))
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered.wrappedValue = $0 }
        .help(help)
    }

    // MARK: - Create Menu

    private var createMenuButton: some View {
        Menu {
            Button {
                nav.navigate(to: .drafts)
            } label: {
                Label("Compose", systemImage: "square.and.pencil")
            }

            Button {
                createNewNote()
            } label: {
                Label("Note", systemImage: "note.text")
            }

            Divider()

            Divider()

            Button {
                nav.navigate(to: .workflows)
            } label: {
                Label("Workflows", systemImage: "wand.and.stars")
            }

        } label: {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(createHovered ? 0.9 : 0.45))
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .tint(.white.opacity(createHovered ? 0.9 : 0.45))
        .frame(width: 24, height: 24)
        .background(
            Circle()
                .fill(Color.white.opacity(createHovered ? 0.12 : 0))
        )
        .onHover { createHovered = $0 }
        .help("Create new…")
    }

    // MARK: - Actions

    private func toggleRecording() {
        if isScreenRecording {
            Task { @MainActor in
                await screenRecorder.stopRecording()
            }
        } else if isRecording {
            controller.stopRecording()
        } else {
            controller.startRecording()
        }
    }

    private func createNewNote() {
        Task { @MainActor in
            let noteId = UUID()
            let note = TalkieObject.newNote(id: noteId, text: "")
            do {
                let repository = TalkieObjectRepository()
                try await repository.saveRecording(note)
                await RecordingsViewModel.shared.loadRecordings()
                nav.navigate(to: .recordings, params: ["recordingId": noteId.uuidString])
            } catch {
                Log(.ui).error("Failed to create note: \(error)")
            }
        }
    }

    private func formatElapsed(_ time: TimeInterval) -> String {
        let mins = Int(time) / 60
        let secs = Int(time) % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

/// Record button — red circle with morphing icon (dot → square) and pulsing ring.
private struct RecordButtonContent: View {
    let isRecording: Bool
    var isHovered: Bool = false
    @State private var isPulsing = false

    var body: some View {
        ZStack {
            // Hover ring (idle only)
            if !isRecording && isHovered {
                Circle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 24, height: 24)
            }

            // Pulsing ring when recording
            if isRecording {
                Circle()
                    .stroke(Color.red.opacity(0.4), lineWidth: 1.5)
                    .frame(width: 20, height: 20)
                    .scaleEffect(isPulsing ? 1.5 : 1.0)
                    .opacity(isPulsing ? 0.0 : 0.7)
                    .animation(
                        .easeOut(duration: 1.2).repeatForever(autoreverses: false),
                        value: isPulsing
                    )
            }

            Circle()
                .fill(isRecording ? Color.red : Color.red.opacity(isHovered ? 1.0 : 0.8))
                .frame(width: 18, height: 18)
                .scaleEffect(isHovered && !isRecording ? 1.12 : 1.0)
                .overlay(
                    Group {
                        if isRecording {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(Color.white)
                                .frame(width: 7, height: 7)
                        } else {
                            Circle()
                                .fill(Color.white.opacity(0.95))
                                .frame(width: 6, height: 6)
                        }
                    }
                )
                .shadow(color: Color.red.opacity(isRecording ? 0.4 : (isHovered ? 0.35 : 0.15)), radius: isRecording ? 5 : (isHovered ? 4 : 2), y: 0)
        }
        .frame(width: 24, height: 24)
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .onChange(of: isRecording) { _, recording in
            isPulsing = recording
        }
        .onAppear {
            if isRecording { isPulsing = true }
        }
    }
}

/// Subtle pulsing effect for the recording dot
private struct PulsingModifier: ViewModifier {
    @State private var isPulsing = false

    func body(content: Content) -> some View {
        content
            .opacity(isPulsing ? 0.4 : 1.0)
            .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: isPulsing)
            .onAppear { isPulsing = true }
    }
}

// MARK: - Preview

#Preview {
    AppNavigation()
        .frame(width: 1200, height: 800)
}

// MARK: - Backwards Compatibility Alias
typealias TalkieNavigationViewNative = AppNavigation
