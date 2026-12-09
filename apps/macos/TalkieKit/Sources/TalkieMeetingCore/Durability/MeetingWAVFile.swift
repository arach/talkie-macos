// TLK-039: a hand-rolled WAV reader/writer for meeting segments.
//
// `AVAudioFile` infers the container from the URL extension, so it cannot write
// `segment-0000.partial` — and the two-phase commit needs the file to carry a
// non-final name until it has been validated and synced. Owning the header also
// lets the writer keep one descriptor across write → validate → F_FULLFSYNC →
// rename, which is exactly the order the durability ladder demands.

import Foundation
import AudioToolbox

/// PCM shape of a meeting segment file.
public struct MeetingWAVFormat: Sendable, Equatable {
    public var sampleRate: Double
    public var channelCount: Int
    public var bitsPerSample: Int

    public init(sampleRate: Double, channelCount: Int, bitsPerSample: Int) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.bitsPerSample = bitsPerSample
    }

    public var bytesPerFrame: Int { channelCount * bitsPerSample / 8 }

    /// TLK-039 canonical capture format: 16 kHz mono 16-bit PCM, the format the
    /// finalizer and every annotation provider expect.
    public static let canonical = MeetingWAVFormat(sampleRate: 16_000, channelCount: 1, bitsPerSample: 16)
}

/// What a WAV file on disk actually claims to contain.
public struct MeetingWAVInfo: Sendable, Equatable {
    public var format: MeetingWAVFormat
    public var frameCount: Int
    public var dataOffset: Int
    public var dataByteCount: Int
    public var fileByteCount: Int

    public var duration: TimeInterval {
        format.sampleRate > 0 ? TimeInterval(frameCount) / format.sampleRate : 0
    }
}

public enum MeetingWAVError: Error, CustomStringConvertible {
    case notReadable(URL)
    case notRIFF(URL)
    case missingFormatChunk(URL)
    case missingDataChunk(URL)
    case truncated(URL, declared: Int, actual: Int)
    case unsupportedEncoding(URL, formatTag: Int)

    public var description: String {
        switch self {
        case .notReadable(let url): return "\(url.lastPathComponent) is not readable"
        case .notRIFF(let url): return "\(url.lastPathComponent) is not a RIFF/WAVE file"
        case .missingFormatChunk(let url): return "\(url.lastPathComponent) has no fmt chunk"
        case .missingDataChunk(let url): return "\(url.lastPathComponent) has no data chunk"
        case .truncated(let url, let declared, let actual):
            return "\(url.lastPathComponent) declares \(declared) data bytes but holds \(actual)"
        case .unsupportedEncoding(let url, let tag):
            return "\(url.lastPathComponent) uses unsupported WAV encoding \(tag)"
        }
    }
}

// MARK: - Reading

/// Structural WAV parsing. Deliberately independent of the file extension so it
/// works on `.partial` files mid-commit.
public enum MeetingWAVInspector {

    /// Parse the header chunks. Reads at most the first 4 KB plus the file size.
    public static func inspect(_ url: URL) throws -> MeetingWAVInfo {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw MeetingWAVError.notReadable(url) }
        defer { try? handle.close() }

        let fileSize = DurableFile.fileSize(of: url)
        guard let header = try? handle.read(upToCount: 4096), header.count >= 12 else {
            throw MeetingWAVError.notRIFF(url)
        }
        let bytes = [UInt8](header)
        guard ascii(bytes, 0, 4) == "RIFF", ascii(bytes, 8, 4) == "WAVE" else {
            throw MeetingWAVError.notRIFF(url)
        }

        var cursor = 12
        var format: MeetingWAVFormat?
        var formatTag = 0
        var dataOffset = 0
        var declaredDataBytes = 0

        while cursor + 8 <= bytes.count {
            let chunkID = ascii(bytes, cursor, 4)
            let chunkSize = Int(uint32(bytes, cursor + 4))
            let body = cursor + 8
            if chunkID == "fmt " && body + 16 <= bytes.count {
                formatTag = Int(uint16(bytes, body))
                let channels = Int(uint16(bytes, body + 2))
                let sampleRate = Double(uint32(bytes, body + 4))
                let bits = Int(uint16(bytes, body + 14))
                format = MeetingWAVFormat(sampleRate: sampleRate, channelCount: channels, bitsPerSample: bits)
            } else if chunkID == "data" {
                dataOffset = body
                declaredDataBytes = chunkSize
                break
            }
            // Chunks are word-aligned.
            cursor = body + chunkSize + (chunkSize % 2)
        }

        guard let format else { throw MeetingWAVError.missingFormatChunk(url) }
        // 1 = WAVE_FORMAT_PCM, 0xFFFE = extensible (still PCM for our writer).
        guard formatTag == 1 || formatTag == 0xFFFE else {
            throw MeetingWAVError.unsupportedEncoding(url, formatTag: formatTag)
        }
        guard dataOffset > 0 else { throw MeetingWAVError.missingDataChunk(url) }

        let availableBytes = max(0, fileSize - dataOffset)
        guard declaredDataBytes <= availableBytes else {
            throw MeetingWAVError.truncated(url, declared: declaredDataBytes, actual: availableBytes)
        }
        let bytesPerFrame = max(1, format.bytesPerFrame)
        return MeetingWAVInfo(
            format: format,
            frameCount: declaredDataBytes / bytesPerFrame,
            dataOffset: dataOffset,
            dataByteCount: declaredDataBytes,
            fileByteCount: fileSize
        )
    }

    /// Frame count as the system decoder sees it. Opens through AudioToolbox
    /// with an explicit WAVE type hint so the `.partial` extension is irrelevant.
    /// This is the "decode" half of the commit's decode-and-duration check: a
    /// file that only *looks* like a WAV fails here.
    public static func decodedFrameCount(_ url: URL) throws -> (frames: Int, format: MeetingWAVFormat) {
        var fileID: AudioFileID?
        let status = AudioFileOpenURL(url as CFURL, .readPermission, kAudioFileWAVEType, &fileID)
        guard status == noErr, let fileID else { throw MeetingWAVError.notReadable(url) }
        defer { AudioFileClose(fileID) }

        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(fileID, kAudioFilePropertyDataFormat, &asbdSize, &asbd) == noErr else {
            throw MeetingWAVError.missingFormatChunk(url)
        }
        var packets: UInt64 = 0
        var packetsSize = UInt32(MemoryLayout<UInt64>.size)
        guard AudioFileGetProperty(fileID, kAudioFilePropertyAudioDataPacketCount, &packetsSize, &packets) == noErr else {
            throw MeetingWAVError.missingDataChunk(url)
        }
        let format = MeetingWAVFormat(
            sampleRate: asbd.mSampleRate,
            channelCount: Int(asbd.mChannelsPerFrame),
            bitsPerSample: Int(asbd.mBitsPerChannel)
        )
        // LPCM: one packet is one frame.
        return (Int(packets), format)
    }

    private static func ascii(_ bytes: [UInt8], _ offset: Int, _ length: Int) -> String {
        guard offset + length <= bytes.count else { return "" }
        return String(bytes: bytes[offset..<(offset + length)], encoding: .ascii) ?? ""
    }

    private static func uint16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func uint32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}

// MARK: - Writing

/// Streaming WAV writer over a single file descriptor. The 44-byte canonical
/// header is written up front with zero sizes and patched in place at
/// `finishWriting()`, so a `kill -9` mid-segment leaves a `.partial` whose
/// header honestly declares zero frames — never a `.wav` claiming data it lacks.
public final class MeetingWAVWriter {
    public let url: URL
    public let format: MeetingWAVFormat

    private var descriptor: Int32 = -1
    private var closed = false
    public private(set) var frameCount: Int = 0

    private static let headerByteCount = 44

    public init(url: URL, format: MeetingWAVFormat = .canonical) throws {
        self.url = url
        self.format = format
        self.descriptor = try DurableFile.openForWriting(url)
        do {
            try DurableFile.write(Self.header(format: format, dataByteCount: 0), to: descriptor, path: url.path)
        } catch {
            DurableFile.closeDescriptor(descriptor)
            descriptor = -1
            throw error
        }
    }

    public var byteCount: Int { Self.headerByteCount + frameCount * format.bytesPerFrame }

    /// Append interleaved samples. Little-endian is the native byte order on
    /// every Apple platform, so the in-memory layout is already WAV layout.
    public func append(_ samples: UnsafeBufferPointer<Int16>) throws {
        guard !closed, descriptor >= 0, samples.count > 0 else { return }
        try DurableFile.write(UnsafeRawBufferPointer(samples), to: descriptor, path: url.path)
        frameCount += samples.count / max(1, format.channelCount)
    }

    public func append(_ samples: [Int16]) throws {
        try samples.withUnsafeBufferPointer { try append($0) }
    }

    /// Patch the RIFF and data chunk sizes. The descriptor stays open so the
    /// caller can validate, then F_FULLFSYNC the same file.
    public func finishWriting() throws {
        guard !closed, descriptor >= 0 else { return }
        let dataBytes = frameCount * format.bytesPerFrame
        try DurableFile.writeAt(uint32Data(UInt32(clamping: 36 + dataBytes)), offset: 4,
                                fd: descriptor, path: url.path)
        try DurableFile.writeAt(uint32Data(UInt32(clamping: dataBytes)), offset: 40,
                                fd: descriptor, path: url.path)
    }

    public func sync() throws {
        guard !closed, descriptor >= 0 else { return }
        try DurableFile.fullSync(fd: descriptor, path: url.path)
    }

    public func close() {
        guard !closed else { return }
        closed = true
        DurableFile.closeDescriptor(descriptor)
        descriptor = -1
    }

    deinit { close() }

    // MARK: - Header

    private func uint32Data(_ value: UInt32) -> Data {
        var little = value.littleEndian
        return Data(bytes: &little, count: 4)
    }

    static func header(format: MeetingWAVFormat, dataByteCount: Int) -> Data {
        var data = Data(capacity: headerByteCount)
        func appendASCII(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func appendUInt32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        let channels = UInt16(clamping: format.channelCount)
        let bits = UInt16(clamping: format.bitsPerSample)
        let blockAlign = UInt16(clamping: format.bytesPerFrame)
        let byteRate = UInt32(clamping: Int(format.sampleRate) * format.bytesPerFrame)

        appendASCII("RIFF")
        appendUInt32(UInt32(clamping: 36 + dataByteCount))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1) // WAVE_FORMAT_PCM
        appendUInt16(channels)
        appendUInt32(UInt32(clamping: Int(format.sampleRate)))
        appendUInt32(byteRate)
        appendUInt16(blockAlign)
        appendUInt16(bits)
        appendASCII("data")
        appendUInt32(UInt32(clamping: dataByteCount))
        return data
    }
}
