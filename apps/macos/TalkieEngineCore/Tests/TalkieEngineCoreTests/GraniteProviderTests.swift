import AVFoundation
import CryptoKit
import Foundation
import Testing
import TalkieKit
import VoxCore
import VoxEngine
@testable import TalkieEngineCore

struct GraniteProviderTests {
    @Test func importVerifiesBytesAndPreservesExistingModelOnFailure() throws {
        let fixture = try GraniteFixture()
        defer { fixture.remove() }
        #expect(!fixture.store.isInstalled)
        try fixture.store.importModel(from: fixture.source)
        #expect(fixture.store.isInstalled)
        #expect(try fixture.store.verifiedModelURL() == fixture.store.modelURL)
        let bad = fixture.root.appending(path: "bad.gguf")
        try Data(repeating: 0, count: fixture.bytes.count).write(to: bad)
        #expect(throws: (any Error).self) { try fixture.store.importModel(from: bad) }
        #expect(try Data(contentsOf: fixture.store.modelURL) == fixture.bytes)
        // Size-only enumeration never implies that a native load skips integrity.
        try Data(repeating: 1, count: fixture.bytes.count).write(to: fixture.store.modelURL)
        #expect(fixture.store.isInstalled)
        #expect(throws: (any Error).self) { try fixture.store.verifiedModelURL() }
    }

    @Test func enumerationDoesNotLoadAndRawOutputHasNoTimestamps() async throws {
        #expect(TalkieASRProvider.graniteModelId == VoxSpeechModelPolicy.graniteModelId)
        let fixture = try GraniteFixture()
        defer { fixture.remove() }
        try fixture.store.importModel(from: fixture.source)
        let context = FakeGraniteContext()
        let provider = fixture.provider(context)
        let before = await provider.models()
        #expect(before.first { $0.id == TalkieASRProvider.graniteModelId }?.installed == true)
        #expect(context.snapshot.created == 0)
        let output = try await provider.transcribe(url: fixture.source, modelId: TalkieASRProvider.graniteModelId)
        #expect(output.text == " raw native text ")
        #expect(output.words.isEmpty)
        #expect(output.metrics.audioDurationMs == 10)
        #expect(context.snapshot.sampleCount == 160)
        #expect(context.snapshot.created == 1)
        #expect(context.snapshot.ranOnMainThread == false)
        await provider.unloadGranite()
        #expect(context.snapshot.closed == 1)
    }

    @Test func cancellationDiscardsOutputAndUnloadWaitsForRunReturn() async throws {
        let fixture = try GraniteFixture()
        defer { fixture.remove() }
        try fixture.store.importModel(from: fixture.source)
        let context = FakeGraniteContext(blocked: true)
        let provider = fixture.provider(context)
        let run = Task { try await provider.transcribe(url: fixture.source, modelId: TalkieASRProvider.graniteModelId) }
        try await waitUntil { context.snapshot.running }
        let unload = Task { await provider.unloadGranite() }
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        await unload.value
        #expect(context.snapshot.cancellations == 1)
        #expect(context.snapshot.closed == 1)
        #expect(!context.snapshot.closedWhileRunning)
    }

    @Test func cancelledQueuedRequestCannotCancelCurrentOrNextRequest() async throws {
        let fixture = try GraniteFixture()
        defer { fixture.remove() }
        try fixture.store.importModel(from: fixture.source)
        let context = FakeGraniteContext(blocked: true)
        let provider = fixture.provider(context)
        let first = Task { try await provider.transcribe(url: fixture.source, modelId: TalkieASRProvider.graniteModelId) }
        try await waitUntil { context.snapshot.running }
        let queued = Task { try await provider.transcribe(url: fixture.source, modelId: TalkieASRProvider.graniteModelId) }
        queued.cancel()
        context.release()
        _ = try await first.value
        await #expect(throws: CancellationError.self) { try await queued.value }
        let next = try await provider.transcribe(url: fixture.source, modelId: TalkieASRProvider.graniteModelId)
        #expect(next.text == " raw native text ")
        #expect(context.snapshot.cancellations == 0)
        #expect(context.snapshot.created == 1)
        await provider.unloadGranite()
    }

    @Test func switchingAwayUnloadsGraniteBeforeNativePreload() async throws {
        let fixture = try GraniteFixture()
        defer { fixture.remove() }
        try fixture.store.importModel(from: fixture.source)
        let context = FakeGraniteContext()
        let native = FakeNativeProvider { #expect(context.snapshot.closed == 1) }
        let provider = fixture.provider(context, native: native)
        _ = try await provider.preload(modelId: TalkieASRProvider.graniteModelId) { _ in }
        _ = try await provider.preload(modelId: "parakeet:v3") { _ in }
        #expect(context.snapshot.closed == 1)
    }

    @Test func nativeBusyEvictionRejectsGraniteWithoutLoading() async throws {
        let fixture = try GraniteFixture()
        defer { fixture.remove() }
        try fixture.store.importModel(from: fixture.source)
        let context = FakeGraniteContext()
        let provider = fixture.provider(context, evict: { throw GraniteError.native("streaming is busy") })
        await #expect(throws: (any Error).self) { try await provider.preload(modelId: TalkieASRProvider.graniteModelId) { _ in } }
        #expect(context.snapshot.created == 0)
    }

    @Test func audioConversionPreservesValidFramesAcrossLongRecording() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "granite-audio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let exact = root.appending(path: "exact.wav")
        try writeAudio(exact, rate: 16_000, channels: 1, frames: 6_464)
        #expect(try GraniteAudioLoader.load(exact).samples.count == 6_464)
        let stereo = root.appending(path: "stereo.caf")
        try writeAudio(stereo, rate: 48_000, channels: 2, frames: 4_803)
        let converted = try GraniteAudioLoader.load(stereo)
        #expect(abs(converted.samples.count - 1_601) <= 1)
        #expect(converted.samples.allSatisfy { $0.isFinite })
        let limit = root.appending(path: "limit.wav")
        try writeAudio(limit, rate: 16_000, channels: 1, frames: 480_000)
        #expect(try GraniteAudioLoader.load(limit).samples.count == 480_000)
        let long = root.appending(path: "long.wav")
        try writeAudio(long, rate: 16_000, channels: 1, frames: 480_001)
        #expect(try GraniteAudioLoader.load(long).samples.count == 480_001)
        let empty = root.appending(path: "empty.wav")
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        _ = try AVAudioFile(forWriting: empty, settings: format.settings)
        #expect(throws: (any Error).self) { try GraniteAudioLoader.load(empty) }
    }

    @Test(arguments: [479_999, 480_000, 480_001, 960_000, 1_923_457])
    func windowsCoverEverySampleInOrder(count: Int) throws {
        let samples = (0..<count).map { Float($0 + 1) }
        var chunker = GraniteAudioChunker()
        var chunks: [[Float]] = []
        // Exercise production-sized streaming buffers rather than one giant append.
        for offset in stride(from: 0, to: count, by: 4096) {
            try chunker.append(Array(samples[offset..<min(count, offset + 4096)])) { chunks.append($0) }
        }
        try chunker.finish { chunks.append($0) }
        #expect(chunks.allSatisfy { $0.count <= 480_000 && $0.count >= 160 })
        #expect(chunks.flatMap { $0 } == samples)
        #expect(chunks.last?.last == Float(count))
    }

    @Test func quietBoundaryPreservesRepeatedWordsAndTail() throws {
        var samples = [Float](repeating: 0.2, count: 980_123)
        samples.replaceSubrange(440_000..<448_000, with: repeatElement(0, count: 8_000))
        var chunker = GraniteAudioChunker()
        var chunks: [[Float]] = []
        try chunker.append(samples) { chunks.append($0) }
        try chunker.finish { chunks.append($0) }
        #expect((440_000..<448_000).contains(chunks[0].count))
        #expect(chunks.flatMap { $0 } == samples)
    }

    @Test func cancellationBetweenWindowsStopsBeforeTail() async throws {
        let task = Task {
            var chunker = GraniteAudioChunker()
            var calls = 0
            try chunker.append([Float](repeating: 0.2, count: 1_000_000)) { _ in
                calls += 1
                withUnsafeCurrentTask { $0?.cancel() }
            }
            try chunker.finish { _ in calls += 1 }
            return calls
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func sessionRecombinesNativeWindowsWithoutDeduplicatingIntentionalWords() async throws {
        let fixture = try GraniteFixture()
        defer { fixture.remove() }
        try fixture.store.importModel(from: fixture.source)
        let context = FakeGraniteContext(responses: ["first echo ", " echo middle ", "last watermelon"])
        let samples = (0..<960_160).map { Float($0 + 1) }
        let session = GraniteSession(store: fixture.store, runtimeURL: { fixture.source },
            createContext: { _, _ in context },
            loadAudio: { _ in GraniteAudio(samples: samples, inputBytes: samples.count * 4, durationMs: 60_010) })
        let output = try await session.transcribe(url: fixture.source, cancellation: GraniteCancellation())
        #expect(output.text == "first echo echo middle last watermelon")
        #expect(context.snapshot.windows == [480_000, 480_000, 160])
        #expect(context.snapshot.edges == [1, 480_000, 480_001, 960_000, 960_001, 960_160])
        await session.unload()
        #expect(context.snapshot.closed == 1)
    }

    @Test func longResamplingPreservesCoverageAndConvertedTail() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "granite-resample-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeAudio(url, rate: 44_100, channels: 2, frames: 2_668_077)
        var chunks: [[Float]] = []
        let metadata = try GraniteAudioLoader.stream(url) { chunks.append($0) }
        let converted = chunks.flatMap { $0 }
        #expect(abs(converted.count - 968_010) <= 1)
        #expect(chunks.count >= 3)
        #expect(chunks.allSatisfy { $0.count <= 480_000 })
        #expect(converted == (try GraniteAudioLoader.load(url)).samples)
        #expect(metadata.durationMs > 60_000)
        #expect(abs(converted.last ?? 0) > 0.001)
    }

    @Test func frameReadClampsBeforeNarrowingLargeFileLength() {
        let huge = AVAudioFramePosition(UInt32.max) + 1
        #expect(GraniteAudioLoader.boundedFrameCount(remaining: huge, capacity: 4096) == 4096)
        #expect(GraniteAudioLoader.boundedFrameCount(remaining: .max, capacity: 4096) == 4096)
        #expect(GraniteAudioLoader.boundedFrameCount(remaining: 123, capacity: 4096) == 123)
        #expect(GraniteAudioLoader.boundedFrameCount(remaining: 0, capacity: 4096) == 0)
    }

    private func waitUntil(_ condition: @Sendable () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() && ContinuousClock.now < end { await Task.yield() }
        try #require(condition(), "Timed out waiting for the fake native call")
    }

    private func writeAudio(_ url: URL, rate: Double, channels: AVAudioChannelCount, frames: AVAudioFrameCount) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<Int(channels) {
            let data = try #require(buffer.floatChannelData?[channel])
            for frame in 0..<Int(frames) { data[frame] = 0.1 * sin(Float(frame) * 0.08) }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}

private struct GraniteFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: "granite-provider-\(UUID().uuidString)")
    let bytes = Data("small synthetic model fixture".utf8)
    let store: GraniteModelStore
    var source: URL { root.appending(path: "source.gguf") }
    init() throws {
        store = GraniteModelStore(directory: root.appending(path: "cache"),
                                  expectedHash: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
                                  expectedSize: Int64(bytes.count))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try bytes.write(to: source)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
    func provider(_ context: FakeGraniteContext, native: any ASRProvider = FakeNativeProvider(),
                  evict: @escaping @Sendable () async throws -> Void = {}) -> TalkieASRProvider {
        let session = GraniteSession(store: store, runtimeURL: { source }, createContext: { _, _ in
            context.created()
            return context
        }, loadAudio: { _ in GraniteAudio(samples: [Float](repeating: 0.1, count: 160), inputBytes: 320, durationMs: 10) })
        return TalkieASRProvider(coordinator: GraniteProviderCoordinator(native: native, granite: session, evictNative: evict))
    }
}

private final class FakeGraniteContext: GraniteContext, @unchecked Sendable {
    struct Snapshot {
        var created = 0, closed = 0, cancellations = 0, sampleCount = 0
        var windows: [Int] = []
        var edges: [Float] = []
        var running = false, closedWhileRunning = false, ranOnMainThread = false
    }
    private let condition = NSCondition()
    private var state = Snapshot()
    private var blocked: Bool
    private var responses: [String]
    init(blocked: Bool = false, responses: [String] = []) {
        self.blocked = blocked
        self.responses = responses
    }
    var snapshot: Snapshot { condition.lock(); defer { condition.unlock() }; return state }
    func created() { condition.lock(); state.created += 1; condition.unlock() }
    func resetCancellation() {}
    func cancel() { condition.lock(); state.cancellations += 1; blocked = false; condition.broadcast(); condition.unlock() }
    func release() { condition.lock(); blocked = false; condition.broadcast(); condition.unlock() }
    func transcribe(_ samples: [Float]) throws -> String {
        condition.lock()
        defer { condition.unlock() }
        state.running = true
        state.sampleCount = samples.count
        state.windows.append(samples.count)
        state.edges.append(contentsOf: [samples.first ?? 0, samples.last ?? 0])
        state.ranOnMainThread = Thread.isMainThread
        while blocked {
            if !condition.wait(until: Date().addingTimeInterval(3)) { break }
        }
        state.running = false
        return responses.isEmpty ? " raw native text " : responses.removeFirst()
    }
    func close() { condition.lock(); state.closed += 1; state.closedWhileRunning = state.running; condition.unlock() }
}

private struct FakeNativeProvider: ASRProvider {
    var onPreload: @Sendable () -> Void = {}
    func models() async -> [ASRModelInfo] { [] }
    func install(modelId: String, progress: @escaping @Sendable (ModelProgress) -> Void) async throws -> ASRModelInfo {
        try await preload(modelId: modelId, progress: progress)
    }
    func preload(modelId: String, progress: @escaping @Sendable (ModelProgress) -> Void) async throws -> ASRModelInfo {
        onPreload()
        return ASRModelInfo(id: modelId, name: modelId, backend: "fixture", installed: true, preloaded: true, available: true)
    }
    func transcribe(url: URL, modelId: String) async throws -> TranscriptionOutput { throw GraniteError.emptyAudio }
}
