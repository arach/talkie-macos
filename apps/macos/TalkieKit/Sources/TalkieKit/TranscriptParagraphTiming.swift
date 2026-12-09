import Foundation

/// Playback seeks use canonical prose. Older recordings can contain BPE pieces,
/// and postprocessing can change the word sequence, so distinguish estimates
/// from matching whole-word timings without reconstructing transcript text.
public enum TranscriptParagraphTiming {
    public enum Alignment: String, Sendable {
        case matchingWordSequence
        case proportionalWords
        case durationEstimate
        case unavailable
    }
    public struct Result: Sendable {
        public let starts: [TimeInterval?]
        public let alignment: Alignment
    }

    public static func attach(paragraphs: [String], transcript: String, words: [WordSegment], duration: TimeInterval) -> Result {
        guard !paragraphs.isEmpty else { return Result(starts: [], alignment: .unavailable) }
        let tokens = transcript.split(whereSeparator: \.isWhitespace).map(String.init)
        let paragraphTokens = paragraphs.map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        guard !tokens.isEmpty else { return Result(starts: paragraphs.map { _ in nil }, alignment: .unavailable) }
        guard words.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end >= $0.start }) else {
            return Result(starts: paragraphs.map { _ in nil }, alignment: .unavailable)
        }
        let alignment: Alignment
        if !words.isEmpty {
            alignment = words.map(\.word) == tokens && paragraphTokens.flatMap({ $0 }) == tokens
                ? .matchingWordSequence : .proportionalWords
        } else if duration.isFinite && duration > 0 {
            alignment = .durationEstimate
        } else {
            alignment = .unavailable
        }
        var offset = 0
        let starts: [TimeInterval?] = paragraphTokens.map { paragraph in
            defer { offset += paragraph.count }
            switch alignment {
            case .matchingWordSequence:
                return words[min(offset, words.count - 1)].start
            case .proportionalWords:
                // Preserve the legacy display estimate for archived subword
                // arrays and edited prose. This is not forced word alignment.
                let index = min(Int(Double(offset) * Double(words.count) / Double(tokens.count)), words.count - 1)
                return words[max(index, 0)].start
            case .durationEstimate:
                return Double(offset) / Double(tokens.count) * duration
            case .unavailable:
                return nil
            }
        }
        return Result(starts: starts, alignment: alignment)
    }
}
