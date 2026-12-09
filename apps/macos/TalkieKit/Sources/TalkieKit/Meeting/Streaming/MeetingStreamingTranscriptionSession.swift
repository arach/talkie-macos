import Foundation

/// One provider connection for one live meeting feed.
///
/// Capture pacing, reconnects, provider-session rotation, and cross-session
/// timeline joining belong to the meeting streaming coordinator. Implementors
/// own only one WebSocket lifecycle and never write meeting durability files.
/// Callers must serialize `sendPCM` calls so provider audio order stays stable.
public protocol MeetingStreamingTranscriptionSession: Sendable {
    var events: AsyncThrowingStream<MeetingStreamingTranscriptionEvent, Error> { get }

    func connect() async throws
    func sendPCM(_ data: Data) async throws
    /// Half-closes audio input. The caller must bound how long it waits for the
    /// events stream to drain because providers may not close promptly.
    func finishInput() async throws
    func cancel() async
}
