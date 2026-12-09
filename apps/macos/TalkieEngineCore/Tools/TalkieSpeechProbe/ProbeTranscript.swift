import Foundation
import TalkieKit

struct ProbeTranscript {
    /// Opt-in check for a known synthetic final word, without logging a transcript.
    static func verifyTail(_ text: String, expected: String) throws -> Bool {
        let actual = text.split(whereSeparator: \.isWhitespace).last.map(String.init)?
            .trimmingCharacters(in: .punctuationCharacters).lowercased()
        guard actual == expected.lowercased() else {
            throw ProbeError.message("The expected synthetic final word was not preserved.")
        }
        return true
    }

    /// Validate real whole-word output and the exact paragraph seek mapper used
    /// by the app, without emitting transcript contents or word labels.
    static func verifyWordTimings(text: String, words: [WordSegment], audioSeconds: Double) throws -> [String: Any] {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty, words.map(\.word) == tokens, audioSeconds.isFinite, audioSeconds > 0,
              words.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end >= $0.start }),
              zip(words, words.dropFirst()).allSatisfy({ $0.0.start <= $0.1.start }),
              let maxEnd = words.map(\.end).max(), maxEnd <= audioSeconds + 0.16 else {
            throw ProbeError.message("Whole-word text/timing evidence did not match the source audio.")
        }
        let paragraphs = stride(from: 0, to: tokens.count, by: 7).map {
            tokens[$0..<min($0 + 7, tokens.count)].joined(separator: " ")
        }
        let timing = TranscriptParagraphTiming.attach(paragraphs: paragraphs, transcript: text, words: words, duration: audioSeconds)
        guard timing.alignment == .matchingWordSequence,
              timing.starts.enumerated().allSatisfy({ $0.element == words[$0.offset * 7].start }) else {
            throw ProbeError.message("The production paragraph seek mapper did not preserve native word starts.")
        }
        return ["alignedWords": words.count, "paragraphSeekChecks": timing.starts.count,
                "alignment": timing.alignment.rawValue, "maxWordEndSeconds": maxEnd, "withinAudio": true]
    }

}
