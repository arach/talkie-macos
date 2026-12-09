import Foundation
import Testing
@testable import TalkieAgent

struct LiveTraceMetricTests {
    @Test("Actionable latency uses mic readiness and stop finalization without double counting milestones")
    func actionableLatencyUsesExplicitBoundaries() {
        let steps = [
            LiveTraceStep(
                name: "request_to_first_buffer",
                startMs: 0,
                durationMs: 120,
                kind: .elapsedMilestone
            ),
            LiveTraceStep(
                name: "request_to_first_write",
                startMs: 0,
                durationMs: 145,
                kind: .elapsedMilestone
            ),
            LiveTraceStep(name: "recording", startMs: 10, durationMs: 1_990),
            LiveTraceStep(name: "stop_finalize", startMs: 2_000, durationMs: 300),
            LiveTraceStep(name: "file_save", startMs: 2_300, durationMs: 40),
            LiveTraceStep(name: "engine", startMs: 2_340, durationMs: 500),
            LiveTraceStep(name: "paste", startMs: 2_840, durationMs: 60)
        ]
        let metric = LiveTraceMetric(
            traceId: "trace-test",
            timestamp: Date(timeIntervalSince1970: 0),
            totalMs: 2_900,
            steps: steps
        )

        #expect(metric.requestToFirstBufferMs == 120)
        #expect(metric.requestToFirstWriteMs == 145)
        #expect(metric.preRecordingMs == 145)
        #expect(metric.recordingMs == 1_990)
        #expect(metric.postRecordingMs == 900)
        #expect(metric.actionableMs == 1_045)
        #expect(metric.bottleneck?.name == "engine")
    }

    @Test("First buffer remains the readiness fallback when file writing never succeeds")
    func firstBufferIsReadinessFallback() {
        let metric = LiveTraceMetric(
            traceId: "trace-no-write",
            timestamp: Date(timeIntervalSince1970: 0),
            totalMs: 100,
            steps: [
                LiveTraceStep(
                    name: "request_to_first_buffer",
                    startMs: 0,
                    durationMs: 90,
                    kind: .elapsedMilestone
                ),
                LiveTraceStep(name: "recording", startMs: 5, durationMs: 95)
            ]
        )

        #expect(metric.requestToFirstWriteMs == nil)
        #expect(metric.preRecordingMs == 90)
        #expect(metric.actionableMs == 90)
    }
}

struct FirstBufferRecoveryPolicyTests {
    @Test("No-buffer recovery terminates at its bounded attempt budget")
    func terminatesAtAttemptBudget() {
        let policy = FirstBufferRecoveryPolicy(maximumAttempts: 3)

        #expect(policy.action(afterFailedAttempt: 1) == .retry)
        #expect(policy.action(afterFailedAttempt: 2) == .retry)
        #expect(policy.action(afterFailedAttempt: 3) == .terminate)
        #expect(policy.action(afterFailedAttempt: 4) == .terminate)
    }
}

struct OrderedAudioSegmentDeliveryTests {
    @Test("Segment delivery is FIFO and drain protects source lifetime")
    func deliveryOrderingAndLifetime() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appending(path: UUID().uuidString)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }

        let sourceURL = directory.appending(path: "segment.wav")
        let copiedURL = directory.appending(path: "sidecar.wav")
        let payload = Data("closed audio segment".utf8)
        try payload.write(to: sourceURL)

        let probe = SegmentDeliveryProbe()
        let delivery = OrderedAudioSegmentDelivery(label: "to.talkie.tests.segment-delivery")
        delivery.enqueue {
            do {
                try fileManager.copyItem(at: sourceURL, to: copiedURL)
                probe.record(1)
            } catch {
                probe.record(error)
            }
        }
        delivery.enqueue {
            probe.record(2)
        }

        delivery.waitUntilDrained()
        try fileManager.removeItem(at: sourceURL)

        #expect(probe.error == nil)
        #expect(probe.values == [1, 2])
        #expect(try Data(contentsOf: copiedURL) == payload)
    }
}

private final class SegmentDeliveryProbe {
    private let lock = NSLock()
    private var storedValues: [Int] = []
    private var storedError: Error?

    var values: [Int] {
        lock.withLock { storedValues }
    }

    var error: Error? {
        lock.withLock { storedError }
    }

    func record(_ value: Int) {
        lock.withLock {
            storedValues.append(value)
        }
    }

    func record(_ error: Error) {
        lock.withLock {
            storedError = error
        }
    }
}
