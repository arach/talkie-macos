import Foundation
import TalkieKit

/// Authenticated external API adapter for the same file-backed Workflow domain used by the native UI.
@MainActor
struct WorkflowDomainAPI {
    struct Record: Encodable {
        let definition: WorkflowDefinition
        let slug: String
        let source: String
        let preferences: WorkflowConfiguration.WorkflowPreferenceSnapshot

        init(_ workflow: Workflow) {
            definition = workflow.definition
            slug = workflow.slug
            switch workflow.source {
            case .system: source = "system"
            case .user: source = "user"
            case .imported: source = "imported"
            }
            preferences = .init(
                isEnabled: workflow.isEnabled, isPinned: workflow.isPinned,
                autoRun: workflow.autoRun, autoRunOrder: workflow.autoRunOrder,
                sortOrder: workflow.sortOrder, showInInterstitial: workflow.showInInterstitial,
                showInDrafts: workflow.showInDrafts, appBundleIDs: workflow.appBundleIDs
            )
        }
    }

    struct DomainInfoResponse: Encodable {
        let apiRequiresRunningApp = true
        let offlineEditsReloadAutomatically = true
        let definitionDirectories: [String]
        let configurationPath: String
    }
    struct ListResponse: Encodable { let workflows: [Record] }
    struct RecordResponse: Encodable { let workflow: Record }
    struct DeleteResponse: Encodable { let deletedID: UUID; let retainedArtifacts: Bool }
    struct RunRequest: Decodable { let recordingId: UUID; let runId: UUID?; let parameters: [String: String]?; var selectedScreenshotFilename: String? = nil }
    struct RunResponse: Encodable { let runId: UUID; let workflowId: UUID; let recordingId: UUID; let outputs: [String: String] }
    struct HistoryResponse: Encodable { let runs: [WorkflowRunModel] }

    struct APIError: LocalizedError {
        let statusCode: Int
        let message: String
        init(_ statusCode: Int, _ message: String) { self.statusCode = statusCode; self.message = message }
        var errorDescription: String? { message }
    }

    static func info() -> DomainInfoResponse {
        let root = TalkieEnvironment.current.appSupportDirectory.appending(path: "workflows", directoryHint: .isDirectory)
        return DomainInfoResponse(
            definitionDirectories: ["system", "user", "imported"].map { root.appending(path: $0, directoryHint: .isDirectory).path },
            configurationPath: root.appending(path: "config.json").path
        )
    }

    static func list() async -> ListResponse {
        await WorkflowService.shared.reloadFromDisk()
        return ListResponse(workflows: WorkflowService.shared.workflows.map(Record.init))
    }

    static func get(id: UUID) async throws -> RecordResponse {
        await WorkflowService.shared.reloadFromDisk()
        guard let workflow = WorkflowService.shared.workflow(byID: id) else { throw APIError(404, "Workflow not found.") }
        return RecordResponse(workflow: Record(workflow))
    }

    static func save(id: UUID?, definition: WorkflowDefinition, slug: String? = nil, expectedModifiedAt: Date? = nil) async throws -> RecordResponse {
        guard id == nil || id == definition.id else { throw APIError(422, "Body workflow ID must match the request path.") }
        await WorkflowService.shared.reloadFromDisk()
        let existing = WorkflowService.shared.workflow(byID: definition.id)
        if id == nil, existing != nil { throw APIError(409, "Workflow already exists; use PUT to update it.") }
        if id != nil, existing == nil { throw APIError(404, "Workflow not found.") }
        if let expectedModifiedAt, existing?.modifiedAt != expectedModifiedAt {
            throw APIError(409, "Workflow changed since the supplied expectedModifiedAt revision.")
        }
        var savedDefinition = definition
        if let existing {
            savedDefinition.modifiedAt = max(Date(), existing.modifiedAt.addingTimeInterval(1))
        }
        do { try await WorkflowService.shared.save(savedDefinition, slug: slug) }
        catch { throw APIError(422, error.localizedDescription) }
        return try await get(id: definition.id)
    }

    static func setPreferences(id: UUID, preference: WorkflowConfiguration.WorkflowPreferenceSnapshot) async throws -> RecordResponse {
        await WorkflowService.shared.reloadFromDisk()
        guard WorkflowService.shared.workflow(byID: id) != nil else { throw APIError(404, "Workflow not found.") }
        do { try await WorkflowService.shared.setPreferences(preference, for: id) }
        catch { throw APIError(422, error.localizedDescription) }
        return try await get(id: id)
    }

    static func delete(id: UUID, expectedModifiedAt: Date? = nil) async throws -> DeleteResponse {
        await WorkflowService.shared.reloadFromDisk()
        guard let workflow = WorkflowService.shared.workflow(byID: id) else { throw APIError(404, "Workflow not found.") }
        if let expectedModifiedAt, workflow.modifiedAt != expectedModifiedAt {
            throw APIError(409, "Workflow changed since the supplied expectedModifiedAt revision.")
        }
        do { try await WorkflowService.shared.delete(workflow) }
        catch { throw APIError(422, error.localizedDescription) }
        return DeleteResponse(deletedID: id, retainedArtifacts: true)
    }

    static func run(id: UUID, request: RunRequest) async throws -> RunResponse {
        await WorkflowService.shared.reloadFromDisk()
        guard let workflow = WorkflowService.shared.workflow(byID: id) else { throw APIError(404, "Workflow not found.") }
        guard workflow.isEnabled else { throw APIError(422, "Workflow is disabled.") }
        guard var recording = try await TalkieObjectRepository().fetchRecording(id: request.recordingId) else { throw APIError(404, "Recording not found.") }
        // Restrict the execution snapshot, never the saved Library object.
        if let filename = request.selectedScreenshotFilename {
            guard let screenshot = recording.screenshots.first(where: { $0.filename == filename }),
                  var assets = recording.assets else {
                throw APIError(422, "Selected screenshot no longer belongs to this recording.")
            }
            assets.screenshots = [screenshot]
            recording.assetsJSON = assets.toJSON()
        }
        var parameters = workflow.definition.inputs.parameters.reduce(into: [String: String]()) { defaults, specification in
            if let defaultValue = specification.defaultValue {
                defaults[specification.key] = defaultValue
            }
        }
        parameters.merge(request.parameters ?? [:]) { _, supplied in supplied }
        try validate(recording: recording, for: workflow.definition, parameters: parameters)
        let runID = request.runId ?? UUID()
        do {
            let outputs = try await WorkflowExecutor.shared.executeWorkflow(
                workflow.definition, for: recording, initialOutputs: parameters, runID: runID
            )
            return RunResponse(runId: runID, workflowId: id, recordingId: request.recordingId, outputs: outputs)
        } catch let error as WorkflowRunRequestError {
            throw APIError(409, error.localizedDescription)
        } catch { throw APIError(500, error.localizedDescription) }
    }

    static func history(workflowID: UUID? = nil, recordingID: UUID? = nil) async throws -> HistoryResponse {
        let runs = try await TalkieObjectRepository().fetchWorkflowRuns(
            workflowID: workflowID, recordingID: recordingID
        )
        return HistoryResponse(runs: runs)
    }

    private static func validate(recording: TalkieObject, for workflow: WorkflowDefinition, parameters: [String: String]) throws {
        guard let recordType = WorkflowRecordType(recording.type), workflow.inputs.acceptedRecordTypes.contains(recordType) else {
            throw APIError(422, "Recording type '\(recording.type.rawValue)' is not accepted by this workflow.")
        }
        let hasText = !(recording.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(recording.notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        for asset in workflow.inputs.requiredAssets {
            let available: Bool = switch asset {
            case .transcript, .text: hasText
            case .audio: recording.hasAudio
            case .screenshot: !recording.screenshots.isEmpty
            case .clip: !recording.clips.isEmpty
            case .image: !recording.screenshots.isEmpty || recording.attachments.contains { $0.kind == .image }
            case .meetingAudio: recording.type == .meeting && !(recording.assets?.speakerTurns ?? []).isEmpty
            }
            guard available || (asset == .transcript && workflow.startsWithTranscribe) else {
                throw APIError(422, "Recording is missing required workflow asset '\(asset.rawValue)'.")
            }
        }
        for parameter in workflow.inputs.parameters where parameter.required {
            guard let value = parameters[parameter.key], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw APIError(422, "Missing required workflow input parameter '\(parameter.key)'.")
            }
        }
    }
}
