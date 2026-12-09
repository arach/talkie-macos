//
//  WorkflowService.swift
//  Talkie macOS
//
//  Single entry point for workflow operations.
//  Combines WorkflowFileRepository (JSON files) + WorkflowPreferencesRepository (GRDB).
//  Replaces WorkflowManager.
//

import Foundation
import Observation
import TalkieKit

private let log = Log(.workflow)

// MARK: - Unified Workflow

/// A workflow with its preferences merged (what the UI sees)
struct Workflow: Identifiable, Hashable {
    let id: UUID
    let definition: WorkflowDefinition
    let source: WorkflowSource
    let filePath: URL

    // Preferences (from GRDB)
    var isEnabled: Bool
    var isPinned: Bool
    var autoRun: Bool
    var autoRunOrder: Int
    var sortOrder: Int
    var showInInterstitial: Bool = false
    var showInDrafts: Bool = false
    var appBundleIDs: [String] = []

    var slug: String { filePath.deletingPathExtension().lastPathComponent }

    // Convenience accessors
    var name: String { definition.name }
    var description: String { definition.description }
    var icon: String { definition.icon }
    var color: WorkflowColor { definition.color }
    var maintainer: String? { definition.maintainer }
    var steps: [WorkflowStep] { definition.steps }
    var createdAt: Date { definition.createdAt }
    var modifiedAt: Date { definition.modifiedAt }

    var isEditable: Bool { source.isEditable }
    var isSystem: Bool { source == .system }
    var isTalkieMaintained: Bool { definition.isTalkieMaintained }
    var hasMaintainer: Bool { definition.hasMaintainer }

    // MARK: - Hashable

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: Workflow, rhs: Workflow) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - Workflow Service

@MainActor
@Observable
final class WorkflowService {
    static let shared = WorkflowService()

    // MARK: - State

    /// All workflows (merged definition + preferences)
    private(set) var workflows: [Workflow] = []
    /// Advances whenever canonical definitions or preferences are reloaded.
    /// Views use this to propagate same-ID definition changes without changing
    /// WorkflowDefinition's identity-based equality semantics.
    private(set) var domainRevision: UInt64 = 0

    /// Quick access by ID
    private var workflowsByID: [UUID: Workflow] = [:]

    // MARK: - Dependencies

    private let fileRepo = WorkflowFileRepository.shared
    private let prefsRepo = WorkflowPreferencesRepository()
    private let configStore = WorkflowConfigurationStore.shared
    private let legacyAdoptionStore = WorkflowLegacyAdoptionStore()

    // MARK: - Initialization

    private init() {
        AppMode.guard(.lite, "WorkflowService")
        fileRepo.onFileSystemReload = { [weak self] in
            await self?.reload()
        }
    }

    /// Initialize the service (call on app launch)
    func initialize() async {
        log.info("Initializing WorkflowService")

        // Initialize file repository (creates directories, syncs bundled files, loads)
        await fileRepo.initialize()

        // Migrate from old WorkflowManager if needed
        await migrateFromLegacy()

        // Adopt editor-era code workspaces into the canonical Workflow domain.
        await adoptLegacyEditorWorkspaces()

        // Merge file data with preferences
        await reload()

        log.info("WorkflowService ready with \(workflows.count) workflows")
    }

    // MARK: - Reload

    /// Reload all workflows (merges file data with preferences)
    func reload() async {
        configStore.reloadFromDisk()
        // Get all loaded workflows from files
        let loaded = fileRepo.loadedWorkflows
        let allPrefs = (try? configStore.synchronize(loadedWorkflows: loaded, using: prefsRepo))
            ?? (try? prefsRepo.fetch(for: loaded.map(\.id)))
            ?? [:]

        // Merge into unified Workflow objects
        workflows = loaded.map { loaded in
            let prefs = allPrefs[loaded.id] ?? WorkflowPreference.defaults(for: loaded.id)
            return Workflow(
                id: loaded.id,
                definition: loaded.definition,
                source: loaded.definition.source,
                filePath: loaded.filePath,
                isEnabled: prefs.isEnabled,
                isPinned: prefs.isPinned,
                autoRun: prefs.autoRun,
                autoRunOrder: prefs.autoRunOrder,
                sortOrder: prefs.sortOrder,
                showInInterstitial: prefs.showInInterstitial,
                showInDrafts: prefs.showInDrafts,
                appBundleIDs: prefs.appBundleIDs
            )
        }

        // Sort: pinned first, then by sortOrder, then by name
        workflows.sort { a, b in
            if a.isPinned != b.isPinned { return a.isPinned && !b.isPinned }
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        // Use uniquingKeysWith to handle any duplicate IDs gracefully (shouldn't happen, but safety first)
        workflowsByID = Dictionary(workflows.map { ($0.id, $0) }) { _, new in new }
        domainRevision &+= 1
    }

    /// Refresh file-backed definitions before rebuilding the UI-facing models.
    /// Use this when an external writer, such as the agent console, may have
    /// created a workflow immediately before navigation.
    func reloadFromDisk() async {
        await fileRepo.reloadAll()
        await reload()
    }

    // MARK: - Read

    /// Get a workflow by ID
    func workflow(byID id: UUID) -> Workflow? {
        workflowsByID[id]
    }

    /// Get a workflow by its stable file-backed slug.
    ///
    /// Agent-authored flat workflows may omit a UUID, so their filename is the
    /// durable identity available when generating links from the agent console.
    func workflow(bySlug slug: String) -> Workflow? {
        let normalizedSlug = slug
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(/\.json$/, with: "")

        guard !normalizedSlug.isEmpty else { return nil }
        return workflows.first {
            $0.slug.localizedStandardCompare(normalizedSlug) == .orderedSame
        }
    }

    /// Get all workflows for a specific source
    func workflows(for source: WorkflowSource) -> [Workflow] {
        workflows.filter { $0.source == source }
    }

    /// Get all pinned workflows
    var pinnedWorkflows: [Workflow] {
        workflows.filter { $0.isPinned }
    }

    /// Get all auto-run workflows in order
    var autoRunWorkflows: [Workflow] {
        workflows
            .filter { $0.autoRun && $0.isEnabled }
            .sorted { $0.autoRunOrder < $1.autoRunOrder }
    }

    /// Get all enabled workflows
    var enabledWorkflows: [Workflow] {
        workflows.filter { $0.isEnabled }
    }

    /// Workflows whose declared input contract accepts a given record/media shape.
    func workflowsAccepting(
        _ objectType: TalkieObjectType,
        assetKind: WorkflowAssetKind? = nil,
        surface: WorkflowInvocationSurface? = nil
    ) -> [Workflow] {
        enabledWorkflows.filter { workflow in
            let inputs = workflow.definition.inputs
            guard inputs.accepts(objectType, assetKind: assetKind) else { return false }
            guard let surface else { return true }
            return inputs.surfaces.contains(surface)
        }
    }

    // MARK: - Actions (Context-Aware Quick Actions)

    /// Get actions (single-step LLM workflows) for the interstitial
    /// - Parameter sourceAppBundleID: The bundle ID of the app where recording started (optional filtering)
    /// - Returns: Workflows configured to appear in interstitial, filtered by app context
    func actionsForInterstitial(sourceAppBundleID: String? = nil) -> [Workflow] {
        do {
            let actionIDs = try prefsRepo.fetchInterstitialActionIDs(sourceAppBundleID: sourceAppBundleID)
            return actionIDs.compactMap { workflowsByID[$0] }
        } catch {
            log.error("Failed to fetch interstitial actions: \(error)")
            return []
        }
    }

    /// Get actions for drafts/quick edit mode
    /// - Parameter appPreset: Optional app preset name to filter by (e.g., "Email", "Code")
    /// - Returns: Workflows configured to appear in drafts, filtered by app preset
    func actionsForDrafts(appPreset: String? = nil) -> [Workflow] {
        do {
            let actionIDs = try prefsRepo.fetchDraftsActionIDs(appPreset: appPreset)
            return actionIDs.compactMap { workflowsByID[$0] }
        } catch {
            log.error("Failed to fetch drafts actions: \(error)")
            return []
        }
    }

    /// Get all available app presets for the drafts preset picker
    /// - Returns: Sorted list of preset names (e.g., ["Code", "Email", "Slack"])
    func availableAppPresets() -> [String] {
        do {
            return try prefsRepo.fetchAppPresets()
        } catch {
            log.error("Failed to fetch app presets: \(error)")
            return []
        }
    }

    /// Check if a workflow is configured as an action (shows in any context)
    func isAction(_ workflow: Workflow) -> Bool {
        do {
            let pref = try prefsRepo.fetch(for: workflow.id)
            return (pref?.showInInterstitial ?? false) || (pref?.showInDrafts ?? false)
        } catch {
            return false
        }
    }

    /// Get all workflows configured as actions (for the Actions settings view)
    var allActions: [Workflow] {
        workflows.filter { isAction($0) }
    }

    /// Update action context for a workflow
    func setActionContext(
        for workflowId: UUID,
        showInInterstitial: Bool? = nil,
        showInDrafts: Bool? = nil,
        appBundleIDs: [String]? = nil
    ) async throws {
        let fallback = workflowsByID[workflowId]
            .map { WorkflowConfiguration.WorkflowPreferenceSnapshot(workflow: $0.definition) }
            ?? .init()

        configStore.updateWorkflowPreference(for: workflowId, defaultingTo: fallback) {
            if let showInInterstitial { $0.showInInterstitial = showInInterstitial }
            if let showInDrafts { $0.showInDrafts = showInDrafts }
            if let appBundleIDs { $0.appBundleIDs = appBundleIDs }
        }
        await reload()
    }

    // MARK: - Create/Update/Delete

    /// Save a workflow definition (creates or updates in user/ directory)
    func save(_ definition: WorkflowDefinition, slug: String? = nil) async throws {
        try await fileRepo.save(definition, slug: slug)
        await reload()
    }

    /// Create an explicitly registered code-backed workflow. Merely placing a
    /// directory under Editor does not create Workflow domain membership.
    func createCodeWorkflow(
        name: String,
        description: String = "",
        entryPoint: String = "source.ts",
        inputs: WorkflowInputContract = .memoTranscript
    ) async throws -> Workflow {
        let id = UUID()
        let definition = WorkflowDefinition(
            id: id,
            name: fileRepo.nextAvailableName(for: name),
            description: description,
            inputs: inputs,
            codeWorkspace: WorkflowCodeWorkspace(workspaceID: id, entryPoint: entryPoint)
        )
        try await save(definition)
        guard let workflow = workflow(byID: id) else {
            throw WorkflowFileError.workflowNotFound(id)
        }
        return workflow
    }

    /// Delete a workflow (only works for user/ workflows)
    func delete(_ workflow: Workflow) async throws {
        guard let loaded = fileRepo.workflow(byID: workflow.id) else {
            throw WorkflowFileError.workflowNotFound(workflow.id)
        }
        // Keep the editor workspace and run history as retained artifacts. The
        // tombstone prevents the legacy scanner from recreating membership.
        legacyAdoptionStore.markDeleted(workflowID: workflow.id)
        try await fileRepo.delete(loaded)
        try? prefsRepo.delete(for: workflow.id)
        configStore.removeWorkflowPreference(for: workflow.id)
        if workflow.definition.codeWorkspace != nil {
            await unregisterEditorAdapter(for: workflow.id)
        }
        await reload()
    }

    /// Editor registration is a derived mirror of canonical Workflow domain
    /// membership. Deletion remains available while TalkieAgent is offline;
    /// the adoption tombstone above prevents the retained workspace from being
    /// rediscovered, while a live editor is reconciled immediately.
    private func unregisterEditorAdapter(for workflowID: UUID) async {
        do {
            struct Manifest: Decodable {
                let schemaVersion: Int
                let baseURL: String
                let environment: String
            }

            let directory = TalkieEnvironment.current.appSupportDirectory.appending(path: "Editor")
            let manifest = try JSONDecoder().decode(
                Manifest.self,
                from: Data(contentsOf: directory.appending(path: "endpoint.json"))
            )
            guard manifest.schemaVersion == 1,
                  manifest.environment == TalkieEnvironment.current.rawValue,
                  let baseURL = URL(string: manifest.baseURL),
                  baseURL.scheme == "http", baseURL.host == "127.0.0.1", baseURL.port != nil,
                  baseURL.user == nil, baseURL.password == nil,
                  baseURL.query == nil, baseURL.fragment == nil else {
                throw CocoaError(.fileReadCorruptFile)
            }

            let token = try String(
                contentsOf: directory.appending(path: "token"),
                encoding: .utf8
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { throw CocoaError(.fileReadCorruptFile) }

            var request = URLRequest(
                url: baseURL.appending(path: "api/workspaces/\(workflowID.uuidString.lowercased())")
            )
            request.httpMethod = "DELETE"
            request.timeoutInterval = 2
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) || http.statusCode == 404 else {
                throw URLError(.badServerResponse)
            }
        } catch {
            log.warning(
                "Workflow \(workflowID.uuidString) was deleted while its editor adapter could not be unregistered: \(error.localizedDescription)"
            )
        }
    }

    /// Duplicate a workflow to user/ directory
    func duplicate(_ workflow: Workflow, newName: String? = nil) async throws -> Workflow {
        guard let loaded = fileRepo.workflow(byID: workflow.id) else {
            throw WorkflowFileError.workflowNotFound(workflow.id)
        }
        let duplicated = try await fileRepo.duplicate(loaded, newName: newName)
        await reload()

        guard let registered = self.workflow(byID: duplicated.id) else {
            throw WorkflowFileError.workflowNotFound(duplicated.id)
        }
        return registered
    }

    // MARK: - Preferences

    /// Update enabled state
    func setEnabled(_ enabled: Bool, for workflowId: UUID) async throws {
        let fallback = workflowsByID[workflowId]
            .map { WorkflowConfiguration.WorkflowPreferenceSnapshot(workflow: $0.definition) }
            ?? .init()

        configStore.updateWorkflowPreference(for: workflowId, defaultingTo: fallback) {
            $0.isEnabled = enabled
        }
        await reload()
    }

    /// Update pinned state
    func setPinned(_ pinned: Bool, for workflowId: UUID) async throws {
        let fallback = workflowsByID[workflowId]
            .map { WorkflowConfiguration.WorkflowPreferenceSnapshot(workflow: $0.definition) }
            ?? .init()

        configStore.updateWorkflowPreference(for: workflowId, defaultingTo: fallback) {
            $0.isPinned = pinned
        }
        await reload()
    }

    /// Update auto-run state
    func setAutoRun(_ autoRun: Bool, for workflowId: UUID, order: Int = 0) async throws {
        let fallback = workflowsByID[workflowId]
            .map { WorkflowConfiguration.WorkflowPreferenceSnapshot(workflow: $0.definition) }
            ?? .init()

        configStore.updateWorkflowPreference(for: workflowId, defaultingTo: fallback) {
            $0.autoRun = autoRun
            $0.autoRunOrder = order
        }
        await reload()
    }

    /// Update sort order
    func setSortOrder(_ order: Int, for workflowId: UUID) async throws {
        let fallback = workflowsByID[workflowId]
            .map { WorkflowConfiguration.WorkflowPreferenceSnapshot(workflow: $0.definition) }
            ?? .init()

        configStore.updateWorkflowPreference(for: workflowId, defaultingTo: fallback) {
            $0.sortOrder = order
        }
        await reload()
    }

    /// Atomically replace externally editable workflow preferences in the
    /// canonical config.json-backed store.
    func setPreferences(
        _ preference: WorkflowConfiguration.WorkflowPreferenceSnapshot,
        for workflowId: UUID
    ) async throws {
        guard workflowsByID[workflowId] != nil else {
            throw WorkflowFileError.workflowNotFound(workflowId)
        }
        configStore.updateWorkflowPreference(for: workflowId, defaultingTo: preference) {
            $0 = preference
        }
        await reload()
    }





    // MARK: - Legacy Migration

    private let legacyMigrationKey = "workflowService_migrated_v1"

    private func adoptLegacyEditorWorkspaces() async {
        let initialLedger: WorkflowLegacyAdoptionStore.Ledger
        do {
            initialLedger = try legacyAdoptionStore.load()
        } catch {
            log.error("Editor adoption ledger is unreadable; skipping adoption to preserve tombstones: \(error.localizedDescription)")
            return
        }
        var ledger = initialLedger
        var definitionsByLegacyID: [String: UUID] = [:]
        for loaded in fileRepo.loadedWorkflows {
            if let legacyID = loaded.definition.codeWorkspace?.legacyBehaviorID {
                definitionsByLegacyID[legacyID] = loaded.definition.id
            }
        }

        for candidate in legacyAdoptionStore.candidates() {
            if ledger.receipts[candidate.id] != nil { continue }

            if let existingID = definitionsByLegacyID[candidate.id] {
                ledger.receipts[candidate.id] = .init(
                    legacyBehaviorID: candidate.id,
                    workflowID: existingID,
                    state: .adopted,
                    adoptedAt: Date(),
                    deletedAt: nil
                )
                continue
            }

            let workflowID = UUID()
            let definition = WorkflowDefinition(
                id: workflowID,
                name: candidate.name,
                description: "Adopted from the Talkie code editor.",
                inputs: WorkflowInputContract(
                    acceptedRecordTypes: [.memo, .dictation, .meeting],
                    requiredAssets: [.transcript],
                    surfaces: [.library, .memoDetail, .manual],
                    parameters: []
                ),
                codeWorkspace: WorkflowCodeWorkspace(
                    workspaceID: workflowID,
                    entryPoint: URL(fileURLWithPath: candidate.path).lastPathComponent,
                    legacyBehaviorID: candidate.id
                ),
                steps: [],
                createdAt: candidate.createdDate ?? Date(),
                modifiedAt: candidate.updatedDate ?? candidate.createdDate ?? Date()
            )

            do {
                try await fileRepo.save(definition, slug: candidate.id)
                ledger.receipts[candidate.id] = .init(
                    legacyBehaviorID: candidate.id,
                    workflowID: workflowID,
                    state: .adopted,
                    adoptedAt: Date(),
                    deletedAt: nil
                )
                log.info("Adopted legacy editor workspace as workflow: \(candidate.id)")
            } catch {
                log.error("Failed to adopt editor workspace '\(candidate.id)': \(error.localizedDescription)")
            }
        }

        do {
            try legacyAdoptionStore.save(ledger)
        } catch {
            log.error("Failed to persist editor adoption receipts: \(error.localizedDescription)")
        }
    }

    /// Migrate from old WorkflowManager (UserDefaults blob)
    private func migrateFromLegacy() async {
        // Check if already migrated
        guard !UserDefaults.standard.bool(forKey: legacyMigrationKey) else {
            return
        }

        log.info("Migrating from legacy WorkflowManager...")

        // Load legacy workflows from UserDefaults
        let legacyKey = "workflows_v2"
        guard let data = UserDefaults.standard.data(forKey: legacyKey),
              let legacyWorkflows = try? JSONDecoder().decode([WorkflowDefinition].self, from: data),
              !legacyWorkflows.isEmpty else {
            log.info("No legacy workflows to migrate")
            UserDefaults.standard.set(true, forKey: legacyMigrationKey)
            return
        }

        var migratedCount = 0

        for workflow in legacyWorkflows {
            // Skip system workflows (they're bundled now)
            if workflow.id == WorkflowDefinition.systemTranscribeWorkflowId ||
               workflow.id == WorkflowDefinition.heyTalkieWorkflowId {
                // Just migrate preferences
                try? prefsRepo.migrateFromDefinition(workflow)
                continue
            }

            // Save user workflows to user/ directory
            do {
                try await fileRepo.save(workflow)
                try? prefsRepo.migrateFromDefinition(workflow)
                migratedCount += 1
            } catch {
                log.error("Failed to migrate workflow '\(workflow.name)': \(error)")
            }
        }

        log.info("Migrated \(migratedCount) workflows from legacy storage")
        UserDefaults.standard.set(true, forKey: legacyMigrationKey)
    }
}
