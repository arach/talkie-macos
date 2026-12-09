//
//  DictionaryManager.swift
//  Talkie
//
//  Manages multiple dictionaries - coordinates between UI and file storage
//  Syncs enabled entries to Engine for processing
//

import Foundation
import Combine
import TalkieKit

private let log = Log(.system)

@MainActor
final class DictionaryManager: ObservableObject {
    static let shared = DictionaryManager()
    private var dictionaryChanges: AnyCancellable?
    private var refreshingSettings = false
    private var reloadPending = false

    // MARK: - Published State

    @Published private(set) var dictionaries: [TalkieDictionary] = []
    @Published private(set) var isLoaded: Bool = false
    @Published private(set) var isLoading: Bool = false

    /// Global enable/disable for dictionary processing
    /// Written to shared settings so TalkieAgent can read it
    @Published var isGloballyEnabled: Bool {
        didSet {
            guard oldValue != isGloballyEnabled, !refreshingSettings else { return }
            TalkieSharedSettings.set(isGloballyEnabled, forKey: AgentSettingsKey.dictionaryEnabled)
            DictionaryStoreChange.post()
            syncToEngine()
        }
    }

    /// Enable/disable symbolic mapping (slash → /, dash → -, etc.)
    /// Written to shared settings so TalkieAgent can read it
    @Published var isSymbolicMappingEnabled: Bool {
        didSet {
            guard oldValue != isSymbolicMappingEnabled, !refreshingSettings else { return }
            TalkieSharedSettings.set(isSymbolicMappingEnabled, forKey: AgentSettingsKey.symbolicMappingEnabled)
            DictionaryStoreChange.post()
            Task {
                await EngineClient.shared.setSymbolicMappingEnabled(isSymbolicMappingEnabled)
            }
        }
    }

    /// Enable/disable filler-word removal (um/uh/uhm variants)
    /// Written to shared settings so TalkieAgent can read it
    @Published var isFillerRemovalEnabled: Bool {
        didSet {
            guard oldValue != isFillerRemovalEnabled, !refreshingSettings else { return }
            TalkieSharedSettings.set(isFillerRemovalEnabled, forKey: AgentSettingsKey.fillerRemovalEnabled)
            DictionaryStoreChange.post()
            Task {
                await EngineClient.shared.setFillerRemovalEnabled(isFillerRemovalEnabled)
            }
        }
    }

    // MARK: - Computed

    /// The default (system) dictionary — always present, not deletable
    var defaultDictionary: TalkieDictionary? {
        dictionaries.first(where: { $0.source == .system })
    }

    /// All non-system dictionaries (named/additional)
    var namedDictionaries: [TalkieDictionary] {
        dictionaries.filter { $0.source != .system }
    }

    /// Total entry count across all dictionaries
    var totalEntryCount: Int {
        dictionaries.reduce(0) { $0 + $1.entries.count }
    }

    /// Total enabled entry count
    var enabledEntryCount: Int {
        dictionaries
            .filter { $0.isEnabled }
            .reduce(0) { $0 + $1.enabledEntryCount }
    }

    /// All enabled entries from enabled dictionaries (for Engine)
    var allEnabledEntries: [DictionaryEntry] {
        dictionaries
            .filter { $0.isEnabled }
            .flatMap { $0.enabledEntries }
    }

    // MARK: - Init

    private init() {
        self.isGloballyEnabled = TalkieSharedSettings.bool(forKey: AgentSettingsKey.dictionaryEnabled)
        // Default to true if not set (matches previous always-on behavior)
        if TalkieSharedSettings.object(forKey: AgentSettingsKey.symbolicMappingEnabled) == nil {
            self.isSymbolicMappingEnabled = true
        } else {
            self.isSymbolicMappingEnabled = TalkieSharedSettings.bool(forKey: AgentSettingsKey.symbolicMappingEnabled)
        }
        if TalkieSharedSettings.object(forKey: AgentSettingsKey.fillerRemovalEnabled) == nil {
            self.isFillerRemovalEnabled = true
        } else {
            self.isFillerRemovalEnabled = TalkieSharedSettings.bool(forKey: AgentSettingsKey.fillerRemovalEnabled)
        }
        dictionaryChanges = DistributedNotificationCenter.default()
            .publisher(for: DictionaryStoreChange.notification)
            .sink { [weak self] notification in
                guard notification.object as? String != DictionaryStoreChange.sender else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    TalkieSharedSettings.synchronize()
                    self.refreshingSettings = true
                    self.isGloballyEnabled = TalkieSharedSettings.bool(forKey: AgentSettingsKey.dictionaryEnabled)
                    self.isSymbolicMappingEnabled = TalkieSharedSettings.object(forKey: AgentSettingsKey.symbolicMappingEnabled) as? Bool ?? true
                    self.isFillerRemovalEnabled = TalkieSharedSettings.object(forKey: AgentSettingsKey.fillerRemovalEnabled) as? Bool ?? true
                    self.refreshingSettings = false
                    await self.reload()
                }
            }
    }

    // MARK: - Load

    func load() async {
        guard !isLoading else {
            reloadPending = true
            return
        }
        isLoading = true
        reloadPending = false

        do {
            // Load manifest first
            try await DictionaryFileManager.shared.loadManifest()

            // Migrate legacy format if needed
            try await DictionaryFileManager.shared.migrateFromLegacyFormat()

            // Migrate UUID filenames to name-based filenames
            try await DictionaryFileManager.shared.migrateToNameBasedFilenames()

            // Migrate default dictionary to .system source
            try await DictionaryFileManager.shared.migrateToSystemDefault()

            // Reload manifest after migrations
            try await DictionaryFileManager.shared.loadManifest()

            // Load all dictionaries
            let loaded = try await DictionaryFileManager.shared.loadAllDictionaries()
            dictionaries = loaded
            isLoaded = true

            log.info("Dictionaries loaded", detail: "\(dictionaries.count) dictionaries, \(totalEntryCount) total entries")

            // Sync to engine
            syncToEngine()

        } catch {
            log.error("Failed to load dictionaries", error: error)
            isLoaded = true
        }

        isLoading = false
        if reloadPending { await load() }
    }

    // MARK: - Dictionary CRUD

    func createDictionary(name: String, description: String? = nil) async {
        do {
            let dictionary = try await DictionaryFileManager.shared.createDictionary(
                name: name,
                description: description
            )
            dictionaries.append(dictionary)
            log.info("Dictionary created", detail: name)
        } catch {
            log.error("Failed to create dictionary", error: error)
        }
    }

    func updateDictionary(_ dictionary: TalkieDictionary) async {
        do {
            let updated = try await DictionaryFileManager.shared.updateMetadata(
                id: dictionary.id,
                name: dictionary.name,
                description: dictionary.description,
                isEnabled: dictionary.isEnabled
            )

            if let index = dictionaries.firstIndex(where: { $0.id == dictionary.id }) {
                dictionaries[index] = updated
            }

            syncToEngine()
            log.debug("Dictionary updated", detail: dictionary.name)
        } catch {
            log.error("Failed to update dictionary", error: error)
        }
    }

    func deleteDictionary(_ dictionary: TalkieDictionary) async {
        do {
            try await DictionaryFileManager.shared.deleteDictionary(id: dictionary.id)
            dictionaries.removeAll { $0.id == dictionary.id }
            syncToEngine()
            log.info("Dictionary deleted", detail: dictionary.name)
        } catch {
            log.error("Failed to delete dictionary", error: error)
        }
    }

    func toggleDictionary(_ dictionary: TalkieDictionary) async {
        do {
            try await DictionaryFileManager.shared.toggleDictionary(id: dictionary.id)

            if let index = dictionaries.firstIndex(where: { $0.id == dictionary.id }) {
                dictionaries[index].isEnabled.toggle()
            }

            syncToEngine()
        } catch {
            log.error("Failed to toggle dictionary", error: error)
        }
    }

    // MARK: - Entry CRUD

    func addEntry(to dictionaryId: UUID, entry: DictionaryEntry) async {
        await saveEntry(entry, in: dictionaryId)
    }

    func updateEntry(in dictionaryId: UUID, entry: DictionaryEntry) async {
        await saveEntry(entry, in: dictionaryId)
    }

    private func saveEntry(_ entry: DictionaryEntry, in dictionaryId: UUID) async {
        do {
            try await DictionaryFileManager.shared.saveEntry(entry, in: dictionaryId)
            await reload()
        } catch {
            log.error("Failed to save dictionary entry", error: error)
        }
    }

    func deleteEntry(from dictionaryId: UUID, entry: DictionaryEntry) async {
        do {
            try await DictionaryFileManager.shared.deleteEntry(id: entry.id, from: dictionaryId)
            await reload()
        } catch {
            log.error("Failed to delete dictionary entry", error: error)
        }
    }

    func toggleEntry(in dictionaryId: UUID, entry: DictionaryEntry) async {
        do {
            try await DictionaryFileManager.shared.toggleEntry(id: entry.id, in: dictionaryId)
            await reload()
        } catch {
            log.error("Failed to toggle dictionary entry", error: error)
        }
    }

    // MARK: - Import

    func importDictionary(from url: URL) async throws -> TalkieDictionary {
        let dictionary = try await DictionaryFileManager.shared.importDictionary(from: url)
        dictionaries.append(dictionary)
        syncToEngine()
        log.info("Dictionary imported", detail: "\(dictionary.name) with \(dictionary.entries.count) entries")
        return dictionary
    }

    func importDictionary(from data: Data, name: String? = nil) async throws -> TalkieDictionary {
        let dictionary = try await DictionaryFileManager.shared.importDictionary(from: data, name: name)
        dictionaries.append(dictionary)
        syncToEngine()
        log.info("Dictionary imported", detail: "\(dictionary.name) with \(dictionary.entries.count) entries")
        return dictionary
    }

    // MARK: - Engine Sync

    func syncToEngine() {
        Task {
            await EngineClient.shared.setSymbolicMappingEnabled(isSymbolicMappingEnabled)
            await EngineClient.shared.setFillerRemovalEnabled(isFillerRemovalEnabled)
        }

        guard isGloballyEnabled else {
            // Disable dictionary in engine
            Task {
                await EngineClient.shared.setDictionaryEnabled(false)
            }
            return
        }

        Task {
            do {
                let entries = try await DictionaryFileManager.shared.getAllEnabledEntries()
                try await EngineClient.shared.updateDictionary(entries)
                await EngineClient.shared.setDictionaryEnabled(true)
                log.debug("Dictionary synced to Engine", detail: "\(entries.count) entries")
            } catch {
                log.warning("Failed to sync dictionary to Engine", error: error)
            }
        }
    }

    /// Force reload dictionaries from disk and sync to Engine
    func reload() async {
        isLoaded = false
        await load()
    }

    // MARK: - Quick Actions

    /// Create a default system dictionary if none exists
    func ensureDefaultDictionary() async {
        guard defaultDictionary == nil else { return }
        do {
            let dictionary = try await DictionaryFileManager.shared.ensureDefaultDictionary()
            dictionaries.insert(dictionary, at: 0)
            log.info("Default system dictionary created")
        } catch {
            log.error("Failed to create default dictionary", error: error)
        }
    }
}
