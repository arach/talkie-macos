//
//  MeetingFeedActivity.swift
//  TalkieKit
//
//  TLK-039 review B4: the feed-silence half of auto-stop.
//
//  The spec's bound is "an unanswered prompt for 10 minutes **and** both feeds
//  show silence" (`tlk-039-meeting-note-taker.md:378-383`). The end signal
//  alone is not enough: the meeting app releasing the mic is evidence that
//  *that app's* call ended, not that the conversation in the room did.
//
//  Two different questions get two different measurements, because conflating
//  them produces two different lies:
//
//  - **Packets** answer "is this feed still delivering?". A feed that stops
//    delivering has been lost, which is a capture-provenance fact (review S6).
//    It is NOT silence: the mic engine keeps handing over buffers of room tone
//    all through the quietest meeting, so packet arrival can never go quiet and
//    a packet-only gate would disable auto-stop outright.
//  - **Level** answers "is anyone making a sound?". That is the spec's
//    "silence", and it is measured against a level threshold, not against
//    digital zero — exact zeros mean TCC denial or a dead source
//    (`MeetingCaptureHealthMonitor`), and a real room never reaches them.
//
//  Failure direction is deliberate. If the threshold is too sensitive, the
//  tracker reports activity that is really room tone, the silence gate never
//  opens, and the recording keeps running — bounded by the session ceiling, not
//  by this file. Auto-stop can only ever fire on evidence; it can never fire
//  because a measurement was missing.
//

import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif

/// When a feed last delivered a packet, and when it last carried audible audio.
///
/// Pure value type: it holds no hardware and no clock of its own, so every
/// number in it can be driven from a test.
public struct MeetingFeedActivityTracker: Sendable, Equatable {

    /// Level above which a window counts as audible, as linear RMS
    /// (≈ -45 dBFS). A calibration constant, not a contract value: normal
    /// speech sits 15-35 dB above it, and room tone through a typical input
    /// gain sits below it. TLK-039 does not fix this number.
    public static let defaultRMSThreshold: Double = 0.0056

    public var rmsThreshold: Double

    /// The last packet of any kind, audible or not.
    public private(set) var lastPacketAt: Date?
    /// The last packet whose level cleared `rmsThreshold`.
    public private(set) var lastActivityAt: Date?
    /// Last measured linear RMS, if any. Unmeasured packets leave this alone
    /// so a HUD meter can keep showing the last real level.
    public private(set) var lastRMS: Double?

    public init(rmsThreshold: Double = MeetingFeedActivityTracker.defaultRMSThreshold) {
        self.rmsThreshold = rmsThreshold
    }

    /// Record one measured packet or health window.
    public mutating func note(rms: Double, at instant: Date) {
        lastPacketAt = instant
        lastRMS = rms
        if rms >= rmsThreshold { lastActivityAt = instant }
    }

    /// Record a packet whose level was not measured. Counts as delivery, never
    /// as audible audio — an unmeasured packet must not hold auto-stop off.
    public mutating func notePacket(at instant: Date) {
        lastPacketAt = instant
    }

    /// How long this feed has been delivering nothing.
    ///
    /// `sessionStart` is the fallback: a feed that never delivered a packet has
    /// been silent for the whole session, which is exactly what a tap that
    /// never bound to a process looks like. Answering `nil` there would leave
    /// the commonest auto-stop case — the meeting app quit, so the tap has no
    /// process left — unable to ever satisfy the gate.
    public func secondsSincePacket(now: Date, sessionStart: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(lastPacketAt ?? sessionStart))
    }

    /// How long this feed has carried no audible audio, measured the same way.
    public func secondsSinceActivity(now: Date, sessionStart: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(lastActivityAt ?? sessionStart))
    }

    public mutating func reset() {
        lastPacketAt = nil
        lastActivityAt = nil
        lastRMS = nil
    }

    // MARK: - Measurement

    /// Linear RMS across every channel of a float buffer, or `nil` when the
    /// buffer is not float PCM (in which case the caller records delivery only).
    #if canImport(AVFoundation)
    public static func rms(of buffer: AVAudioPCMBuffer) -> Double? {
        guard let channels = buffer.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frames > 0, channelCount > 0 else { return nil }

        var sumOfSquares = 0.0
        for channel in 0..<channelCount {
            let samples = channels[channel]
            for frame in 0..<frames {
                let value = Double(samples[frame])
                sumOfSquares += value * value
            }
        }
        return (sumOfSquares / Double(frames * channelCount)).squareRoot()
    }
    #endif
}
