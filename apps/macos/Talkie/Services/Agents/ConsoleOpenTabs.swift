//
//  ConsoleOpenTabs.swift
//  Talkie
//
//  Which tab definitions are open in the Console strip, in strip order, and
//  which one is active.
//
//  Definitions (`.talkierc` files, TabDefinitionRegistry) are profiles. Open
//  tabs are the slots the user has opened from those profiles. Closing a tab
//  drops the slot and ends its session; the file stays on disk and the
//  definition is offered again from the strip's `+` menu. Deleting the
//  definition is a separate, explicit action.
//

import Foundation
import Observation
import TalkieKit

private let log = Log(.ui)

@MainActor
@Observable
final class ConsoleOpenTabs {
    static let shared = ConsoleOpenTabs()

    private enum DefaultsKey {
        static let openIds = "console.openTabIds"
        /// Pre-dates the open-tab list; kept so the active tab survives the
        /// upgrade from "every definition is a tab".
        static let activeId = "console.activeTabId"
    }

    private(set) var openIds: [String]
    private(set) var activeId: String?

    @ObservationIgnored private let defaults: UserDefaults
    /// True until the open-tab list has been written once. On that first
    /// reconcile every definition is opened, which is what the strip showed
    /// before open and closed tabs were distinct.
    @ObservationIgnored private var needsSeed: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.stringArray(forKey: DefaultsKey.openIds)
        needsSeed = stored == nil
        openIds = stored ?? []
        activeId = defaults.string(forKey: DefaultsKey.activeId)
    }

    // MARK: - Queries

    var isEmpty: Bool { openIds.isEmpty }

    func isOpen(_ id: String) -> Bool {
        openIds.contains(id)
    }

    /// Open definitions in strip order. Ids without a definition are skipped;
    /// `reconcile` drops them for good.
    func openTabs(from definitions: [TabDefinition]) -> [TabDefinition] {
        openIds.compactMap { id in definitions.first { $0.id == id } }
    }

    /// Definitions on disk that are not open, in registry order.
    func closedTabs(from definitions: [TabDefinition]) -> [TabDefinition] {
        definitions.filter { !isOpen($0.id) }
    }

    /// Id of the tab `offset` places from `id` in strip order, wrapping.
    func id(offsetFrom id: String, by offset: Int) -> String? {
        guard let index = openIds.firstIndex(of: id) else { return openIds.first }
        let count = openIds.count
        return openIds[((index + offset) % count + count) % count]
    }

    // MARK: - Mutations

    func open(_ id: String, activate: Bool = true) {
        if !openIds.contains(id) {
            openIds.append(id)
        }
        if activate {
            activeId = id
        }
        persist()
    }

    func activate(_ id: String) {
        guard openIds.contains(id), activeId != id else { return }
        activeId = id
        persist()
    }

    /// Removes the tab from the strip. When it was active, the tab to its
    /// right takes over, else the one to its left. Returns the new active id.
    @discardableResult
    func close(_ id: String) -> String? {
        guard let index = openIds.firstIndex(of: id) else { return activeId }
        openIds.remove(at: index)
        if activeId == id {
            activeId = openIds.isEmpty ? nil : openIds[min(index, openIds.count - 1)]
        }
        persist()
        return activeId
    }

    func move(_ id: String, by offset: Int) {
        guard let index = openIds.firstIndex(of: id) else { return }
        let target = max(0, min(openIds.count - 1, index + offset))
        guard target != index else { return }
        openIds.remove(at: index)
        openIds.insert(id, at: target)
        persist()
    }

    /// Drops ids whose definition is gone and repairs the active id. Runs on
    /// every registry reload, so a `.talkierc` deleted from under the active
    /// tab hands the strip to its neighbour instead of leaving a dangling
    /// id and an empty console.
    func reconcile(with definitions: [TabDefinition]) {
        let known = Set(definitions.map(\.id))
        var changed = false

        if needsSeed {
            needsSeed = false
            openIds = definitions.map(\.id)
            changed = true
            log.info("Seeded console tab strip from definitions", detail: "\(openIds.count) tabs")
        }

        let previousActiveIndex = activeId.flatMap { openIds.firstIndex(of: $0) }
        let surviving = openIds.filter { known.contains($0) }
        if surviving != openIds {
            openIds = surviving
            changed = true
        }

        if let activeId, !openIds.contains(activeId) {
            let index = min(previousActiveIndex ?? 0, max(openIds.count - 1, 0))
            self.activeId = openIds.isEmpty ? nil : openIds[index]
            changed = true
        } else if activeId == nil, let first = openIds.first {
            activeId = first
            changed = true
        }

        if changed {
            persist()
        }
    }

    // MARK: - Persistence

    private func persist() {
        defaults.set(openIds, forKey: DefaultsKey.openIds)
        if let activeId {
            defaults.set(activeId, forKey: DefaultsKey.activeId)
        } else {
            defaults.removeObject(forKey: DefaultsKey.activeId)
        }
    }
}
