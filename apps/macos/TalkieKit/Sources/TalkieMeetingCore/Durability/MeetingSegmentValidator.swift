// TLK-039 (Durability ladder, layer 1): the "decoded and duration-checked" gate
// between closing a `.partial` and renaming it to `segment-NNNN.wav`.
//
// A segment that fails here is never renamed. The whole point of the two-phase
// commit is that the presence of `segment-NNNN.wav` is proof of validity, so
// the recovery sweep can adopt any committed file it finds without re-checking
// whether the process that wrote it was still alive.

import Foundation

public struct MeetingSegmentValidation: Sendable, Equatable {
    public var frameCount: Int
    public var byteCount: Int
    public var duration: TimeInterval
}

public enum MeetingSegmentValidationError: Error, CustomStringConvertible, Equatable {
    case empty(URL)
    case formatMismatch(URL, expected: MeetingWAVFormat, found: MeetingWAVFormat)
    case frameCountMismatch(URL, expected: Int, headerFrames: Int, decodedFrames: Int)
    case unreadable(URL, reason: String)

    public var description: String {
        switch self {
        case .empty(let url):
            return "\(url.lastPathComponent) holds no audio frames"
        case .formatMismatch(let url, let expected, let found):
            return "\(url.lastPathComponent) is \(found.sampleRate)Hz/\(found.channelCount)ch/\(found.bitsPerSample)bit, expected \(expected.sampleRate)Hz/\(expected.channelCount)ch/\(expected.bitsPerSample)bit"
        case .frameCountMismatch(let url, let expected, let header, let decoded):
            return "\(url.lastPathComponent) frame count mismatch: wrote \(expected), header \(header), decoder \(decoded)"
        case .unreadable(let url, let reason):
            return "\(url.lastPathComponent) failed to decode: \(reason)"
        }
    }
}

/// Validates a closed `.partial` before it may be renamed into place.
public struct MeetingSegmentValidator: Sendable {
    public var expectedFormat: MeetingWAVFormat
    /// Skip the AudioToolbox decode pass (structural parse only). Kept for
    /// environments without an audio stack; the default path uses both.
    public var decodeThroughSystem: Bool

    public init(expectedFormat: MeetingWAVFormat = .canonical, decodeThroughSystem: Bool = true) {
        self.expectedFormat = expectedFormat
        self.decodeThroughSystem = decodeThroughSystem
    }

    /// - Parameter expectedFrameCount: frames the writer believes it wrote.
    ///   The header and the system decoder must both agree with it exactly;
    ///   a mismatch means a short write or a truncated file.
    public func validate(_ url: URL, expectedFrameCount: Int) throws -> MeetingSegmentValidation {
        let info: MeetingWAVInfo
        do {
            info = try MeetingWAVInspector.inspect(url)
        } catch {
            throw MeetingSegmentValidationError.unreadable(url, reason: "\(error)")
        }

        guard info.format == expectedFormat else {
            throw MeetingSegmentValidationError.formatMismatch(url, expected: expectedFormat, found: info.format)
        }
        guard info.frameCount > 0 else { throw MeetingSegmentValidationError.empty(url) }

        var decodedFrames = info.frameCount
        if decodeThroughSystem {
            do {
                let decoded = try MeetingWAVInspector.decodedFrameCount(url)
                decodedFrames = decoded.frames
                guard decoded.format == expectedFormat else {
                    throw MeetingSegmentValidationError.formatMismatch(url, expected: expectedFormat, found: decoded.format)
                }
            } catch let error as MeetingSegmentValidationError {
                throw error
            } catch {
                throw MeetingSegmentValidationError.unreadable(url, reason: "\(error)")
            }
        }

        guard info.frameCount == expectedFrameCount, decodedFrames == expectedFrameCount else {
            throw MeetingSegmentValidationError.frameCountMismatch(
                url, expected: expectedFrameCount, headerFrames: info.frameCount, decodedFrames: decodedFrames)
        }

        return MeetingSegmentValidation(
            frameCount: info.frameCount,
            byteCount: info.fileByteCount,
            duration: info.duration
        )
    }
}
