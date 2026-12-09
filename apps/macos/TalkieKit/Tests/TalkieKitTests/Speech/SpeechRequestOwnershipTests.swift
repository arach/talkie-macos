import Foundation
import Testing
@testable import TalkieKit

struct SpeechRequestOwnershipTests {
    @Test func cancellationWaitsForADurableAudioCopy() {
        #expect(!SpeechRequestOwnership.canCancelProcessing(audioIsDurable: false))
        #expect(SpeechRequestOwnership.canCancelProcessing(audioIsDurable: true))
    }
    @Test func onlyTheCurrentNoncancelledRecordingCanPublish() {
        let first = UUID(), next = UUID()
        #expect(SpeechRequestOwnership.mayPublish(owner: first, current: first, taskCancelled: false))
        #expect(!SpeechRequestOwnership.mayPublish(owner: first, current: first, taskCancelled: true))
        #expect(!SpeechRequestOwnership.mayPublish(owner: first, current: next, taskCancelled: false))
        #expect(!SpeechRequestOwnership.mayPublish(owner: first, current: nil, taskCancelled: false))
        #expect(!SpeechRequestOwnership.mayPublish(owner: nil, current: nil, taskCancelled: false))
    }
    @Test @MainActor func resettingTheUIFlagCannotReviveACancelledProcessingTask() async {
        let recording = UUID()
        let owner = Task { @MainActor in
            // The controller clears isCancelled when returning idle. The Task's
            // cancellation and recording lease must still fence a late reply.
            SpeechRequestOwnership.mayPublish(owner: recording, current: recording, taskCancelled: Task.isCancelled)
        }
        owner.cancel()
        #expect(await owner.value == false)
    }
}


@MainActor
private final class SpeechTestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

extension SpeechRequestOwnershipTests {
    @Test @MainActor func cancelledProviderReplyCannotPublishAfterUIReset() async {
        let recording = UUID()
        let started = SpeechTestGate(), release = SpeechTestGate()
        var published = false
        let processing = Task { @MainActor in
            started.open()
            // Model a provider that returns even after its caller was cancelled.
            await release.wait()
            guard SpeechRequestOwnership.mayPublish(owner: recording, current: recording, taskCancelled: Task.isCancelled) else { return }
            published = true
        }
        await started.wait()
        processing.cancel()
        release.open()
        await processing.value
        #expect(!published)
    }

    @Test @MainActor func replacedRecordingSurvivesAnOldProviderCompletion() async {
        let first = UUID(), next = UUID()
        var current: UUID? = first
        let started = SpeechTestGate(), release = SpeechTestGate()
        var published: [UUID] = []
        let processing = Task { @MainActor in
            started.open()
            await release.wait()
            guard SpeechRequestOwnership.mayPublish(owner: first, current: current, taskCancelled: Task.isCancelled) else { return }
            published.append(first)
            current = nil
        }
        await started.wait()
        current = next
        release.open()
        await processing.value
        #expect(published.isEmpty)
        #expect(current == next)
    }

    @Test @MainActor func currentRecordingCanPublishAfterProviderCompletion() async {
        let recording = UUID()
        let started = SpeechTestGate(), release = SpeechTestGate()
        var published: [UUID] = []
        let processing = Task { @MainActor in
            started.open()
            await release.wait()
            guard SpeechRequestOwnership.mayPublish(owner: recording, current: recording, taskCancelled: Task.isCancelled) else { return }
            published.append(recording)
        }
        await started.wait()
        release.open()
        await processing.value
        #expect(published == [recording])
    }
}
