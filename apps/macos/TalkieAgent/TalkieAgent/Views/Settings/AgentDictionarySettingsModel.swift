import Combine
import Foundation
import Observation
import TalkieKit

/// A small editor for the existing personal dictionary, shared with Talkie.
@MainActor @Observable
final class AgentDictionarySettingsModel {
    private(set) var dictionary: TalkieDictionary?
    private(set) var isLoading = false
    private(set) var isSaving = false
    var error: String?
    var isEnabled = TalkieSharedSettings.bool(forKey: AgentSettingsKey.dictionaryEnabled) {
        didSet {
            guard oldValue != isEnabled, !refreshingSettings else { return }
            TalkieSharedSettings.set(isEnabled, forKey: AgentSettingsKey.dictionaryEnabled)
            DictionaryStoreChange.post()
            Task { await EngineClient.shared.setDictionaryEnabled(isEnabled) }
        }
    }

    @ObservationIgnored private var changes: AnyCancellable?
    @ObservationIgnored private var refreshingSettings = false
    @ObservationIgnored private var reloadPending = false

    init() {
        changes = DistributedNotificationCenter.default()
            .publisher(for: DictionaryStoreChange.notification)
            .sink { [weak self] notification in
                guard notification.object as? String != DictionaryStoreChange.sender else { return }
                Task { @MainActor [weak self] in await self?.load() }
            }
    }

    func load() async {
        guard !isLoading else {
            reloadPending = true
            return
        }
        isLoading = true
        reloadPending = false
        do {
            dictionary = try await DictionaryFileManager.shared.ensureDefaultDictionary()
            TalkieSharedSettings.synchronize()
            refreshingSettings = true
            isEnabled = TalkieSharedSettings.bool(forKey: AgentSettingsKey.dictionaryEnabled)
            refreshingSettings = false
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
        if reloadPending { await load() }
    }

    func add(trigger: String, replacement: String) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            let latest = try await DictionaryFileManager.shared.ensureDefaultDictionary()
            let entry = DictionaryEntry(
                trigger: trigger,
                replacement: replacement,
                matchType: trigger.contains(where: \.isWhitespace) ? .phrase : .word
            )
            try await DictionaryFileManager.shared.saveEntry(entry, in: latest.id)
            await load()
            await syncToEngine()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func delete(_ entry: DictionaryEntry) async {
        guard let dictionary, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await DictionaryFileManager.shared.deleteEntry(id: entry.id, from: dictionary.id)
            await load()
            await syncToEngine()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func syncToEngine() async {
        do {
            let entries = try await DictionaryFileManager.shared.getAllEnabledEntries()
            try await EngineClient.shared.updateDictionary(entries)
            await EngineClient.shared.setDictionaryEnabled(isEnabled)
        } catch {
            self.error = "Saved. The transcription service could not refresh yet: \(error.localizedDescription)"
        }
    }
}
