//
//  RecordingsViewModel.swift
//  Talkie
//
//  ViewModel for unified Recordings view
//  Handles both memos and dictations from the unified recordings table
//

import Foundation
import Observation
import SwiftUI
import TalkieKit
import GRDB

private let log = Log(.database)

// MARK: - Legacy Filter Type (for backwards compatibility)

enum RecordingsFilterType: String, CaseIterable, Identifiable {
    case all = "All"
    case memos = "Memos"
    case dictations = "Dictations"
    case notes = "Notes"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "list.bullet"
        case .memos: return "doc.text"
        case .dictations: return "waveform"
        case .notes: return "note.text"
        }
    }
}

// MARK: - Recordings ViewModel

@MainActor
@Observable
final class RecordingsViewModel {

    // MARK: - Singleton

    static let shared = RecordingsViewModel()

    // MARK: - Published State

    var recordings: [TalkieObject] = []
    /// Stable Library list sections and latest-day digest inputs. Built on the
    /// media index actor before recordings are published to SwiftUI.
    var libraryPresentation = TalkieLibraryPresentationSnapshot.empty
    /// Creation times for the week behind the newest item, unpaged, so the
    /// overview's activity grid covers the week rather than the loaded page.
    private var activityDates: [Date]?
    /// Decoded assets and resolved media paths published before Library rows.
    /// Rows never need to parse JSON or search the filesystem themselves.
    var mediaSnapshots: [UUID: TalkieObjectMediaSnapshot] = [:]
    /// Lightweight invalidation token for consumers that derive cached media
    /// collections from `mediaSnapshots` (for example Scope Home captures).
    var mediaSnapshotRevision = 0
    var isLoading = false
    var isLoadingNextPage = false
    var error: Error?

    // Semantic filter state
    var filterState = RecordingFilterState()

    // Legacy type filter (for backwards compatibility during transition)
    var filterType: RecordingsFilterType = .all

    // Sort
    var sortField: RecordingSortField = .createdAt
    var sortAscending = false

    // Legacy (kept for backwards compatibility)
    var searchQuery = ""
    var activeFilters: Set<RecordingFilter> = []

    // Pagination
    var totalCount = 0
    private var currentLimit = 50
    private let pageSize = 50
    private var pageLoadGeneration = 0
    private var observationResultGeneration = 0

    // MARK: - Dependencies

    private let repository: TalkieObjectRepository
    private let dbManager: DatabaseManager
    @ObservationIgnored private let mediaIndex = TalkieMediaIndex.shared

    // MARK: - Observation

    private var observationCancellable: AnyDatabaseCancellable?
    @ObservationIgnored private var observationKey: String?
    @ObservationIgnored private var externalLibraryObserver: NSObjectProtocol?

    // MARK: - Computed Properties

    var hasMorePages: Bool {
        recordings.count < totalCount
    }

    var displayedCount: Int {
        recordings.count
    }

    var memosCount: Int {
        recordings.filter { $0.type == .memo }.count
    }

    var dictationsCount: Int {
        recordings.filter { $0.type == .dictation }.count
    }

    // MARK: - Init

    init(repository: TalkieObjectRepository = TalkieObjectRepository(), dbManager: DatabaseManager = .shared) {
        self.repository = repository
        self.dbManager = dbManager
        observeExternalLibraryMutations()
    }

    // MARK: - Actions

    /// Start observing recordings. Call once on app launch or when the view appears.
    func loadRecordings() async {
        await startObservation()
    }

    /// Load the next page and quietly expand the observation window.
    func loadNextPage() async {
        guard hasMorePages, !isLoading, !isLoadingNextPage else { return }

        let whereClause = filterState.toSQL()
        let orderBy = orderByClause()
        let offset = recordings.count
        let generation = pageLoadGeneration
        let requestID = String(UUID().uuidString.prefix(8))

        isLoadingNextPage = true

        do {
            async let nextPage = repository.fetchRecordingsWithSQL(
                whereClause: whereClause,
                sortBy: sortField,
                ascending: sortAscending,
                limit: pageSize,
                offset: offset,
                requester: "RecordingsViewModel.loadNextPage",
                queryLabel: filterState.description,
                requestID: requestID
            )
            async let count = repository.countRecordingsWithSQL(
                whereClause: whereClause,
                requester: "RecordingsViewModel.loadNextPage",
                queryLabel: filterState.description,
                requestID: requestID
            )

            let (newRecordings, newTotalCount) = try await (nextPage, count)

            guard generation == pageLoadGeneration,
                  whereClause == filterState.toSQL(),
                  orderBy == orderByClause()
            else {
                if generation == pageLoadGeneration {
                    isLoadingNextPage = false
                }
                return
            }

            totalCount = newTotalCount

            let existingIDs = Set(recordings.map(\.id))
            let uniqueNewRecordings = newRecordings.filter { !existingIDs.contains($0.id) }
            let combinedRecordings = recordings + uniqueNewRecordings
            let presentation = await mediaIndex.libraryPresentation(
                for: combinedRecordings,
                activityDates: activityDates
            )

            guard generation == pageLoadGeneration,
                  whereClause == filterState.toSQL(),
                  orderBy == orderByClause()
            else {
                if generation == pageLoadGeneration {
                    isLoadingNextPage = false
                }
                return
            }

            if !uniqueNewRecordings.isEmpty {
                publishLibraryPresentation(presentation)
                withAnimation(.easeOut(duration: 0.18)) {
                    recordings.append(contentsOf: uniqueNewRecordings)
                }
            }

            currentLimit = max(pageSize, recordings.count)
            isLoadingNextPage = false

            // Keep the live observation aligned with the enlarged window,
            // but do it quietly after the append so the visible interaction
            // stays incremental instead of replacing the whole list.
            await startObservation(showsLoading: false)
        } catch {
            guard generation == pageLoadGeneration else { return }
            self.error = error
            isLoadingNextPage = false
            log.error("loadNextPage failed: \(error.localizedDescription)")
        }
    }

    /// Change type filter (legacy - now uses semantic filter)
    func setFilterType(_ type: RecordingsFilterType) async {
        filterType = type
        let semanticFilter: SemanticFilter = {
            switch type {
            case .all: return .all
            case .memos: return .memos
            case .dictations: return .dictations
            case .notes: return .notes
            }
        }()
        await selectSemanticFilter(semanticFilter)
    }

    /// Refresh (re-subscribes the observation)
    func refresh() async {
        if !recordings.isEmpty { await reindexCurrentMediaFiles() }
        await startObservation(force: true)
    }

    /// Re-resolve file-backed media without re-decoding unchanged JSON.
    /// Called when the app becomes active or an external sync/import may have
    /// materialized files after their database rows arrived.
    func refreshMediaSnapshots(forceFileSystem: Bool = true) async {
        let input = recordings
        let presentation = await mediaIndex.libraryPresentation(
            for: input,
            activityDates: activityDates,
            refreshFileSystem: forceFileSystem
        )
        guard input == recordings else { return }
        publishLibraryPresentation(presentation)
    }

    /// Prime the actor cache before a database resubscription. The next
    /// observation publishes the same snapshots once, avoiding a redundant
    /// UI invalidation and Scope Home directory refresh.
    private func reindexCurrentMediaFiles() async {
        _ = await mediaIndex.objectSnapshots(
            for: recordings,
            refreshFileSystem: true
        )
    }

    private func observeExternalLibraryMutations() {
        guard externalLibraryObserver == nil else { return }
        externalLibraryObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(TalkieLibraryNotifications.recordsDidChange),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.refresh()
            }
        }
    }

    /// Search
    func search(query: String) async {
        searchQuery = query
        filterState.searchQuery = query
        currentLimit = pageSize
        await startObservation()
    }

    /// Toggle a filter on/off (legacy)
    func toggleFilter(_ filter: RecordingFilter) async {
        if activeFilters.contains(filter) {
            activeFilters.remove(filter)
        } else {
            activeFilters.insert(filter)
        }
        currentLimit = pageSize
        await startObservation()
    }

    /// Check if a filter is active (legacy)
    func isFilterActive(_ filter: RecordingFilter) -> Bool {
        activeFilters.contains(filter)
    }

    /// Clear all filters (legacy)
    func clearFilters() async {
        activeFilters.removeAll()
        currentLimit = pageSize
        await startObservation()
    }

    // MARK: - Semantic Filter Actions

    /// Select a semantic filter without toggling it off when it is already active.
    func selectSemanticFilter(_ filter: SemanticFilter) async {
        filterState.select(filter)
        currentLimit = pageSize
        await startObservation()
    }

    /// Toggle a semantic filter
    func toggleSemanticFilter(_ filter: SemanticFilter) async {
        filterState.toggle(filter)
        currentLimit = pageSize
        await startObservation()
    }

    /// Check if semantic filter is active
    func isSemanticFilterActive(_ filter: SemanticFilter) -> Bool {
        filterState.isActive(filter)
    }

    /// Clear all semantic filters
    func clearSemanticFilters() async {
        filterState.clearAll()
        currentLimit = pageSize
        await startObservation()
    }

    /// Set a date filter and reload
    func setDateFilter(_ date: Date) async {
        filterState.setDateFilter(date)
        currentLimit = pageSize
        await startObservation()
    }

    /// Clear the date filter and reload
    func clearDateFilter() async {
        filterState.clearDateFilter()
        currentLimit = pageSize
        await startObservation()
    }

    // MARK: - GRDB ValueObservation

    /// Start (or restart) the database observation with current filters/sort.
    /// The observation automatically pushes new values whenever the recordings table changes.
    func startObservation(showsLoading: Bool = true, force: Bool = false) async {
        let whereClause = filterState.toSQL()
        let orderBy = orderByClause()
        let limit = currentLimit
        let key = "\(whereClause)|\(orderBy)|\(limit)"
        guard force || observationKey != key else {
            return
        }
        observationKey = key
        pageLoadGeneration += 1
        let observationGeneration = pageLoadGeneration
        isLoadingNextPage = false
        observationCancellable?.cancel()
        observationCancellable = nil

        if showsLoading {
            isLoading = true
        }
        error = nil

        log.debug("observation.start: \(filterState.description), sort=\(sortField), limit=\(limit)")
        #if DEBUG
        FrameRateMonitor.shared.beginRecordingsObservation(
            filter: filterState.description,
            sort: String(describing: sortField),
            limit: limit
        )
        #endif

        let dbQueue: DatabaseQueue
        do {
            dbQueue = try await dbManager.databaseWhenReady()
            #if DEBUG
            FrameRateMonitor.shared.markRecordingsObservation(stage: "db_ready")
            #endif
        } catch {
            guard pageLoadGeneration == observationGeneration else { return }
            observationKey = nil
            self.error = error
            self.isLoading = false
            log.error("observation.start failed: \(error.localizedDescription)")
            #if DEBUG
            FrameRateMonitor.shared.failRecordingsObservation(error.localizedDescription)
            #endif
            return
        }

        guard pageLoadGeneration == observationGeneration else { return }
        let observation = ValueObservation.tracking { db -> (recordings: [TalkieObject], count: Int, activity: [Date]) in
            let countSQL = """
                SELECT COUNT(*) FROM recordings
                WHERE deletedAt IS NULL AND type != 'segment' AND (\(whereClause))
                """
            let fetchSQL = """
                SELECT * FROM recordings
                WHERE deletedAt IS NULL AND type != 'segment' AND (\(whereClause))
                ORDER BY \(orderBy)
                LIMIT \(limit)
                """
            // Eight days back from the newest item covers the grid's week
            // in any time zone; the grid trims to whole local days.
            let activitySQL = """
                SELECT createdAt FROM recordings
                WHERE deletedAt IS NULL AND type != 'segment' AND (\(whereClause))
                  AND createdAt >= (
                    SELECT datetime(MAX(createdAt), '-8 days') FROM recordings
                    WHERE deletedAt IS NULL AND type != 'segment' AND (\(whereClause))
                  )
                """
            let count = try Int.fetchOne(db, sql: countSQL) ?? 0
            let recordings = try TalkieObject.fetchAll(db, sql: fetchSQL)
            let activity = try Date.fetchAll(db, sql: activitySQL)
            return (recordings, count, activity)
        }
        #if DEBUG
        FrameRateMonitor.shared.markRecordingsObservation(stage: "tracking_created")
        #endif

        observationCancellable = observation.start(
            in: dbQueue,
            scheduling: .async(onQueue: .main),
            onError: { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self, self.pageLoadGeneration == observationGeneration else { return }
                    self.observationKey = nil
                    self.error = error
                    self.isLoading = false
                    log.error("observation.error: \(error.localizedDescription)")
                    #if DEBUG
                    FrameRateMonitor.shared.failRecordingsObservation(error.localizedDescription)
                    #endif
                }
            },
            onChange: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self, self.pageLoadGeneration == observationGeneration else { return }
                    self.observationResultGeneration &+= 1
                    let resultGeneration = self.observationResultGeneration
                    if !force, !self.isLoading, self.recordings == result.recordings,
                       self.activityDates == result.activity {
                        if self.totalCount != result.count { self.totalCount = result.count }
                        return
                    }
                    self.activityDates = result.activity
                    let presentation = await self.mediaIndex.libraryPresentation(
                        for: result.recordings,
                        activityDates: result.activity
                    )
                    guard self.pageLoadGeneration == observationGeneration,
                          self.observationResultGeneration == resultGeneration else { return }
                    self.publishLibraryPresentation(presentation)
                    self.recordings = result.recordings
                    self.totalCount = result.count
                    self.isLoading = false
                    log.debug("observation.update: total=\(result.count), displayed=\(result.recordings.count)")
                    #if DEBUG
                    FrameRateMonitor.shared.finishRecordingsObservation(
                        displayed: result.recordings.count,
                        total: result.count
                    )
                    #endif
                }
            }
        )
        #if DEBUG
        FrameRateMonitor.shared.markRecordingsObservation(stage: "start_returned")
        #endif
    }

    private func publishMediaSnapshots(_ snapshots: [UUID: TalkieObjectMediaSnapshot]) {
        mediaSnapshots = snapshots
        mediaSnapshotRevision &+= 1
    }

    private func publishLibraryPresentation(_ presentation: TalkieLibraryPresentationSnapshot) {
        libraryPresentation = presentation
        publishMediaSnapshots(presentation.mediaSnapshots)
    }

    /// Build ORDER BY clause from current sort settings
    private func orderByClause() -> String {
        switch sortField {
        case .createdAt:
            return sortAscending ? "createdAt ASC" : "createdAt DESC"
        case .title:
            return sortAscending ? "title COLLATE NOCASE ASC" : "title COLLATE NOCASE DESC"
        case .duration:
            return sortAscending ? "duration ASC" : "duration DESC"
        case .type:
            return sortAscending ? "type ASC, createdAt DESC" : "type DESC, createdAt DESC"
        }
    }

    // Legacy compatibility aliases
    func loadWithSemanticFilters() async { await startObservation() }
    func loadNextPageWithSemanticFilters() async { await loadNextPage() }

    // MARK: - Pin / Star

    /// Toggle pin on the given recording; the value observer will refresh the list.
    func togglePin(_ recording: TalkieObject) async {
        do {
            try await repository.setRecordingPinned(id: recording.id, pinned: !recording.isPinned)
        } catch {
            self.error = error
            log.error("Failed to toggle pin: \(error.localizedDescription)")
        }
    }

    /// Toggle star on the given recording.
    func toggleStar(_ recording: TalkieObject) async {
        do {
            try await repository.setRecordingStarred(id: recording.id, starred: !recording.isStarred)
        } catch {
            self.error = error
            log.error("Failed to toggle star: \(error.localizedDescription)")
        }
    }

    // MARK: - Delete Operations

    /// Soft delete a recording (for memos)
    func softDeleteRecording(_ recording: TalkieObject) async {
        do {
            try await repository.softDeleteRecording(id: recording.id)
            // ValueObservation will automatically update the list
            log.info("Soft deleted recording: \(recording.id.uuidString.prefix(8))")
        } catch {
            self.error = error
            log.error("Failed to soft delete: \(error.localizedDescription)")
        }
    }

    /// Hard delete a recording (for dictations or permanent delete)
    func hardDeleteRecording(_ recording: TalkieObject) async {
        do {
            try await repository.hardDeleteRecording(id: recording.id)
            // ValueObservation will automatically update the list
            log.info("Hard deleted recording: \(recording.id.uuidString.prefix(8))")
        } catch {
            self.error = error
            log.error("Failed to hard delete: \(error.localizedDescription)")
        }
    }

    /// Delete recording (uses soft delete for memos/notes, hard delete for dictations).
    /// Posts a snackbar toast on success — undoable for soft deletes,
    /// info-only for hard deletes (which can't be reversed).
    func deleteRecording(_ recording: TalkieObject) async {
        let label = recording.displayTitle
        let trimmed = label.count > 40 ? String(label.prefix(40)) + "…" : label
        if recording.type == .memo || recording.type == .note {
            await softDeleteRecording(recording)
            let id = recording.id
            ToastService.shared.showUndoable("Deleted \(trimmed.isEmpty ? "item" : "“\(trimmed)”")") { [weak self] in
                Task { await self?.restoreRecording(id: id) }
            }
        } else {
            await hardDeleteRecording(recording)
            ToastService.shared.showInfo("Permanently deleted \(trimmed.isEmpty ? "item" : "“\(trimmed)”")")
        }
    }

    /// Restore a previously soft-deleted memo/note. Used by the toast's
    /// Undo action.
    func restoreRecording(id: UUID) async {
        do {
            try await repository.restoreRecording(id: id)
        } catch {
            self.error = error
            ToastService.shared.showError("Could not restore: \(error.localizedDescription)")
            log.error("Failed to restore: \(error.localizedDescription)")
        }
    }

    // MARK: - Promotion

    /// Promote a dictation to a memo
    func promoteToMemo(_ recording: TalkieObject) async {
        guard recording.type == .dictation else {
            log.warning("Cannot promote non-dictation: \(recording.id)")
            return
        }

        do {
            _ = try await repository.promoteToMemo(id: recording.id)
            // ValueObservation will automatically update the list
            log.info("Promoted recording to memo: \(recording.id.uuidString.prefix(8))")
        } catch {
            self.error = error
            log.error("Failed to promote: \(error.localizedDescription)")
        }
    }

    // MARK: - Helper

    /// Get a single recording by ID
    func getRecording(id: UUID) -> TalkieObject? {
        recordings.first { $0.id == id }
    }
}
