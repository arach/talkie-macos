import Foundation
import Testing
@testable import TalkieKit

@MainActor
struct VoxSystemVoiceCatalogTests {
    @Test func olderAndUnknownVoiceMetadataDoesNotInventQuality() throws {
        let old = try voice(id: "com.apple.voice.premium.fake-name")
        #expect(old.quality == nil && old.isDefault == nil && old.language == nil)
        let explicit = try voice(id: "plain-id", quality: "premium")
        #expect(explicit.quality == "premium")
        #expect(try voice(id: "unknown", quality: "future-quality").quality == "future-quality")
        #expect(try JSONDecoder().decode(VoxSpeechClient.Voice.self, from: Data(#"{"id":"null","name":"Unknown","quality":null}"#.utf8)).quality == nil)
    }

    @Test func readyInventoryUsesOnlyActualAvailableEvidence() async throws {
        let values = try [voice(id: "unknown"), voice(id: "ready", available: true), voice(id: "unavailable", available: false)]
        let catalog = VoxSystemVoiceCatalog(load: { values })
        let result = try await catalog.refresh()
        #expect(result.map(\.id) == ["unknown", "ready"])
        #expect(catalog.voices.map(\.id) == result.map(\.id))
        #expect(!catalog.isLoading && catalog.lastError == nil)
    }

    @Test func repeatedBackgroundReadsJoinOneLoadWithoutBlockingTheSnapshot() async throws {
        let loader = VoiceCatalogLoader()
        let catalog = VoxSystemVoiceCatalog(load: { try await loader.load() })
        for _ in 0..<20 { catalog.refreshIfNeeded() }
        #expect(catalog.voices.isEmpty)
        try await waitForCalls(1, loader)
        #expect(catalog.isLoading)
        let ready = try voice(id: "ready")
        await loader.succeed([ready])
        _ = try await catalog.refresh()
        #expect(await loader.calls == 1)
        #expect(catalog.voices.first?.id == "ready")
    }

    @Test func forcedAndNormalWaitersJoinAndCancellationDoesNotCancelTheSharedOwner() async throws {
        let loader = VoiceCatalogLoader()
        let catalog = VoxSystemVoiceCatalog(load: { try await loader.load() })
        let first = Task { try await catalog.refresh() }
        try await waitForCalls(1, loader)
        var secondAdmitted = false
        let second = Task {
            secondAdmitted = true
            return try await catalog.refresh(force: true)
        }
        // Wait for the second MainActor caller to reach its refresh await;
        // scheduler yield alone is not evidence that the lease was admitted.
        let admissionDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !secondAdmitted {
            guard ContinuousClock.now < admissionDeadline else { throw VoiceCatalogFixtureFailure() }
            try await Task.sleep(for: .milliseconds(1))
        }
        first.cancel()
        await loader.succeed([try voice(id: "ready")])
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await second.value.first?.id == "ready")
        #expect(await loader.calls == 1)
        #expect(catalog.voices.first?.id == "ready")
    }

    @Test func freshnessUsesUptimeAndExplicitRefreshCanBypassTTL() async throws {
        let clock = VoiceCatalogClock()
        let loader = VoiceCatalogLoader()
        let catalog = VoxSystemVoiceCatalog(now: { clock.time }, load: { try await loader.load() })
        let first = Task { try await catalog.refresh() }
        try await waitForCalls(1, loader)
        await loader.succeed([try voice(id: "first")])
        _ = try await first.value
        clock.time = 59
        #expect(try await catalog.refresh().first?.id == "first")
        #expect(await loader.calls == 1)
        let forced = Task { try await catalog.refresh(force: true) }
        try await waitForCalls(2, loader)
        await loader.succeed([try voice(id: "forced")])
        _ = try await forced.value
        clock.time = 120
        let expired = Task { try await catalog.refresh() }
        try await waitForCalls(3, loader)
        await loader.succeed([try voice(id: "expired")])
        #expect(try await expired.value.first?.id == "expired")
    }

    @Test func failedRefreshKeepsTheSnapshotAndDoesNotReflectRemoteErrorText() async throws {
        let loader = VoiceCatalogLoader()
        let catalog = VoxSystemVoiceCatalog(load: { try await loader.load() })
        let first = Task { try await catalog.refresh() }
        try await waitForCalls(1, loader)
        await loader.succeed([try voice(id: "saved")])
        _ = try await first.value
        let failed = Task { try await catalog.refresh(force: true) }
        try await waitForCalls(2, loader)
        await loader.fail()
        await #expect(throws: (any Error).self) { try await failed.value }
        #expect(catalog.voices.first?.id == "saved" && !catalog.isLoading)
        #expect(catalog.lastError == VoxSystemVoiceCatalog.unavailableMessage)
        #expect(catalog.lastError?.contains("private fixture details") == false)
    }

    @Test func backgroundFailureHasABoundedRetryDelayAndExplicitRetryStillWorks() async throws {
        let clock = VoiceCatalogClock()
        let loader = VoiceCatalogLoader()
        let catalog = VoxSystemVoiceCatalog(now: { clock.time }, load: { try await loader.load() })
        let failed = Task { try await catalog.refresh() }
        try await waitForCalls(1, loader)
        await loader.fail()
        await #expect(throws: (any Error).self) { try await failed.value }
        for _ in 0..<20 { catalog.refreshIfNeeded() }
        await Task.yield()
        #expect(await loader.calls == 1)
        clock.time = 5
        catalog.refreshIfNeeded()
        try await waitForCalls(2, loader)
        await loader.succeed([try voice(id: "retry")])
        #expect(try await catalog.refresh().first?.id == "retry")
    }

    @Test func invalidationFencesALateLoaderThatIgnoresCancellation() async throws {
        let loader = VoiceCatalogLoader()
        let catalog = VoxSystemVoiceCatalog(load: { try await loader.load() })
        let old = Task { try await catalog.refresh() }
        try await waitForCalls(1, loader)
        catalog.invalidate()
        let replacement = Task { try await catalog.refresh() }
        try await waitForCalls(2, loader)
        await loader.succeed([try voice(id: "replacement")], index: 1)
        _ = try await replacement.value
        await loader.succeed([try voice(id: "stale")], index: 0)
        await #expect(throws: CancellationError.self) { try await old.value }
        #expect(catalog.voices.first?.id == "replacement" && !catalog.isLoading && catalog.lastError == nil)
    }

    @Test func invalidationDoesNotEraseKnownVoicesOrStartIO() async throws {
        let value = try voice(id: "known")
        let catalog = VoxSystemVoiceCatalog(load: { [value] })
        _ = try await catalog.refresh()
        catalog.invalidate()
        #expect(catalog.voices.first?.id == "known" && !catalog.isLoading)
    }

    @Test func cancellationBeforeAdmissionDoesNotStartDiscovery() async throws {
        let loader = VoiceCatalogLoader()
        let catalog = VoxSystemVoiceCatalog(load: { try await loader.load() })
        let task = Task { try await catalog.refresh() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await loader.calls == 0)
    }

    private func voice(id: String, quality: String? = nil, available: Bool? = nil) throws -> VoxSpeechClient.Voice {
        var value: [String: Any] = ["id": id, "name": id]
        if let quality { value["quality"] = quality }
        if let available { value["available"] = available }
        return try JSONDecoder().decode(VoxSpeechClient.Voice.self, from: JSONSerialization.data(withJSONObject: value))
    }

    private func waitForCalls(_ count: Int, _ loader: VoiceCatalogLoader) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await loader.calls < count {
            guard ContinuousClock.now < deadline else { throw VoiceCatalogFixtureFailure() }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}

@MainActor private final class VoiceCatalogClock { var time: TimeInterval = 0 }
private struct VoiceCatalogFixtureFailure: LocalizedError {
    var errorDescription: String? { "private fixture details" }
}
private actor VoiceCatalogLoader {
    private(set) var calls = 0
    private var pending: [CheckedContinuation<[VoxSpeechClient.Voice], Error>?] = []
    func load() async throws -> [VoxSpeechClient.Voice] {
        calls += 1
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }
    func succeed(_ voices: [VoxSpeechClient.Voice], index: Int? = nil) {
        let index = index ?? (pending.firstIndex { $0 != nil } ?? 0)
        let continuation = pending[index]
        pending[index] = nil
        continuation?.resume(returning: voices)
    }
    func fail() {
        guard let index = pending.firstIndex(where: { $0 != nil }) else { return }
        let continuation = pending[index]
        pending[index] = nil
        continuation?.resume(throwing: VoiceCatalogFixtureFailure())
    }
}
