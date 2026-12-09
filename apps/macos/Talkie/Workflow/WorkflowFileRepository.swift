//
//  WorkflowFileRepository.swift
//  Talkie macOS
//
//  File-based workflow storage with hot-reload support
//  Workflows are stored in two directories:
//  - system/: Protected workflows (Transcribe, Hey Talkie) - synced from bundle on update
//  - user/: User-created workflows - never touched by app updates
//
//  Templates are loaded directly from the app bundle (not synced to disk)
//

import Foundation
import Observation
import TalkieKit

private let log = Log(.workflow)

// MARK: - Workflow Source

/// Identifies where a workflow came from (file storage location)
enum WorkflowFileSource: String, Codable {
    case system     // Protected, synced from bundle on update
    case user       // User-created, never touched by app
    case imported   // Imported via URL, stored with credentials

    var directoryName: String {
        switch self {
        case .system: return "system"
        case .user: return "user"
        case .imported: return "imported"
        }
    }

    var isEditable: Bool {
        self == .user || self == .imported
    }
}

// MARK: - Loaded Workflow

/// A workflow loaded from a file, with source tracking
struct LoadedWorkflow: Identifiable {
    let definition: WorkflowDefinition
    let source: WorkflowFileSource
    let filePath: URL

    var id: UUID { definition.id }
    var slug: String { filePath.deletingPathExtension().lastPathComponent }
}

// MARK: - Workflow File Repository

/// Manages file-based workflow storage with FSEvents hot-reload
@MainActor
@Observable
final class WorkflowFileRepository {
    static let shared = WorkflowFileRepository()

    // MARK: - State

    /// All loaded workflows (from all sources)
    private(set) var loadedWorkflows: [LoadedWorkflow] = []

    /// Quick access by ID
    private var workflowsByID: [UUID: LoadedWorkflow] = [:]

    // MARK: - Paths

    private static var workflowsBaseURL: URL {
        TalkieEnvironment.current.appSupportDirectory
            .appendingPathComponent("workflows", isDirectory: true)
    }

    private static func directoryURL(for source: WorkflowFileSource) -> URL {
        workflowsBaseURL.appendingPathComponent(source.directoryName, isDirectory: true)
    }

    // MARK: - File Watching

    private var fileWatchSources: [DispatchSourceFileSystemObject] = []
    private var directoryDescriptors: [Int32] = []

    /// Lets the UI-facing service rebuild its merged models after an external
    /// writer changes a workflow file.
    @ObservationIgnored
    var onFileSystemReload: (@MainActor () async -> Void)?

    // MARK: - Initialization

    private init() {}

    /// Initialize repository and load workflows
    func initialize() async {
        log.info("Initializing WorkflowFileRepository")

        // Create directories
        ensureDirectoriesExist()

        // Sync bundled workflows to system/starters
        await syncBundledWorkflows()

        // Load all workflows
        await reloadAll()

        // Start watching for changes
        startFileWatching()

        log.info("Loaded \(loadedWorkflows.count) workflows")
    }

    // MARK: - Directory Setup

    private func ensureDirectoriesExist() {
        let fm = FileManager.default

        for source in [WorkflowFileSource.system, .user, .imported] {
            let url = Self.directoryURL(for: source)
            if !fm.fileExists(atPath: url.path) {
                do {
                    try fm.createDirectory(at: url, withIntermediateDirectories: true)
                    log.debug("Created directory: \(source.directoryName)")
                } catch {
                    log.error("Failed to create \(source.directoryName) directory: \(error)")
                }
            }
        }
    }

    // MARK: - Bundle Sync

    /// Track which app version we last synced system workflows from
    private static let syncVersionKey = "WorkflowFileRepository.lastSyncVersion"

    /// Sync bundled system workflows to system/ directory (only on app update or first run)
    private func syncBundledWorkflows() async {
        guard let resourcePath = Bundle.main.resourcePath else { return }

        // Only sync on first run or app update (not every startup)
        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let lastSyncVersion = UserDefaults.standard.string(forKey: Self.syncVersionKey)

        guard lastSyncVersion != currentVersion else {
            // Already synced for this version
            return
        }

        log.info("Syncing system workflows (version \(lastSyncVersion ?? "none") → \(currentVersion))")

        // Try both direct path and nested Resources/ path (Xcode folder reference creates nesting)
        let directPath = resourcePath
        let nestedPath = (resourcePath as NSString).appendingPathComponent("Resources")

        // System workflows (always overwrite)
        let systemPaths = [
            (directPath as NSString).appendingPathComponent("SystemWorkflows"),
            (nestedPath as NSString).appendingPathComponent("SystemWorkflows")
        ]

        let fm = FileManager.default
        let destDir = Self.directoryURL(for: .system)
        var synced = 0

        for path in systemPaths {
            if fm.fileExists(atPath: path) {
                do {
                    let files = try fm.contentsOfDirectory(atPath: path)
                    let jsonFiles = files.filter { $0.hasSuffix(".json") }

                    for filename in jsonFiles {
                        let srcURL = URL(fileURLWithPath: path).appendingPathComponent(filename)
                        let destURL = destDir.appendingPathComponent(filename)

                        // Overwrite system workflows from bundle
                        try? fm.removeItem(at: destURL)
                        try fm.copyItem(at: srcURL, to: destURL)
                        synced += 1
                    }
                } catch {
                    log.error("Failed to sync system workflows: \(error)")
                }
                break
            }
        }

        UserDefaults.standard.set(currentVersion, forKey: Self.syncVersionKey)
        log.info("Synced \(synced) system workflows")
    }

    // MARK: - Templates (from bundle, not synced)

    /// Load workflow templates from bundle for the template picker
    /// These are NOT synced to disk - just loaded on demand
    func loadTemplates() -> [WorkflowDefinition] {
        guard let resourcePath = Bundle.main.resourcePath else {
            log.error("No bundle resource path")
            return []
        }

        // Try both direct path and nested Resources/ path
        let directPath = resourcePath
        let nestedPath = (resourcePath as NSString).appendingPathComponent("Resources")
        let templatesPaths = [
            (directPath as NSString).appendingPathComponent("WorkflowTemplates"),
            (nestedPath as NSString).appendingPathComponent("WorkflowTemplates")
        ]

        let fm = FileManager.default
        var templates: [WorkflowDefinition] = []

        for templatesPath in templatesPaths {
            guard fm.fileExists(atPath: templatesPath) else { continue }

            do {
                let files = try fm.contentsOfDirectory(atPath: templatesPath)
                let jsonFiles = files.filter { $0.hasSuffix(".json") }

                for filename in jsonFiles {
                    let fileURL = URL(fileURLWithPath: templatesPath).appendingPathComponent(filename)
                    do {
                        let template = try SimpleWorkflowLoader.load(from: fileURL)
                        templates.append(template)
                    } catch {
                        log.error("Failed to load template \(filename): \(error)")
                    }
                }

                log.debug("Loaded \(templates.count) workflow templates from \(templatesPath)")
                break
            } catch {
                log.error("Failed to read templates directory: \(error)")
            }
        }

        if templates.isEmpty {
            log.warning("No WorkflowTemplates folder found in bundle")
        }

        return templates.sorted { $0.name < $1.name }
    }

    // MARK: - Loading

    /// Reload all workflows from disk
    func reloadAll() async {
        var all: [LoadedWorkflow] = []

        // Load system first, then user, then imported (later sources override earlier if same ID)
        for source in [WorkflowFileSource.system, .user, .imported] {
            let workflows = await loadWorkflows(from: source)
            all.append(contentsOf: workflows)
        }

        // Deduplicate by ID - keep the later one (user workflows override system)
        workflowsByID = Dictionary(all.map { ($0.id, $0) }) { existing, new in
            log.warning("Duplicate workflow ID: \(existing.id) - keeping '\(new.definition.name)' from \(new.source), discarding '\(existing.definition.name)' from \(existing.source)")
            return new
        }

        // Use deduplicated list (from dictionary values) to ensure no duplicates
        loadedWorkflows = Array(workflowsByID.values)
        log.info("Loaded \(loadedWorkflows.count) workflows")
    }

    private func loadWorkflows(from source: WorkflowFileSource) async -> [LoadedWorkflow] {
        let dir = Self.directoryURL(for: source)
        let fm = FileManager.default

        guard fm.fileExists(atPath: dir.path) else { return [] }

        var results: [LoadedWorkflow] = []

        do {
            let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            let jsonFiles = files.filter { $0.pathExtension == "json" }

            for fileURL in jsonFiles {
                do {
                    let workflow = try await loadWorkflow(from: fileURL)
                    results.append(LoadedWorkflow(
                        definition: workflow,
                        source: source,
                        filePath: fileURL
                    ))
                } catch {
                    log.error("Failed to load \(fileURL.lastPathComponent): \(error)")
                }
            }
        } catch {
            log.error("Failed to read \(source.directoryName) directory: \(error)")
        }

        return results
    }

    private func loadWorkflow(from fileURL: URL) async throws -> WorkflowDefinition {
        let data = try Data(contentsOf: fileURL)

        // Try native WorkflowDefinition format first
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let definition = try? decoder.decode(WorkflowDefinition.self, from: data) {
            return definition
        }

        // Fall back to SimpleWorkflowLoader for flat starter workflow format
        // (flat format uses same type names, just different structure)
        return try SimpleWorkflowLoader.load(from: fileURL)
    }

    // MARK: - CRUD Operations

    /// Get a workflow by ID
    func workflow(byID id: UUID) -> LoadedWorkflow? {
        workflowsByID[id]
    }

    /// Get all workflows for a specific source
    func workflows(for source: WorkflowFileSource) -> [LoadedWorkflow] {
        loadedWorkflows.filter { $0.source == source }
    }

    /// Save a workflow to the specified source directory
    /// Handles renames by deleting the old file if the slug changes
    func save(_ workflow: WorkflowDefinition, slug: String? = nil, source: WorkflowFileSource = .user) async throws {
        guard source != .system else {
            throw WorkflowFileError.cannotDeleteSystemWorkflow
        }
        if let codeWorkspace = workflow.codeWorkspace {
            guard codeWorkspace.workspaceID == workflow.id else {
                throw WorkflowFileError.invalidCodeWorkspace("workspaceID must equal the workflow id")
            }
            let entryPoint = codeWorkspace.entryPoint.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entryPoint.isEmpty,
                  !entryPoint.hasPrefix("/"),
                  !entryPoint.split(separator: "/").contains("..") else {
                throw WorkflowFileError.invalidCodeWorkspace("entryPoint must be a contained relative path")
            }
        }

        let effectiveSlug = slug ?? slugify(workflow.name)
        guard !effectiveSlug.isEmpty,
              effectiveSlug != ".", effectiveSlug != "..",
              !effectiveSlug.contains("/"), !effectiveSlug.contains("\\") else {
            throw WorkflowFileError.invalidSlug(effectiveSlug)
        }
        let newFileURL = Self.directoryURL(for: source).appendingPathComponent("\(effectiveSlug).json")

        if let occupyingWorkflow = loadedWorkflows.first(where: { $0.filePath == newFileURL && $0.definition.id != workflow.id }) {
            throw WorkflowFileError.slugCollision(effectiveSlug, occupyingWorkflow.definition.id)
        }

        let renamedWorkflow = workflowsByID[workflow.id].flatMap {
            $0.source.isEditable && $0.filePath != newFileURL ? $0 : nil
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let data = try encoder.encode(workflow)
        try data.write(to: newFileURL, options: .atomic)

        if let renamedWorkflow, FileManager.default.fileExists(atPath: renamedWorkflow.filePath.path) {
            try FileManager.default.removeItem(at: renamedWorkflow.filePath)
            log.info("Renamed workflow: deleted old file \(renamedWorkflow.filePath.lastPathComponent)")
        }

        log.info("Saved workflow: \(workflow.name) to \(newFileURL.lastPathComponent)")

        // Reload to pick up the change
        await reloadAll()
    }

    /// Delete a workflow (only works for user/ workflows)
    func delete(_ workflow: LoadedWorkflow) async throws {
        guard workflow.source == .user else {
            throw WorkflowFileError.cannotDeleteSystemWorkflow
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: workflow.filePath.path) {
            try fm.removeItem(at: workflow.filePath)
        } else {
            log.warning("Workflow file already missing during delete: \(workflow.filePath.lastPathComponent)")
        }
        log.info("Deleted workflow: \(workflow.definition.name)")

        await reloadAll()
    }

    /// Duplicate a workflow to user/ directory
    func duplicate(_ workflow: LoadedWorkflow, newName: String? = nil) async throws -> LoadedWorkflow {
        var copy = workflow.definition
        let copyID = UUID()
        let copyName = newName ?? nextAvailableCopyName(for: workflow.definition.name)
        copy = WorkflowDefinition(
            id: copyID,
            name: copyName,
            description: workflow.definition.description,
            icon: workflow.definition.icon,
            color: workflow.definition.color,
            maintainer: workflow.definition.maintainer,
            inputs: workflow.definition.inputs,
            codeWorkspace: workflow.definition.codeWorkspace.map {
                WorkflowCodeWorkspace(workspaceID: copyID, entryPoint: $0.entryPoint)
            },
            steps: workflow.definition.steps,
            isEnabled: workflow.definition.isEnabled,
            isPinned: false,  // Duplicates start unpinned
            autoRun: false,   // Don't auto-run duplicates
            createdAt: Date(),
            modifiedAt: Date()
        )

        let slug = slugify(copy.name)
        var copiedProjectURL: URL?
        if let originalWorkspace = workflow.definition.codeWorkspace {
            let workspaceRoot = TalkieEnvironment.current.appSupportDirectory
                .appending(path: "Editor/workspaces", directoryHint: .isDirectory)
            let sourceProject = workspaceRoot
                .appending(path: originalWorkspace.workspaceID.uuidString.lowercased(), directoryHint: .isDirectory)
                .appending(path: "project", directoryHint: .isDirectory)
            let destinationProject = workspaceRoot
                .appending(path: copyID.uuidString.lowercased(), directoryHint: .isDirectory)
                .appending(path: "project", directoryHint: .isDirectory)
            guard FileManager.default.fileExists(atPath: sourceProject.path) else {
                throw WorkflowFileError.invalidCodeWorkspace("source project is unavailable")
            }
            try FileManager.default.createDirectory(at: destinationProject.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: sourceProject, to: destinationProject)
            copiedProjectURL = destinationProject.deletingLastPathComponent()
        }
        do {
            try await save(copy, slug: slug)
        } catch {
            if let copiedProjectURL { try? FileManager.default.removeItem(at: copiedProjectURL) }
            throw error
        }

        guard let duplicated = workflowsByID[copy.id] else {
            throw WorkflowFileError.workflowNotFound(copy.id)
        }
        return duplicated
    }

    private func nextAvailableCopyName(for originalName: String) -> String {
        nextAvailableName(for: "\(originalName) Copy")
    }

    func nextAvailableName(for baseName: String) -> String {
        var candidate = baseName
        var suffix = 2

        while loadedWorkflows.contains(where: { $0.slug == slugify(candidate) }) {
            candidate = "\(baseName) \(suffix)"
            suffix += 1
        }
        return candidate
    }

    // MARK: - File Watching

    private func startFileWatching() {
        stopFileWatching()

        for source in [WorkflowFileSource.system, .user, .imported] {
            let dir = Self.directoryURL(for: source)
            watchDirectory(dir)
        }
        watchDirectory(Self.workflowsBaseURL)
    }

    private func stopFileWatching() {
        for source in fileWatchSources {
            source.cancel()
        }
        fileWatchSources.removeAll()

        for fd in directoryDescriptors {
            close(fd)
        }
        directoryDescriptors.removeAll()
    }

    private func watchDirectory(_ url: URL) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {
            log.error("Failed to open \(url.path) for watching")
            return
        }

        directoryDescriptors.append(fd)

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            // Vnode events are level-triggered. Consume the accumulated flags
            // before reloading or the same event immediately fires again.
            _ = source.data
            Task { @MainActor in
                log.debug("File change detected in \(url.lastPathComponent)")
                guard let self else { return }
                await self.reloadAll()
                await self.onFileSystemReload?()
            }
        }

        source.setCancelHandler {
            close(fd)
        }

        source.resume()
        fileWatchSources.append(source)
    }

    // MARK: - Helpers

    /// Convert a name to a filesystem-safe slug
    private func slugify(_ name: String) -> String {
        var slug = name.lowercased()

        // Replace spaces with dashes
        slug = slug.replacingOccurrences(of: " ", with: "-")

        // Remove non-alphanumeric except dashes
        slug = slug.components(separatedBy: CharacterSet.alphanumerics.union(.init(charactersIn: "-")).inverted).joined()

        // Collapse multiple dashes
        while slug.contains("--") {
            slug = slug.replacingOccurrences(of: "--", with: "-")
        }

        // Trim dashes from ends
        slug = slug.trimmingCharacters(in: .init(charactersIn: "-"))

        // Ensure not empty
        if slug.isEmpty {
            slug = "workflow-\(UUID().uuidString.prefix(8))"
        }

        return slug
    }

    // Note: No deinit needed - this is a singleton that lives for app lifetime
    // File watching is cleaned up by the OS when the process terminates
}

// MARK: - Errors

enum WorkflowFileError: LocalizedError {
    case cannotDeleteSystemWorkflow
    case workflowNotFound(UUID)
    case invalidJSON(String)
    case invalidCodeWorkspace(String)
    case invalidSlug(String)
    case slugCollision(String, UUID)

    var errorDescription: String? {
        switch self {
        case .cannotDeleteSystemWorkflow:
            return "Cannot delete system workflows. Duplicate to user folder first."
        case .workflowNotFound(let id):
            return "Workflow not found: \(id)"
        case .invalidJSON(let detail):
            return "Invalid workflow JSON: \(detail)"
        case .invalidCodeWorkspace(let detail):
            return "Invalid code workspace: \(detail)"
        case .invalidSlug(let slug):
            return "Invalid workflow slug: \(slug)"
        case .slugCollision(let slug, let workflowID):
            return "Workflow slug '\(slug)' belongs to another workflow (\(workflowID))."
        }
    }
}
