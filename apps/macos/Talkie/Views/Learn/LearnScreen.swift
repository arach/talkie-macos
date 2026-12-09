//
//  LearnScreen.swift
//  Talkie macOS
//
//  Agent-powered "Learn" interstitial — Scope theme replacement for
//  the data-listing StatsScreen. Not a dashboard of "things
//  you've done"; a discovery surface that puts Talkie's surface area
//  in front of you, with an agent box at the top to ask about it.
//
//  Ported from `design/studio/app/mac-learn/` (2026-05-17). See that
//  study's NOTES.md for the design rationale.
//
//  Composition: the article browser fills the page. The tips, features
//  and integrations sections below are no longer mounted (2026-11-01).
//

import SwiftUI
import TalkieKit
#if canImport(FoundationModels)
import FoundationModels
#endif

private let learnLog = Log(.ui)

// MARK: - Screen

struct LearnScreen: View {
    @Environment(\.navigationState) private var navigationState
    @State private var showingAISetup = false
    let onNavigate: (NavigationSection) -> Void
    let onOpenSettings: (SettingsSection) -> Void

    init(
        onNavigate: @escaping (NavigationSection) -> Void = { _ in },
        onOpenSettings: @escaping (SettingsSection) -> Void = { _ in }
    ) {
        self.onNavigate = onNavigate
        self.onOpenSettings = onOpenSettings
    }

    var body: some View {
        // Learn is the article browser, full height: no stats band, no card.
        knowledgeSection
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Surface.canvas)
        .appleIntelligenceSetupSheet(isPresented: $showingAISetup)
    }

    private func open(_ destination: LearnDestination) {
        switch destination {
        case .section(let section):
            onNavigate(section)
        case .settings(let section):
            onOpenSettings(section)
        case .agentSettings:
            ServiceManager.shared.live.showSettings()
        }
    }

    private func handleLearnBridgeURL(_ url: URL) {
        let host = url.host?.localizedLowercase ?? ""
        let path = url.pathComponents.dropFirst().first?.localizedLowercase ?? ""

        switch host {
        case "open":
            if !openBridgeSection(path) {
                learnLog.warning("Unhandled Learn open bridge: \(url.absoluteString)")
            }
        case "settings":
            guard !path.isEmpty else {
                open(.section(.settings))
                return
            }
            if let section = SettingsSection.from(path: path) {
                open(.settings(section.canonicalSection))
            } else {
                learnLog.warning("Unhandled Learn settings bridge: \(url.absoluteString)")
            }
        case "tray":
            learnLog.info("Ignoring Learn tray bridge; tray is retired", detail: path)
        case "home":
            open(.section(.home))
        case "compose":
            open(.section(.drafts))
        case "library":
            open(.section(.recordings))
        default:
            if !openBridgeSection(host) {
                learnLog.warning("Unhandled Learn bridge URL: \(url.absoluteString)")
            }
        }
    }

    @discardableResult
    private func openBridgeSection(_ rawTarget: String) -> Bool {
        let target = rawTarget
            .replacing("_", with: "-")
            .localizedLowercase

        switch target {
        case "home", "today":
            open(.section(.home))
        case "compose", "drafts":
            open(.section(.drafts))
        case "notes":
            open(.section(.notes))
        case "memos", "recordings", "library":
            open(.section(.recordings))
        case "dictations":
            open(.section(.dictations))
        case "workflows", "workflow":
            open(.section(.workflows))
        case "context", "context-rules", "rules":
            open(.section(.dictionary))
        case "console", "system-console", "agents":
            open(.section(.systemConsole))
        case "screenshots", "captures":
            open(.section(.screenshots))
        case "models":
            open(.section(.models))
        case "settings":
            open(.section(.settings))
        default:
            return false
        }
        return true
    }

    // MARK: - Knowledge

    private var knowledgeSection: some View {
        LearnKnowledgeBaseView(onBridgeAction: handleLearnBridgeURL)
    }

    // MARK: - Did you know

    private var tipsSection: some View {
        HomeSection(title: "Did you know?") {
            ForEach(Array(LearnTip.all.enumerated()), id: \.offset) { index, tip in
                LearnTipRow(tip: tip) { open(tip.destination) }
                if index < LearnTip.all.count - 1 { Hairline() }
            }
        }
    }

    // MARK: - Features

    private var featuresSection: some View {
        HomeSection(title: "Features") {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3),
                alignment: .leading,
                spacing: 4
            ) {
                ForEach(LearnFeature.all, id: \.name) { feature in
                    LearnFeatureTile(feature: feature) { open(feature.destination) }
                }
            }
            .padding(.top, 10)
        }
    }

    // MARK: - Integrations

    private var integrationsSection: some View {
        let registry = LLMProviderRegistry.shared
        let apple = AppleIntelligenceReadiness.current
        let others = registry.providers.filter { $0.id != "apple-local" }
        let connected = others.filter { registry.configuredProviderIds.contains($0.id) }.count
            + (apple.isReady ? 1 : 0)
        return HomeSection(
            title: "Integrations",
            detail: "\(connected) connected",
            link: HomeSectionLink(label: "Providers") { open(.settings(.aiProviders)) }
        ) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 32, alignment: .top), count: 2),
                alignment: .leading,
                spacing: 0
            ) {
                LearnIntegrationRow(
                    name: "Apple Intelligence",
                    state: apple.isReady ? .ready : .setup,
                    detail: apple.detail.sentenceCased
                ) {
                    // Always the live checklist: setup steps while it isn't
                    // ready, a status + smoke test once it is.
                    if case .unsupported = apple {
                        open(.settings(.aiProviders))
                    } else {
                        showingAISetup = true
                    }
                }
                ForEach(others, id: \.id) { provider in
                    let isConnected = registry.configuredProviderIds.contains(provider.id)
                    LearnIntegrationRow(
                        name: provider.name,
                        state: isConnected ? .ready : .off,
                        detail: integrationDetail(provider, connected: isConnected, registry: registry)
                    ) {
                        open(.settings(.aiProviders))
                    }
                }
            }
        }
        .task { await registry.refreshModels() }
    }

    private func integrationDetail(_ provider: LLMProvider, connected: Bool, registry: LLMProviderRegistry) -> String {
        guard connected else { return "Not set up" }
        if registry.selectedProviderId == provider.id, let model = registry.selectedModelId {
            return "Default · \(model)"
        }
        return "Connected"
    }
}

private enum LearnDestination {
    case section(NavigationSection)
    case settings(SettingsSection)
    case agentSettings
}

// MARK: - Content

private struct LearnTip {
    let symbol: String
    let hook: String
    let detail: String
    let link: String
    let destination: LearnDestination

    static let all: [LearnTip] = [
        .init(symbol: "plusminus", hook: "You can diff Compose edits",
              detail: "Voice instructions revise existing text; the changes show as inline diffs before you accept.",
              link: "Open Compose", destination: .section(.drafts)),
        .init(symbol: "viewfinder", hook: "Hyper+S captures with audio",
              detail: "The screen grab joins the current recording, pinned alongside the words.",
              link: "Shortcuts", destination: .agentSettings),
        .init(symbol: "app.badge", hook: "Context rules scope to apps",
              detail: "Bind a rule to one app, or to anywhere except Slack. The matcher reads the foreground app at trigger time.",
              link: "Dictionary", destination: .section(.dictionary)),
    ]
}

private struct LearnFeature {
    let symbol: String
    let name: String
    let detail: String
    let destination: LearnDestination

    static var all: [LearnFeature] {
        entries.filter {
            if case .section(.systemConsole) = $0.destination {
                return EmbeddedTerminalCapability.isEnabled
            }
            return true
        }
    }

    private static let entries: [LearnFeature] = [
        .init(symbol: "point.3.connected.trianglepath.dotted", name: "Workflows",
              detail: "Chain steps that run when a recording lands.", destination: .section(.workflows)),
        .init(symbol: "character.book.closed", name: "Dictionary",
              detail: "Change how Talkie behaves per app.", destination: .section(.dictionary)),
        .init(symbol: "terminal", name: "Terminals",
              detail: "Agent and shell tabs inside Talkie.", destination: .section(.systemConsole)),
        .init(symbol: "square.and.pencil", name: "Compose",
              detail: "Write and revise text by voice.", destination: .section(.drafts)),
        .init(symbol: "command", name: "Hyper keys",
              detail: "One chord layer for capture and delivery.", destination: .agentSettings),
        .init(symbol: "waveform", name: "Memos",
              detail: "Longer recordings with transcripts.", destination: .section(.recordings)),
    ]
}

// MARK: - Rows

private struct LearnTipRow: View {
    let tip: LearnTip
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: tip.symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.muted)
                    .frame(width: 24, height: 24)
                    .background(Ink.wash, in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(tip.hook)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Ink.primary)
                    Text(tip.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.muted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 3) {
                    Text(tip.link)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering ? Accent.solid : Ink.faint)
                .padding(.top, 4)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 12)
            .background(hovering ? Ink.washSubtle : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -6)
        .onHover { hovering = $0 }
    }
}

private struct LearnFeatureTile: View {
    let feature: LearnFeature
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: feature.symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.muted)
                    .frame(width: 24, height: 24)
                    .background(Ink.wash, in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(feature.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Ink.primary)
                    Text(feature.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.muted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(hovering ? Ink.washSubtle : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -8)
        .onHover { hovering = $0 }
    }
}

private struct LearnIntegrationRow: View {
    enum State { case ready, setup, off }

    let name: String
    let state: State
    let detail: String
    let action: () -> Void
    @SwiftUI.State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(name)
                    .font(.system(size: 13))
                    .foregroundStyle(state == .off ? Ink.muted : Ink.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(state == .setup ? Ink.muted : Ink.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 6)
            .frame(height: 36)
            .background(hovering ? Ink.washSubtle : .clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottom) { Hairline().padding(.horizontal, 6) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -6)
        .onHover { hovering = $0 }
    }

    private var dotColor: Color {
        switch state {
        case .ready: Positive.solid
        case .setup: Signal.solid
        case .off: Ink.subtle.opacity(0.5)
        }
    }
}

// MARK: - Apple Intelligence readiness

/// The on-device model's real state, so the Integrations tile stops
/// claiming "available" while macOS is still downloading the model or the
/// Mac and Siri languages disagree. Each reason maps to a step in the
/// `apple-on-device-model` Learn recipe.
enum AppleIntelligenceReadiness {
    case ready
    case needsSetup(String)
    case unsupported(String)

    static var current: AppleIntelligenceReadiness {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .ready
            case .unavailable(.appleIntelligenceNotEnabled):
                return .needsSetup("turn on apple intelligence")
            case .unavailable(.modelNotReady):
                return .needsSetup("model not ready")
            case .unavailable(.deviceNotEligible):
                return .unsupported("not supported on this mac")
            case .unavailable:
                return .needsSetup("unavailable")
            }
        }
        #endif
        return .unsupported("requires macOS 26")
    }

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var detail: String {
        switch self {
        case .ready: "on-device"
        case .needsSetup(let reason), .unsupported(let reason): reason
        }
    }
}

// MARK: - Apple Intelligence setup

/// Live checklist over `AppleIntelligenceDoctor`: re-checks every few
/// seconds while the model isn't ready, offers the fix each failing check
/// carries, and can hand the whole job to the Claude console, which runs
/// `talkie doctor ai` and drives System Settings itself.
struct AppleIntelligenceSetupSheet: View {
    let onOpenGuide: () -> Void
    let onChooseProvider: () -> Void
    let onAskAgent: () -> Void
    let onClose: () -> Void

    @State private var diagnosis: AppleIntelligenceDiagnosis?
    @State private var isSmokeTesting = false
    @State private var copiedCommand: String?

    private static let ok = Color.hex("54A06A")
    private static let modelChecks: Set<AppleIntelligenceDiagnosis.CheckID> = [.model, .power, .smokeTest]

    static let agentPrompt = """
    Apple Intelligence (Apple's on-device model) isn't ready on this Mac. \
    Run `talkie doctor ai --json` and fix every failing check. For an `openSettings` fix, \
    open that URL and make the change in System Settings yourself with computer use if you have it; \
    otherwise tell me exactly what to click. Then run `talkie doctor ai --wait 900 --smoke` and report the result.
    """

    @MainActor
    static func handOffToAgent(navigationState: NavigationState) {
        guard let session = navigationState.navigateToConsoleTab("claude", createIfMissing: TabPresets.claude) else { return }
        Task { @MainActor in
            // Give Claude Code's TUI time to come up before typing into it.
            for _ in 0..<20 where !session.isRunning {
                try? await Task.sleep(for: .milliseconds(250))
            }
            try? await Task.sleep(for: .seconds(3))
            guard session.isRunning else { return }
            session.send(agentPrompt + "\r")
        }
    }

    // MARK: State

    private enum Headline { case checking, ready, working, blocked }

    private var headline: Headline {
        guard let diagnosis else { return .checking }
        if diagnosis.ready { return .ready }
        return diagnosis.checks.contains { $0.status == .fail } ? .blocked : .working
    }

    private var title: String {
        switch headline {
        case .checking: "Checking this Mac…"
        case .ready: "Ready on this Mac"
        case .working: "Getting the model ready"
        case .blocked: "Needs one fix"
        }
    }

    private var subtitle: String {
        switch headline {
        case .checking, .ready: "On-device model · no key · nothing leaves this Mac"
        case .working, .blocked: diagnosis?.summary ?? ""
        }
    }

    private var tint: Color {
        switch headline {
        case .checking: Ink.subtle
        case .ready: Self.ok
        case .working: Signal.solid
        case .blocked: Danger.solid
        }
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 26)
                .padding(.top, 24)
                .padding(.bottom, 20)

            if let diagnosis {
                VStack(alignment: .leading, spacing: 18) {
                    group("Requirements", diagnosis.checks.filter { !Self.modelChecks.contains($0.id) })
                    group("Model", diagnosis.checks.filter { Self.modelChecks.contains($0.id) })
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 22)
            }

            Rectangle().fill(Stroke.subtle).frame(height: 0.5)

            footer
                .padding(.horizontal, 26)
                .padding(.vertical, 16)
        }
        .background(Surface.pane)
        .task {
            // Re-check until ready; downloads finish on their own schedule.
            while !Task.isCancelled {
                let next = await AppleIntelligenceDoctor.diagnose()
                if !isSmokeTesting {
                    withAnimation(.easeOut(duration: 0.2)) { diagnosis = next }
                }
                if next.ready { break }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            statusMark
            VStack(alignment: .leading, spacing: 5) {
                Text("Apple Intelligence")
                    .font(TypeScale.eyebrow)
                    .foregroundStyle(Ink.faint)
                Text(title)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(headline == .blocked ? Danger.text : Ink.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Ink.muted)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Ink.wash))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .keyboardShortcut(.cancelAction)
            .help("Close")
        }
    }

    private var statusMark: some View {
        ZStack {
            Circle().fill(tint.opacity(0.12))
            Circle().strokeBorder(tint.opacity(0.35), lineWidth: 1)
            switch headline {
            case .checking, .working:
                ProgressView().controlSize(.small).tint(tint)
            case .ready:
                Image(systemName: "checkmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
            case .blocked:
                Image(systemName: "exclamationmark").font(.system(size: 16, weight: .bold)).foregroundStyle(tint)
            }
        }
        .frame(width: 44, height: 44)
        .padding(.top, 2)
    }

    @ViewBuilder
    private func group(_ name: String, _ checks: [AppleIntelligenceDiagnosis.Check]) -> some View {
        if !checks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(name)
                    .font(TypeScale.eyebrow)
                    .foregroundStyle(Ink.muted)
                VStack(spacing: 0) {
                    ForEach(Array(checks.enumerated()), id: \.element.id) { index, check in
                        if index > 0 {
                            Rectangle().fill(Stroke.subtle).frame(height: 0.5).padding(.leading, 30)
                        }
                        row(check)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Ink.washSubtle))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Stroke.subtle, lineWidth: 0.5))
            }
        }
    }

    private func row(_ check: AppleIntelligenceDiagnosis.Check) -> some View {
        let needsFix = check.status != .ok && check.fix != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                dot(check.status)
                Text(check.title)
                    .font(.system(size: 13))
                    .foregroundStyle(check.status == .fail ? Ink.primary : Ink.dim)
                Spacer(minLength: 12)
                Text(check.detail)
                    .font(TypeScale.mono(size: 10, weight: .medium))
                    .foregroundStyle(check.status == .fail ? Danger.text : Ink.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if needsFix, let fix = check.fix {
                HStack(spacing: 8) {
                    Text(fix.title)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.muted)
                    Spacer(minLength: 8)
                    fixControl(fix)
                }
                .padding(.leading, 20)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, needsFix ? 10 : 9)
    }

    @ViewBuilder
    private func dot(_ status: AppleIntelligenceDiagnosis.Status) -> some View {
        switch status {
        case .pending:
            ProgressView().controlSize(.mini).frame(width: 10, height: 10)
        default:
            Circle()
                .fill(dotColor(status))
                .frame(width: 7, height: 7)
                .frame(width: 10, height: 10)
        }
    }

    private func dotColor(_ status: AppleIntelligenceDiagnosis.Status) -> Color {
        switch status {
        case .ok: Self.ok
        case .warn: Signal.solid
        case .fail: Danger.solid
        case .pending: Signal.solid
        case .skipped: Ink.subtle
        }
    }

    @ViewBuilder
    private func fixControl(_ fix: AppleIntelligenceDiagnosis.Fix) -> some View {
        switch fix.kind {
        case .openSettings:
            Button("Open Settings") {
                if let target = fix.target, let url = URL(string: target) { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(SetupCapsuleStyle(kind: .quiet, compact: true))
        case .runCommand:
            Button(copiedCommand == fix.target ? "Copied" : "Copy command") {
                guard let command = fix.target else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copiedCommand = command
            }
            .buttonStyle(SetupCapsuleStyle(kind: .quiet, compact: true))
        case .chooseProvider:
            Button("Choose provider", action: onChooseProvider)
                .buttonStyle(SetupCapsuleStyle(kind: .quiet, compact: true))
        case .wait:
            EmptyView()
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button(action: onOpenGuide) {
                HStack(spacing: 5) {
                    Image(systemName: "book").font(.system(size: 11))
                    Text("Setup guide")
                }
            }
            .buttonStyle(SetupCapsuleStyle(kind: .plain))
            Spacer()
            if diagnosis?.ready == true {
                Button {
                    Task {
                        isSmokeTesting = true
                        let result = await AppleIntelligenceDoctor.diagnose(smokeTest: true)
                        withAnimation(.easeOut(duration: 0.2)) { diagnosis = result }
                        isSmokeTesting = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isSmokeTesting { ProgressView().controlSize(.mini) }
                        Text(isSmokeTesting ? "Testing…" : "Test the model")
                    }
                }
                .buttonStyle(SetupCapsuleStyle(kind: .quiet))
                .disabled(isSmokeTesting)
            } else if diagnosis != nil && EmbeddedTerminalCapability.isEnabled {
                Button(action: onAskAgent) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").font(.system(size: 11))
                        Text("Let the agent fix it")
                    }
                }
                .buttonStyle(SetupCapsuleStyle(kind: .prominent))
                .help("Opens the Claude console, which runs talkie doctor ai and works through System Settings")
            }
        }
    }
}

// MARK: - Shared entry points

extension View {
    /// Presents the Apple Intelligence setup checklist with the standard
    /// wiring (guide → Learn article, provider → Settings, agent → Claude
    /// console), so every surface that shows Apple Intelligence can offer it.
    func appleIntelligenceSetupSheet(isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented) {
            AppleIntelligenceSetupSheet(
                onOpenGuide: {
                    isPresented.wrappedValue = false
                    NavigationState.shared.navigateToLearn(articleID: "apple-on-device-model")
                },
                onChooseProvider: {
                    isPresented.wrappedValue = false
                    NavigationState.shared.navigateToSettings(.aiProviders)
                },
                onAskAgent: {
                    isPresented.wrappedValue = false
                    AppleIntelligenceSetupSheet.handOffToAgent(navigationState: NavigationState.shared)
                },
                onClose: { isPresented.wrappedValue = false }
            )
            .frame(width: 520)
        }
    }
}

/// One-line live status for settings pages: dot, readiness, and the button
/// into the setup checklist ("Set up" while blocked, "Check setup" once ready).
struct AppleIntelligenceStatusRow: View {
    @State private var readiness = AppleIntelligenceReadiness.current
    @State private var showingSetup = false

    private var isReady: Bool { if case .ready = readiness { true } else { false } }

    private var dotColor: Color {
        switch readiness {
        case .ready: Color.hex("54A06A")
        case .needsSetup: Danger.solid
        case .unsupported: Ink.subtle
        }
    }

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: "apple.logo")
                .font(.system(size: 15))
                .foregroundStyle(Theme.current.foreground)
                .frame(width: ProviderRowMetrics.iconColumn, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Apple Intelligence")
                    .font(Theme.current.typeRowTitle)
                    .foregroundStyle(Theme.current.foreground)
                Text("On-device model · free · no key")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .lineLimit(1)
            }
            .frame(width: ProviderRowMetrics.nameColumn, alignment: .leading)
            // Status sits in the value column, where key rows show their key.
            HStack(spacing: 6) {
                Circle().fill(dotColor).frame(width: 6, height: 6)
                Text(isReady ? "Ready" : readiness.detail.prefix(1).uppercased() + readiness.detail.dropFirst())
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(isReady ? Theme.current.foregroundSecondary : Danger.text)
            }
            Spacer(minLength: Spacing.sm)
            Button(isReady ? "Check setup" : "Set up") { showingSetup = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(width: ProviderRowMetrics.actionsColumn, alignment: .trailing)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        .frame(minHeight: ProviderRowMetrics.rowHeight)
        .appleIntelligenceSetupSheet(isPresented: $showingSetup)
        .onChange(of: showingSetup) { _, open in
            if !open { readiness = AppleIntelligenceReadiness.current }
        }
    }
}

/// Capsule buttons for the setup sheet: prominent = cobalt (the user's
/// action), quiet = washed ink, plain = text only.
private struct SetupCapsuleStyle: ButtonStyle {
    enum Kind { case prominent, quiet, plain }
    let kind: Kind
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        SetupCapsuleBody(configuration: configuration, kind: kind, compact: compact)
    }

    private struct SetupCapsuleBody: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        let compact: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 11 : 12, weight: .medium))
                .foregroundStyle(foreground)
                .padding(.horizontal, kind == .plain ? 4 : (compact ? 10 : 14))
                .frame(height: compact ? 24 : 30)
                .background(Capsule().fill(background))
                .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }

        private var foreground: Color {
            switch kind {
            case .prominent: .white
            case .quiet: Ink.dim
            case .plain: hovering ? Accent.solid : Ink.muted
            }
        }

        private var background: Color {
            switch kind {
            case .prominent: Accent.solid.opacity(hovering ? 0.9 : 1)
            case .quiet: hovering ? Ink.primary.opacity(0.09) : Ink.wash
            case .plain: .clear
            }
        }
    }
}
