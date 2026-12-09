@preconcurrency import AVFoundation
import Foundation

struct GraniteAudio: Sendable {
    let samples: [Float]
    let inputBytes: Int
    let durationMs: Int
}

enum GraniteAudioLoader {
    static let sampleRate: Double = 16_000

    static func boundedFrameCount(remaining: AVAudioFramePosition, capacity: AVAudioFrameCount) -> AVAudioFrameCount {
        AVAudioFrameCount(min(max(0, remaining), AVAudioFramePosition(capacity)))
    }

    /// One continuous converter per recording. Only frameLength samples are
    /// submitted: no decoder alignment padding is counted as valid audio.
    static func load(_ url: URL) throws -> GraniteAudio {
        var samples: [Float] = []
        let metadata = try stream(url) { samples.append(contentsOf: $0) }
        return GraniteAudio(samples: samples, inputBytes: metadata.inputBytes, durationMs: metadata.durationMs)
    }

    /// Bounds PCM residency to one native window plus one conversion buffer.
    /// Conversion remains continuous across boundaries (including converter drain).
    static func stream(_ url: URL, consume: ([Float]) throws -> Void) throws -> GraniteAudio {
        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let duration = Double(file.length) / format.sampleRate
        guard duration.isFinite, duration > 0 else { throw GraniteError.emptyAudio }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
            throw GraniteError.audioConversion
        }
        var chunker = GraniteAudioChunker()
        var sampleCount = 0
        func append(_ values: UnsafeBufferPointer<Float>) throws {
            guard values.allSatisfy(\.isFinite) else { throw GraniteError.audioConversion }
            sampleCount += values.count
            try chunker.append(Array(values), consume: consume)
        }
        if format == target {
            while file.framePosition < file.length {
                try Task.checkCancellation()
                try file.read(into: input, frameCount: boundedFrameCount(remaining: file.length - file.framePosition, capacity: input.frameCapacity))
                guard input.frameLength > 0, let channel = input.floatChannelData?[0] else { throw GraniteError.audioConversion }
                try append(UnsafeBufferPointer(start: channel, count: Int(input.frameLength)))
            }
        } else {
            guard let converter = AVAudioConverter(from: format, to: target),
                  let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4096) else { throw GraniteError.audioConversion }
            var readError: Error?
            var finished = false
            while !finished {
                try Task.checkCancellation()
                var error: NSError?
                let status = converter.convert(to: output, error: &error) { requested, inputStatus in
                    guard file.framePosition < file.length else {
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    do {
                        try Task.checkCancellation()
                        let count = min(requested, boundedFrameCount(remaining: file.length - file.framePosition, capacity: input.frameCapacity))
                        try file.read(into: input, frameCount: count)
                        guard input.frameLength > 0 else { throw GraniteError.audioConversion }
                        inputStatus.pointee = .haveData
                        return input
                    } catch {
                        readError = error
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                }
                if let readError { throw readError }
                if status == .error { throw error ?? GraniteError.audioConversion as NSError }
                guard let channel = output.floatChannelData?[0] else { throw GraniteError.audioConversion }
                try append(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
                finished = status == .endOfStream
                if status == .inputRanDry && output.frameLength == 0 { throw GraniteError.audioConversion }
            }
        }
        guard sampleCount > 0 else { throw GraniteError.emptyAudio }
        try chunker.finish(consume: consume)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return GraniteAudio(samples: [], inputBytes: (attributes[.size] as? NSNumber)?.intValue ?? 0,
                            durationMs: Int((duration * 1000).rounded()))
    }
}

/// Non-overlapping, exhaustive partitions: no textual overlap heuristics can
/// erase intentional repeated words. Prefer the middle of a quiet 200 ms span
/// in the last five seconds; continuous speech falls back to the hard window.
struct GraniteAudioChunker {
    static let window = 480_000
    private var pending: [Float] = []

    mutating func append(_ samples: [Float], consume: ([Float]) throws -> Void) throws {
        pending.append(contentsOf: samples)
        while pending.count > Self.window {
            try Task.checkCancellation()
            let end = min(boundary(), pending.count - 160)
            try consume(Array(pending[..<end]))
            pending.removeFirst(end)
        }
    }

    mutating func finish(consume: ([Float]) throws -> Void) throws {
        try Task.checkCancellation()
        if !pending.isEmpty { try consume(pending); pending.removeAll() }
    }

    private func boundary() -> Int {
        let span = 3_200
        let searchStart = Self.window - 80_000
        // Relative gating avoids treating uniformly quiet speech as silence.
        var strongest: Float = 0
        for start in stride(from: searchStart, through: Self.window - span, by: 800) {
            strongest = max(strongest, power(start: start, count: span))
        }
        let silenceThreshold = min(Float(0.0001), strongest * 0.01)
        // Search backward so silence near the limit wins. Never remove silence:
        // it belongs to exactly one of the two adjacent windows.
        for start in stride(from: Self.window - span, through: Self.window - 80_000, by: -800) {
            let energy = power(start: start, count: span)
            if energy <= silenceThreshold { return start + span / 2 }
        }
        // Fast speech may have only brief inter-word valleys. Prefer one of
        // those to an arbitrary frame, but don't mistake a flat signal for one.
        var quietest = Float.greatestFiniteMagnitude
        var valley = Self.window
        for start in stride(from: Self.window - 640, through: searchStart, by: -320) {
            let energy = power(start: start, count: 640)
            if energy < quietest { quietest = energy; valley = start + 320 }
        }
        return quietest < strongest * 0.05 ? valley : Self.window
    }

    private func power(start: Int, count: Int) -> Float {
        pending[start..<(start + count)].reduce(Float(0)) { $0 + $1 * $1 } / Float(count)
    }
}
