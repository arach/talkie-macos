import Foundation
import GRDB
import Observation
import TalkieKit

/// Detail identity is independent of the list's current page/filter.
@MainActor @Observable
final class RecordingDetailStore {
    private(set) var id: UUID?
    private(set) var recording: TalkieObject?
    @ObservationIgnored private var observation: AnyDatabaseCancellable?
    @ObservationIgnored private var generation = 0

    func select(_ id: UUID?, seed: TalkieObject? = nil) async {
        if self.id == id, observation != nil { return }
        generation &+= 1
        let request = generation
        observation?.cancel()
        observation = nil
        self.id = id
        recording = seed?.id == id ? seed : nil
        guard let id else { return }
        do {
            let database = try await DatabaseManager.shared.databaseWhenReady()
            guard request == generation, !Task.isCancelled else { return }
            observation = ValueObservation.tracking { db in
                // `recordings.id` and every column keyed to it are uppercase
                // TEXT since migration v36. GRDB's query builder encodes a bare
                // `UUID` as a 16-byte blob — `databaseUUIDEncodingStrategy`
                // governs persistence, not comparisons — and SQLite never
                // compares a BLOB equal to a TEXT, so the bare form silently
                // matched nothing. Both forms are matched because an
                // un-migrated database can still hold blobs.
                try TalkieObject
                    .filter(TalkieObject.Columns.id == id.databaseKey || TalkieObject.Columns.id == id)
                    .filter(TalkieObject.Columns.deletedAt == nil).fetchOne(db)
            }.removeDuplicates().start(in: database, scheduling: .async(onQueue: .main), onError: { error in
                Log(.database).error("Detail observation failed", detail: error.localizedDescription)
            }, onChange: { [weak self] object in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == request else { return }
                    if self.recording != object { self.recording = object }
                }
            })
        } catch {
            Log(.database).error("Detail load failed", detail: error.localizedDescription)
        }
    }

    func stop() {
        generation &+= 1
        observation?.cancel()
        observation = nil
        id = nil
        recording = nil
    }
}
