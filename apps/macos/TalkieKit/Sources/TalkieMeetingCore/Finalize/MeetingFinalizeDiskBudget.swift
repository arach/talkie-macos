import Foundation

/// Peak scratch requirement for one `MeetingFinalizer.finalize` pass.
///
/// Finalize renders **every** feed to a temporary canonical-rate float32 `.caf`
/// before any AAC encoding begins, and all of those files exist at once. The
/// encodes land beside them. A volume that cannot hold the sum fails deep
/// inside CoreAudio as an opaque `-40` write error, so the budget is computed
/// up front from the manifest's frame counts and checked against free space.
///
/// Every quantity derives from `MeetingFinalizer.canonicalSampleRate` and the
/// session's own frame count. Nothing here is a tuned free-space threshold.
public struct MeetingFinalizeDiskBudget: Equatable, Sendable {
    /// Canonical scratch is non-interleaved Float32, one channel per feed.
    public static let bytesPerCanonicalFrame: Int64 = 4

    /// AAC-LC at the canonical 16 kHz mono rate and `AVAudioQuality.high`
    /// lands near 32 kbit/s, a sixteenth of the Float32 PCM it replaces.
    /// Deliberately generous: over-reserving delays a finalize, while
    /// under-reserving is the failure this preflight exists to prevent.
    public static let aacCompressionDivisor: Int64 = 16

    /// Filesystem overhead, metadata, and encoder slack: one tenth on top.
    /// Integer arithmetic throughout, so the budget is exactly reproducible.
    public static let safetyMarginDivisor: Int64 = 10

    /// The playback canonical is a two-channel centered mix.
    public static let playbackChannelCount: Int64 = 2

    public let feedCount: Int
    public let sessionFrameCount: Int

    public init(feedCount: Int, sessionFrameCount: Int) {
        self.feedCount = max(0, feedCount)
        self.sessionFrameCount = max(0, sessionFrameCount)
    }

    /// One full-length Float32 `.caf` per feed, all live simultaneously.
    public var scratchBytes: Int64 {
        Int64(feedCount) * Int64(sessionFrameCount) * Self.bytesPerCanonicalFrame
    }

    /// One mono `tracks/<feed>.m4a` per feed, written beside the scratch.
    public var encodedTrackBytes: Int64 {
        Int64(feedCount) * encodedBytesPerChannel
    }

    /// The stereo playback mix.
    public var encodedPlaybackBytes: Int64 {
        Self.playbackChannelCount * encodedBytesPerChannel
    }

    /// What must be free where `tracks/` lives.
    public var tracksVolumeBytes: Int64 {
        Self.withMargin(scratchBytes + encodedTrackBytes)
    }

    /// What must be free where the playback canonical is promoted.
    public var playbackVolumeBytes: Int64 {
        Self.withMargin(encodedPlaybackBytes)
    }

    /// The whole pass, for the common case where both live on one volume.
    public var requiredBytes: Int64 {
        tracksVolumeBytes + playbackVolumeBytes
    }

    private var encodedBytesPerChannel: Int64 {
        (Int64(sessionFrameCount) * Self.bytesPerCanonicalFrame) / Self.aacCompressionDivisor
    }

    private static func withMargin(_ bytes: Int64) -> Int64 {
        guard bytes > 0 else { return 0 }
        return bytes + (bytes / safetyMarginDivisor)
    }
}

/// The one place a disk shortfall becomes a sentence a person can act on.
///
/// The detached recorder serializes finalize failures across its control socket
/// as `String(describing:)`, so the same shortfall reaches TalkieAgent either as
/// a typed `MeetingFinalizer.FinalizeError` (in-process recovery) or as that
/// dump (a live stop). `parse` recovers the numbers from the dump so both paths
/// produce identical copy.
public enum MeetingDiskSpaceShortfall {
    /// The case name, which is also the dump's stable prefix.
    public static let marker = "insufficientDiskSpace"

    public static func message(requiredBytes: Int64, availableBytes: Int64) -> String {
        let required = format(requiredBytes)
        let available = format(availableBytes)
        return "This meeting needs \(required) of free space to finish encoding, "
            + "and only \(available) is available. Every recorded moment is already "
            + "saved — free up space and the meeting finishes on its own."
    }

    /// Recovers `(required, available)` from a `String(describing:)` dump of
    /// `FinalizeError.insufficientDiskSpace`, or nil when `raw` is not one.
    public static func parse(_ raw: String) -> (requiredBytes: Int64, availableBytes: Int64)? {
        guard let markerRange = raw.range(of: marker) else { return nil }
        let numbers = raw[markerRange.upperBound...]
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int64($0) }
        guard numbers.count >= 2 else { return nil }
        return (numbers[0], numbers[1])
    }

    private static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}
