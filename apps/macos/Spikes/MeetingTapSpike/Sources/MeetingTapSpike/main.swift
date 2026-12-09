// TLK-039 M1 spike: system-audio capture via Core Audio process taps.
//
//   meeting-tap-spike list
//       Enumerate audio process objects (pid, bundle id, running input/output).
//   meeting-tap-spike record --seconds N [--pid P ...] [--bundle-id ID ...] [--global] [--out DIR]
//       Tap the given processes (or all system audio with --global), record the
//       tap and the default mic to WAVs, print host-time anchors and stats.
//
// Throwaway spike: measurements feed the TLK-039 spec; not production code.

import AppKit
import AVFoundation
import CoreAudio
import Foundation

// MARK: - Property access helpers

func propertyAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
}

func readProperty<T>(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector, default value: T) throws -> T {
    var address = propertyAddress(selector)
    var size = UInt32(MemoryLayout<T>.size)
    var result = value
    let err = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &result)
    guard err == noErr else { throw SpikeError("read \(selector) on \(objectID) failed: \(err)") }
    return result
}

func readArrayProperty<T>(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> [T] {
    var address = propertyAddress(selector)
    var size: UInt32 = 0
    var err = AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &size)
    guard err == noErr else { throw SpikeError("size of \(selector) failed: \(err)") }
    let count = Int(size) / MemoryLayout<T>.size
    var result = [T](unsafeUninitializedCapacity: count) { _, initialized in initialized = count }
    err = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &result)
    guard err == noErr else { throw SpikeError("read \(selector) failed: \(err)") }
    return result
}

struct SpikeError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

// MARK: - Process objects

struct AudioProcess {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let runningInput: Bool
    let runningOutput: Bool

    var appName: String {
        NSRunningApplication(processIdentifier: pid)?.localizedName ?? "?"
    }
}

func allAudioProcesses() throws -> [AudioProcess] {
    let objectIDs: [AudioObjectID] = try readArrayProperty(
        AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
    return objectIDs.compactMap { objectID in
        guard let pid = try? readProperty(objectID, kAudioProcessPropertyPID, default: pid_t(0)) else { return nil }
        var bundleID = ""
        var address = propertyAddress(kAudioProcessPropertyBundleID)
        var cfString: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        if AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfString) == noErr {
            bundleID = cfString as String
        }
        let input = (try? readProperty(objectID, kAudioProcessPropertyIsRunningInput, default: UInt32(0))) ?? 0
        let output = (try? readProperty(objectID, kAudioProcessPropertyIsRunningOutput, default: UInt32(0))) ?? 0
        return AudioProcess(
            objectID: objectID, pid: pid, bundleID: bundleID,
            runningInput: input != 0, runningOutput: output != 0)
    }
}

func processObjectID(forPID pid: pid_t) throws -> AudioObjectID {
    var address = propertyAddress(kAudioHardwarePropertyTranslatePIDToProcessObject)
    var pidValue = pid
    var objectID = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let err = withUnsafeMutablePointer(to: &pidValue) { pidPointer in
        AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), pidPointer, &size, &objectID)
    }
    guard err == noErr, objectID != kAudioObjectUnknown else {
        throw SpikeError("no audio process object for pid \(pid): \(err)")
    }
    return objectID
}

// MARK: - Tap recorder

final class TapRecorder {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private let queue = DispatchQueue(label: "tap-io")

    private(set) var firstBufferHostTime: UInt64 = 0
    private(set) var lastBufferHostTime: UInt64 = 0
    private(set) var framesWritten: Int = 0
    private(set) var format: AVAudioFormat?
    private(set) var peak: Float = 0
    private(set) var sumSquares: Double = 0
    private(set) var sampleCount: Int = 0

    func start(processObjectIDs: [AudioObjectID], global: Bool, outputURL: URL) throws {
        let description: CATapDescription
        if global {
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        } else {
            description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        }
        description.uuid = UUID()
        description.name = "MeetingTapSpike"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var err = AudioHardwareCreateProcessTap(description, &tapID)
        guard err == noErr, tapID != kAudioObjectUnknown else {
            throw SpikeError("AudioHardwareCreateProcessTap failed: \(err) (TCC denied? check System Settings → Privacy & Security → Screen & System Audio Recording)")
        }

        let asbd: AudioStreamBasicDescription = try readProperty(
            tapID, kAudioTapPropertyFormat,
            default: AudioStreamBasicDescription())
        guard let tapFormat = AVAudioFormat(streamDescription: withUnsafePointer(to: asbd) { $0 }) else {
            throw SpikeError("could not build AVAudioFormat from tap ASBD")
        }
        format = tapFormat

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "MeetingTapSpike-Aggregate",
            kAudioAggregateDeviceUIDKey as String: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceSubDeviceListKey as String: [] as [[String: Any]],
            kAudioAggregateDeviceTapListKey as String: [
                [kAudioSubTapUIDKey as String: description.uuid.uuidString]
            ],
        ]
        err = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateID)
        guard err == noErr else { throw SpikeError("AudioHardwareCreateAggregateDevice failed: \(err)") }

        file = try AVAudioFile(
            forWriting: outputURL, settings: tapFormat.settings,
            commonFormat: tapFormat.commonFormat, interleaved: tapFormat.isInterleaved)

        err = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue) {
            [weak self] _, inputData, inputTime, _, _ in
            guard let self else { return }
            if self.firstBufferHostTime == 0 {
                self.firstBufferHostTime = inputTime.pointee.mHostTime
            }
            self.lastBufferHostTime = inputTime.pointee.mHostTime
            guard let file = self.file,
                  let buffer = AVAudioPCMBuffer(
                    pcmFormat: tapFormat,
                    bufferListNoCopy: inputData, deallocator: nil)
            else { return }
            let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            for audioBuffer in bufferList {
                let count = Int(audioBuffer.mDataByteSize) / MemoryLayout<Float>.size
                if let data = audioBuffer.mData?.assumingMemoryBound(to: Float.self) {
                    for sampleIndex in 0..<count {
                        let value = data[sampleIndex]
                        self.peak = max(self.peak, abs(value))
                        self.sumSquares += Double(value * value)
                    }
                    self.sampleCount += count
                }
            }
            do {
                try file.write(from: buffer)
                self.framesWritten += Int(buffer.frameLength)
            } catch {
                fputs("tap write error: \(error)\n", stderr)
            }
        }
        guard err == noErr, ioProcID != nil else { throw SpikeError("AudioDeviceCreateIOProcIDWithBlock failed: \(err)") }

        err = AudioDeviceStart(aggregateID, ioProcID)
        guard err == noErr else { throw SpikeError("AudioDeviceStart failed: \(err)") }
    }

    func stop() {
        if let ioProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
        file = nil
    }
}

// MARK: - Mic recorder

final class MicRecorder {
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?

    private(set) var firstBufferHostTime: UInt64 = 0
    private(set) var lastBufferHostTime: UInt64 = 0
    private(set) var framesWritten: Int = 0
    private(set) var format: AVAudioFormat?

    func start(outputURL: URL) throws {
        let inputFormat = engine.inputNode.inputFormat(forBus: 0)
        format = inputFormat
        file = try AVAudioFile(forWriting: outputURL, settings: inputFormat.settings)
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) {
            [weak self] buffer, when in
            guard let self else { return }
            if self.firstBufferHostTime == 0 { self.firstBufferHostTime = when.hostTime }
            self.lastBufferHostTime = when.hostTime
            do {
                try self.file?.write(from: buffer)
                self.framesWritten += Int(buffer.frameLength)
            } catch {
                fputs("mic write error: \(error)\n", stderr)
            }
        }
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        file = nil
    }
}

// MARK: - Host time

func hostTimeToSeconds(_ hostTime: UInt64) -> Double {
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    return Double(hostTime) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
}

// MARK: - Output device switching

func allOutputDevices() throws -> [(id: AudioObjectID, name: String, transport: UInt32, isDefault: Bool)] {
    let deviceIDs: [AudioObjectID] = try readArrayProperty(
        AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
    let defaultOutput: AudioObjectID = (try? readProperty(
        AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
        default: AudioObjectID(kAudioObjectUnknown))) ?? AudioObjectID(kAudioObjectUnknown)
    return deviceIDs.compactMap { deviceID in
        var streamAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        var streamSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &streamAddress, 0, nil, &streamSize) == noErr,
              streamSize > 0 else { return nil }
        var name: CFString = "?" as CFString
        var nameAddress = propertyAddress(kAudioObjectPropertyName)
        var nameSize = UInt32(MemoryLayout<CFString>.size)
        _ = AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil, &nameSize, &name)
        let transport = (try? readProperty(deviceID, kAudioDevicePropertyTransportType, default: UInt32(0))) ?? 0
        return (deviceID, name as String, transport, deviceID == defaultOutput)
    }
}

func allInputDevices() throws -> [(id: AudioObjectID, name: String, isDefault: Bool)] {
    let deviceIDs: [AudioObjectID] = try readArrayProperty(
        AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
    let defaultInput: AudioObjectID = (try? readProperty(
        AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice,
        default: AudioObjectID(kAudioObjectUnknown))) ?? AudioObjectID(kAudioObjectUnknown)
    return deviceIDs.compactMap { deviceID in
        var streamAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var streamSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &streamAddress, 0, nil, &streamSize) == noErr,
              streamSize > 0 else { return nil }
        var name: CFString = "?" as CFString
        var nameAddress = propertyAddress(kAudioObjectPropertyName)
        var nameSize = UInt32(MemoryLayout<CFString>.size)
        _ = AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil, &nameSize, &name)
        return (deviceID, name as String, deviceID == defaultInput)
    }
}

func runInput(arguments: [String]) throws {
    let devices = try allInputDevices()
    if let query = arguments.first {
        guard let match = devices.first(where: { $0.name.localizedCaseInsensitiveContains(query) }) else {
            throw SpikeError("no input device matching \(query)")
        }
        var address = propertyAddress(kAudioHardwarePropertyDefaultInputDevice)
        var deviceID = match.id
        let err = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
            UInt32(MemoryLayout<AudioObjectID>.size), &deviceID)
        guard err == noErr else { throw SpikeError("set default input failed: \(err)") }
        print("default input → \(match.name)")
    } else {
        for device in devices { print("\(device.isDefault ? "*" : " ") \(device.name)") }
    }
}

func runOutput(arguments: [String]) throws {
    let devices = try allOutputDevices()
    switch arguments.first {
    case .some(let query) where query != "list":
        let match: (id: AudioObjectID, name: String, transport: UInt32, isDefault: Bool)?
        if query == "builtin" {
            match = devices.first(where: { $0.transport == kAudioDeviceTransportTypeBuiltIn })
        } else {
            match = devices.first(where: { $0.name.localizedCaseInsensitiveContains(query) })
        }
        guard let target = match else { throw SpikeError("no output device matching \(query)") }
        var address = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        var deviceID = target.id
        let err = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
            UInt32(MemoryLayout<AudioObjectID>.size), &deviceID)
        guard err == noErr else { throw SpikeError("set default output failed: \(err)") }
        print("default output → \(target.name)")
    default:
        for device in devices {
            let transportBytes = withUnsafeBytes(of: device.transport.bigEndian) { String(bytes: $0, encoding: .ascii) ?? "?" }
            print("\(device.isDefault ? "*" : " ") \(device.name) [\(transportBytes)]")
        }
    }
}

// MARK: - Device-targeted playback (never touches system defaults)

func runPlay(arguments: [String]) throws {
    var filePath: String?
    var deviceQuery: String?
    var index = 0
    while index < arguments.count {
        switch arguments[index] {
        case "--device": index += 1; deviceQuery = arguments[index]
        default: filePath = arguments[index]
        }
        index += 1
    }
    guard let filePath else { throw SpikeError("play needs a file path") }

    let file = try AVAudioFile(forReading: URL(fileURLWithPath: filePath))
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)

    if let deviceQuery {
        let devices = try allOutputDevices()
        guard let target = devices.first(where: { $0.name.localizedCaseInsensitiveContains(deviceQuery) }) else {
            throw SpikeError("no output device matching \(deviceQuery)")
        }
        var deviceID = target.id
        let err = AudioUnitSetProperty(
            engine.outputNode.audioUnit!,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0,
            &deviceID, UInt32(MemoryLayout<AudioObjectID>.size))
        guard err == noErr else { throw SpikeError("bind output to \(target.name) failed: \(err)") }
        print("playing \(filePath) → \(target.name)")
    }

    try engine.start()
    let done = DispatchSemaphore(value: 0)
    player.scheduleFile(file, at: nil) { done.signal() }
    player.play()
    done.wait()
    Thread.sleep(forTimeInterval: 0.3)
    engine.stop()
}

// MARK: - Commands

func runList() throws {
    let processes = try allAudioProcesses()
        .sorted { ($0.runningOutput ? 0 : 1, $0.bundleID) < ($1.runningOutput ? 0 : 1, $1.bundleID) }
    print("pid      in  out  bundle id / app")
    for process in processes {
        let flags = "\(process.runningInput ? "I" : "-")   \(process.runningOutput ? "O" : "-")"
        print(String(format: "%-8d %@   %@ (%@)", process.pid, flags, process.bundleID, process.appName))
    }
    print("\n\(processes.count) audio process objects")
}

func runRecord(arguments: [String]) throws {
    var seconds = 10.0
    var pids: [pid_t] = []
    var bundleIDs: [String] = []
    var global = false
    var outDir = FileManager.default.currentDirectoryPath

    var index = 0
    while index < arguments.count {
        switch arguments[index] {
        case "--seconds": index += 1; seconds = Double(arguments[index]) ?? 10
        case "--pid": index += 1; pids.append(pid_t(arguments[index]) ?? 0)
        case "--bundle-id": index += 1; bundleIDs.append(arguments[index])
        case "--global": global = true
        case "--out": index += 1; outDir = arguments[index]
        default: throw SpikeError("unknown argument \(arguments[index])")
        }
        index += 1
    }

    if !bundleIDs.isEmpty {
        let processes = try allAudioProcesses()
        for bundleID in bundleIDs {
            let matches = processes.filter { $0.bundleID.localizedCaseInsensitiveContains(bundleID) }
            guard !matches.isEmpty else { throw SpikeError("no audio process matches bundle id \(bundleID)") }
            pids.append(contentsOf: matches.map(\.pid))
        }
    }
    guard global || !pids.isEmpty else {
        throw SpikeError("record needs --global, --pid, or --bundle-id (see `list`)")
    }

    let processObjects = try pids.map { try processObjectID(forPID: $0) }
    let outURL = URL(fileURLWithPath: outDir)
    let systemURL = outURL.appendingPathComponent("spike-system.wav")
    let micURL = outURL.appendingPathComponent("spike-mic.wav")
    try? FileManager.default.removeItem(at: systemURL)
    try? FileManager.default.removeItem(at: micURL)

    let tap = TapRecorder()
    let mic = MicRecorder()

    print("scope: \(global ? "GLOBAL (all system audio)" : "process-scoped, pids \(pids)")")
    try tap.start(processObjectIDs: processObjects, global: global, outputURL: systemURL)
    try mic.start(outputURL: micURL)
    print("recording \(seconds)s → \(systemURL.path), \(micURL.path)")

    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.25))
    }

    tap.stop()
    mic.stop()

    print("\n--- results ---")
    print("tap  format: \(tap.format?.description ?? "?")")
    print("mic  format: \(mic.format?.description ?? "?")")
    print(String(format: "tap  frames: %d (%.2fs at %.0f Hz)", tap.framesWritten,
                 Double(tap.framesWritten) / (tap.format?.sampleRate ?? 1), tap.format?.sampleRate ?? 0))
    print(String(format: "mic  frames: %d (%.2fs at %.0f Hz)", mic.framesWritten,
                 Double(mic.framesWritten) / (mic.format?.sampleRate ?? 1), mic.format?.sampleRate ?? 0))
    let tapRMS = tap.sampleCount > 0 ? (tap.sumSquares / Double(tap.sampleCount)).squareRoot() : 0
    print(String(format: "tap  signal: rms=%.6f peak=%.6f over %d samples", tapRMS, tap.peak, tap.sampleCount))
    if tap.lastBufferHostTime > tap.firstBufferHostTime, mic.lastBufferHostTime > mic.firstBufferHostTime,
       let tapFormat = tap.format, let micFormat = mic.format {
        let tapSpan = hostTimeToSeconds(tap.lastBufferHostTime) - hostTimeToSeconds(tap.firstBufferHostTime)
        let micSpan = hostTimeToSeconds(mic.lastBufferHostTime) - hostTimeToSeconds(mic.firstBufferHostTime)
        let tapRate = Double(tap.framesWritten) / tapSpan
        let micRate = Double(mic.framesWritten) / micSpan
        print(String(format: "clock: tap %.4f Hz effective (nominal %.0f), mic %.4f Hz effective (nominal %.0f)",
                     tapRate, tapFormat.sampleRate, micRate, micFormat.sampleRate))
        let tapDriftPerHour = (tapRate / tapFormat.sampleRate - 1) * 3600 * 1000
        let micDriftPerHour = (micRate / micFormat.sampleRate - 1) * 3600 * 1000
        print(String(format: "clock: drift vs host clock — tap %+.1f ms/h, mic %+.1f ms/h, cross-feed %+.1f ms/h",
                     tapDriftPerHour, micDriftPerHour, tapDriftPerHour - micDriftPerHour))
    }
    if tap.firstBufferHostTime > 0, mic.firstBufferHostTime > 0 {
        let offset = hostTimeToSeconds(tap.firstBufferHostTime) - hostTimeToSeconds(mic.firstBufferHostTime)
        print(String(format: "first-buffer host-time offset (tap - mic): %+.1f ms", offset * 1000))
    } else {
        print("WARNING: a feed delivered no buffers (tap first=\(tap.firstBufferHostTime), mic first=\(mic.firstBufferHostTime))")
    }
}

// MARK: - Entry

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch arguments.first {
    case "list": try runList()
    case "output": try runOutput(arguments: Array(arguments.dropFirst()))
    case "input": try runInput(arguments: Array(arguments.dropFirst()))
    case "play": try runPlay(arguments: Array(arguments.dropFirst()))
    case "record": try runRecord(arguments: Array(arguments.dropFirst()))
    default:
        print("""
        usage:
          meeting-tap-spike list
          meeting-tap-spike record --seconds N [--pid P ...] [--bundle-id ID ...] [--global] [--out DIR]
        """)
        exit(arguments.isEmpty ? 0 : 1)
    }
} catch {
    fputs("error: \(error)\n", stderr)
    exit(1)
}
