// Shared serialization gate for the detached recorder's mutable lifecycle.
//
// Control commands run on the socket thread while signals, the duration
// ceiling, and lease-loss callbacks arrive on other queues. Pause/resume must
// not overlap stop/discard/finalize, and exactly one terminal path may end the
// process. A terminal claimant fences new operations, waits for an operation
// already in flight, then owns the process through its final response/exit.

#if os(macOS)
import Foundation

public final class MeetingRecorderLifecycleGate: @unchecked Sendable {
    public enum TerminalOwner: Equatable, Sendable {
        case controlCommand
        case runtimeTrigger
        case leaseLoss
        case captureFailure
    }

    private let condition = NSCondition()
    private var operationInProgress = false
    private var terminalOwner: TerminalOwner?

    public init() {}

    /// Runs one non-terminal lifecycle operation. Nil means a terminal path
    /// already fenced the recorder while this caller was entering or waiting.
    public func perform<Result>(_ operation: () throws -> Result) rethrows -> Result? {
        condition.lock()
        while operationInProgress, terminalOwner == nil {
            condition.wait()
        }
        guard terminalOwner == nil else {
            condition.unlock()
            return nil
        }
        operationInProgress = true
        condition.unlock()

        defer { finishOperation() }
        return try operation()
    }

    /// Claims the one-way terminal transition before waiting. This prevents a
    /// new pause/resume from slipping in behind a terminal path while allowing
    /// an operation already in progress to complete before finalization starts.
    public func performTerminal<Result>(
        owner candidate: TerminalOwner,
        _ operation: () throws -> Result
    ) rethrows -> Result? {
        condition.lock()
        guard terminalOwner == nil else {
            condition.unlock()
            return nil
        }
        terminalOwner = candidate
        while operationInProgress {
            condition.wait()
        }
        operationInProgress = true
        condition.unlock()

        defer { finishOperation() }
        return try operation()
    }

    public func isTerminalOwned(by candidate: TerminalOwner) -> Bool {
        condition.withLock { terminalOwner == candidate }
    }

    public var currentTerminalOwner: TerminalOwner? {
        condition.withLock { terminalOwner }
    }

    private func finishOperation() {
        condition.lock()
        operationInProgress = false
        condition.broadcast()
        condition.unlock()
    }
}
#endif
