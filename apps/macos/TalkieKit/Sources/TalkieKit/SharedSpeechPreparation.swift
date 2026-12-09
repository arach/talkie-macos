import Foundation
import Observation

/// Process-local presentation/accounting only. Vox remains the model owner.
/// Overlapping preparations count wall time once, not once per caller.
@MainActor @Observable
public final class SharedSpeechPreparation {
    public static let shared = SharedSpeechPreparation()
    private let now: @MainActor @Sendable () -> TimeInterval
    private var active: Set<UUID> = []
    private var beganAt: TimeInterval?
    private var completedSeconds: TimeInterval = 0

    public init(now: @escaping @MainActor @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    public var isPreparing: Bool { !active.isEmpty }
    public var totalPreparationSeconds: TimeInterval {
        completedSeconds + (beganAt.map { max(0, now() - $0) } ?? 0)
    }

    @discardableResult public func begin() -> UUID {
        if active.isEmpty { beganAt = now() }
        let ticket = UUID()
        active.insert(ticket)
        return ticket
    }

    public func finish(_ ticket: UUID) {
        guard active.remove(ticket) != nil else { return }
        if active.isEmpty {
            if let beganAt { completedSeconds += max(0, now() - beganAt) }
            beganAt = nil
        }
    }
}
