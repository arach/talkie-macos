#if os(macOS)
import AVFoundation
import CoreMedia
import Foundation

/// One explicitly selected microphone supplies both the recording and its preview.
/// AVCaptureDeviceInput binds the device by UID, without changing the Mac's default
/// input or depending on AVAudioEngine's synthetic default-device aggregate.
public final class MicrophoneFileCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    public struct Snapshot: Sendable {
        public let frames: Int64
        public let duration: TimeInterval
        public let power: Float
        public let receiving: Bool
        public let failure: String?
        public let silentDuration: TimeInterval
    }

    private let session = AVCaptureSession()
    // AVFoundation requires a serial sample-buffer delegate queue. File writes and
    // preview conversion stay ordered here; stop drains it before closing the file.
    private let samples = DispatchQueue(label: "to.talkie.microphone.samples", qos: .userInitiated)
    private let lifecycle = NSLock()
    private let lock = NSLock()
    private let url: URL
    private var file: AVAudioFile?
    private var accepting = false
    private var frames: Int64 = 0
    private var rate: Double = 16_000
    private var power: Float = -160
    private var silentFrames: Int64 = 0
    private var lastBufferAt: TimeInterval = 0
    private var failure: String?
    private var preview: (@Sendable (AVAudioPCMBuffer) -> Void)?
    public let deviceName: String

    public init(url: URL, deviceUID: String, preview: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil) throws {
        guard let device = AVCaptureDevice(uniqueID: deviceUID), device.hasMediaType(.audio) else {
            throw CaptureError.unavailable
        }
        self.url = url
        self.deviceName = device.localizedName
        self.preview = preview
        super.init()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false
        ]
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input), session.canAddOutput(output) else { throw CaptureError.unavailable }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: samples)
    }

    @discardableResult public func record() -> Bool {
        lifecycle.lock(); defer { lifecycle.unlock() }
        lock.withLock {
            accepting = true
            lastBufferAt = ProcessInfo.processInfo.systemUptime
        }
        session.startRunning()
        let running = session.isRunning
        if !running { lock.withLock { accepting = false; failure = "Microphone could not start." } }
        Log(.audio).info("Microphone capture started", detail: "device=\(deviceName) running=\(running) appMuted=\(AVAudioApplication.shared.isInputMuted)")
        return running
    }

    public func stop() {
        lifecycle.lock(); defer { lifecycle.unlock() }
        session.stopRunning()
        samples.sync {
            lock.withLock {
                accepting = false
                preview = nil
                file = nil
            }
        }
        let value = snapshot
        Log(.audio).info("Microphone capture finalized", detail: "device=\(deviceName) frames=\(value.frames) seconds=\(value.duration) failure=\(value.failure ?? "none")")
    }

    public func setPreview(_ sink: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        lock.withLock { preview = sink }
    }

    public var snapshot: Snapshot {
        lock.withLock {
            Snapshot(frames: frames, duration: Double(frames) / rate, power: power,
                     receiving: accepting && failure == nil && ProcessInfo.processInfo.systemUptime - lastBufferAt < 2,
                     failure: failure, silentDuration: Double(silentFrames) / rate)
        }
    }

    public var currentTime: TimeInterval { snapshot.duration }
    public var isRecording: Bool { session.isRunning && snapshot.receiving }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        do {
            try consume(Self.copyPCM(from: sampleBuffer))
        } catch {
            lock.withLock { failure = error.localizedDescription }
            Log(.audio).error("Microphone sample write failed", detail: error.localizedDescription)
        }
    }

    /// Copies before the capture delegate returns, so neither consumer can read
    /// a recycled CMSampleBuffer. Kept independent of hardware for regression tests.
    static func copyPCM(from sampleBuffer: CMSampleBuffer) throws -> AVAudioPCMBuffer {
        guard let description = sampleBuffer.formatDescription,
              CMFormatDescriptionGetMediaType(description) == kCMMediaType_Audio else { throw CaptureError.invalidAudio }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let count = sampleBuffer.numSamples
        guard count > 0, count <= Int(Int32.max),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { throw CaptureError.invalidAudio }
        buffer.frameLength = AVAudioFrameCount(count)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList) == noErr else { throw CaptureError.invalidAudio }
        return buffer
    }

    private func consume(_ buffer: AVAudioPCMBuffer) throws {
        lock.lock(); defer { lock.unlock() }
        guard accepting, failure == nil else { return }
        if file == nil {
            rate = buffer.format.sampleRate
            file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                AVNumberOfChannelsKey: buffer.format.channelCount,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ], commonFormat: buffer.format.commonFormat, interleaved: buffer.format.isInterleaved)
            Log(.audio).info("Microphone first samples", detail: "device=\(deviceName) rate=\(rate) channels=\(buffer.format.channelCount)")
        }
        try file?.write(from: buffer)
        frames += Int64(buffer.frameLength)
        lastBufferAt = ProcessInfo.processInfo.systemUptime
        if let data = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            var sum: Float = 0
            for index in 0..<Int(buffer.frameLength) { sum += data[index] * data[index] }
            power = 20 * log10(max(sqrt(sum / Float(buffer.frameLength)), 1e-8))
            silentFrames = sum == 0 ? silentFrames + Int64(buffer.frameLength) : 0
        }
        preview?(buffer)
    }

    private enum CaptureError: LocalizedError {
        case unavailable, invalidAudio
        var errorDescription: String? {
            switch self {
            case .unavailable: "The selected microphone is unavailable. Choose a microphone in Audio Settings."
            case .invalidAudio: "The microphone delivered an invalid audio buffer."
            }
        }
    }
}
#endif
