import Foundation
import Testing
@testable import TalkieKit

struct PCMVoiceActivityDetectorTests {
    @Test func detectsEnergyBeforeAnyTranscriptAndEndsOnAudioClock() throws {
        var detector = PCMVoiceActivityDetector()
        #expect(try detector.consume(pcm(value: 0, count: 16_000)).isEmpty)
        let onset = try detector.consume(pcm(value: 0.02, count: 160))
        #expect(onset.map(\.type) == ["speechStart"])
        // 790 ms silence is not enough, regardless of inference/transport time.
        #expect(try detector.consume(pcm(value: 0, count: 12_640)).isEmpty)
        let end = try detector.consume(pcm(value: 0, count: 160))
        #expect(end.map(\.type) == ["speechEnd"])
        #expect(end.first?.silenceDuration == 0.8)
        #expect(try detector.consume(pcm(value: 0, count: 16_000)).isEmpty)
        #expect(try detector.consume(pcm(value: 0.02, count: 160)).map(\.type) == ["speechStart"])
    }

    @Test func packetBoundariesDoNotChangeActivity() throws {
        let audio = pcm(value: 0.02, count: 8_000) + pcm(value: 0, count: 12_800)
        for packetSamples in [1, 5, 159, 160, 1280, 16_000, 20_800] {
            var detector = PCMVoiceActivityDetector()
            var events: [StreamingASREvent] = []
            for offset in stride(from: 0, to: audio.count, by: packetSamples * 4) {
                events += try detector.consume(audio.subdata(in: offset..<min(offset + packetSamples * 4, audio.count)))
            }
            #expect(events.map(\.type) == ["speechStart", "speechEnd"])
            #expect(events.last?.silenceDuration == 0.8)
        }
    }

    @Test func rejectedInputDoesNotMutatePendingWindow() throws {
        var detector = PCMVoiceActivityDetector()
        #expect(try detector.consume(pcm(value: 0.02, count: 159)).isEmpty)
        for invalid in [Data(), Data([1, 2]), pcm(value: .nan, count: 160), pcm(value: .infinity, count: 1), Data(repeating: 0, count: 256_004)] {
            #expect(throws: (any Error).self) { try detector.consume(invalid) }
        }
        #expect(try detector.consume(pcm(value: 0.02, count: 1)).map(\.type) == ["speechStart"])
    }

    @Test func quietAudioDoesNotBecomeSpeechBecauseDecoderEmitsText() throws {
        var detector = PCMVoiceActivityDetector()
        var reducer = VoxStreamingEventReducer()
        #expect(try detector.consume(pcm(value: 0.001, count: 16_000)).isEmpty)
        let decoded = try reducer.consume(text: "synthetic delayed result", endOfUtterance: true)
        #expect(decoded.map(\.type) == ["transcript"])
        #expect(try detector.consume(pcm(value: 0, count: 16_000)).isEmpty)
    }

    private func pcm(value: Float, count: Int) -> Data {
        var result = Data(capacity: count * 4)
        for _ in 0..<count {
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { result.append(contentsOf: $0) }
        }
        return result
    }
}
