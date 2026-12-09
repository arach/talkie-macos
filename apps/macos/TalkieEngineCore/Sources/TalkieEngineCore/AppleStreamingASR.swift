@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech
import TalkieKit
import VoxCore
import VoxEngine

/// Live preview on Apple's on-device SpeechAnalyzer. The system owns the model,
/// so the preview downloads nothing and never evicts Parakeet from the ANE.
@available(macOS 26.0, *)
actor AppleStreamingASR: EmbeddedStreamingASR {
    static let modelId = "apple:speech-transcriber"

    private final class Session {
        let analyzer: SpeechAnalyzer
        let input: AsyncStream<AnalyzerInput>.Continuation
        let converter: AVAudioConverter?
        let format: AVAudioFormat
        var results: Task<Void, Error>?
        var finals: [String] = []
        var volatile = ""
        var reportedFinals = 0
        var reportedText = ""
        var samples = 0
        init(analyzer: SpeechAnalyzer, input: AsyncStream<AnalyzerInput>.Continuation, converter: AVAudioConverter?, format: AVAudioFormat) {
            self.analyzer = analyzer
            self.input = input
            self.converter = converter
            self.format = format
        }
        var finalText: String { finals.joined(separator: " ") }
        var liveText: String { volatile.isEmpty ? finalText : [finalText, volatile].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    private static let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var sessions: [UUID: Session] = [:]

    func prepare(modelId: String) async throws -> CoreMLPlacement? {
        let transcriber = try await Self.transcriber()
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed: break
        case .unsupported: throw EngineError.operationFailed("Apple speech does not support this language")
        default:
            try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
        }
        return nil
    }

    func open(clientId: String, modelId: String) async throws -> UUID {
        let transcriber = try await Self.transcriber()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw EngineError.operationFailed("Apple speech has no compatible audio format")
        }
        try await analyzer.prepareToAnalyze(in: format)
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        let converter = format == Self.pcm ? nil : AVAudioConverter(from: Self.pcm, to: format)
        let id = UUID()
        let session = Session(analyzer: analyzer, input: input, converter: converter, format: format)
        sessions[id] = session
        session.results = Task { [weak self] in
            for try await result in transcriber.results {
                await self?.record(id, text: String(result.text.characters), isFinal: result.isFinal)
            }
        }
        try await analyzer.start(inputSequence: stream)
        return id
    }

    func append(sessionId: UUID, clientId: String, samples: [Float]) async throws -> [StreamingASRUpdate] {
        let session = try session(sessionId)
        session.input.yield(AnalyzerInput(buffer: try Self.buffer(samples, for: session)))
        session.samples += samples.count
        var updates: [StreamingASRUpdate] = []
        if session.finals.count > session.reportedFinals {
            session.reportedFinals = session.finals.count
            updates.append(Self.update(session.finalText, endOfUtterance: true, samples: session.samples))
        }
        let live = session.liveText
        if live != session.reportedText, live != session.finalText {
            updates.append(Self.update(live, endOfUtterance: false, samples: session.samples))
        }
        session.reportedText = live
        return updates
    }

    func finish(sessionId: UUID, clientId: String) async throws -> StreamingASRUpdate {
        let session = try session(sessionId)
        defer { sessions[sessionId] = nil }
        session.input.finish()
        try await session.analyzer.finalizeAndFinishThroughEndOfInput()
        try await session.results?.value
        return Self.update(session.finalText, endOfUtterance: true, samples: session.samples)
    }

    func cancel(sessionId: UUID, clientId: String) async throws {
        guard let session = sessions.removeValue(forKey: sessionId) else { return }
        session.input.finish()
        session.results?.cancel()
        await session.analyzer.cancelAndFinishNow()
    }

    private func record(_ id: UUID, text: String, isFinal: Bool) {
        guard let session = sessions[id] else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            if !text.isEmpty { session.finals.append(text) }
            session.volatile = ""
        } else {
            session.volatile = text
        }
    }

    private func session(_ id: UUID) throws -> Session {
        guard let session = sessions[id] else { throw EngineError.operationFailed("Unknown streaming session") }
        return session
    }

    private static func transcriber() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else {
            throw EngineError.operationFailed("Apple speech is unavailable for this language")
        }
        return SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    private static func update(_ text: String, endOfUtterance: Bool, samples: Int) -> StreamingASRUpdate {
        StreamingASRUpdate(text: text, words: [], endOfUtterance: endOfUtterance, endpointSource: endOfUtterance ? "model" : nil,
                           processedAudioMs: samples / 16, chunkLatencyMs: 0)
    }

    /// 16 kHz mono float32 in, the analyzer's preferred format out.
    private static func buffer(_ samples: [Float], for session: Session) throws -> AVAudioPCMBuffer {
        guard let source = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw EngineError.operationFailed("Invalid PCM packet")
        }
        source.frameLength = source.frameCapacity
        samples.withUnsafeBufferPointer { source.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        guard let converter = session.converter else { return source }
        let capacity = AVAudioFrameCount((Double(samples.count) * session.format.sampleRate / pcm.sampleRate).rounded(.up)) + 1_024
        guard let output = AVAudioPCMBuffer(pcmFormat: session.format, frameCapacity: capacity) else {
            throw EngineError.operationFailed("Invalid PCM packet")
        }
        var supplied = false
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return source
        }
        if let failure { throw failure }
        return output
    }
}

/// Sends Apple model IDs to SpeechAnalyzer and everything else to Vox.
actor StreamingASRRouter: EmbeddedStreamingASR {
    private let native: any EmbeddedStreamingASR
    private let apple: (any EmbeddedStreamingASR)?
    private var owners: [UUID: any EmbeddedStreamingASR] = [:]

    init(native: any EmbeddedStreamingASR = NativeStreamingASR.shared, apple: (any EmbeddedStreamingASR)? = nil) {
        self.native = native
        if let apple { self.apple = apple } else if #available(macOS 26.0, *) { self.apple = AppleStreamingASR() } else { self.apple = nil }
    }

    func prepare(modelId: String) async throws -> CoreMLPlacement? { try await backend(modelId).prepare(modelId: modelId) }
    func open(clientId: String, modelId: String) async throws -> UUID {
        let backend = try backend(modelId)
        let id = try await backend.open(clientId: clientId, modelId: modelId)
        owners[id] = backend
        return id
    }
    func append(sessionId: UUID, clientId: String, samples: [Float]) async throws -> [StreamingASRUpdate] {
        try await owner(sessionId).append(sessionId: sessionId, clientId: clientId, samples: samples)
    }
    func finish(sessionId: UUID, clientId: String) async throws -> StreamingASRUpdate {
        defer { owners[sessionId] = nil }
        return try await owner(sessionId).finish(sessionId: sessionId, clientId: clientId)
    }
    func cancel(sessionId: UUID, clientId: String) async throws {
        guard let owner = owners.removeValue(forKey: sessionId) else { return }
        try await owner.cancel(sessionId: sessionId, clientId: clientId)
    }

    private func backend(_ modelId: String) throws -> any EmbeddedStreamingASR {
        guard modelId.hasPrefix("apple:") else { return native }
        guard let apple else { throw EngineError.operationFailed("Apple speech requires macOS 26") }
        return apple
    }
    private func owner(_ id: UUID) throws -> any EmbeddedStreamingASR {
        guard let owner = owners[id] else { throw EngineError.operationFailed("Unknown streaming session") }
        return owner
    }
}
