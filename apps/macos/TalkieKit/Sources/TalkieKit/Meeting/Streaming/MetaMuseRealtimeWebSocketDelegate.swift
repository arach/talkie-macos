import Foundation

final class MetaMuseRealtimeWebSocketDelegate: NSObject, URLSessionWebSocketDelegate,
    @unchecked Sendable {
    struct CloseObservation: Sendable, Equatable {
        var code: Int
        var reason: String?
    }

    private struct Waiter {
        var id: UUID
        var continuation: CheckedContinuation<CloseObservation?, Never>
    }

    private let lock = NSLock()
    private var observations: [Int: CloseObservation] = [:]
    private var waiters: [Int: [Waiter]] = [:]

    func observation(for taskIdentifier: Int) async -> CloseObservation? {
        await withCheckedContinuation { continuation in
            let waiterID = UUID()

            lock.lock()
            if let observation = observations[taskIdentifier] {
                lock.unlock()
                continuation.resume(returning: observation)
                return
            }
            waiters[taskIdentifier, default: []].append(
                Waiter(id: waiterID, continuation: continuation)
            )
            lock.unlock()

            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.timeout(waiterID: waiterID, taskIdentifier: taskIdentifier)
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let observation = CloseObservation(
            code: closeCode.rawValue,
            reason: reason.flatMap { String(data: $0, encoding: .utf8) }
        )

        lock.lock()
        observations[webSocketTask.taskIdentifier] = observation
        let taskWaiters = waiters.removeValue(forKey: webSocketTask.taskIdentifier) ?? []
        lock.unlock()

        for waiter in taskWaiters {
            waiter.continuation.resume(returning: observation)
        }
    }

    private func timeout(waiterID: UUID, taskIdentifier: Int) {
        lock.lock()
        guard var taskWaiters = waiters[taskIdentifier],
              let index = taskWaiters.firstIndex(where: { $0.id == waiterID }) else {
            lock.unlock()
            return
        }
        let waiter = taskWaiters.remove(at: index)
        if taskWaiters.isEmpty {
            waiters.removeValue(forKey: taskIdentifier)
        } else {
            waiters[taskIdentifier] = taskWaiters
        }
        lock.unlock()

        waiter.continuation.resume(returning: nil)
    }
}
