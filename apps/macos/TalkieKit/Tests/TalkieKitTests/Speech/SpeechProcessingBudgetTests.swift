import Foundation
import Testing
@testable import TalkieKit

struct SpeechProcessingBudgetTests {
    @Test func observedColdPreparationDoesNotSpendTheInferenceBudget() {
        // Local native preparation was 279.512 seconds; the old 120-second
        // watchdog declared a healthy compiling model stuck before it finished.
        let preparing = 279.512
        let elapsed = preparing + 10
        #expect(elapsed < SpeechProcessingBudget.watchdogThreshold(preparingSeconds: preparing))
    }

    @Test func warmRequestsKeepTheExistingInferenceDeadline() {
        #expect(SpeechProcessingBudget.watchdogThreshold(preparingSeconds: 0) == 120)
        #expect(121 > SpeechProcessingBudget.watchdogThreshold(preparingSeconds: 0))
    }

    @Test func preparationAndTotalWorkAreStillBounded() {
        #expect(SpeechProcessingBudget.requestSeconds == 720)
        #expect(SpeechProcessingBudget.requestSeconds == SpeechProcessingBudget.preparationSeconds + SpeechProcessingBudget.transcriptionSeconds)
        #expect(SpeechProcessingBudget.watchdogThreshold(preparingSeconds: 600) == 720)
        #expect(601 > SpeechProcessingBudget.watchdogThreshold(preparingSeconds: 601))
        #expect(721 > SpeechProcessingBudget.watchdogThreshold(preparingSeconds: 600))
    }

    @Test func invalidMeasurementsDoNotGrantUnboundedGrace() {
        for value in [-1, Double.nan, .infinity, -.infinity] {
            #expect(SpeechProcessingBudget.watchdogThreshold(preparingSeconds: value) == 120)
        }
    }
}

@MainActor
struct SharedSpeechPreparationTests {
    @Test func overlappingRequestsCountTimeOnlyOnceAndStaleFinishesAreIgnored() {
        let clock = PreparationTestClock()
        let state = SharedSpeechPreparation(now: { clock.seconds })
        let a = state.begin()
        clock.seconds = 10
        let b = state.begin()
        clock.seconds = 20
        #expect(state.isPreparing && state.totalPreparationSeconds == 20)
        state.finish(a)
        clock.seconds = 30
        #expect(state.isPreparing && state.totalPreparationSeconds == 30)
        state.finish(b)
        clock.seconds = 50
        #expect(!state.isPreparing && state.totalPreparationSeconds == 30)
        let next = state.begin()
        state.finish(a) // A callback from an old operation cannot stop this one.
        clock.seconds = 60
        #expect(state.isPreparing && state.totalPreparationSeconds == 40)
        state.finish(next)
        #expect(!state.isPreparing && state.totalPreparationSeconds == 40)
    }

    @Test func onlyPreparationDuringTheCurrentCaptureReceivesGrace() {
        let clock = PreparationTestClock()
        let state = SharedSpeechPreparation(now: { clock.seconds })
        let a = state.begin()
        clock.seconds = 100
        let captureBaseline = state.totalPreparationSeconds
        clock.seconds = 150
        state.finish(a)
        #expect(state.totalPreparationSeconds - captureBaseline == 50)
        #expect(SpeechProcessingBudget.watchdogThreshold(preparingSeconds: state.totalPreparationSeconds - captureBaseline) == 170)
    }
}

@MainActor private final class PreparationTestClock { var seconds: TimeInterval = 0 }
