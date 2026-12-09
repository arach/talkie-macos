import Foundation

/// Provider-neutral events emitted while a meeting feed is being transcribed.
/// Times are processing positions within one provider session, not word-level
/// acoustic timestamps. A coordinator adds the provider-session timeline
/// offset when it joins sessions after rotation or reconnect.
public enum MeetingStreamingTranscriptionEvent: Sendable, Equatable {
    case connected(providerSessionID: String)
    case speechStarted(turnID: Int, audioProcessedMilliseconds: Int64)
    case transcript(
        turnID: Int?,
        text: String,
        isFinal: Bool,
        audioProcessedMilliseconds: Int64
    )
    case speechEnded(turnID: Int, audioProcessedMilliseconds: Int64)
    case speaker(label: String, audioProcessedMilliseconds: Int64)
    case turnCompleted(turnID: Int, text: String, audioProcessedMilliseconds: Int64)
    case audioProgress(milliseconds: Int64)
}
