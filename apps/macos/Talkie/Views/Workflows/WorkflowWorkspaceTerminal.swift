import AppKit
import Observation
import SwiftUI
import TalkieKit

/// Place above the WKWebView in the same native container. Rectangles are web
/// viewport CSS points; the host converts only the AppKit Y-axis here.
@MainActor
final class WorkflowWorkspaceTerminal: NSView {
    private struct Entry {
        let directory: URL
        let state: TerminalState
        let view: NSHostingView<TerminalSurface>
    }

    private var entries: [UUID: Entry] = [:]
    private var activeWorkflowID: UUID?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    /// Hiding preserves the PTY and terminal scrollback. Call teardown for a
    /// deleted workflow or when its owning workspace window is destroyed.
    func update(workflowID: UUID, cwd: URL, rect: CGRect, visible: Bool) throws {
        guard EmbeddedTerminalCapability.isEnabled else { hide(); return }
        guard visible else { hide(); return }
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite,
              rect.width > 1, rect.height > 1, let superview else {
            hide()
            return
        }
        let viewport = CGRect(origin: .zero, size: superview.bounds.size)
        let clipped = rect.intersection(viewport)
        guard !clipped.isNull, clipped.width > 1, clipped.height > 1 else { hide(); return }
        let directory = try validatedDirectory(cwd, workflowID: workflowID)
        if let existing = entries[workflowID], existing.directory != directory {
            teardown(workflowID: workflowID)
        }
        if entries[workflowID] == nil {
            entries[workflowID] = try makeEntry(workflowID: workflowID, directory: directory)
        }
        for (id, entry) in entries {
            entry.state.isActive = id == workflowID
            entry.view.isHidden = id != workflowID
        }
        activeWorkflowID = workflowID
        frame = CGRect(
            x: clipped.minX,
            y: superview.isFlipped ? clipped.minY : superview.bounds.height - clipped.maxY,
            width: clipped.width,
            height: clipped.height
        )
        isHidden = false
        entries[workflowID]?.view.frame = bounds
    }

    func hide() {
        for entry in entries.values { entry.state.isActive = false }
        // Release native focus immediately; SwiftUI's isActive update also
        // blurs the renderer so a hidden PTY cannot consume editor keystrokes.
        if let responder = window?.firstResponder as? NSView,
           responder === self || responder.isDescendant(of: self) {
            window?.makeFirstResponder(nil)
        }
        isHidden = true
        activeWorkflowID = nil
    }

    func teardown(workflowID: UUID) {
        guard let entry = entries.removeValue(forKey: workflowID) else { return }
        entry.state.isActive = false
        entry.state.session.handleConsoleClosed()
        entry.view.removeFromSuperview()
        if activeWorkflowID == workflowID { hide() }
    }

    func teardown() {
        hide()
        for id in Array(entries.keys) { teardown(workflowID: id) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window != nil, newWindow == nil { teardown() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func validatedDirectory(_ cwd: URL, workflowID: UUID) throws -> URL {
        let expected = TalkieEnvironment.current.appSupportDirectory
            .appending(path: "Editor/workspaces", directoryHint: .isDirectory)
            .appending(path: workflowID.uuidString.lowercased(), directoryHint: .isDirectory)
            .appending(path: "project", directoryHint: .isDirectory)
            .standardizedFileURL
        let requested = cwd.standardizedFileURL
        guard requested == expected,
              requested.resolvingSymlinksInPath() == expected,
              (try? requested.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw TerminalError.invalidWorkspace
        }
        return requested
    }

    private func makeEntry(workflowID: UUID, directory: URL) throws -> Entry {
        #if TALKIE_WITH_EMBEDDED_TERMINAL && canImport(Termini)
        guard let shell = ExecutableResolver.resolve("zsh") else { throw TerminalError.shellUnavailable }
        let workspace = ManagedAgentWorkspace(
            id: workflowID.uuidString.lowercased(),
            rootURL: directory,
            createdAt: Date(),
            profile: .helloWorld,
            contextFileURL: directory.appending(path: "WORKFLOW.md"),
            agentsFileURL: directory.appending(path: "AGENTS.md")
        )
        let session = ManagedAgentConsoleSession(profile: .localShell, workspace: workspace, prompt: "", notes: "")
        var environment = ExecutableResolver.enrichedEnvironment()
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TALKIE_WORKSPACE"] = directory.path
        let state = TerminalState(session: session)
        let hostingView = NSHostingView(rootView: TerminalSurface(state: state))
        hostingView.frame = bounds
        hostingView.autoresizingMask = [.width, .height]
        addSubview(hostingView)
        session.startWithLaunchSpec(.init(
            executableURL: shell,
            arguments: ["-i"],
            environment: environment,
            workingDirectoryURL: directory,
            sessionMode: .ephemeral,
            shouldSendInitialPrompt: false
        ), reason: "Workflow workspace shell")
        return Entry(directory: directory, state: state, view: hostingView)
        #else
        throw TerminalError.rendererUnavailable
        #endif
    }

    private enum TerminalError: LocalizedError {
        case invalidWorkspace, shellUnavailable, rendererUnavailable
        var errorDescription: String? {
            switch self {
            case .invalidWorkspace: "Workflow terminal workspace is unavailable or outside its assigned directory."
            case .shellUnavailable: "An interactive shell could not be found."
            case .rendererUnavailable: "The native terminal renderer is unavailable in this build."
            }
        }
    }

    @Observable
    fileprivate final class TerminalState {
        let session: ManagedAgentConsoleSession
        let replayToken = UUID()
        var isActive = false
        var isReady = false
        init(session: ManagedAgentConsoleSession) { self.session = session }
    }

    private struct TerminalSurface: View {
        @Bindable var state: TerminalState
        @Environment(\.colorScheme) private var colorScheme
        var body: some View {
            let settings = SettingsManager.shared
            let dark = colorScheme == .dark
            ManagedAgentTerminalView(
                session: state.session,
                isReady: $state.isReady,
                isActive: state.isActive,
                loaderReplayToken: state.replayToken,
                appearance: settings.consoleTerminalAppearance(isDark: dark),
                backgroundColor: settings.resolvedConsoleTerminalTheme(isDark: dark).backgroundColor,
                foregroundColor: settings.resolvedConsoleTerminalTheme(isDark: dark).foregroundColor
            )
            .id(state.session.id)
        }
    }
}
