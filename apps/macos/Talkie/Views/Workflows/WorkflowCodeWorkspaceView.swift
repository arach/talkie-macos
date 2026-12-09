import SwiftUI
import AVFoundation
import TalkieKit
import WebKit

/// Connects a canonical code-backed Workflow to TalkieAgent's editor.
struct WorkflowCodeWorkspaceView: View {
    let workflow: WorkflowDefinition
    let domainRevision: UInt64
    let onSelectWorkflow: (Workflow) -> Void
    let onDeleteWorkflow: () -> Void

    private let workflowService = WorkflowService.shared
    @State private var endpoint: WorkflowEditorEndpoint?
    @State private var failure: String?
    @State private var retryID = UUID()
    @State private var renameDraft = ""
    @State private var showingRename = false
    @State private var showingDeleteConfirmation = false
    @State private var operationError: String?
    @State private var isPerformingOperation = false

    private var registeredWorkflow: Workflow? {
        workflowService.workflow(byID: workflow.id)
    }

    var body: some View {
        Group {
            if let endpoint, let registeredWorkflow,
               let codeWorkspace = registeredWorkflow.definition.codeWorkspace {
                VStack(spacing: 0) {
                    WorkflowCodeWorkspaceManagementBar(
                        workflow: registeredWorkflow.definition,
                        registeredWorkflow: registeredWorkflow,
                        isPerformingOperation: isPerformingOperation,
                        onToggleEnabled: {
                            updatePreference {
                                try await workflowService.setEnabled(!registeredWorkflow.isEnabled, for: workflow.id)
                            }
                        },
                        onTogglePinned: {
                            updatePreference {
                                try await workflowService.setPinned(!registeredWorkflow.isPinned, for: workflow.id)
                            }
                        },
                        onToggleAutoRun: {
                            updatePreference {
                                try await workflowService.setAutoRun(!registeredWorkflow.autoRun, for: workflow.id)
                            }
                        },
                        onRename: {
                            renameDraft = workflow.name
                            showingRename = true
                        },
                        onDuplicate: duplicateWorkflow,
                        onDelete: { showingDeleteConfirmation = true }
                    )
                    if let failure {
                        HStack { Text(failure).font(.callout); Spacer(); Button("Retry") { retryID = UUID(); self.failure = nil } }
                            .padding(12)
                    }
                    WorkflowEditorWebView(
                        endpoint: endpoint,
                        workflow: registeredWorkflow,
                        codeWorkspace: codeWorkspace,
                        domainRevision: domainRevision
                    ) { failure = $0 }
                        .id("\(endpoint.processID)-\(retryID)")
                }
            } else {
                ContentUnavailableView {
                    Label("Workflows", systemImage: "curlybraces")
                } description: {
                    Text(failure ?? "Connecting to TalkieAgent's workflow editor…")
                }
            }
        }
        .task {
            while !Task.isCancelled {
                do {
                    let discovered = try WorkflowEditorEndpoint.load()
                    if endpoint != discovered { endpoint = discovered; failure = nil }
                } catch {
                    if endpoint == nil { failure = "Waiting for TalkieAgent's editor. Open TalkieAgent and check its service status." }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .alert("Rename Workflow", isPresented: $showingRename) {
            TextField("Name", text: $renameDraft)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { renameWorkflow() }
                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(
            "Delete \(workflow.name)?",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Workflow", role: .destructive) { deleteWorkflow() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its workspace and run history will be retained.")
        }
        .alert("Workflow Error", isPresented: Binding(
            get: { operationError != nil },
            set: { if !$0 { operationError = nil } }
        )) {
            Button("OK") { operationError = nil }
        } message: {
            Text(operationError ?? "The workflow operation failed.")
        }
    }

    private func updatePreference(_ operation: @escaping @MainActor () async throws -> Void) {
        performOperation {
            try await operation()
            guard let refreshed = workflowService.workflow(byID: workflow.id) else {
                throw WorkflowFileError.workflowNotFound(workflow.id)
            }
            onSelectWorkflow(refreshed)
        }
    }

    private func renameWorkflow() {
        let name = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var definition = registeredWorkflow?.definition else { return }
        definition.name = name
        definition.modifiedAt = Date()
        performOperation {
            try await workflowService.save(definition)
            guard let refreshed = workflowService.workflow(byID: definition.id) else {
                throw WorkflowFileError.workflowNotFound(definition.id)
            }
            onSelectWorkflow(refreshed)
        }
    }

    private func duplicateWorkflow() {
        guard let registeredWorkflow else { return }
        performOperation {
            let duplicate = try await workflowService.duplicate(registeredWorkflow)
            onSelectWorkflow(duplicate)
        }
    }

    private func deleteWorkflow() {
        guard let registeredWorkflow else { return }
        performOperation {
            try await workflowService.delete(registeredWorkflow)
            onDeleteWorkflow()
        }
    }

    private func performOperation(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !isPerformingOperation else { return }
        isPerformingOperation = true
        Task { @MainActor in
            defer { isPerformingOperation = false }
            do { try await operation() }
            catch { operationError = error.localizedDescription }
        }
    }
}

private struct WorkflowCodeWorkspaceManagementBar: View {
    let workflow: WorkflowDefinition
    let registeredWorkflow: Workflow?
    let isPerformingOperation: Bool
    let onToggleEnabled: () -> Void
    let onTogglePinned: () -> Void
    let onToggleAutoRun: () -> Void
    let onRename: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: workflow.icon)
                .foregroundStyle(workflow.color.color)
            Text(workflow.name)
                .font(.headline)
                .lineLimit(1)
            Text("Code")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()

            Menu {
                if let registeredWorkflow {
                    Button(registeredWorkflow.isEnabled ? "Disable" : "Enable", action: onToggleEnabled)
                    Button(registeredWorkflow.isPinned ? "Unpin" : "Pin", action: onTogglePinned)
                    Button(registeredWorkflow.autoRun ? "Disable Auto-run" : "Enable Auto-run", action: onToggleAutoRun)

                    Divider()

                    Button("Rename…", action: onRename)
                    Button("Duplicate", action: onDuplicate)

                    Divider()

                    Button("Delete…", role: .destructive, action: onDelete)
                        .disabled(!registeredWorkflow.isEditable)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(isPerformingOperation || registeredWorkflow == nil)
            .help("Manage workflow")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Theme.current.surface1)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct WorkflowEditorEndpoint: Hashable {
    let url: URL
    let token: String
    let processID: Int32

    static func load() throws -> Self {
        struct Manifest: Decodable { let schemaVersion: Int; let baseURL: String; let environment: String; let pid: Int32 }
        let directory = TalkieEnvironment.current.appSupportDirectory.appending(path: "Editor")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: directory.appending(path: "endpoint.json")))
        guard manifest.schemaVersion == 1, manifest.environment == TalkieEnvironment.current.rawValue,
              let url = URL(string: manifest.baseURL), url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let token = try String(contentsOf: directory.appending(path: "token"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return Self(url: url, token: token, processID: manifest.pid)
    }
}

private struct WorkflowEditorWebView: NSViewRepresentable {
    let endpoint: WorkflowEditorEndpoint
    let workflow: Workflow
    let codeWorkspace: WorkflowCodeWorkspace
    /// Forces updateNSView for same-ID canonical definition edits while the
    /// existing WKWebView and its unsaved editor buffers stay mounted.
    let domainRevision: UInt64
    let onFailure: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFailure: onFailure) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let encoded = (try? JSONEncoder().encode(endpoint.token)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.__talkieEditorToken = \(encoded); window.__talkieEmbeddedTerminalEnabled = \(EmbeddedTerminalCapability.isEnabled);",
            injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        configuration.userContentController.add(context.coordinator, name: "talkieWorkflow")
        let view = WKWebView(frame: .zero, configuration: configuration)
        context.coordinator.webView = view
        context.coordinator.endpoint = endpoint
        context.coordinator.update(workflow, codeWorkspace)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        if let terminal = context.coordinator.terminal {
            terminal.frame = view.bounds
            view.addSubview(terminal)
        }
        view.load(URLRequest(url: endpoint.url))
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.endpoint = endpoint
        context.coordinator.update(workflow, codeWorkspace)
        context.coordinator.prepareAndSendSelection()
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.cancelDictation()
        coordinator.terminal?.teardown()
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "talkieWorkflow")
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var endpoint: WorkflowEditorEndpoint?
        private var workflow: Workflow?
        private var codeWorkspace: WorkflowCodeWorkspace?
        private var runTasks: [UUID: Task<Void, Never>] = [:]
        private var registeredWorkflowIDs: Set<UUID> = []
        private var preparingWorkflowIDs: Set<UUID> = []
        private var lastSelectionKey: String?
        private var isPageReady = false
        private struct DictationRequest: Equatable {
            let requestId: String
            let workflowId: String
            let conversationId: String
        }
        private var dictationRequest: DictationRequest?
        private var ownsDictationCapture = false
        let terminal = EmbeddedTerminalCapability.isEnabled ? WorkflowWorkspaceTerminal() : nil
        let onFailure: (String?) -> Void

        init(onFailure: @escaping (String?) -> Void) { self.onFailure = onFailure }
        func update(_ workflow: Workflow, _ codeWorkspace: WorkflowCodeWorkspace) {
            if self.workflow?.id != workflow.id { cancelDictation() }
            self.workflow = workflow
            self.codeWorkspace = codeWorkspace
        }

        func sendSelection(_ workflow: Workflow? = nil, _ codeWorkspace: WorkflowCodeWorkspace? = nil) {
            guard let workflow = workflow ?? self.workflow, let codeWorkspace = codeWorkspace ?? self.codeWorkspace else { return }
            guard isPageReady else { return }
            let input = workflow.definition.inputs
            let parameters: [[String: Any]] = input.parameters.map { parameter in
                var value: [String: Any] = [
                    "key": parameter.key,
                    "label": parameter.label,
                    "valueType": parameter.valueType.rawValue,
                    "required": parameter.required
                ]
                if let defaultValue = parameter.defaultValue { value["defaultValue"] = defaultValue }
                if let templateKey = parameter.templateKey { value["templateKey"] = templateKey }
                if let help = parameter.help { value["help"] = help }
                return value
            }
            let payload: [String: Any] = [
                "workflowId": workflow.id.uuidString.lowercased(),
                "name": workflow.name,
                "description": workflow.description,
                "entryPoint": codeWorkspace.entryPoint,
                "inputs": [
                    "acceptedRecordTypes": input.acceptedRecordTypes.map(\.rawValue),
                    "requiredAssets": input.requiredAssets.map(\.rawValue),
                    "surfaces": input.surfaces.map(\.rawValue),
                    "parameters": parameters
                ],
                "isEnabled": workflow.isEnabled,
                "isPinned": workflow.isPinned,
                "autoRun": workflow.autoRun,
                "modifiedAt": workflow.modifiedAt.ISO8601Format(.init(includingFractionalSeconds: true))
            ]
            guard let selectionData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
                  let selectionKey = String(data: selectionData, encoding: .utf8) else { return }
            guard selectionKey != lastSelectionKey else { return }
            lastSelectionKey = selectionKey
            call("__talkieWorkflowSelect", payload)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "talkieWorkflow", let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
            switch action {
            case "ready":
                isPageReady = true
                lastSelectionKey = nil
                prepareAndSendSelection()
            case "selectWorkflow":
                if let raw = body["workflowId"] as? String, let id = UUID(uuidString: raw) {
                    NavigationState.shared.navigate(to: .workflows, params: ["workflowId": id.uuidString])
                }
            case "executeWorkflow": execute(body)
            case "cancelWorkflow":
                if let workflow, let raw = body["runId"] as? String, let id = UUID(uuidString: raw) {
                    runTasks[id]?.cancel()
                    Task { try? await WorkflowExecutor.shared.cancelCodeWorkflowRun(workflowID: workflow.id, runID: id) }
                }
            case "dictationStart": startDictation(body)
            case "dictationStop": stopDictation(body)
            case "dictationCancel":
                if request(from: body) == dictationRequest { cancelDictation() }
            case "terminalLayout": updateTerminal(body)
            default: break
            }
        }

        private func request(from body: [String: Any]) -> DictationRequest? {
            guard let requestId = body["requestId"] as? String, !requestId.isEmpty,
                  let workflowId = body["workflowId"] as? String,
                  UUID(uuidString: workflowId) == workflow?.id,
                  let conversationId = body["conversationId"] as? String, !conversationId.isEmpty else { return nil }
            return DictationRequest(requestId: requestId, workflowId: workflowId, conversationId: conversationId)
        }

        private func sendDictation(_ request: DictationRequest, state: String, text: String? = nil, error: String? = nil) {
            var payload: [String: Any] = ["requestId": request.requestId, "workflowId": request.workflowId,
                                         "conversationId": request.conversationId, "state": state]
            if let text { payload["text"] = text }
            if let error { payload["error"] = error }
            call("__talkieWorkflowDictation", payload)
        }

        private func startDictation(_ body: [String: Any]) {
            guard let request = request(from: body) else { return }
            guard dictationRequest == nil else { return }
            dictationRequest = request
            sendDictation(request, state: "preparing")
            Task { @MainActor [weak self] in
                let permission: Bool
                switch AVCaptureDevice.authorizationStatus(for: .audio) {
                case .authorized: permission = true
                case .notDetermined: permission = await AVCaptureDevice.requestAccess(for: .audio)
                default: permission = false
                }
                guard let self, self.dictationRequest == request else { return }
                guard permission else {
                    self.dictationRequest = nil
                    self.sendDictation(request, state: "error", error: "Allow Talkie to use the microphone in System Settings → Privacy & Security → Microphone.")
                    return
                }
                let input = DictationInput.shared
                guard !input.isPreparing, !input.isRecording, !input.isTranscribing else {
                    self.dictationRequest = nil
                    self.sendDictation(request, state: "error", error: "Finish the current voice action before starting dictation.")
                    return
                }
                self.ownsDictationCapture = true
                do {
                    try await input.startCapture(purpose: .workflowChatDictation)
                    guard self.dictationRequest == request else { return }
                    self.sendDictation(request, state: "recording")
                } catch {
                    guard self.dictationRequest == request else { return }
                    self.ownsDictationCapture = false
                    self.dictationRequest = nil
                    self.sendDictation(request, state: "error", error: error.localizedDescription)
                }
            }
        }

        private func stopDictation(_ body: [String: Any]) {
            guard let request = request(from: body), request == dictationRequest,
                  ownsDictationCapture, DictationInput.shared.isRecording,
                  DictationInput.shared.activePurpose == .workflowChatDictation else { return }
            // Transcription cannot be interrupted by DictationInput. Cancellation
            // invalidates this request so its eventual result cannot edit a draft.
            sendDictation(request, state: "transcribing")
            Task { @MainActor [weak self] in
                guard let self, self.dictationRequest == request, self.ownsDictationCapture else { return }
                self.ownsDictationCapture = false
                do {
                    let text = try await DictationInput.shared.stopAndTranscribe()
                    guard self.dictationRequest == request else { return }
                    self.dictationRequest = nil
                    self.sendDictation(request, state: "idle", text: text)
                } catch {
                    guard self.dictationRequest == request else { return }
                    self.dictationRequest = nil
                    self.sendDictation(request, state: "error", error: error.localizedDescription)
                }
            }
        }

        func cancelDictation() {
            let previous = dictationRequest
            dictationRequest = nil
            if ownsDictationCapture, DictationInput.shared.activePurpose == .workflowChatDictation {
                DictationInput.shared.cancel()
            }
            ownsDictationCapture = false
            if let previous { sendDictation(previous, state: "idle") }
        }

        func prepareAndSendSelection() {
            guard let workflow, let codeWorkspace, let endpoint else { return }
            if registeredWorkflowIDs.contains(workflow.id) { sendSelection(workflow, codeWorkspace); return }
            guard preparingWorkflowIDs.insert(workflow.id).inserted else { return }
            Task { @MainActor [weak self] in
                defer { self?.preparingWorkflowIDs.remove(workflow.id) }
                do {
                    var request = URLRequest(url: endpoint.url.appending(path: "api/workspaces/\(workflow.id.uuidString.lowercased())"))
                    request.httpMethod = "PUT"
                    request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    var body: [String: String] = [
                        "workflowId": workflow.id.uuidString.lowercased(), "name": workflow.name,
                        "entryPoint": codeWorkspace.entryPoint
                    ]
                    if let legacy = codeWorkspace.legacyBehaviorID { body["legacyBehaviorId"] = legacy }
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (_, response) = try await URLSession.shared.data(for: request)
                    guard ((response as? HTTPURLResponse)?.statusCode ?? 500) < 300 else { throw URLError(.badServerResponse) }
                    guard self?.workflow?.id == workflow.id else { return }
                    self?.registeredWorkflowIDs.insert(workflow.id)
                    self?.sendSelection(workflow, codeWorkspace)
                } catch { self?.onFailure("The workflow workspace could not be prepared.") }
            }
        }

        private func updateTerminal(_ body: [String: Any]) {
            guard EmbeddedTerminalCapability.isEnabled, let terminal else { return }
            guard let workflow, body["workflowId"] as? String == workflow.id.uuidString.lowercased(),
                  let visible = body["visible"] as? Bool else { return }
            guard visible, let raw = body["rect"] as? [String: Any],
                  let x = raw["x"] as? Double, let y = raw["y"] as? Double,
                  let width = raw["width"] as? Double, let height = raw["height"] as? Double else {
                terminal.hide(); return
            }
            let cwd = TalkieEnvironment.current.appSupportDirectory
                .appending(path: "Editor/workspaces/\(workflow.id.uuidString.lowercased())/project", directoryHint: .isDirectory)
            do { try terminal.update(workflowID: workflow.id, cwd: cwd, rect: CGRect(x: x, y: y, width: width, height: height), visible: true) }
            catch { onFailure(error.localizedDescription) }
        }

        private func execute(_ body: [String: Any]) {
            guard let workflow, body["workflowId"] as? String == workflow.id.uuidString.lowercased(),
                  let raw = body["recordingId"] as? String, let recordingID = UUID(uuidString: raw) else { return }
            let runID = UUID()
            emit(workflow.id, runID, "queued")
            runTasks[runID] = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    emit(workflow.id, runID, "running")
                    _ = try await WorkflowDomainAPI.run(
                        id: workflow.id,
                        request: .init(recordingId: recordingID, runId: runID, parameters: nil)
                    )
                    emit(workflow.id, runID, "succeeded")
                } catch is CancellationError {
                    emit(workflow.id, runID, "cancelled")
                } catch {
                    emit(workflow.id, runID, "failed", error.localizedDescription)
                }
                runTasks.removeValue(forKey: runID)
            }
        }

        private func emit(_ workflowID: UUID, _ runID: UUID, _ status: String, _ error: String? = nil) {
            var payload: [String: Any] = ["workflowId": workflowID.uuidString.lowercased(), "runId": runID.uuidString.lowercased(), "status": status]
            if let error { payload["error"] = error }
            call("__talkieWorkflowRun", payload)
        }

        private func call(_ function: String, _ payload: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: data, encoding: .utf8) else { return }
            webView?.evaluateJavaScript("window.\(function)?.(\(json));")
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            cancelDictation()
            isPageReady = false
            lastSelectionKey = nil
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onFailure(nil); prepareAndSendSelection() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { onFailure("The editor connection was interrupted. Retry to reconnect.") }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { cancelDictation(); onFailure("The editor view stopped. Your saved code and runs are still available.") }
        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            guard let window = webView.window else { completionHandler(false); return }
            let alert = NSAlert(); alert.messageText = message; alert.addButton(withTitle: "Confirm"); alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn) }
        }
        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            if let window = webView.window ?? NSApp.mainWindow {
                panel.beginSheetModal(for: window) { response in completionHandler(response == .OK ? panel.urls : nil) }
            } else {
                completionHandler(panel.runModal() == .OK ? panel.urls : nil)
            }
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let endpoint, let url = navigationAction.request.url, url.scheme == endpoint.url.scheme,
                  url.host == endpoint.url.host, url.port == endpoint.url.port else { return .cancel }
            return .allow
        }
    }
}
