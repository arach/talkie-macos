import Foundation

/// Vox emits cumulative text; legacy Talkie clients expect confirmed segment
/// deltas plus a replaceable partial suffix. Never append the whole transcript
/// after every endpoint (that duplicates earlier utterances). Transcript arrival
/// and decoder EOU are not acoustic activity; this reducer emits only text.
public struct VoxStreamingEventReducer: Sendable {
    private var confirmed = ""
    private var previousPartial = ""
    public init() {}

    public mutating func consume(text: String, endOfUtterance: Bool) throws -> [StreamingASREvent] {
        guard text.hasPrefix(confirmed) else { throw VoxDaemonConnection.ConnectionError.protocolViolation }
        let suffix = String(text.dropFirst(confirmed.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        var events: [StreamingASREvent] = []
        if !suffix.isEmpty {
            if suffix != previousPartial || endOfUtterance {
                events.append(StreamingASREvent(type: "transcript", text: suffix, isFinal: endOfUtterance))
            }
        }
        if endOfUtterance {
            confirmed = text
            previousPartial = ""
        } else { previousPartial = suffix }
        return events
    }
}
