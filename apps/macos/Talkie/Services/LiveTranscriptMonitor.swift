import AVFoundation
import Foundation
import Observation
import TalkieKit

private let logger = Log(.transcription)

/// Presentation state for a preview fed by the recording owner's microphone.
/// Granite's final pass can use Apple speech for provisional words; preview
/// failures must never stop or change the microphone recording.
@MainActor @Observable
final class LiveTranscriptMonitor {
    static let shared = LiveTranscriptMonitor()
    private(set) var transcript = ""
    private(set) var lastError: String?
    @ObservationIgnored private var feed: StreamingPreviewFeed?
    @ObservationIgnored private var generation: UInt64 = 0
    private init() {}

    #if DEBUG
    func stage(_ text: String) { transcript = text }
    #endif

    /// Starts decoding without opening another microphone. The owner supplies
    /// exactly the buffers it writes to disk to the returned sink.
    func start() throws -> @Sendable (AVAudioPCMBuffer) -> Void {
        guard feed == nil else { throw DictationInputError.captureBusy("Another speech preview is active") }
        generation &+= 1
        let token = generation
        transcript = ""
        lastError = nil
        let value = StreamingPreviewFeed()
        value.onText = { [weak self] text in
            guard let self, self.generation == token else { return }
            self.transcript = text
        }
        value.onError = { [weak self] error in
            guard let self, self.generation == token else { return }
            self.lastError = error
        }
        feed = value
        logger.info("Live preview attached to recording")
        return value.sink
    }

    func stop(clearingTranscript: Bool = false) async {
        if clearingTranscript { cancel(); return }
        guard let current = feed else { return }
        // Keep ownership until draining completes, preventing overlapping starts.
        let token = generation
        await current.finish(within: 2)
        if generation == token { feed = nil }
    }

    func cancel() {
        generation &+= 1
        let current = feed
        feed = nil
        current?.cancel()
        transcript = ""
    }

    /// Confined to the recording's serial sample callback. No model, actor hop or unbounded
    /// Task is created per audio buffer.
    fileprivate nonisolated final class LivePreviewPCMResampler: @unchecked Sendable {
        private let converter: AVAudioConverter
        private let target: AVAudioFormat
        init(format: AVAudioFormat) throws {
            guard format.sampleRate > 0, format.channelCount > 0,
                  let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
                  let converter = AVAudioConverter(from: format, to: target) else { throw CocoaError(.fileReadCorruptFile) }
            self.target = target
            self.converter = converter
        }
        func convert(_ buffer: AVAudioPCMBuffer) throws -> Data {
            let frames = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate)) + 32
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: frames) else { throw CocoaError(.fileReadCorruptFile) }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true
                state.pointee = .haveData
                return buffer
            }
            if let error { throw error }
            guard status != .error, let samples = output.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
            return Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Float>.size)
        }
    }
}

/// Live words for a capture another service owns. The owner's mic tap hands
/// each buffer to `sink`; this streams them through the agent's Vox session
/// and reports the running text. It opens no tap, writes no file and saves
/// nothing, so one capture feeds both the preview and the final clip.
@MainActor
final class StreamingPreviewFeed {
    /// Called on the main actor with the words heard so far.
    var onText: (String) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    let sink: @Sendable (AVAudioPCMBuffer) -> Void
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var feeder: Task<Void, Never>?
    private var session: String?
    private var cancelled = false
    private var done = false
    private static var handoff: Task<Void, Never>?

    init() {
        // Room for the session to open while the model loads (~25 s of tap buffers).
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(512))
        self.continuation = continuation
        let tap = TapConverter(continuation: continuation)
        sink = { buffer in tap.convert(buffer) }
        // A cancelled/opening session must release the agent before a new
        // preview opens it. Cancellation does not make an in-flight XPC call vanish.
        let previous = Self.handoff
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if self.cancelled { self.done = true; return }
            await self.run(stream)
        }
        feeder = task
        Self.handoff = task
    }

    private func run(_ stream: AsyncThrowingStream<Data, Error>) async {
        defer { done = true }
        let client = EngineClient.shared
        do {
            var session = try await client.startStreamingASR()
            guard !cancelled else { _ = try? await client.stopStreamingASR(sessionId: session); return }
            self.session = session
            var completedText = ""
            var utterances: [String] = []
            var partial = ""
            var pending = Data()
            var samples = 0
            for try await data in stream {
                guard !cancelled else { break }
                pending.append(data)
                guard pending.count >= 16_000 else { continue } // a quarter second per XPC call
                let events = try await client.feedStreamingASR(sessionId: session, audio: pending)
                samples += pending.count / 4
                pending = Data()
                guard !cancelled else { break }
                for event in events where event.type == "transcript" {
                    guard let text = event.text else { continue }
                    if event.isFinal == true { utterances.append(text); partial = "" } else { partial = text }
                }
                onText(InverseTextNormalizer.normalize(([completedText] + utterances + [partial]).filter { !$0.isEmpty }.joined(separator: " ")))
                // Roll over before the engine's 120-second session limit.
                if samples >= 100 * 16_000 {
                    let final = try await client.stopStreamingASR(sessionId: session)
                    self.session = nil
                    guard !cancelled else { return }
                    completedText = [completedText, final].filter { !$0.isEmpty }.joined(separator: " ")
                    utterances = []; partial = ""; samples = 0
                    session = try await client.startStreamingASR()
                    guard !cancelled else { _ = try? await client.stopStreamingASR(sessionId: session); return }
                    self.session = session
                }
            }
            if cancelled {
                self.session = nil
                _ = try? await client.stopStreamingASR(sessionId: session)
                return
            }
            if !pending.isEmpty { _ = try? await client.feedStreamingASR(sessionId: session, audio: pending) }
            self.session = nil
            let final = try await client.stopStreamingASR(sessionId: session)
            if !cancelled, !final.isEmpty { onText(InverseTextNormalizer.normalize([completedText, final].filter { !$0.isEmpty }.joined(separator: " "))) }
        } catch {
            if let session { self.session = nil; _ = try? await client.stopStreamingASR(sessionId: session) }
            if !cancelled {
                onError(error.localizedDescription)
                logger.warning("Speech preview ended", detail: error.localizedDescription)
            }
        }
    }

    /// Ends the audio, flushes the decoder tail and closes the session so the
    /// batch pass can take the model. Gives up after `seconds`.
    func finish(within seconds: Double) async {
        continuation.finish()
        let deadline = Date().addingTimeInterval(seconds)
        while !done, !Task.isCancelled, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        if !done { cancel() }
        await feeder?.value
    }

    /// Drops the preview; its words are discarded.
    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        feeder?.cancel()
        continuation.finish()
    }

    #if DEBUG
    /// Diagnostic processes must release their XPC session before exiting.
    static func waitForCleanup() async { await handoff?.value }
    #endif

    /// Lives on the audio thread: resamples to 16 kHz mono and queues the PCM.
    private nonisolated final class TapConverter: @unchecked Sendable {
        private let continuation: AsyncThrowingStream<Data, Error>.Continuation
        private var resampler: LiveTranscriptMonitor.LivePreviewPCMResampler?
        private var failed = false
        init(continuation: AsyncThrowingStream<Data, Error>.Continuation) { self.continuation = continuation }
        func convert(_ buffer: AVAudioPCMBuffer) {
            guard !failed else { return }
            do {
                if resampler == nil { resampler = try LiveTranscriptMonitor.LivePreviewPCMResampler(format: buffer.format) }
                guard let data = try resampler?.convert(buffer), !data.isEmpty else { return }
                if case .dropped = continuation.yield(data) {
                    failed = true
                    continuation.finish(throwing: CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "speech preview could not keep up with audio"]))
                }
            } catch {
                failed = true
                continuation.finish(throwing: error)
            }
        }
    }
}
