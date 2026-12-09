import AVFoundation
import Foundation

struct ProbeAudio {
    let samples: Data
    let sampleCount: Int
    var duration: Double { Double(sampleCount) / 16000 }

    init(path: String) throws {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1,
              file.length > 0, file.length <= 16000 * 90,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw ProbeError.message("Use a synthetic 16 kHz mono WAV under 90 seconds.")
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { throw ProbeError.message("WAV must decode as Float32 PCM.") }
        sampleCount = Int(buffer.frameLength)
        samples = Data(bytes: channel, count: sampleCount * MemoryLayout<Float>.size)
    }

    func packet(offset: Int) -> Data {
        samples.subdata(in: (offset * 4)..<(min(offset + 1280, sampleCount) * 4))
    }

    /// Deliver each packet when a real microphone would have captured its last
    /// sample. Sleeping after acknowledgements incorrectly accumulates inference
    /// latency and sends the first packet 80 ms before it could exist.
    func pace(offset: Int, startedAt: ContinuousClock.Instant) async throws {
        let end = min(offset + 1280, sampleCount)
        let target = startedAt.advanced(by: .seconds(Double(end) / 16000))
        if ContinuousClock.now < target {
            try await Task.sleep(until: target, clock: .continuous)
        }
    }
}
