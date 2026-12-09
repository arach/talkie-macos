//
//  DictionaryFileManager.swift
//  Talkie
//
//  Manages multiple dictionary files on disk
//  Storage: ~/Library/Application Support/Talkie/Dictionaries/
//
//  Each dictionary is stored as: {name}.dict.json (e.g., personal.dict.json)
//  Manifest file tracks all dictionaries: manifest.json
//

import Foundation
import Darwin

private let log = Log(.system)

// MARK: - Dictionary File Manager

public actor DictionaryFileManager {
    public static let shared = DictionaryFileManager()

    // MARK: - Storage Paths

    private let dictionariesDirectory: URL

    private var manifestURL: URL {
        dictionariesDirectory.appendingPathComponent("manifest.json")
    }

    // MARK: - Manifest

    /// Manifest tracks dictionary metadata without loading all entries
    public struct Manifest: Codable, Sendable {
        public var dictionaries: [DictionaryManifestEntry]
        public var version: Int = 1

        public struct DictionaryManifestEntry: Codable, Identifiable, Sendable {
            public let id: UUID
            public var name: String
            public var description: String?
            public var isEnabled: Bool
            public var entryCount: Int
            public var source: DictionarySource
            public var fileName: String
            public var createdAt: Date
            public var modifiedAt: Date
        }
    }

    private var manifest: Manifest = Manifest(dictionaries: [])

    // MARK: - Init

    public init(directory: URL = TalkieEnvironment.current.appSupportDirectory
        .appending(path: "Dictionaries", directoryHint: .isDirectory)) {
        dictionariesDirectory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // The apps run in separate processes, so an actor alone cannot protect a
    // read-modify-write. This stable lock file is never atomically replaced.
    private var fileLockDepth = 0

    private func withFileLock<Value>(_ operation: () throws -> Value) throws -> Value {
        if fileLockDepth > 0 { return try operation() }
        let lockURL = dictionariesDirectory.appending(path: ".dictionary.lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno != EINTR { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        fileLockDepth = 1
        defer {
            fileLockDepth = 0
            _ = flock(descriptor, LOCK_UN)
        }
        return try operation()
    }

    // MARK: - Load/Save Manifest

    public func loadManifest() throws {
        return try withFileLock {
            guard FileManager.default.fileExists(atPath: manifestURL.path) else {
                log.info("No manifest found, starting fresh")
                manifest = Manifest(dictionaries: [])
                return
            }

            let data = try Data(contentsOf: manifestURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            manifest = try decoder.decode(Manifest.self, from: data)
            log.info("Manifest loaded", detail: "\(manifest.dictionaries.count) dictionaries")
        }
    }

    private func saveManifest() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        try data.write(to: manifestURL, options: .atomic)
        log.debug("Manifest saved")
        DictionaryStoreChange.post()
    }

    // MARK: - Filename Helpers

    /// Generate a clean filename from dictionary name
    private func generateFileName(for name: String, excludingId: UUID? = nil) -> String {
        // Create slug: lowercase, replace spaces with dashes, remove special chars
        let slug = name
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted)
            .joined()

        let baseSlug = slug.isEmpty ? "dictionary" : slug
        var fileName = "\(baseSlug).dict.json"

        // Check for conflicts with other dictionaries
        var counter = 2
        while manifest.dictionaries.contains(where: { $0.fileName == fileName && $0.id != excludingId }) {
            fileName = "\(baseSlug)-\(counter).dict.json"
            counter += 1
        }

        return fileName
    }

    // MARK: - Dictionary Operations

    /// Get all dictionary metadata (without loading entries)
    public func getAllDictionaryMetadata() -> [Manifest.DictionaryManifestEntry] {
        manifest.dictionaries
    }

    /// Load a specific dictionary with all its entries
    public func loadDictionary(id: UUID) throws -> TalkieDictionary {
        return try withFileLock {
            try loadManifest()
            guard let entry = manifest.dictionaries.first(where: { $0.id == id }) else {
                throw DictionaryFileError.notFound(id)
            }

            let fileURL = dictionariesDirectory.appendingPathComponent(entry.fileName)
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(TalkieDictionary.self, from: data)
        }
    }

    /// Load all enabled dictionaries
    public func loadAllEnabledDictionaries() throws -> [TalkieDictionary] {
        return try withFileLock {
            try loadManifest()
            var dictionaries: [TalkieDictionary] = []

            for entry in manifest.dictionaries where entry.isEnabled {
                do {
                    let dict = try loadDictionary(id: entry.id)
                    dictionaries.append(dict)
                } catch {
                    log.error("Failed to load dictionary '\(entry.name)'", error: error)
                }
            }

            return dictionaries
        }
    }

    /// Load all dictionaries (enabled and disabled)
    public func loadAllDictionaries() throws -> [TalkieDictionary] {
        return try withFileLock {
            try loadManifest()
            var dictionaries: [TalkieDictionary] = []

            for entry in manifest.dictionaries {
                do {
                    let dict = try loadDictionary(id: entry.id)
                    dictionaries.append(dict)
                } catch {
                    log.error("Failed to load dictionary '\(entry.name)'", error: error)
                }
            }

            return dictionaries
        }
    }

    /// Save a dictionary to disk
    public func saveDictionary(_ dictionary: TalkieDictionary) throws {
        return try withFileLock {
            try loadManifest()
            // Check if this dictionary already exists with a different filename
            let existingEntry = manifest.dictionaries.first(where: { $0.id == dictionary.id })
            let oldFileName = existingEntry?.fileName

            // Generate filename from name (handles conflicts)
            let fileName = generateFileName(for: dictionary.name, excludingId: dictionary.id)
            let fileURL = dictionariesDirectory.appendingPathComponent(fileName)

            // Save dictionary file
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(dictionary)
            try data.write(to: fileURL, options: .atomic)

            // If name changed and old file exists, delete it
            if let oldFileName = oldFileName, oldFileName != fileName {
                let oldFileURL = dictionariesDirectory.appendingPathComponent(oldFileName)
                if FileManager.default.fileExists(atPath: oldFileURL.path) {
                    try? FileManager.default.removeItem(at: oldFileURL)
                    log.debug("Renamed dictionary file", detail: "\(oldFileName) → \(fileName)")
                }
            }

            // Update manifest
            let manifestEntry = Manifest.DictionaryManifestEntry(
                id: dictionary.id,
                name: dictionary.name,
                description: dictionary.description,
                isEnabled: dictionary.isEnabled,
                entryCount: dictionary.entries.count,
                source: dictionary.source,
                fileName: fileName,
                createdAt: dictionary.createdAt,
                modifiedAt: dictionary.modifiedAt
            )

            if let index = manifest.dictionaries.firstIndex(where: { $0.id == dictionary.id }) {
                manifest.dictionaries[index] = manifestEntry
            } else {
                manifest.dictionaries.append(manifestEntry)
            }

            try saveManifest()
            log.info("Dictionary saved", detail: "'\(dictionary.name)' → \(fileName)")
        }
    }

    /// Create a new dictionary
    public func createDictionary(name: String, description: String? = nil, source: DictionarySource = .manual) throws -> TalkieDictionary {
        return try withFileLock {
            let dictionary = TalkieDictionary(
                name: name,
                description: description,
                source: source
            )
            try saveDictionary(dictionary)
            return dictionary
        }
    }

    /// Delete a dictionary
    public func deleteDictionary(id: UUID) throws {
        return try withFileLock {
            try loadManifest()
            guard let index = manifest.dictionaries.firstIndex(where: { $0.id == id }) else {
                throw DictionaryFileError.notFound(id)
            }

            let entry = manifest.dictionaries[index]
            let fileURL = dictionariesDirectory.appendingPathComponent(entry.fileName)

            // Delete file
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }

            // Remove from manifest
            manifest.dictionaries.remove(at: index)
            try saveManifest()

            log.info("Dictionary deleted", detail: entry.name)
        }
    }

    /// Toggle dictionary enabled state
    public func toggleDictionary(id: UUID) throws {
        return try withFileLock {
            var dictionary = try loadDictionary(id: id)
            dictionary.isEnabled.toggle()
            try saveDictionary(dictionary)
        }
    }

    /// Apply an entry edit to the latest on-disk dictionary, retaining edits from the other app.
    public func saveEntry(_ entry: DictionaryEntry, in dictionaryID: UUID) throws {
        return try withFileLock {
            var dictionary = try loadDictionary(id: dictionaryID)
            if let index = dictionary.entries.firstIndex(where: { $0.id == entry.id }) {
                dictionary.entries[index] = entry
            } else {
                dictionary.entries.append(entry)
            }
            dictionary.modifiedAt = Date()
            try saveDictionary(dictionary)
        }
    }

    /// Toggle the current entry without recreating an entry deleted by the other app.
    public func toggleEntry(id: UUID, in dictionaryID: UUID) throws {
        return try withFileLock {
            var dictionary = try loadDictionary(id: dictionaryID)
            guard let index = dictionary.entries.firstIndex(where: { $0.id == id }) else { return }
            dictionary.entries[index].isEnabled.toggle()
            dictionary.modifiedAt = Date()
            try saveDictionary(dictionary)
        }
    }

    public func deleteEntry(id: UUID, from dictionaryID: UUID) throws {
        return try withFileLock {
            var dictionary = try loadDictionary(id: dictionaryID)
            dictionary.entries.removeAll { $0.id == id }
            dictionary.modifiedAt = Date()
            try saveDictionary(dictionary)
        }
    }

    /// Reuse the same system dictionary in both applications.
    public func ensureDefaultDictionary() throws -> TalkieDictionary {
        return try withFileLock {
            try migrateFromLegacyFormat()
            try migrateToNameBasedFilenames()
            try migrateToSystemDefault()
            if let entry = manifest.dictionaries.first(where: { $0.source == .system }) {
                return try loadDictionary(id: entry.id)
            }
            return try createDictionary(name: "Personal", description: "Your personal word replacements", source: .system)
        }
    }

    /// Metadata edits never replace entries from an older UI snapshot.
    public func updateMetadata(id: UUID, name: String, description: String?, isEnabled: Bool) throws -> TalkieDictionary {
        return try withFileLock {
            var dictionary = try loadDictionary(id: id)
            dictionary.name = name
            dictionary.description = description
            dictionary.isEnabled = isEnabled
            dictionary.modifiedAt = Date()
            try saveDictionary(dictionary)
            return dictionary
        }
    }

    // MARK: - Import

    /// Import a dictionary from JSON data
    public func importDictionary(from data: Data, name: String? = nil) throws -> TalkieDictionary {
        return try withFileLock {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            // Try to decode as TalkieDictionary first
            if var dictionary = try? decoder.decode(TalkieDictionary.self, from: data) {
                // Generate new ID for imported dictionary
                dictionary = TalkieDictionary(
                    id: UUID(),
                    name: name ?? dictionary.name,
                    description: dictionary.description,
                    isEnabled: true,
                    entries: dictionary.entries,
                    createdAt: Date(),
                    modifiedAt: Date(),
                    source: .imported
                )
                try saveDictionary(dictionary)
                return dictionary
            }

            // Try to decode as array of DictionaryEntry (legacy format)
            if let entries = try? decoder.decode([DictionaryEntry].self, from: data) {
                let dictionary = TalkieDictionary(
                    name: name ?? "Imported Dictionary",
                    description: "Imported from JSON file",
                    entries: entries,
                    source: .imported
                )
                try saveDictionary(dictionary)
                return dictionary
            }

            throw DictionaryFileError.invalidFormat
        }
    }

    /// Import from a file URL
    public func importDictionary(from url: URL) throws -> TalkieDictionary {
        return try withFileLock {
            let data = try Data(contentsOf: url)
            let fileName = url.deletingPathExtension().lastPathComponent
            return try importDictionary(from: data, name: fileName)
        }
    }

    // MARK: - Migration

    /// Migrate UUID-based filenames to name-based filenames
    public func migrateToNameBasedFilenames() throws {
        return try withFileLock {
            try loadManifest()
            var needsSave = false

            for (index, entry) in manifest.dictionaries.enumerated() {
                // Check if filename is UUID-based (contains UUID pattern)
                if entry.fileName.contains("-") && entry.fileName.count > 40 {
                    let newFileName = generateFileName(for: entry.name, excludingId: entry.id)
                    let oldFileURL = dictionariesDirectory.appendingPathComponent(entry.fileName)
                    let newFileURL = dictionariesDirectory.appendingPathComponent(newFileName)

                    // Rename the file
                    if FileManager.default.fileExists(atPath: oldFileURL.path) {
                        try FileManager.default.moveItem(at: oldFileURL, to: newFileURL)
                        manifest.dictionaries[index].fileName = newFileName
                        needsSave = true
                        log.info("Migrated dictionary filename", detail: "\(entry.fileName) → \(newFileName)")
                    }
                }
            }

            if needsSave {
                try saveManifest()
            }
        }
    }

    /// Migrate from old single-dictionary format
    public func migrateFromLegacyFormat() throws {
        return try withFileLock {
            try loadManifest()
            let legacyURL = dictionariesDirectory.deletingLastPathComponent()
                .appending(path: "dictionary.json")

            guard FileManager.default.fileExists(atPath: legacyURL.path) else {
                log.debug("No legacy dictionary to migrate")
                return
            }

            // Check if we've already migrated
            guard manifest.dictionaries.isEmpty else {
                log.debug("Manifest already has dictionaries, skipping migration")
                return
            }

            let data = try Data(contentsOf: legacyURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let entries = try decoder.decode([DictionaryEntry].self, from: data)

            guard !entries.isEmpty else {
                log.debug("Legacy dictionary is empty, skipping migration")
                return
            }

            // Create new dictionary from legacy entries
            let dictionary = TalkieDictionary(
                name: "Personal",
                description: "Migrated from legacy dictionary",
                entries: entries,
                source: .manual
            )

            try saveDictionary(dictionary)
            log.info("Migrated legacy dictionary", detail: "\(entries.count) entries")

            // Optionally rename the old file
            let backupURL = legacyURL.deletingPathExtension().appendingPathExtension("json.migrated")
            try? FileManager.default.moveItem(at: legacyURL, to: backupURL)
        }
    }

    // MARK: - System Dictionary Migration

    /// Ensure one dictionary has source `.system` (the default dictionary).
    /// If none exists, promote the "Personal" dictionary or the first `.manual` one.
    public func migrateToSystemDefault() throws {
        return try withFileLock {
            try loadManifest()
            // Already have a system dictionary — nothing to do
            if manifest.dictionaries.contains(where: { $0.source == .system }) {
                return
            }

            // Find candidate: prefer one named "Personal", otherwise first .manual
            let candidateIndex = manifest.dictionaries.firstIndex(where: { $0.name == "Personal" && $0.source == .manual })
                ?? manifest.dictionaries.firstIndex(where: { $0.source == .manual })

            guard let index = candidateIndex else { return }

            let entry = manifest.dictionaries[index]

            // Load full dictionary, update source, save back
            var dict = try loadDictionary(id: entry.id)
            dict.source = .system
            try saveDictionary(dict)

            log.info("Migrated dictionary to system default", detail: entry.name)
        }
    }

    // MARK: - Get all entries flattened

    /// Get all enabled entries from all enabled dictionaries (for Engine sync)
    public func getAllEnabledEntries() throws -> [DictionaryEntry] {
        return try withFileLock {
            let dictionaries = try loadAllEnabledDictionaries()
            return dictionaries.flatMap { $0.enabledEntries }
        }
    }

    // MARK: - Presets

    /// Directory containing bundled preset dictionaries
    private var presetsDirectory: URL? {
        Bundle.main.url(forResource: "Presets", withExtension: nil)
    }

    /// List all available presets from the app bundle
    public func listAvailablePresets() -> [PresetInfo] {
        guard let presetsDir = presetsDirectory else {
            log.warning("Presets directory not found in bundle")
            return []
        }

        var presets: [PresetInfo] = []

        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: presetsDir,
                includingPropertiesForKeys: nil
            )

            for fileURL in contents where fileURL.pathExtension == "json" && fileURL.lastPathComponent.contains(".dict.") {
                do {
                    let data = try Data(contentsOf: fileURL)
                    let preset = try JSONDecoder().decode(PresetDictionary.self, from: data)

                    // Check if already installed by matching name
                    let isInstalled = manifest.dictionaries.contains { entry in
                        entry.source == .preset && entry.name == preset.name
                    }

                    let presetId = fileURL.deletingPathExtension().deletingPathExtension().lastPathComponent
                    presets.append(PresetInfo(
                        id: presetId,
                        name: preset.name,
                        description: preset.description,
                        version: preset.version,
                        entryCount: preset.entries.count,
                        isInstalled: isInstalled
                    ))
                } catch {
                    log.error("Failed to parse preset \(fileURL.lastPathComponent)", error: error)
                }
            }
        } catch {
            log.error("Failed to list presets", error: error)
        }

        return presets.sorted { $0.name < $1.name }
    }

    /// Install a preset dictionary
    public func installPreset(id: String) throws -> TalkieDictionary {
        return try withFileLock {
            try loadManifest()
            guard let presetsDir = presetsDirectory else {
                throw DictionaryFileError.presetNotFound(id)
            }

            let fileURL = presetsDir.appendingPathComponent("\(id).dict.json")
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw DictionaryFileError.presetNotFound(id)
            }

            let data = try Data(contentsOf: fileURL)
            let preset = try JSONDecoder().decode(PresetDictionary.self, from: data)

            // Check if already installed
            if let existingEntry = manifest.dictionaries.first(where: { $0.source == .preset && $0.name == preset.name }) {
                // Already installed - return existing
                log.info("Preset already installed", detail: preset.name)
                return try loadDictionary(id: existingEntry.id)
            }

            // Convert and save
            let dictionary = preset.toTalkieDictionary()
            try saveDictionary(dictionary)

            log.info("Preset installed", detail: "\(preset.name) (\(preset.entries.count) entries)")
            return dictionary
        }
    }

    /// Uninstall a preset dictionary
    public func uninstallPreset(name: String) throws {
        return try withFileLock {
            try loadManifest()
            guard let entry = manifest.dictionaries.first(where: { $0.source == .preset && $0.name == name }) else {
                throw DictionaryFileError.notFound(UUID())
            }

            try deleteDictionary(id: entry.id)
            log.info("Preset uninstalled", detail: name)
        }
    }

    /// Check if a preset is installed
    public func isPresetInstalled(name: String) -> Bool {
        manifest.dictionaries.contains { $0.source == .preset && $0.name == name }
    }
}

// MARK: - Errors

public enum DictionaryFileError: LocalizedError {
    case notFound(UUID)
    case invalidFormat
    case migrationFailed(String)
    case presetNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let id):
            return "Dictionary not found: \(id)"
        case .invalidFormat:
            return "Invalid dictionary file format"
        case .migrationFailed(let reason):
            return "Migration failed: \(reason)"
        case .presetNotFound(let name):
            return "Preset not found: \(name)"
        }
    }
}

// MARK: - Preset Dictionary Format

/// JSON format for bundled preset dictionaries
struct PresetDictionary: Codable {
    let name: String
    let description: String?
    let version: String?
    let entries: [PresetEntry]

    struct PresetEntry: Codable {
        let trigger: String
        let replacement: String
        let matchType: String
        let category: String?
    }

    /// Convert to TalkieDictionary
    public func toTalkieDictionary() -> TalkieDictionary {
        let dictionaryEntries = entries.compactMap { entry -> DictionaryEntry? in
            // Parse matchType string to enum
            let matchType: DictionaryMatchType
            switch entry.matchType.lowercased() {
            case "word", "exact":
                matchType = .word
            case "phrase", "caseinsensitive":
                matchType = .phrase
            case "regex":
                matchType = .regex
            case "fuzzy":
                matchType = .fuzzy
            default:
                matchType = .word
            }

            return DictionaryEntry(
                trigger: entry.trigger,
                replacement: entry.replacement,
                matchType: matchType,
                isEnabled: true,
                category: entry.category
            )
        }

        return TalkieDictionary(
            name: name,
            description: description,
            isEnabled: true,
            entries: dictionaryEntries,
            source: .preset
        )
    }
}

// MARK: - Preset Info

/// Metadata about an available preset (without loading all entries)
public struct PresetInfo: Identifiable, Sendable {
    public let id: String  // filename without extension
    public let name: String
    public let description: String?
    public let version: String?
    public let entryCount: Int
    public let isInstalled: Bool
}
