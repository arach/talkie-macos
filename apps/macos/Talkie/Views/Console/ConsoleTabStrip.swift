//
//  ConsoleTabStrip.swift
//  Talkie
//
//  The Console's tab row: one strip of open tabs under the bezel title bar,
//  a `+` menu that reopens definitions or starts new sessions, and an
//  overflow menu when the row is wider than the bezel. Replaces the icon
//  rail (ConsoleTabRail) and the breadcrumb chips that lived in the title
//  bar.
//

import AppKit
import SwiftUI
import TalkieKit

// MARK: - Phase

/// Where a console tab is in its lifecycle, read off the session pool.
enum ConsoleTabPhase: Equatable {
    /// Open in the strip with nothing launched — restored at app start, or
    /// its session was ended.
    case idle
    case launching
    case running
    case exited(Int32)
    case failed(String)

    @MainActor
    init(state: ConsoleSessionPool.TabSessionState) {
        if let session = state.session {
            switch session.status {
            case .launching: self = .launching
            case .running: self = .running
            case .exited(let code): self = .exited(code)
            case .failed(let message): self = .failed(message)
            }
        } else if let error = state.launchError {
            self = .failed(error)
        } else {
            self = .idle
        }
    }

    var isLive: Bool {
        switch self {
        case .launching, .running: true
        case .idle, .exited, .failed: false
        }
    }

    var isOver: Bool {
        switch self {
        case .exited, .failed: true
        case .idle, .launching, .running: false
        }
    }

    var label: String {
        switch self {
        case .idle: "Idle"
        case .launching: "Launching"
        case .running: "Running"
        case .exited(let code): code == 0 ? "Exited" : "Exited \(code)"
        case .failed: "Failed"
        }
    }

    @MainActor
    var tint: Color {
        switch self {
        case .idle: Theme.current.foregroundMuted
        case .launching: Signal.solid
        case .running: Theme.current.accent
        case .exited(let code): code == 0 ? Theme.current.foregroundMuted : Signal.solid
        case .failed: SemanticColor.error
        }
    }
}

// MARK: - Strip

struct ConsoleTabStripActions {
    let select: (TabDefinition) -> Void
    let close: (TabDefinition) -> Void
    let endSession: (TabDefinition) -> Void
    let restart: (TabDefinition) -> Void
    let move: (TabDefinition, Int) -> Void
    let edit: (TabDefinition) -> Void
    let duplicate: (TabDefinition) -> Void
    let reveal: (TabDefinition) -> Void
    let deleteDefinition: (TabDefinition) -> Void
    let openClosed: (TabDefinition) -> Void
    let newFromTemplate: (TabDefinition) -> Void
    let newCustom: () -> Void
}

struct ConsoleTabStrip: View {
    /// Open tabs in strip order.
    let tabs: [TabDefinition]
    let activeId: String?
    /// Definitions on disk that are not open — offered under `+` › Open.
    let closedTabs: [TabDefinition]
    let templates: [TabDefinition]
    /// Definitions that failed to parse, keyed by file id.
    let errors: [String: String]
    let pool: ConsoleSessionPool
    let actions: ConsoleTabStripActions

    static let height: CGFloat = 32
    /// Inactive tabs stop one point short of the strip's bottom hairline; the
    /// active tab runs over it so it reads as attached to the pane below.
    static let tabHeight: CGFloat = 25
    static let activeTabHeight: CGFloat = 26

    @State private var contentWidth: CGFloat = 0
    @State private var viewportWidth: CGFloat = 0

    private var isOverflowing: Bool {
        contentWidth > viewportWidth + 0.5
    }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 2) {
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                            ConsoleTabStripItem(
                                tab: tab,
                                label: tab.displayLabel(number: index + 1),
                                isActive: tab.id == activeId,
                                state: pool.state(for: tab.id),
                                canMoveLeft: index > 0,
                                canMoveRight: index < tabs.count - 1,
                                actions: actions
                            )
                            .id(tab.id)
                        }
                    }
                    .padding(.leading, Spacing.sm)
                    .padding(.trailing, Spacing.xs)
                    .padding(.top, Self.height - Self.activeTabHeight)
                    .background(widthReader($contentWidth))
                }
                .frame(height: Self.height)
                .background(widthReader($viewportWidth))
                .onAppear { scrollToActive(proxy) }
                .onChange(of: activeId) { _, _ in scrollToActive(proxy) }
            }

            if isOverflowing {
                overflowMenu
            }

            newTabMenu
                .padding(.trailing, Spacing.sm)
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) {
            Rectangle()
                .fill(Theme.current.border.opacity(0.65))
                .frame(height: 1)
        }
        .background(Theme.current.surface1)
        .accessibilityIdentifier("console-tab-strip")
    }

    private func scrollToActive(_ proxy: ScrollViewProxy) {
        guard let activeId else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            proxy.scrollTo(activeId, anchor: nil)
        }
    }

    private func widthReader(_ width: Binding<CGFloat>) -> some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { width.wrappedValue = geo.size.width }
                .onChange(of: geo.size.width) { _, newWidth in
                    width.wrappedValue = newWidth
                }
        }
    }

    // MARK: Menus

    private var overflowMenu: some View {
        Menu {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                Button {
                    actions.select(tab)
                } label: {
                    Label(
                        tab.displayLabel(number: index + 1),
                        systemImage: tab.id == activeId ? "checkmark" : tab.symbolName
                    )
                }
            }
        } label: {
            stripGlyph("chevron.down")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 22, height: 22)
        .help("All tabs")
    }

    private var newTabMenu: some View {
        Menu {
            if !closedTabs.isEmpty {
                Section("Open") {
                    ForEach(closedTabs) { tab in
                        Button {
                            actions.openClosed(tab)
                        } label: {
                            Label(tab.label, systemImage: tab.symbolName)
                        }
                    }
                }
            }

            Section("New") {
                ForEach(templates) { template in
                    Button {
                        actions.newFromTemplate(template)
                    } label: {
                        Label("New \(template.label)", systemImage: template.symbolName)
                    }
                }

                Button {
                    actions.newCustom()
                } label: {
                    Label("Custom Tab…", systemImage: "slider.horizontal.3")
                }
            }

            if !errors.isEmpty {
                Section("Unreadable") {
                    ForEach(errors.keys.sorted(), id: \.self) { id in
                        Button {} label: {
                            Label("\(id) — \(errors[id] ?? "")", systemImage: "exclamationmark.triangle")
                        }
                        .disabled(true)
                    }
                }
            }
        } label: {
            stripGlyph("plus")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 22, height: 22)
        .help("New tab")
        .accessibilityIdentifier("console-new-tab")
    }

    private func stripGlyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Theme.current.foregroundSecondary)
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
    }
}

// MARK: - Item

private struct ConsoleTabStripItem: View {
    let tab: TabDefinition
    let label: String
    let isActive: Bool
    let state: ConsoleSessionPool.TabSessionState
    let canMoveLeft: Bool
    let canMoveRight: Bool
    let actions: ConsoleTabStripActions

    @State private var isHovered = false
    @State private var isCloseHovered = false

    private var phase: ConsoleTabPhase { ConsoleTabPhase(state: state) }
    private var hasSession: Bool { state.session != nil }
    private var showsClose: Bool { isActive || isHovered }
    private var height: CGFloat {
        isActive ? ConsoleTabStrip.activeTabHeight : ConsoleTabStrip.tabHeight
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: { actions.select(tab) }) {
                HStack(spacing: 6) {
                    TabIconView(tab: tab, size: 10, weight: .semibold)
                        .foregroundStyle(iconColor)
                        .frame(width: 12, height: 12)

                    Text(label)
                        .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(labelColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label) tab")

            trailingSlot
                .padding(.trailing, 6)
        }
        .frame(minWidth: 96, maxWidth: 184)
        .frame(height: height)
        .background(fill, in: ConsoleTabShape())
        .overlay {
            if isActive {
                ConsoleTabShape(closed: false)
                    .stroke(Theme.current.border.opacity(0.95), lineWidth: 1)
            }
        }
        .overlay(alignment: .top) {
            if isActive {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Theme.current.accent)
                    .frame(height: 2)
                    .padding(.horizontal, 5)
                    .padding(.top, 1)
            }
        }
        .contentShape(ConsoleTabShape())
        .onHover { isHovered = $0 }
        .help(tooltip)
        .contextMenu { contextMenu }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    @ViewBuilder
    private var trailingSlot: some View {
        if showsClose {
            Button(action: { actions.close(tab) }) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(isCloseHovered ? Theme.current.foreground : Theme.current.foregroundSecondary)
                    .frame(width: 16, height: 16)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(isCloseHovered ? Theme.current.surfaceHover : .clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isCloseHovered = $0 }
            .help("Close \(label)")
            .accessibilityLabel("Close \(label)")
        } else {
            statusGlyph
                .frame(width: 16, height: 16)
        }
    }

    @ViewBuilder
    private var statusGlyph: some View {
        if state.isStale, phase.isLive {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Signal.solid)
        } else {
            switch phase {
            case .running:
                PhosphorDot(color: Theme.current.accent, size: 5)
            case .launching:
                Circle()
                    .fill(Signal.solid)
                    .frame(width: 5, height: 5)
            case .exited:
                Circle()
                    .strokeBorder(phase.tint, lineWidth: 1)
                    .frame(width: 6, height: 6)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(SemanticColor.error)
            case .idle:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button("Restart Session") { actions.restart(tab) }
        Button("End Session") { actions.endSession(tab) }
            .disabled(!hasSession)
        Button("Close Tab") { actions.close(tab) }
        Divider()
        Button("Move Left") { actions.move(tab, -1) }
            .disabled(!canMoveLeft)
        Button("Move Right") { actions.move(tab, 1) }
            .disabled(!canMoveRight)
        Divider()
        Button("Edit Tab…") { actions.edit(tab) }
        Button("Duplicate Tab") { actions.duplicate(tab) }
        Button("Reveal in Finder") { actions.reveal(tab) }
        if !tab.readOnly {
            Divider()
            Button("Delete Definition", role: .destructive) { actions.deleteDefinition(tab) }
        }
    }

    private var fill: Color {
        if isActive { return Theme.current.surfaceBase }
        if isHovered { return Theme.current.surfaceHover }
        return .clear
    }

    private var iconColor: Color {
        if isActive { return Theme.current.accent }
        if phase.isOver || phase == .idle { return Theme.current.foregroundMuted }
        return Theme.current.foregroundSecondary
    }

    private var labelColor: Color {
        if isActive { return Theme.current.foreground }
        if phase.isOver || phase == .idle { return Theme.current.foregroundMuted }
        return Theme.current.foregroundSecondary
    }

    private var tooltip: String {
        var parts = [label, tab.harness.displayName]
        if let model = tab.model, !model.isEmpty {
            parts.append(model)
        }
        if !tab.cwd.isEmpty {
            parts.append(tab.cwd)
        }
        parts.append(phase.label)
        return parts.joined(separator: " · ")
    }
}

/// Tab silhouette: rounded top corners, square bottom so the active tab
/// meets the pane below it. `closed: false` leaves the bottom edge open for
/// stroking, so the active tab has no seam against the pane.
private struct ConsoleTabShape: Shape {
    var radius: CGFloat = 6
    var closed: Bool = true

    func path(in rect: CGRect) -> Path {
        let inset: CGFloat = closed ? 0 : 0.5
        let minX = rect.minX + inset
        let maxX = rect.maxX - inset
        let minY = rect.minY + inset
        let r = min(radius, (maxX - minX) / 2, rect.height)

        var path = Path()
        path.move(to: CGPoint(x: minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: minX, y: minY + r))
        path.addQuadCurve(to: CGPoint(x: minX + r, y: minY), control: CGPoint(x: minX, y: minY))
        path.addLine(to: CGPoint(x: maxX - r, y: minY))
        path.addQuadCurve(to: CGPoint(x: maxX, y: minY + r), control: CGPoint(x: maxX, y: minY))
        path.addLine(to: CGPoint(x: maxX, y: rect.maxY))
        if closed {
            path.closeSubpath()
        }
        return path
    }
}

// MARK: - Labels

extension TabDefinition {
    /// Strip label: the user's label, or "<family> <n>" when the label is
    /// empty or is only a number.
    func displayLabel(number: Int) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Int(trimmed) == nil else {
            return "\(familyLabel) \(number)"
        }
        return trimmed
    }

    /// The family a tab was minted from — "Claude", "Talkie Shell",
    /// "Bridge Logs" — with any numeric suffix stripped.
    var familyLabel: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, Int(trimmed) == nil {
            let pieces = trimmed.split(separator: " ")
            if pieces.count > 1, let last = pieces.last, Int(last) != nil {
                return pieces.dropLast().joined(separator: " ")
            }
            return trimmed
        }

        if shell?.initScript == TabPresets.bridgeLogsInitScriptPath {
            return "Bridge Logs"
        }
        if shell?.initScript?.contains("talkie-shell") == true {
            return "Talkie Shell"
        }

        switch harness {
        case .claudeCode: return "Claude"
        case .pi: return "Pi"
        case .shell: return "Shell"
        case .opencode: return "OpenCode"
        }
    }
}

// MARK: - Icon

struct TabIconView: View {
    let tab: TabDefinition
    var size: CGFloat = 16
    var weight: Font.Weight = .regular

    var body: some View {
        if tab.harness == .pi, let piImage = NSImage(named: "PiIcon") {
            Image(nsImage: piImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else if tab.harness == .claudeCode, let claudeImage = NSImage(named: "ProviderLogos/Anthropic") {
            Image(nsImage: claudeImage)
                .resizable()
                .renderingMode(.template)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else if tab.harness == .pi {
            Text("π")
                .font(TypeScale.display(size: size + 2, weight: weight))
        } else {
            Image(systemName: tab.symbolName)
                .font(.system(size: size, weight: weight))
        }
    }
}
