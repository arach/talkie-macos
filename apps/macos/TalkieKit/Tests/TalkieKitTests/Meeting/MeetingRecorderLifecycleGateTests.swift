import Foundation
import XCTest
@testable import TalkieKit

final class MeetingRecorderLifecycleGateTests: XCTestCase {
    private final class MutationLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []

        func append(_ value: String) {
            lock.withLock { values.append(value) }
        }

        var snapshot: [String] {
            lock.withLock { values }
        }
    }

    func testRuntimeStopWaitsForInFlightPauseThenFinalizes() {
        let gate = MeetingRecorderLifecycleGate()
        let pauseStarted = DispatchSemaphore(value: 0)
        let allowPauseToFinish = DispatchSemaphore(value: 0)
        let stopFinished = DispatchSemaphore(value: 0)
        let mutations = MutationLog()

        DispatchQueue.global(qos: .userInitiated).async {
            _ = gate.perform {
                mutations.append("pause-start")
                pauseStarted.signal()
                allowPauseToFinish.wait()
                mutations.append("pause-finish")
            }
        }

        XCTAssertEqual(pauseStarted.wait(timeout: .now() + 2), .success)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = gate.performTerminal(owner: .runtimeTrigger) {
                mutations.append("stop")
            }
            stopFinished.signal()
        }

        // The terminal claim fences a new resume immediately, even though it
        // is waiting for the pause that already owns the serialized operation.
        let claimDeadline = Date().addingTimeInterval(2)
        while gate.currentTerminalOwner == nil, Date() < claimDeadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        XCTAssertEqual(gate.currentTerminalOwner, .runtimeTrigger)
        XCTAssertNil(gate.perform { mutations.append("late-resume") })
        allowPauseToFinish.signal()
        XCTAssertEqual(stopFinished.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(mutations.snapshot, ["pause-start", "pause-finish", "stop"])
    }

    func testSignalCannotExitAcrossAnInFlightControlFinalizer() {
        let gate = MeetingRecorderLifecycleGate()
        let finalizerStarted = DispatchSemaphore(value: 0)
        let allowFinalizerToFinish = DispatchSemaphore(value: 0)
        let finalizerFinished = DispatchSemaphore(value: 0)
        let mutations = MutationLog()

        DispatchQueue.global(qos: .userInitiated).async {
            _ = gate.performTerminal(owner: .controlCommand) {
                mutations.append("control-start")
                finalizerStarted.signal()
                allowFinalizerToFinish.wait()
                mutations.append("control-finish")
            }
            finalizerFinished.signal()
        }

        XCTAssertEqual(finalizerStarted.wait(timeout: .now() + 2), .success)
        XCTAssertNil(gate.performTerminal(owner: .runtimeTrigger) {
            mutations.append("signal-stop")
        }, "the signal path must return instead of killing the active finalizer")
        XCTAssertFalse(gate.isTerminalOwned(by: .runtimeTrigger))
        allowFinalizerToFinish.signal()
        XCTAssertEqual(finalizerFinished.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(mutations.snapshot, ["control-start", "control-finish"])
    }

    func testFailedControlCommandCannotExitAcrossRuntimeFinalization() {
        let gate = MeetingRecorderLifecycleGate()

        XCTAssertNotNil(gate.performTerminal(owner: .runtimeTrigger) {})
        XCTAssertNil(gate.performTerminal(owner: .controlCommand) {})
        XCTAssertFalse(gate.isTerminalOwned(by: .controlCommand),
                       "the losing command's after-response callback must not exit")
        XCTAssertEqual(gate.currentTerminalOwner, .runtimeTrigger)
    }
}
