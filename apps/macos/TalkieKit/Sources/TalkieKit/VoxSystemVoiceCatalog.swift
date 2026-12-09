import Foundation
import Observation

/// Presentation-only inventory. Native enumeration stays in voxd; this cache
/// never instantiates a speech provider or changes a saved voice selection.
@MainActor @Observable
public final class VoxSystemVoiceCatalog {
    public static let shared = VoxSystemVoiceCatalog()
    public static var unavailableMessage: String {
        String(localized: "System voices could not be loaded from Vox. Try again.")
    }
    public private(set) var voices: [VoxSpeechClient.Voice] = []
    public private(set) var isLoading = false
    public private(set) var lastError: String?

    @ObservationIgnored private let load: @Sendable () async throws -> [VoxSpeechClient.Voice]
    @ObservationIgnored private let now: @MainActor @Sendable () -> TimeInterval
    @ObservationIgnored private let ttl: TimeInterval
    @ObservationIgnored private var refreshedAt: TimeInterval?
    @ObservationIgnored private var retryAfter: TimeInterval = 0
    @ObservationIgnored private var pending: Task<[VoxSpeechClient.Voice], Error>?
    @ObservationIgnored private var generation = UUID()

    public init(ttl: TimeInterval = 60,
                now: @escaping @MainActor @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                load: @escaping @Sendable () async throws -> [VoxSpeechClient.Voice] = {
                    try await VoxSpeechClient(clientId: "talkie-system-voice-catalog").voices(modelId: "avspeech:system")
                }) {
        self.ttl = max(0, ttl)
        self.now = now
        self.load = load
    }

    /// Safe to call while reading a view's snapshot: mutation is deferred to
    /// the task, repeated reads join one request, and errors have a retry delay.
    public func refreshIfNeeded() {
        guard pending == nil, now() >= retryAfter, isStale else { return }
        _ = start()
    }

    @discardableResult
    public func refresh(force: Bool = false) async throws -> [VoxSpeechClient.Voice] {
        try Task.checkCancellation()
        if !force, !isStale { return voices }
        // A forced UI refresh joins a current request rather than replacing a
        // caller's lease. Cancelling a waiter does not cancel shared discovery.
        let task = pending ?? start()
        let result = try await task.value
        try Task.checkCancellation()
        return result
    }

    /// Explicit invalidation is fenced, including a loader that ignores cancel.
    /// Preserve the prior snapshot rather than fabricating an empty inventory.
    public func invalidate() {
        generation = UUID()
        pending?.cancel()
        pending = nil
        refreshedAt = nil
        retryAfter = 0
        isLoading = false
        lastError = nil
    }

    private var isStale: Bool {
        guard let refreshedAt else { return true }
        return now() - refreshedAt >= ttl
    }

    private func start() -> Task<[VoxSpeechClient.Voice], Error> {
        let token = generation
        let load = load
        let task = Task { [weak self] in
            guard let self, self.generation == token else { throw CancellationError() }
            self.isLoading = true
            self.lastError = nil
            do {
                let result = try await load()
                try Task.checkCancellation()
                guard self.generation == token else { throw CancellationError() }
                self.voices = result.filter { $0.available != false }
                self.refreshedAt = self.now()
                self.retryAfter = 0
                self.pending = nil
                self.isLoading = false
                return self.voices
            } catch {
                guard self.generation == token else { throw CancellationError() }
                self.pending = nil
                self.isLoading = false
                self.retryAfter = self.now() + 5
                self.lastError = Self.unavailableMessage
                throw error
            }
        }
        pending = task
        return task
    }
}
