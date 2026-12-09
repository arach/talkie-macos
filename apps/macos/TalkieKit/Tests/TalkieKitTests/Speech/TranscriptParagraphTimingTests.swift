import Foundation
import Testing
@testable import TalkieKit

struct TranscriptParagraphTimingTests {
    @Test func wholeWordSequenceUsesNativeParagraphStartsWithoutRescaling() {
        let words = [word("Hello,", 0.1), word("shared", 0.4), word("Vox.", 0.8), word("Next", 1.7), word("sentence.", 2.0)]
        let result = TranscriptParagraphTiming.attach(paragraphs: ["Hello, shared Vox.", "Next sentence."],
            transcript: "Hello,  shared Vox.\nNext sentence.", words: words, duration: 3)
        #expect(result.alignment == .matchingWordSequence)
        #expect(result.starts == [0.1, 1.7])
    }

    @Test func archivedSubwordArraysRetainTheirExplicitProportionalEstimate() {
        let result = TranscriptParagraphTiming.attach(paragraphs: ["Broadly speaking", "today."], transcript: "Broadly speaking today.",
            words: [word("Br", 0), word("oadly", 0.1), word("speak", 0.2), word("ing", 0.3), word("today.", 0.4)], duration: 1)
        #expect(result.alignment == .proportionalWords)
        #expect(result.starts == [0, 0.3])
    }

    @Test func postprocessedTextIsNotMisrepresentedAsMatchingAlignment() {
        let result = TranscriptParagraphTiming.attach(paragraphs: ["1999."], transcript: "1999.",
            words: [word("nineteen", 0.2), word("ninety", 0.4), word("nine.", 0.6)], duration: 1)
        #expect(result.alignment == .proportionalWords)
        #expect(result.starts == [0.2])
        let sameCount = TranscriptParagraphTiming.attach(paragraphs: ["Arach Hudson"], transcript: "Arach Hudson",
            words: [word("Erik", 0.2), word("Hudson", 0.5)], duration: 1)
        #expect(sameCount.alignment == .proportionalWords)
    }

    @Test func durationFallbackIsAnEstimateNotWordTiming() {
        let result = TranscriptParagraphTiming.attach(paragraphs: ["One two", "three four"], transcript: "One two three four",
                                                      words: [], duration: 10)
        #expect(result.alignment == .durationEstimate)
        #expect(result.starts == [0, 5])
    }

    @Test func noEvidenceDoesNotInventASeekTime() {
        let result = TranscriptParagraphTiming.attach(paragraphs: ["Unknown"], transcript: "Unknown", words: [], duration: 0)
        #expect(result.alignment == .unavailable)
        #expect(result.starts == [nil])
        #expect(TranscriptParagraphTiming.attach(paragraphs: [], transcript: "", words: [], duration: 0).starts.isEmpty)
    }

    @Test func invalidIntervalsDoNotReachPlayback() {
        for invalid in [WordSegment(word: "bad", start: -1, end: 0), WordSegment(word: "bad", start: 2, end: 1),
                        WordSegment(word: "bad", start: .nan, end: 1)] {
            let result = TranscriptParagraphTiming.attach(paragraphs: ["bad"], transcript: "bad", words: [invalid], duration: 10)
            #expect(result.alignment == .unavailable)
            #expect(result.starts == [nil])
        }
    }

    @Test func changedParagraphContentDoesNotClaimExactAlignment() {
        let result = TranscriptParagraphTiming.attach(paragraphs: ["Edited prose"], transcript: "Original prose",
            words: [word("Original", 0), word("prose", 0.5)], duration: 1)
        #expect(result.alignment == .proportionalWords)
    }

    private func word(_ text: String, _ start: Double) -> WordSegment {
        WordSegment(word: text, start: start, end: start + 0.08)
    }
}
