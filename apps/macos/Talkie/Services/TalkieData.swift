//
//  TalkieData.swift
//  Talkie
//
//  Consolidated data layer - single entry point for understanding
//  and managing all data sources in the app.
//
import Foundation
import Observation
import TalkieKit

private let log = Log(.database)

/// Snapshot of data across all sources
struct DataInventory {
    let local: Int
    let live: Int
    let timestamp: Date
}

@MainActor
@Observable
class TalkieData {
    static let shared = TalkieData()
    private let mirrorRepairTolerance = 1

    // Current state
    var inventory: DataInventory?
    var isReady = false
    var lastError: String?

    private let recordingRepo = TalkieObjectRepository()

    private init() {}

    // MARK: - Setup

    /// Configure TalkieData - no longer needs Core Data context
    func configure() {
        log.info("📊 [TalkieData] configure() - GRDB-only mode")

        // Run startup inventory after GRDB is initialized
        DatabaseManager.shared.afterInitialized { [weak self] in
            guard let self else { return }
            log.info("📊 [TalkieData] Database ready, starting runStartupChecks...")
            await self.runStartupChecks()
        }
    }

    // MARK: - Startup Checks

    /// Run on app launch - local inventory and mirror repair
    func runStartupChecks() async {
        await reconcileMemoMirrorIfNeeded(reason: "startup")
        inventory = await takeInventory()
        isReady = true
        NotificationCenter.default.post(name: .talkieDataReady, object: nil)
    }

    // MARK: - Inventory

    /// Count records in all data sources
    func takeInventory() async -> DataInventory {
        async let localCount = countLocal()
        async let liveCount = countLive()
        return DataInventory(local: await localCount, live: await liveCount, timestamp: Date())
    }

    private func countLive() async -> Int {
        (try? await recordingRepo.countDictations()) ?? 0
    }

    private func countMemoRecordings() async -> Int {
        (try? await recordingRepo.countMemoRecordings()) ?? 0
    }

    private func countLocal() async -> Int {
        do {
            let repo = LocalRepository()
            return try await repo.countMemos()
        } catch is CancellationError {
            log.debug("Local memo count cancelled")
            return inventory?.local ?? 0
        } catch {
            log.error("Failed to count local memos: \(error.localizedDescription)")
            return 0
        }
    }

    // MARK: - Manual Refresh

    /// Force a full local re-inventory
    func refresh() async {
        await runStartupChecks()
    }

    // MARK: - Mirror Repair

    /// Ensure unified recordings has memo rows mirrored from voice_memos.
    private func reconcileMemoMirrorIfNeeded(reason: String) async {
        do {
            let refreshed = try await recordingRepo.refreshMemoRecordingsMirrorFields()
            if refreshed > 0 {
                log.info("📊 [TalkieData] Memo mirror fields refreshed (\(reason)): \(refreshed) row(s)")
                await RecordingsViewModel.shared.refresh()
            }
        } catch is CancellationError {
            log.debug("📊 [TalkieData] Memo mirror field refresh cancelled (\(reason))")
            return
        } catch {
            log.error("📊 [TalkieData] Memo mirror field refresh failed: \(error.localizedDescription)")
        }

        let initialMemoCount = await countLocal()
        let initialRecordingMemoCount = await countMemoRecordings()
        let initialDelta = abs(initialMemoCount - initialRecordingMemoCount)

        guard initialDelta > 0 else { return }
        guard initialDelta > mirrorRepairTolerance else {
            log.debug("📊 [TalkieData] Memo mirror minor drift (\(reason)): voice_memos=\(initialMemoCount), recordings.memo=\(initialRecordingMemoCount) (delta=\(initialDelta)) — skipping rebuild")
            return
        }

        log.warning("📊 [TalkieData] Memo mirror mismatch (\(reason)): voice_memos=\(initialMemoCount), recordings.memo=\(initialRecordingMemoCount) — rebuilding")
        do {
            let inserted = try await recordingRepo.rebuildMemoRecordingsMirror()
            log.info("📊 [TalkieData] Memo mirror rebuilt: inserted \(inserted) memo rows into recordings")
            await RecordingsViewModel.shared.refresh()
        } catch {
            log.error("📊 [TalkieData] Memo mirror rebuild failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Notifications

extension Notification.Name {
    static let talkieDataReady = Notification.Name("talkieDataReady")
}
