//
//  MeetingDetectionTests.swift
//  TalkieKitTests
//
//  TLK-039 M4: classification, debounce, and the auto-stop bound.
//  Every test drives time explicitly through snapshot dates — no sleeps,
//  no CoreAudio, no wall clock.
//

import XCTest
@testable import TalkieKit

final class MeetingDetectionTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let catalog = MeetingAppCatalog.default

    // MARK: - Helpers

    private func snapshot(_ offset: TimeInterval,
                          micInUse: Bool = true,
                          processes: [MeetingAudioProcessSample],
                          running: Set<String> = [],
                          executables: Set<String> = []) -> MeetingSignalSnapshot {
        MeetingSignalSnapshot(at: t0.addingTimeInterval(offset),
                              micInUse: micInUse,
                              audioProcesses: processes,
                              runningBundleIDs: running,
                              runningExecutableNames: executables)
    }

    private func process(_ bundleID: String,
                         pid: Int32 = 100,
                         input: Bool = true,
                         output: Bool = false) -> MeetingAudioProcessSample {
        MeetingAudioProcessSample(bundleID: bundleID, pid: pid,
                                  isRunningInput: input, isRunningOutput: output)
    }

    // MARK: - Classification

    func testZoomHoldingMicIsStrong() {
        let candidates = catalog.classify(snapshot(0, processes: [process("us.zoom.xos")]))
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0].bundleID, "us.zoom.xos")
        XCTAssertEqual(candidates[0].confidence, .strong)
        XCTAssertEqual(candidates[0].kind, .dedicated)
    }

    func testZoomWithCptHostIsConfirmed() {
        let candidates = catalog.classify(
            snapshot(0, processes: [process("us.zoom.xos")], executables: ["CptHost"]))
        XCTAssertEqual(candidates[0].confidence, .confirmed)
        XCTAssertTrue(candidates[0].evidence.contains { $0.contains("in-call helper") })
    }

    func testBrowserHoldingMicIsPossibleAndUpgradesWithOutput() {
        let quiet = catalog.classify(snapshot(0, processes: [process("com.google.Chrome")]))
        XCTAssertEqual(quiet[0].confidence, .possible)

        let loud = catalog.classify(snapshot(0, processes: [
            process("com.google.Chrome", pid: 1, input: true, output: true),
        ]))
        XCTAssertEqual(loud[0].confidence, .likely)
    }

    /// FINDINGS 13: Chrome's audio helper carries a derived bundle ID; it must
    /// still resolve to Chrome so the tap scope and the prompt name the app.
    func testChromeHelperResolvesToChrome() {
        let candidates = catalog.classify(snapshot(0, processes: [
            process("com.google.Chrome.helper", pid: 7, input: true, output: true),
        ]))
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0].bundleID, "com.google.Chrome")
        XCTAssertEqual(candidates[0].displayName, "Google Chrome")
        XCTAssertEqual(candidates[0].confidence, .likely)
    }

    /// `com.microsoft.teams2` also contains `com.microsoft.teams`; longest match
    /// must win or Teams reports itself as the classic client.
    func testLongestBundleIDMatchWins() {
        XCTAssertEqual(catalog.descriptor(forBundleID: "com.microsoft.teams2")?.displayName,
                       "Microsoft Teams")
        XCTAssertEqual(catalog.descriptor(forBundleID: "com.microsoft.teams")?.displayName,
                       "Microsoft Teams (classic)")
    }

    func testAppNotHoldingMicIsNotACandidate() {
        // Zoom launched and playing a notification sound is not a meeting.
        let candidates = catalog.classify(snapshot(
            0, micInUse: false,
            processes: [process("us.zoom.xos", input: false, output: true)]))
        XCTAssertTrue(candidates.isEmpty)
    }

    func testUnknownAppHoldingMicIsNotACandidate() {
        let candidates = catalog.classify(snapshot(0, processes: [process("com.apple.Music")]))
        XCTAssertTrue(candidates.isEmpty)
    }

    func testCandidatesAreOrderedByConfidenceThenBundleID() {
        let candidates = catalog.classify(snapshot(0, processes: [
            process("com.google.Chrome", pid: 2),
            process("us.zoom.xos", pid: 1),
        ]))
        XCTAssertEqual(candidates.map(\.bundleID), ["us.zoom.xos", "com.google.Chrome"])
    }

    // MARK: - Start debounce

    func testCandidateNeedsToPersistThroughTheDebounce() {
        var machine = MeetingSignalStateMachine(catalog: catalog)
        let zoom = [process("us.zoom.xos")]

        XCTAssertTrue(machine.ingest(snapshot(0, processes: zoom)).isEmpty)
        XCTAssertTrue(machine.ingest(snapshot(1, processes: zoom)).isEmpty)
        XCTAssertTrue(machine.ingest(snapshot(2.9, processes: zoom)).isEmpty)
        XCTAssertNotNil(machine.pending)

        let events = machine.ingest(snapshot(3, processes: zoom))
        guard case .candidateStarted(let candidate)? = events.first else {
            return XCTFail("expected a start event at the debounce bound, got \(events)")
        }
        XCTAssertEqual(candidate.bundleID, "us.zoom.xos")
        // Detection time is when the signal first appeared, not when it cleared.
        XCTAssertEqual(candidate.detectedAt, t0)
        XCTAssertNil(machine.pending)
        XCTAssertEqual(machine.active?.bundleID, "us.zoom.xos")
    }

    func testBriefMicGrabNeverPrompts() {
        var machine = MeetingSignalStateMachine(catalog: catalog)
        XCTAssertTrue(machine.ingest(snapshot(0, processes: [process("us.zoom.xos")])).isEmpty)
        XCTAssertTrue(machine.ingest(snapshot(1, processes: [])).isEmpty)
        XCTAssertTrue(machine.ingest(snapshot(5, processes: [])).isEmpty)
        XCTAssertNil(machine.active)
        XCTAssertNil(machine.pending)
    }

    func testSwitchingAppsRestartsTheDebounce() {
        var machine = MeetingSignalStateMachine(catalog: catalog)
        _ = machine.ingest(snapshot(0, processes: [process("us.zoom.xos")]))
        _ = machine.ingest(snapshot(2, processes: [process("com.google.Chrome")]))
        // 2 s in on Chrome at t=4 — not yet 3 s from Chrome's first sighting.
        XCTAssertTrue(machine.ingest(snapshot(4, processes: [process("com.google.Chrome")])).isEmpty)
        let events = machine.ingest(snapshot(5, processes: [process("com.google.Chrome")]))
        guard case .candidateStarted(let candidate)? = events.first else {
            return XCTFail("expected Chrome to start at t=5, got \(events)")
        }
        XCTAssertEqual(candidate.bundleID, "com.google.Chrome")
    }

    func testConfidenceSeenDuringDebounceSurvivesIntoTheStartEvent() {
        var machine = MeetingSignalStateMachine(catalog: catalog)
        _ = machine.ingest(snapshot(0, processes: [process("us.zoom.xos")]))
        _ = machine.ingest(snapshot(1, processes: [process("us.zoom.xos")], executables: ["CptHost"]))
        let events = machine.ingest(snapshot(3, processes: [process("us.zoom.xos")]))
        guard case .candidateStarted(let candidate)? = events.first else {
            return XCTFail("expected a start event, got \(events)")
        }
        XCTAssertEqual(candidate.confidence, .confirmed)
    }

    func testActiveCandidateUpgradesWithoutRestarting() {
        var machine = MeetingSignalStateMachine(catalog: catalog)
        for offset in [0.0, 1.0, 3.0] {
            _ = machine.ingest(snapshot(offset, processes: [process("us.zoom.xos")]))
        }
        let events = machine.ingest(
            snapshot(4, processes: [process("us.zoom.xos")], executables: ["CptHost"]))
        guard case .candidateUpgraded(let candidate)? = events.first else {
            return XCTFail("expected an upgrade, got \(events)")
        }
        XCTAssertEqual(candidate.confidence, .confirmed)
        XCTAssertEqual(candidate.id, machine.active?.id, "an upgrade must not mint a new candidate")
    }

    func testSecondAppDoesNotStartWhileOneIsActive() {
        var machine = MeetingSignalStateMachine(catalog: catalog)
        for offset in [0.0, 3.0] {
            _ = machine.ingest(snapshot(offset, processes: [process("us.zoom.xos")]))
        }
        for offset in [4.0, 8.0, 12.0] {
            let events = machine.ingest(snapshot(offset, processes: [
                process("us.zoom.xos", pid: 1),
                process("com.google.Chrome", pid: 2),
            ]))
            XCTAssertTrue(events.isEmpty, "no second start while Zoom is active (t=\(offset))")
        }
        XCTAssertEqual(machine.active?.bundleID, "us.zoom.xos")
    }

    // MARK: - End debounce

    func testEndRequiresTheFullEndDebounce() {
        var machine = MeetingSignalStateMachine(catalog: catalog)
        for offset in [0.0, 3.0] {
            _ = machine.ingest(snapshot(offset, processes: [process("us.zoom.xos")]))
        }
        XCTAssertTrue(machine.ingest(snapshot(4, processes: [])).isEmpty)
        XCTAssertTrue(machine.ingest(snapshot(10, processes: [])).isEmpty)
        XCTAssertNotNil(machine.active, "still active before the 8 s end debounce elapses")

        let events = machine.ingest(snapshot(12, processes: []))
        guard case .candidateEnded(let end)? = events.first else {
            return XCTFail("expected an end event, got \(events)")
        }
        XCTAssertEqual(end.signalLostAt, t0.addingTimeInterval(4))
        XCTAssertEqual(end.endedAt, t0.addingTimeInterval(12))
        XCTAssertNil(machine.active)
        XCTAssertEqual(machine.lastEnded, end)
    }

    /// A device switch or tap rebind drops the mic for a beat. The meeting is
    /// not over, and the end debounce must restart from scratch.
    func testSignalReturningResetsTheEndDebounce() {
        var machine = MeetingSignalStateMachine(catalog: catalog)
        for offset in [0.0, 3.0] {
            _ = machine.ingest(snapshot(offset, processes: [process("us.zoom.xos")]))
        }
        _ = machine.ingest(snapshot(4, processes: []))
        _ = machine.ingest(snapshot(9, processes: []))
        XCTAssertNotNil(machine.signalLostSince)

        _ = machine.ingest(snapshot(10, processes: [process("us.zoom.xos")]))
        XCTAssertNil(machine.signalLostSince)
        XCTAssertNotNil(machine.active)

        // The clock restarts: 7 s of loss is not enough.
        _ = machine.ingest(snapshot(11, processes: []))
        XCTAssertTrue(machine.ingest(snapshot(18, processes: [])).isEmpty)
        XCTAssertNotNil(machine.active)
        XCTAssertFalse(machine.ingest(snapshot(19, processes: [])).isEmpty)
    }

    /// Muting in a meeting client keeps the input stream open, so a mute must
    /// not read as an end.
    func testMutedMeetingKeepsTheCandidateAlive() {
        var machine = MeetingSignalStateMachine(catalog: catalog)
        for offset in [0.0, 3.0] {
            _ = machine.ingest(snapshot(offset, processes: [process("us.zoom.xos")]))
        }
        for offset in [10.0, 60.0, 600.0] {
            let events = machine.ingest(snapshot(
                offset, micInUse: true,
                processes: [process("us.zoom.xos", input: true, output: true)]))
            XCTAssertTrue(events.filter { if case .candidateEnded = $0 { return true }; return false }.isEmpty)
        }
        XCTAssertNotNil(machine.active)
    }

    func testResetDropsActiveWithoutEmittingAnEnd() {
        var machine = MeetingSignalStateMachine(catalog: catalog)
        for offset in [0.0, 3.0] {
            _ = machine.ingest(snapshot(offset, processes: [process("us.zoom.xos")]))
        }
        machine.reset()
        XCTAssertNil(machine.active)
        XCTAssertNil(machine.lastEnded)
    }

    func testMinimumConfidenceFiltersBrowsers() {
        var machine = MeetingSignalStateMachine(
            catalog: catalog,
            configuration: .init(minimumConfidence: .strong))
        for offset in [0.0, 3.0, 6.0] {
            XCTAssertTrue(machine.ingest(snapshot(offset, processes: [process("com.google.Chrome")])).isEmpty)
        }
        XCTAssertNil(machine.active)
    }

    // MARK: - Auto-stop

    private func end(at offset: TimeInterval, bundleID: String = "us.zoom.xos") -> MeetingSignalEnd {
        let candidate = MeetingSignalCandidate(
            bundleID: bundleID,
            displayName: "Zoom",
            kind: .dedicated,
            confidence: .confirmed,
            evidence: [],
            tapBundleIDs: [bundleID],
            detectedAt: t0)
        return MeetingSignalEnd(candidate: candidate,
                                signalLostAt: t0.addingTimeInterval(offset - 8),
                                endedAt: t0.addingTimeInterval(offset))
    }

    /// Silence defaults to "both feeds have been quiet for an hour", so a test
    /// that is about the bound only has to talk about the bound. Tests that are
    /// about the silence gate pass their own numbers.
    private func autoStopInput(isRecording: Bool = true,
                               scope: [String] = ["us.zoom.xos"],
                               end: MeetingSignalEnd?,
                               resumed: Bool = false,
                               snoozedEndKey: String? = nil,
                               micSilence: TimeInterval? = 3_600,
                               systemSilence: TimeInterval? = 3_600,
                               now: TimeInterval) -> MeetingAutoStopEvaluator.Input {
        MeetingAutoStopEvaluator.Input(isRecording: isRecording,
                                       recordingScopeBundleIDs: scope,
                                       end: end,
                                       signalResumed: resumed,
                                       snoozedEndKey: snoozedEndKey,
                                       secondsSinceMicActivity: micSilence,
                                       secondsSinceSystemActivity: systemSilence,
                                       now: t0.addingTimeInterval(now))
    }

    /// The spec's bound is ten minutes with silence on both feeds
    /// (`tlk-039-meeting-note-taker.md:378-383`); the day-2 plan's two minutes
    /// lost. This test is the record of that resolution.
    func testDefaultBoundIsTheSpecsTenMinutes() {
        XCTAssertEqual(MeetingAutoStopEvaluator.defaultBoundSeconds, 600)
        XCTAssertEqual(MeetingAutoStopEvaluator().bound, 600)
        // Still configurable down to the plan's value and up to a quarter hour.
        XCTAssertTrue(MeetingDetectionSettings.autoStopBoundRange.contains(120))
        XCTAssertTrue(MeetingDetectionSettings.autoStopBoundRange.contains(600))
    }

    func testAutoStopWaitsTheFullBound() {
        let evaluator = MeetingAutoStopEvaluator()
        let ended = end(at: 100)

        guard case .armed(let dueAt, let remaining) =
                evaluator.evaluate(autoStopInput(end: ended, now: 400)) else {
            return XCTFail("expected armed 300 s into the bound")
        }
        XCTAssertEqual(dueAt, t0.addingTimeInterval(700))
        XCTAssertEqual(remaining, 300, accuracy: 0.001)

        // One second short of the bound is still not a stop.
        if case .stop = evaluator.evaluate(autoStopInput(end: ended, now: 699)) {
            XCTFail("auto-stop fired before the bound elapsed")
        }
        guard case .stop(let stopped) = evaluator.evaluate(autoStopInput(end: ended, now: 700)) else {
            return XCTFail("expected a stop at the bound")
        }
        XCTAssertEqual(stopped, ended)
    }

    // MARK: - Silence gate (review B4)

    /// The bound is necessary, not sufficient. A meeting that moved off Zoom
    /// and into the room keeps the mic feed live, and that must keep the
    /// recording alive however long the end signal has been held.
    func testAudibleMicHoldsAutoStopOffPastTheBound() {
        let evaluator = MeetingAutoStopEvaluator()
        let ended = end(at: 100)

        guard case .armed(let dueAt, _) = evaluator.evaluate(
            autoStopInput(end: ended, micSilence: 0, now: 10_000)) else {
            return XCTFail("someone still talking must not auto-stop, however old the end signal")
        }
        // The mic has to be quiet for the whole silence window from now.
        XCTAssertEqual(dueAt, t0.addingTimeInterval(10_000 + evaluator.silenceWindow))
    }

    /// The same for the far side of the call: the meeting app let go of the mic
    /// but system audio is still playing the conversation.
    func testAudibleSystemAudioHoldsAutoStopOffPastTheBound() {
        let evaluator = MeetingAutoStopEvaluator()
        guard case .armed = evaluator.evaluate(
            autoStopInput(end: end(at: 100), systemSilence: 0, now: 10_000)) else {
            return XCTFail("audible system audio must hold auto-stop off")
        }
    }

    /// Both clauses have to be satisfied at once: an elapsed bound with a feed
    /// that has been quiet for less than the window is not a stop.
    func testPartialSilenceDoesNotSatisfyTheGate() {
        let evaluator = MeetingAutoStopEvaluator()
        let ended = end(at: 100)
        let halfWindow = evaluator.silenceWindow / 2

        if case .stop = evaluator.evaluate(
            autoStopInput(end: ended, micSilence: halfWindow, now: 1_000)) {
            XCTFail("half a silence window is not sustained silence")
        }
        guard case .stop = evaluator.evaluate(
            autoStopInput(end: ended, micSilence: evaluator.silenceWindow, now: 1_000)) else {
            return XCTFail("a full silence window on both feeds past the bound is a stop")
        }
    }

    /// Any audible packet restarts the whole window rather than resuming a
    /// part-served one.
    func testActivityRestartsTheSilenceCountdown() {
        let evaluator = MeetingAutoStopEvaluator()
        let ended = end(at: 100)

        // Silent long enough, past the bound: this would stop.
        guard case .stop = evaluator.evaluate(
            autoStopInput(end: ended, micSilence: evaluator.silenceWindow, now: 1_000)) else {
            return XCTFail("precondition: silence past the bound stops")
        }
        // A packet arrives. One second later the gate is not nearly satisfied.
        guard case .armed(_, let remaining) = evaluator.evaluate(
            autoStopInput(end: ended, micSilence: 1, now: 1_001)) else {
            return XCTFail("a packet must re-arm rather than stop")
        }
        XCTAssertEqual(remaining, evaluator.silenceWindow - 1, accuracy: 0.001)
    }

    /// An unmeasured feed is not a silent feed. Auto-stop fires on evidence,
    /// never on the absence of it.
    func testUnmeasurableFeedHoldsAutoStopOff() {
        let evaluator = MeetingAutoStopEvaluator()
        let ended = end(at: 100)
        XCTAssertEqual(evaluator.evaluate(autoStopInput(end: ended, micSilence: nil, now: 10_000)),
                       .waitingForSilence(end: ended))
        XCTAssertEqual(evaluator.evaluate(autoStopInput(end: ended, systemSilence: nil, now: 10_000)),
                       .waitingForSilence(end: ended))
    }

    /// Silence is never a reason to stop on its own — the guards still run
    /// first, and there still has to be an end signal.
    func testSilenceAloneNeverStops() {
        let evaluator = MeetingAutoStopEvaluator()
        XCTAssertEqual(
            evaluator.evaluate(autoStopInput(end: nil, micSilence: 100_000,
                                             systemSilence: 100_000, now: 100_000)),
            .idle)
        XCTAssertEqual(
            evaluator.evaluate(autoStopInput(scope: [], end: end(at: 100), now: 10_000)),
            .idle)
    }

    func testSilenceWindowIsClampedAwayFromZero() {
        XCTAssertEqual(MeetingAutoStopEvaluator(silenceWindow: 0).silenceWindow, 1)
        XCTAssertEqual(MeetingAutoStopEvaluator(silenceWindow: -5).silenceWindow, 1)
    }

    func testAutoStopNeverFiresWithoutAnEndSignal() {
        let evaluator = MeetingAutoStopEvaluator()
        XCTAssertEqual(evaluator.evaluate(autoStopInput(end: nil, now: 100_000)), .idle)
    }

    func testAutoStopIsCancelledWhenTheSignalResumes() {
        let evaluator = MeetingAutoStopEvaluator()
        XCTAssertEqual(
            evaluator.evaluate(autoStopInput(end: end(at: 100), resumed: true, now: 500)),
            .idle)
    }

    func testAutoStopIgnoresSessionsScopedToAnotherApp() {
        let evaluator = MeetingAutoStopEvaluator()
        XCTAssertEqual(
            evaluator.evaluate(autoStopInput(scope: ["com.google.Chrome"], end: end(at: 100), now: 500)),
            .idle)
    }

    /// A global tap is not attributable to one app, so no end signal may stop it.
    func testAutoStopIgnoresGlobalScope() {
        let evaluator = MeetingAutoStopEvaluator()
        XCTAssertEqual(evaluator.evaluate(autoStopInput(scope: [], end: end(at: 100), now: 500)), .idle)
    }

    func testAutoStopDoesNothingWhenNotRecording() {
        let evaluator = MeetingAutoStopEvaluator()
        XCTAssertEqual(
            evaluator.evaluate(autoStopInput(isRecording: false, end: end(at: 100), now: 500)),
            .idle)
    }

    func testScopeMatchTolerantOfHelperBundleIDs() {
        let candidate = MeetingSignalCandidate(
            bundleID: "com.google.Chrome", displayName: "Google Chrome", kind: .browser,
            confidence: .likely, evidence: [], tapBundleIDs: ["com.google.Chrome"], detectedAt: t0)
        XCTAssertTrue(MeetingAutoStopEvaluator.scope(["com.google.Chrome.helper"], covers: candidate))
        XCTAssertFalse(MeetingAutoStopEvaluator.scope(["us.zoom.xos"], covers: candidate))
    }

    // MARK: - Snooze ("Keep recording", review B1)

    /// The whole point of the button: after keeping, the bound may elapse many
    /// times over and the session must still be recording.
    func testSnoozeStopsTheBoundFromEverFiringForThatEndSignal() {
        let evaluator = MeetingAutoStopEvaluator()
        let ended = end(at: 100)
        let key = MeetingAutoStopEvaluator.endKey(for: ended)

        guard case .snoozed(let held) =
                evaluator.evaluate(autoStopInput(end: ended, snoozedEndKey: key, now: 160)) else {
            return XCTFail("expected a snooze inside the bound")
        }
        XCTAssertEqual(held, ended)

        // Well past the bound, and an hour past it, is still not a stop.
        XCTAssertEqual(evaluator.evaluate(autoStopInput(end: ended, snoozedEndKey: key, now: 221)),
                       .snoozed(end: ended))
        XCTAssertEqual(evaluator.evaluate(autoStopInput(end: ended, snoozedEndKey: key, now: 3_700)),
                       .snoozed(end: ended))
    }

    /// Re-arming needs a NEW end cycle: the meeting resumed and ended again, so
    /// the key the user answered no longer describes the held end signal.
    func testANewEndCycleReArmsAfterASnooze() {
        let evaluator = MeetingAutoStopEvaluator()
        let first = end(at: 100)
        let staleKey = MeetingAutoStopEvaluator.endKey(for: first)
        let second = end(at: 900)

        XCTAssertNotEqual(staleKey, MeetingAutoStopEvaluator.endKey(for: second))
        guard case .armed = evaluator.evaluate(
            autoStopInput(end: second, snoozedEndKey: staleKey, now: 960)) else {
            return XCTFail("a new end signal must arm again despite the old snooze")
        }
        guard case .stop(let stopped) = evaluator.evaluate(
            autoStopInput(end: second, snoozedEndKey: staleKey, now: 1_500)) else {
            return XCTFail("expected the new cycle to reach the bound")
        }
        XCTAssertEqual(stopped, second)
    }

    /// A snooze is not a licence to stop a session the evaluator would have
    /// left alone anyway — the scope guards still run first.
    func testSnoozeDoesNotOverrideTheIdleGuards() {
        let evaluator = MeetingAutoStopEvaluator()
        let ended = end(at: 100)
        let key = MeetingAutoStopEvaluator.endKey(for: ended)
        XCTAssertEqual(
            evaluator.evaluate(autoStopInput(isRecording: false, end: ended, snoozedEndKey: key, now: 500)),
            .idle)
        XCTAssertEqual(
            evaluator.evaluate(autoStopInput(scope: [], end: ended, snoozedEndKey: key, now: 500)),
            .idle)
        XCTAssertEqual(
            evaluator.evaluate(autoStopInput(scope: ["com.google.Chrome"], end: ended,
                                             snoozedEndKey: key, now: 500)),
            .idle)
    }

    /// An unrelated key (a snooze from an earlier session) must not disarm the
    /// current countdown.
    func testUnrelatedSnoozeKeyIsIgnored() {
        let evaluator = MeetingAutoStopEvaluator()
        let ended = end(at: 100)
        guard case .stop = evaluator.evaluate(
            autoStopInput(end: ended, snoozedEndKey: "us.zoom.xos#0@0", now: 1_000)) else {
            return XCTFail("a foreign snooze key must not hold auto-stop off")
        }
    }

    func testEndKeyIdentifiesTheCandidateAndTheEndInstant() {
        let ended = end(at: 100)
        XCTAssertEqual(MeetingAutoStopEvaluator.endKey(for: ended),
                       "\(ended.candidate.id)@\(ended.endedAt.timeIntervalSince1970)")
        XCTAssertNotEqual(MeetingAutoStopEvaluator.endKey(for: ended),
                          MeetingAutoStopEvaluator.endKey(for: end(at: 101)))
    }

    /// The report carries the snooze so the settings surface can stop showing a
    /// countdown that is not running, and older reports still decode.
    func testAutoStopStateCarriesTheSnoozeAndDecodesWithoutIt() throws {
        let snoozed = MeetingAutoStopState(armed: false, boundSeconds: 120, snoozedEndKey: "k")
        XCTAssertTrue(snoozed.isSnoozed)
        XCTAssertFalse(MeetingAutoStopState(armed: true, boundSeconds: 120).isSnoozed)

        let legacy = Data(#"{"armed":false,"boundSeconds":120}"#.utf8)
        let decoded = try JSONDecoder().decode(MeetingAutoStopState.self, from: legacy)
        XCTAssertNil(decoded.snoozedEndKey)
    }

    func testBoundIsClampedAwayFromZero() {
        XCTAssertEqual(MeetingAutoStopEvaluator(bound: 0).bound, 1)
        XCTAssertEqual(MeetingAutoStopEvaluator(bound: -30).bound, 1)
    }

    // MARK: - Feed activity tracking (review B4)

    /// Level, not packet arrival, is what "silence" means. Room tone below the
    /// threshold still counts as a delivered packet, so the feed is live and
    /// silent at the same time — which is exactly the state auto-stop needs to
    /// be able to see.
    func testTrackerSeparatesDeliveryFromAudibility() {
        var tracker = MeetingFeedActivityTracker()
        tracker.note(rms: MeetingFeedActivityTracker.defaultRMSThreshold / 10, at: t0)
        XCTAssertEqual(tracker.lastPacketAt, t0)
        XCTAssertEqual(tracker.lastRMS, MeetingFeedActivityTracker.defaultRMSThreshold / 10)
        XCTAssertNil(tracker.lastActivityAt, "room tone is not activity")

        tracker.note(rms: 0.2, at: t0.addingTimeInterval(5))
        XCTAssertEqual(tracker.lastActivityAt, t0.addingTimeInterval(5))
    }

    /// A feed that never delivered anything has been silent for the whole
    /// session. Answering "unknown" instead would leave the commonest auto-stop
    /// case — the meeting app quit, so the tap has no process to bind to —
    /// permanently unable to satisfy the gate.
    func testNeverActiveFeedIsSilentSinceTheSessionStarted() {
        let tracker = MeetingFeedActivityTracker()
        let now = t0.addingTimeInterval(600)
        XCTAssertEqual(tracker.secondsSinceActivity(now: now, sessionStart: t0), 600)
        XCTAssertEqual(tracker.secondsSincePacket(now: now, sessionStart: t0), 600)
    }

    func testSilenceIsMeasuredFromTheLastAudiblePacket() {
        var tracker = MeetingFeedActivityTracker()
        tracker.note(rms: 0.3, at: t0.addingTimeInterval(100))
        // Delivery continues, but nothing audible.
        tracker.notePacket(at: t0.addingTimeInterval(160))
        let now = t0.addingTimeInterval(200)
        XCTAssertEqual(tracker.secondsSinceActivity(now: now, sessionStart: t0), 100)
        XCTAssertEqual(tracker.secondsSincePacket(now: now, sessionStart: t0), 40)
    }

    /// An unmeasured packet is delivery evidence only — it must never hold
    /// auto-stop off by pretending to be sound.
    func testUnmeasuredPacketIsNeverActivity() {
        var tracker = MeetingFeedActivityTracker()
        tracker.notePacket(at: t0)
        XCTAssertNil(tracker.lastActivityAt)
        XCTAssertNil(tracker.lastRMS, "unmeasured packets must not invent a level")
    }

#if os(macOS)
    func testStatusJSONDecodesWithoutRMSThenWithRMS() throws {
        let legacy = """
        {"state":"recording","paused":false,"micPacketCount":12,"tapPacketCount":8}
        """
        let decoded = try JSONDecoder().decode(MeetingCaptureStatus.self, from: Data(legacy.utf8))
        XCTAssertNil(decoded.micRMS)
        XCTAssertNil(decoded.systemRMS)

        var status = MeetingCaptureStatus(state: "recording")
        status.micRMS = 0.12
        status.systemRMS = 0.04
        let data = try JSONEncoder().encode(status)
        let roundTrip = try JSONDecoder().decode(MeetingCaptureStatus.self, from: data)
        XCTAssertEqual(roundTrip.micRMS, 0.12)
        XCTAssertEqual(roundTrip.systemRMS, 0.04)
    }
#endif

    // MARK: - Report payload

    func testReportRoundTripsThroughISO8601JSON() throws {
        let report = MeetingSignalReport(
            enabled: true, available: true, micInUse: true,
            lastEvaluatedAt: t0,
            startDebounceSeconds: 3, endDebounceSeconds: 8,
            candidate: MeetingSignalCandidate(
                bundleID: "us.zoom.xos", displayName: "Zoom", kind: .dedicated,
                confidence: .confirmed, evidence: ["Zoom is using the microphone"],
                tapBundleIDs: ["us.zoom.xos"], detectedAt: t0),
            pending: nil,
            lastEnded: nil,
            autoStop: MeetingAutoStopState(armed: false, boundSeconds: 120),
            knownApps: MeetingAppCatalog.default.descriptors,
            recentEvents: [MeetingSignalEventRecord(
                kind: .started, at: t0, bundleID: "us.zoom.xos",
                displayName: "Zoom", confidence: .confirmed)])

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(MeetingSignalReport.self,
                                         from: encoder.encode(report))
        XCTAssertEqual(decoded, report)
    }
}
