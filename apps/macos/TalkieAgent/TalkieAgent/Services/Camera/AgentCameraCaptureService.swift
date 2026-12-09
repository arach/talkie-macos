//
//  AgentCameraCaptureService.swift
//  TalkieAgent
//
//  AVCaptureSession owner for Agent's screen-recording camera bubble and its
//  independently preserved, synchronized camera source.
//

@preconcurrency import AVFoundation
import AppKit
import TalkieKit

private let agentCameraLog = Log(.system)

struct AgentCameraFinishedSource: Sendable {
    let url: URL
    let width: Int
    let height: Int
    let startedAt: Date
    let durationMs: Int
}

private struct SendableAssetWriter: @unchecked Sendable {
    let value: AVAssetWriter
}

@MainActor
@Observable
final class AgentCameraCaptureService: NSObject {
    static let shared = AgentCameraCaptureService()

    enum State: Equatable {
        case idle
        case previewing
        case recording
    }

    private(set) var state: State = .idle
    private(set) var isAuthorized = false
    private(set) var isSessionRunning = false
    private(set) var captureSession: AVCaptureSession?
    private(set) var cameraWidth = 0
    private(set) var cameraHeight = 0

    var bubbleSize: CameraBubbleSize {
        guard let raw = TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraBubbleSize),
              let size = CameraBubbleSize(rawValue: raw) else {
            return .standard
        }
        return size
    }

    var bubbleShape: CameraBubbleShape {
        guard let raw = TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraBubbleShape),
              let shape = CameraBubbleShape(rawValue: raw) else {
            return .circle
        }
        return shape
    }

    var bubblePlacement: CameraBubblePlacement {
        guard let raw = TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraBubblePlacement),
              let placement = CameraBubblePlacement(rawValue: raw) else {
            return .bottomTrailing
        }
        return placement
    }

    @ObservationIgnored
    private var previewReadyContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored
    private var sourceContinuation: CheckedContinuation<AgentCameraFinishedSource?, Never>?
    @ObservationIgnored
    private var sourceURL: URL?
    @ObservationIgnored
    private var sourceStartedAt: Date?
    @ObservationIgnored
    private var videoOutput: AVCaptureVideoDataOutput?
    @ObservationIgnored
    private let captureQueue = DispatchQueue(label: "to.talkie.agent.cameraCapture")

    @ObservationIgnored
    private let writerLock = NSLock()
    @ObservationIgnored
    nonisolated(unsafe) private var _assetWriter: AVAssetWriter?
    @ObservationIgnored
    nonisolated(unsafe) private var _videoInput: AVAssetWriterInput?
    @ObservationIgnored
    nonisolated(unsafe) private var _isRecording = false
    @ObservationIgnored
    nonisolated(unsafe) private var _sessionStartTime: CMTime?
    @ObservationIgnored
    nonisolated(unsafe) private var _recordedWidth = 0
    @ObservationIgnored
    nonisolated(unsafe) private var _recordedHeight = 0

    private override init() {
        super.init()
        isAuthorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            isAuthorized = true
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            isAuthorized = granted
            return granted
        default:
            isAuthorized = false
            return false
        }
    }

    func startPreviewAsync() async -> Bool {
        if state != .idle, isSessionRunning {
            return true
        }
        guard startPreview() else { return false }
        if isSessionRunning {
            return true
        }
        await withCheckedContinuation { continuation in
            previewReadyContinuation = continuation
        }
        return true
    }

    @discardableResult
    func startPreview() -> Bool {
        guard state == .idle else { return true }
        guard isAuthorized else {
            agentCameraLog.warning("Camera not authorized, cannot show Agent camera bubble")
            return false
        }

        let session = AVCaptureSession()
        session.sessionPreset = usesHighQuality ? .high : .hd1280x720

        let device: AVCaptureDevice?
        if let selectedDeviceID = TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraDeviceID),
           !selectedDeviceID.isEmpty,
           let selected = AVCaptureDevice(uniqueID: selectedDeviceID) {
            device = selected
        } else {
            device = AVCaptureDevice.default(for: .video)
        }

        guard let device else {
            agentCameraLog.error("No camera available for Agent camera bubble")
            return false
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                agentCameraLog.error("Cannot add camera input to Agent preview session")
                return false
            }
            session.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            output.alwaysDiscardsLateVideoFrames = false
            output.setSampleBufferDelegate(self, queue: captureQueue)
            guard session.canAddOutput(output) else {
                agentCameraLog.error("Cannot add video output to Agent camera session")
                return false
            }
            session.addOutput(output)
            if device.position == .front,
               let connection = output.connection(with: .video),
               connection.isVideoMirroringSupported {
                connection.isVideoMirrored = true
            }

            videoOutput = output
            captureSession = session
            isSessionRunning = false
            state = .previewing

            captureQueue.async { [weak self] in
                session.startRunning()
                let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)

                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.cameraWidth = Int(dimensions.width)
                    self.cameraHeight = Int(dimensions.height)
                    self.isSessionRunning = true
                    self.previewReadyContinuation?.resume()
                    self.previewReadyContinuation = nil
                    agentCameraLog.info(
                        "Agent camera preview started",
                        detail: "device=\(device.localizedName) size=\(dimensions.width)x\(dimensions.height)"
                    )
                }
            }
            return true
        } catch {
            agentCameraLog.error("Failed to set up Agent camera bubble: \(error)")
            return false
        }
    }

    func stopPreview() {
        guard state != .idle else { return }
        guard state != .recording else {
            agentCameraLog.warning("Cannot stop Agent camera preview while its source is recording")
            return
        }

        let session = captureSession
        captureSession = nil
        videoOutput = nil
        isSessionRunning = false
        state = .idle

        captureQueue.async { session?.stopRunning() }
        agentCameraLog.info("Agent camera bubble preview stopped")
    }

    @discardableResult
    func startSourceRecording(sessionStartTime: CMTime, startedAt: Date) -> Bool {
        guard state == .previewing, isSessionRunning else {
            agentCameraLog.warning("Cannot preserve camera source before preview is ready")
            return false
        }

        let tempDirectory = FileManager.default.temporaryDirectory
            .appending(path: "TalkieAgentCameraSource", directoryHint: .isDirectory)
        let url = tempDirectory.appending(path: "camera_\(UUID().uuidString).mp4")
        do {
            try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let width = cameraWidth > 0 ? cameraWidth : (usesHighQuality ? 1920 : 1280)
            let height = cameraHeight > 0 ? cameraHeight : (usesHighQuality ? 1080 : 720)
            let codec = preferredCodec
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: usesHighQuality ? 4_000_000 : 2_000_000
            ]
            if codec == .h264 {
                compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            }
            let settings: [String: Any] = [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: compression
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else {
                agentCameraLog.error("Cannot add video input to Agent camera source writer")
                try? FileManager.default.removeItem(at: url)
                return false
            }
            writer.add(input)
            guard writer.startWriting() else {
                let writerError = writer.error?.localizedDescription ?? "unknown"
                agentCameraLog.error(
                    "Agent camera source writer could not start: \(writerError)"
                )
                try? FileManager.default.removeItem(at: url)
                return false
            }
            writer.startSession(atSourceTime: sessionStartTime)

            writerLock.lock()
            _assetWriter = writer
            _videoInput = input
            _isRecording = true
            _sessionStartTime = sessionStartTime
            _recordedWidth = width
            _recordedHeight = height
            writerLock.unlock()

            sourceURL = url
            sourceStartedAt = startedAt
            state = .recording
            agentCameraLog.info(
                "Independent Agent camera source recording started",
                detail: "file=\(url.lastPathComponent) size=\(width)x\(height)"
            )
            return true
        } catch {
            agentCameraLog.error("Failed to start Agent camera source recording: \(error)")
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }

    func stopSourceRecording() async -> AgentCameraFinishedSource? {
        guard state == .recording else { return nil }
        return await withCheckedContinuation { continuation in
            sourceContinuation = continuation
            finishSourceRecording()
        }
    }

    func discardSourceRecording() async {
        guard let result = await stopSourceRecording() else { return }
        try? FileManager.default.removeItem(at: result.url)
        agentCameraLog.info("Discarded unpaired Agent camera source")
    }

    private func finishSourceRecording() {
        writerLock.lock()
        let writer = _assetWriter
        let input = _videoInput
        let width = _recordedWidth
        let height = _recordedHeight
        _isRecording = false
        writerLock.unlock()

        guard let writer else {
            sourceContinuation?.resume(returning: nil)
            sourceContinuation = nil
            state = .previewing
            return
        }

        input?.markAsFinished()
        let url = sourceURL
        let startedAt = sourceStartedAt ?? Date()
        let durationMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1000))
        let writerBox = SendableAssetWriter(value: writer)

        writer.finishWriting { [weak self, writerBox] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let writer = writerBox.value
                let result: AgentCameraFinishedSource?
                if writer.status == .completed, let url {
                    result = AgentCameraFinishedSource(
                        url: url,
                        width: width,
                        height: height,
                        startedAt: startedAt,
                        durationMs: durationMs
                    )
                    agentCameraLog.info(
                        "Independent Agent camera source saved",
                        detail: "file=\(url.lastPathComponent) durationMs=\(durationMs)"
                    )
                } else {
                    result = nil
                    if let url {
                        try? FileManager.default.removeItem(at: url)
                    }
                    let writerError = writer.error?.localizedDescription ?? "unknown"
                    agentCameraLog.error(
                        "Agent camera source write failed: \(writerError)"
                    )
                }

                self.resetWriterState()
                self.sourceURL = nil
                self.sourceStartedAt = nil
                self.state = .previewing
                self.sourceContinuation?.resume(returning: result)
                self.sourceContinuation = nil
            }
        }
    }

    func teardown() {
        previewReadyContinuation?.resume()
        previewReadyContinuation = nil
        sourceContinuation?.resume(returning: nil)
        sourceContinuation = nil

        writerLock.lock()
        let writer = _assetWriter
        let input = _videoInput
        _isRecording = false
        _assetWriter = nil
        _videoInput = nil
        _sessionStartTime = nil
        writerLock.unlock()
        input?.markAsFinished()
        writer?.cancelWriting()

        if let sourceURL {
            try? FileManager.default.removeItem(at: sourceURL)
        }
        sourceURL = nil
        sourceStartedAt = nil

        let session = captureSession
        captureSession = nil
        videoOutput = nil
        captureQueue.async { session?.stopRunning() }
        isSessionRunning = false
        state = .idle
        agentCameraLog.info("Agent camera capture service torn down")
    }

    private var usesHighQuality: Bool {
        TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraCaptureQuality) == "high"
    }

    private var preferredCodec: AVVideoCodecType {
        TalkieSharedSettings.string(forKey: AgentSettingsKey.cameraCaptureCodec) == "hevc" ? .hevc : .h264
    }

    private func resetWriterState() {
        writerLock.lock()
        _assetWriter = nil
        _videoInput = nil
        _isRecording = false
        _sessionStartTime = nil
        _recordedWidth = 0
        _recordedHeight = 0
        writerLock.unlock()
    }
}

extension AgentCameraCaptureService: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        writerLock.lock()
        guard let writer = _assetWriter,
              let input = _videoInput,
              let sessionStartTime = _sessionStartTime,
              _isRecording,
              writer.status == .writing,
              CMTimeCompare(timestamp, sessionStartTime) >= 0 else {
            writerLock.unlock()
            return
        }
        if input.isReadyForMoreMediaData {
            input.append(sampleBuffer)
        }
        writerLock.unlock()
    }
}
