import Foundation

final class ProbeReplyGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Error>?
    init(_ continuation: CheckedContinuation<Value?, Error>) { self.continuation = continuation }
    func finish(_ value: Value?, _ error: String?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        if let error { pending?.resume(throwing: ProbeError.message(error)) }
        else { pending?.resume(returning: value) }
    }
}
