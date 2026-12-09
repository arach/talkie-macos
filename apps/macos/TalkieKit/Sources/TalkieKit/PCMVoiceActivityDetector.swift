import Foundation

/// Capture-level energy heuristic, not a speech model or Vox endpoint detector.
/// Preserves Talkie's RMS > 0.01 / 800 ms silence contract on the audio clock.
/// Fixed 10 ms windows make results independent of transport packet boundaries.
public struct PCMVoiceActivityDetector: Sendable {
    private let windowSize = 160
    private let silenceLimit = 12_800
    private var windowSamples = 0
    private var windowSquareSum = 0.0
    private var silentSamples = 0
    private var speaking = false

    public init() {}

    /// Finite mono 16 kHz float32le, bounded to the facade's four-second input.
    /// Validation precedes mutation so rejected data cannot change activity.
    public mutating func consume(_ pcm: Data) throws -> [StreamingASREvent] {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 4), pcm.count <= 256_000 else {
            throw VoxDaemonConnection.ConnectionError.protocolViolation
        }
        return try pcm.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: bytes.count, by: 4) {
                let bits = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                guard Float(bitPattern: bits).isFinite else { throw VoxDaemonConnection.ConnectionError.protocolViolation }
            }
            var events: [StreamingASREvent] = []
            for offset in stride(from: 0, to: bytes.count, by: 4) {
                let bits = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                let sample = Double(Float(bitPattern: bits))
                windowSquareSum += sample * sample
                windowSamples += 1
                guard windowSamples == windowSize else { continue }
                let hasEnergy = windowSquareSum / Double(windowSize) > 0.01 * 0.01
                windowSamples = 0
                windowSquareSum = 0
                if hasEnergy {
                    silentSamples = 0
                    if !speaking {
                        speaking = true
                        events.append(StreamingASREvent(type: "speechStart"))
                    }
                } else if speaking {
                    silentSamples += windowSize
                    if silentSamples >= silenceLimit {
                        speaking = false
                        events.append(StreamingASREvent(type: "speechEnd", silenceDuration: Double(silentSamples) / 16000))
                        silentSamples = 0
                    }
                }
            }
            return events
        }
    }
}
