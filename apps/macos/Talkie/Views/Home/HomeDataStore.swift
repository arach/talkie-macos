import AppKit
import GRDB
import Observation
import TalkieKit

private let homeDataLog = Log(.database)

/// App-lifetime Home read model. Navigation only reads its last good snapshot.
/// GRDB drives local changes; cross-process/sync/activation events reconcile
/// missed writes. No view appearance invalidates this subscription or its media.
@MainActor @Observable
final class HomeDataStore {
    static let shared = HomeDataStore()

    private(set) var snapshot = TalkieHomeSnapshot.empty
    private(set) var meetings: [TalkieObject] = []
    private(set) var media: [UUID: TalkieObjectMediaSnapshot] = [:]
    private(set) var screenshotFiles: [ScreenshotFileSnapshot] = []
    private(set) var captureRevision = 0
    private(set) var isLoaded = false

    @ObservationIgnored private var observation: AnyDatabaseCancellable?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var externalObserver: NSObjectProtocol?
    @ObservationIgnored private var reconciliationTask: Task<Void, Never>?
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var resultGeneration = 0
    @ObservationIgnored private var reconciledGeneration = -1

    private init() {
        for name in [NSApplication.didBecomeActiveNotification, .NSCalendarDayChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.reconcile() }
            })
        }
        externalObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(TalkieLibraryNotifications.recordsDidChange), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reconcile() }
        }
    }

    func start() async {
        guard observation == nil, !isStarting else { return }
        await subscribe(reconcileFiles: !isLoaded)
    }

    private func reconcile() {
        guard observation != nil || isStarting else { return }
        reconciliationTask?.cancel()
        reconciliationTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            await self?.subscribe(reconcileFiles: true)
            guard !Task.isCancelled else { return }
            await WorkflowExecutor.shared.refreshHomeHistory()
        }
    }

    private func subscribe(reconcileFiles: Bool) async {
        generation &+= 1
        let request = generation
        isStarting = true
        observation?.cancel()
        observation = nil
        do {
            let database = try await DatabaseManager.shared.databaseWhenReady()
            guard request == generation else { return }
            homeDataLog.info("home.subscription generation=\(request) reconcileFiles=\(reconcileFiles)")
            let query = ValueObservation.tracking { db in try TalkieHomeSnapshot.fetch(db) }
                .removeDuplicates()
            observation = query.start(in: database, scheduling: .async(onQueue: .main), onError: { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self, request == self.generation else { return }
                    self.observation = nil
                    homeDataLog.error("Home observation failed", detail: error.localizedDescription)
                }
            }, onChange: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self, request == self.generation else { return }
                    self.resultGeneration &+= 1
                    let version = self.resultGeneration
                    let refreshFiles = reconcileFiles && self.reconciledGeneration != request
                    let capturesChanged = result.captures != self.snapshot.captures
                    let media = capturesChanged || !self.isLoaded || refreshFiles
                        ? await TalkieMediaIndex.shared.objectSnapshots(for: result.captures, refreshFileSystem: refreshFiles)
                        : self.media
                    let files = capturesChanged || !self.isLoaded || refreshFiles
                        ? await TalkieMediaIndex.shared.screenshotFiles(in: ScreenshotStorage.screenshotsDirectory, refreshFileSystem: true)
                        : self.screenshotFiles
                    guard request == self.generation, version == self.resultGeneration else { return }
                    self.reconciledGeneration = request
                    let changed = self.snapshot != result
                    let captureFilesChanged = files != self.screenshotFiles
                    if result.meetings != self.snapshot.meetings {
                        // Every meeting is listed, digest or not. Filtering on
                        // digest currency meant a finished recording could be
                        // absent from Home because a cloud annotation call
                        // failed — the readout draws its sparse state and says
                        // what is still pending instead.
                        self.meetings = result.meetings
                    }
                    if changed { self.snapshot = result }
                    if capturesChanged || captureFilesChanged || !self.isLoaded {
                        self.media = media
                        self.screenshotFiles = files
                        self.captureRevision &+= 1
                    }
                    let initial = !self.isLoaded
                    self.isLoaded = true
                    homeDataLog.info("home.snapshot initial=\(initial) changed=\(changed) capturesChanged=\(capturesChanged || captureFilesChanged)")
                    #if DEBUG
                    FrameRateMonitor.shared.markNavigationDataVisible(section: "Home", source: "HomeDataStore", detail: "changed=\(changed)")
                    #endif
                    if initial {
                        StartupProfiler.shared.markReady(reason: "home snapshot loaded")
                        Task {
                            try? await Task.sleep(for: .seconds(1))
                            if !CaptureMarkupCoordinator.shared.isSessionActive {
                                CaptureMarkupWebSession.prepareForCapture()
                            }
                        }
                    }
                }
            })
            isStarting = false
        } catch {
            guard request == generation else { return }
            isStarting = false
            homeDataLog.error("Home subscription failed", detail: error.localizedDescription)
        }
    }
}
