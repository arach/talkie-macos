#if os(macOS)
import AVFoundation
import CoreMedia
import Testing
@testable import TalkieKit

struct MicrophoneFileCaptureTests {
    @Test(arguments: [16_000.0, 44_100.0, 48_000.0])
    func captureCopyRetainsEverySampleAndTheTail(rate: Double) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: true))
        let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048))
        source.frameLength = 2048
        let values = try #require(source.floatChannelData?[0])
        for index in 0..<2048 { values[index] = Float(index % 101) / 101 - 0.5 }
        values[2047] = 0.875
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(rate)), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        #expect(CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
            sampleCount: 2048, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr)
        let captured = try #require(sample)
        #expect(CMSampleBufferSetDataBufferFromAudioBufferList(captured, blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: source.audioBufferList) == noErr)
        let copy = try MicrophoneFileCapture.copyPCM(from: captured)
        #expect(copy.frameLength == source.frameLength)
        #expect(copy.format.sampleRate == rate)
        let copied = try #require(copy.floatChannelData?[0])
        #expect(Array(UnsafeBufferPointer(start: copied, count: 2048)) == Array(UnsafeBufferPointer(start: values, count: 2048)))
        // A recycled source must not erase the recording/preview's copy.
        values[2047] = 0
        #expect(copied[2047] == 0.875)
    }
}
#endif
