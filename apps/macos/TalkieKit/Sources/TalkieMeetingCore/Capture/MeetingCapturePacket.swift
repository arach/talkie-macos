//
//  MeetingCapturePacket.swift
//  TalkieKit
//
//  TLK-039 capture: the unit one capture feed hands to the writer, plus the
//  mach host clock every capture timestamp is expressed in.
//
//  Spec (Timestamps, synchronization, and drift): the timestamp comes from the
//  audio callback itself, never from when an asynchronous writer receives the
//  buffer. FINDINGS 6: first-buffer anchors are not a stable alignment basis,
//  so every packet carries its own capture-time host/sample pair.
//

#if os(macOS)
import AVFoundation
import Foundation

/// Converts mach host times to seconds against a once-read timebase.
public enum MeetingHostClock {
    private static let secondsPerTick: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        guard timebase.denom != 0 else { return 0 }
        return Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }()

    public static func seconds(_ hostTime: UInt64) -> TimeInterval {
        Double(hostTime) * secondsPerTick
    }

    public static var now: UInt64 { mach_absolute_time() }

    public static var nowSeconds: TimeInterval { seconds(mach_absolute_time()) }
}

/// One buffer as it left the audio callback, with the capture-time clock pair
/// and the generation counters the writer needs to rotate segments.
///
/// `@unchecked Sendable`: `AVAudioPCMBuffer` is not `Sendable`, but the buffer
/// in a packet is a private copy the capture service never touches again.
public struct MeetingCapturePacket: @unchecked Sendable {
    public let feed: MeetingFeedRole
    public let buffer: AVAudioPCMBuffer
    /// Mach host time of the first frame in `buffer`, from the callback's `AudioTimeStamp`.
    public let hostTime: UInt64
    /// Device sample time of the first frame in `buffer`.
    public let sampleTime: Double
    /// Bumps whenever the delivered `AVAudioFormat` identity changes (format
    /// change or tap rebuild). A writer must open a new file when this changes.
    public let formatGeneration: Int
    /// The `MeetingClockRun` this packet belongs to.
    public let clockRunID: Int

    public init(feed: MeetingFeedRole, buffer: AVAudioPCMBuffer, hostTime: UInt64,
                sampleTime: Double, formatGeneration: Int, clockRunID: Int) {
        self.feed = feed
        self.buffer = buffer
        self.hostTime = hostTime
        self.sampleTime = sampleTime
        self.formatGeneration = formatGeneration
        self.clockRunID = clockRunID
    }

    public var format: AVAudioFormat { buffer.format }
    public var frameCount: Int { Int(buffer.frameLength) }
    public var hostSeconds: TimeInterval { MeetingHostClock.seconds(hostTime) }
    /// Host time of the end of this buffer, derived from the format's rate.
    public var endHostSeconds: TimeInterval {
        guard buffer.format.sampleRate > 0 else { return hostSeconds }
        return hostSeconds + Double(frameCount) / buffer.format.sampleRate
    }
}
#endif
