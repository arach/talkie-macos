import Foundation

/// Fields consumed by Talkie's merge. The complete normalized response is also
/// retained as private sidecar evidence, never mislabeled as raw vendor JSON.
struct VoxAnnotationResponse: Decodable {
    struct Word: Decodable {
        let word: String
        let start: Double
        let end: Double
        let confidence: Double?
        let logProbability: Double?
        let speakerConfidence: Double?
        let speakerId: String?
        let language: String?
    }
    struct AudioEvent: Decodable {
        let label: String
        let start: Double
        let end: Double
        let speakerId: String?
        let logProbability: Double?
    }
    let modelId: String
    let providerRequestId: String?
    let words: [Word]
    let audioEvents: [AudioEvent]
    let language: String?
    let duration: Double?
    let durationSource: String?

    func meetingResult(feed: MeetingFeedRole, diarize: Bool, evidence: Data) throws -> AnnotationResult {
        func validInterval(_ start: Double, _ end: Double) -> Bool {
            start.isFinite && end.isFinite && start >= 0 && end >= start
        }
        func validConfidence(_ value: Double?) -> Bool {
            value.map { $0.isFinite && (0...1).contains($0) } ?? true
        }
        var mapped: [MeetingAnnotatedWord] = []
        for word in words {
            guard !word.word.isEmpty, validInterval(word.start, word.end),
                  validConfidence(word.confidence), validConfidence(word.speakerConfidence),
                  word.logProbability.map({ $0.isFinite }) ?? true else { throw VoxAnnotationProvider.Failure.invalidResponse }
            mapped.append(MeetingAnnotatedWord(text: word.word, start: word.start, end: word.end,
                speaker: diarize ? word.speakerId : nil, feed: feed, confidence: word.confidence,
                logProbability: word.logProbability, speakerConfidence: word.speakerConfidence, language: word.language))
        }
        for event in audioEvents {
            guard !event.label.isEmpty, validInterval(event.start, event.end),
                  event.logProbability.map({ $0.isFinite }) ?? true else { throw VoxAnnotationProvider.Failure.invalidResponse }
            mapped.append(MeetingAnnotatedWord(kind: .audioEvent, text: event.label, start: event.start, end: event.end,
                speaker: diarize ? event.speakerId : nil, feed: feed, logProbability: event.logProbability))
        }
        guard duration.map({ $0.isFinite && $0 >= 0 }) ?? true else { throw VoxAnnotationProvider.Failure.invalidResponse }
        mapped.sort { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
        return AnnotationResult(words: mapped, languageCode: language, billedDuration: nil, rawProviderJSON: nil,
                                voxEvidenceJSON: evidence, audioDuration: duration, durationSource: durationSource)
    }
}
