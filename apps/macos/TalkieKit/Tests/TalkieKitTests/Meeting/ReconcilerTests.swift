import Foundation
import XCTest
@testable import TalkieKit

/// TLK-039 Lane A: the recovery matrix. Every case here is a crash window the
/// spec's durability ladder names — manifest without row, row without manifest,
/// committed file the manifest never saw, dead lease, unfinished promotion,
/// durable node output the graph never advanced past.
final class MeetingReconcilerTests: XCTestCase {

    private let deadPID: Int32 = 0x7FFF_FFFE
    private lazy var nothingIsRunning: @Sendable (Int32) -> Bool = { _ in false }
    private lazy var everythingIsRunning: @Sendable (Int32) -> Bool = { _ in true }

    private func input(_ scratch: MeetingScratch,
                       manifest: MeetingManifest?,
                       lease: MeetingSessionLease? = nil,
                       processingRun: MeetingProcessingRun? = nil,
                       sidecarAnnotationFeeds: Set<MeetingFeedRole> = [],
                       processRunning: Bool = false) -> MeetingReconciliationInput {
        MeetingReconciliationInput(
            layout: scratch.layout,
            manifest: manifest,
            lease: lease,
            artifacts: MeetingSessionArtifacts.scan(layout: scratch.layout),
            processingRun: processingRun,
            sidecarAnnotationFeeds: sidecarAnnotationFeeds,
            now: Date(timeIntervalSince1970: 2_000_000),
            isProcessRunning: processRunning ? everythingIsRunning : nothingIsRunning
        )
    }

    private func lease(ageSeconds: TimeInterval) -> MeetingSessionLease {
        MeetingSessionLease(ownerPID: deadPID, ownerBundleID: "to.talkie.app.agent",
                            heartbeatAt: Date(timeIntervalSince1970: 2_000_000 - ageSeconds))
    }

    /// A manifest describing `count` committed 30 s segments on one feed.
    private func manifestWithSegments(_ scratch: MeetingScratch, count: Int,
                                      feed: MeetingFeedRole = .localMic,
                                      state: MeetingSessionState = .recording) throws -> MeetingManifest {
        var manifest = makeMeetingTestManifest(sessionID: scratch.sessionID, state: state)
        manifest.clockRuns = [MeetingClockRun(id: 1, feed: feed, deviceName: "Yeti", deviceUID: "yeti",
                                              sampleRate: 48_000, channelCount: 1,
                                              firstHostSeconds: 100, firstSampleTime: 0,
                                              lastHostSeconds: 100 + Double(count) * 30,
                                              lastSampleTime: 0)]
        for index in 0..<count {
            // Frame counts are kept small on purpose: the host-time span is what
            // drives the recovered duration, and 18 real 30 s WAVs is 17 MB of
            // test I/O for no extra coverage.
            let url = try writeMeetingCommittedSegmentFile(layout: scratch.layout, feed: feed,
                                                    index: index, frameCount: 1_600)
            manifest.segments.append(MeetingCommittedSegment(
                feed: feed, index: index, filename: url.lastPathComponent,
                frameCount: 1_600, byteCount: DurableFile.fileSize(of: url), clockRunID: 1,
                firstHostSeconds: 100 + Double(index) * 30,
                lastHostSeconds: 100 + Double(index + 1) * 30))
        }
        return manifest
    }

    // MARK: - Live session

    func testLiveLeaseMeansHandsOff() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 2)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe())

        let plan = reconciler.plan(input(scratch, manifest: manifest,
                                         lease: lease(ageSeconds: 2), processRunning: true))

        XCTAssertTrue(plan.isSessionLive)
        XCTAssertTrue(plan.actions.isEmpty, "recovery must never touch a session someone is still recording")
    }

    func testDeadLeaseIsReleasedAndTheSessionFinalized() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 2)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID]))

        // PID gone.
        let plan = reconciler.plan(input(scratch, manifest: manifest, lease: lease(ageSeconds: 2)))
        XCTAssertFalse(plan.isSessionLive)
        XCTAssertTrue(plan.actions.contains(.releaseStaleLease(sessionID: scratch.sessionID, ownerPID: deadPID)))
        XCTAssertTrue(plan.actions.contains(.finalizeRecovered(sessionID: scratch.sessionID,
                                                               outcome: .interrupted,
                                                               recoveredDuration: 60)))

        // A stale heartbeat is not recovery authority while the PID still
        // exists. The lifetime advisory guard is the exclusive mutation fence.
        let stale = reconciler.plan(input(scratch, manifest: manifest,
                                          lease: lease(ageSeconds: MeetingSessionLease.staleAfter + 5),
                                          processRunning: true))
        XCTAssertTrue(stale.isSessionLive)
        XCTAssertTrue(stale.actions.isEmpty)
    }

    // MARK: - Manifest / row mismatches

    func testManifestWithoutRowCreatesTheRow() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 3)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe())

        let plan = reconciler.plan(input(scratch, manifest: manifest))

        XCTAssertTrue(plan.actions.contains(.createRow(sessionID: scratch.sessionID,
                                                       outcome: .interrupted,
                                                       recoveredDuration: 90)))
    }

    func testRowWithoutADurableManifestIsMarkedDiscardedEmpty() throws {
        let scratch = MeetingScratch()
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: nil))

        XCTAssertEqual(plan.actions.count, 1)
        guard case .markDiscardedEmpty(let sessionID, _) = plan.actions[0] else {
            return XCTFail("expected markDiscardedEmpty, got \(plan.actions)")
        }
        XCTAssertEqual(sessionID, scratch.sessionID)
    }

    func testManifestWithNoCommittedSegmentsIsAlsoDiscardedEmpty() throws {
        let scratch = MeetingScratch()
        let manifest = makeMeetingTestManifest(sessionID: scratch.sessionID)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest))

        XCTAssertTrue(plan.actions.contains { if case .markDiscardedEmpty = $0 { return true }; return false })
        XCTAssertFalse(plan.actions.contains { if case .finalizeRecovered = $0 { return true }; return false })
    }

    func testNothingOnDiskAndNoRowIsANoOp() throws {
        let scratch = MeetingScratch()
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe())

        let plan = reconciler.plan(input(scratch, manifest: nil))

        XCTAssertTrue(plan.isClean)
    }

    // MARK: - Committed file the manifest never saw

    func testCommittedSegmentMissingFromManifestIsAdopted() throws {
        let scratch = MeetingScratch()
        var manifest = try manifestWithSegments(scratch, count: 2)
        // The crash landed between the directory fsync and the manifest rewrite:
        // segment-0002.wav is durable, the manifest never heard about it.
        try writeMeetingCommittedSegmentFile(layout: scratch.layout, feed: .localMic,
                                      index: 2, frameCount: 16_000)
        manifest.state = .recording
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest))

        guard let adopted = plan.actions.compactMap({ action -> [MeetingCommittedSegment]? in
            if case .adoptSegments(_, let segments) = action { return segments }
            return nil
        }).first else {
            return XCTFail("expected adoptSegments, got \(plan.actions)")
        }
        XCTAssertEqual(adopted.count, 1)
        XCTAssertEqual(adopted[0].filename, "segment-0002.wav")
        XCTAssertEqual(adopted[0].frameCount, 16_000)
        XCTAssertEqual(adopted[0].clockRunID, 1)
        // Chained onto the last known segment (100 + 2×30) and one second long.
        XCTAssertEqual(adopted[0].firstHostSeconds, 160, accuracy: 0.001)
        XCTAssertEqual(adopted[0].lastHostSeconds, 161, accuracy: 0.001)
        XCTAssertTrue(plan.actions.contains { if case .finalizeRecovered = $0 { return true }; return false })
    }

    func testAdoptedSegmentsForceFinalizeEvenWhenTracksExist() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 1, state: .finalized)
        try writeMeetingCommittedSegmentFile(layout: scratch.layout, feed: .localMic, index: 1, frameCount: 1_600)
        try writeMeetingFinalizedTrack(layout: scratch.layout, feed: .localMic)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID],
                                                                 withAudioFilename: [scratch.sessionID],
                                                                 canonicals: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest))

        XCTAssertTrue(plan.actions.contains { if case .adoptSegments = $0 { return true }; return false })
        XCTAssertTrue(plan.actions.contains { if case .finalizeRecovered = $0 { return true }; return false },
                      "tracks that predate the adopted audio must be rebuilt")
    }

    func testUncommittedPartialIsQuarantinedAndNeverAdopted() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 1)
        try writeMeetingPartialSegmentFile(layout: scratch.layout, feed: .localMic, index: 1, frameCount: 12_000)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest))

        guard let files = plan.actions.compactMap({ action -> [URL]? in
            if case .quarantinePartials(_, let files) = action { return files }
            return nil
        }).first else {
            return XCTFail("expected quarantinePartials, got \(plan.actions)")
        }
        XCTAssertEqual(files.map(\.lastPathComponent), ["segment-0001.partial"])
        XCTAssertFalse(plan.actions.contains { if case .adoptSegments = $0 { return true }; return false },
                       "a .partial is not committed audio")
    }

    // MARK: - Finalize / promotion

    func testTracksCompleteButCanonicalMissingRerunsPromotionOnly() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 2, state: .finalized)
        try writeMeetingFinalizedTrack(layout: scratch.layout, feed: .localMic)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest))

        XCTAssertTrue(plan.actions.contains(.rerunPromotion(sessionID: scratch.sessionID)))
        XCTAssertFalse(plan.actions.contains { if case .finalizeRecovered = $0 { return true }; return false })
    }

    func testCanonicalPresentButAudioFilenameUnsetSetsIt() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 2, state: .finalized)
        try writeMeetingFinalizedTrack(layout: scratch.layout, feed: .localMic)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID],
                                                                 canonicals: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest))

        XCTAssertEqual(plan.actions, [.setAudioFilename(sessionID: scratch.sessionID,
                                                        filename: "\(scratch.sessionID.uuidString).m4a")])
    }

    func testCompletelyHealthyFinalizedSessionNeedsNothing() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 2, state: .finalized)
        try writeMeetingFinalizedTrack(layout: scratch.layout, feed: .localMic)
        var run = MeetingProcessingRun(sessionID: scratch.sessionID, updatedAt: Date())
        for node in MeetingProcessingNode.allCases { run.nodeStates[node] = .done }
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID],
                                                                 withAudioFilename: [scratch.sessionID],
                                                                 canonicals: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest, processingRun: run))

        XCTAssertTrue(plan.isClean, "a healthy session must reconcile to no actions: \(plan.actions)")
    }

    func testInterruptedSessionWithoutTracksIsFinalizedAsInterrupted() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 18, state: .recording)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest))

        XCTAssertTrue(plan.actions.contains(.finalizeRecovered(sessionID: scratch.sessionID,
                                                               outcome: .interrupted,
                                                               recoveredDuration: 540)))
    }

    func testCrashDuringFinalizeIsRecoveredAsCompletedNotInterrupted() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 2, state: .finalizing)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest))

        XCTAssertTrue(plan.actions.contains(.finalizeRecovered(sessionID: scratch.sessionID,
                                                               outcome: .completed,
                                                               recoveredDuration: 60)),
                      "capture had already stopped; only post-processing was lost")
    }

    func testDiscardedSessionIsLeftAlone() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 1, state: .discarded)
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest))

        XCTAssertTrue(plan.actions.isEmpty)
        XCTAssertTrue(plan.notes.contains { $0.contains("discarded") })
    }

    // MARK: - Pipeline graph

    func testDurableFinalizeOutputAdvancesTheNode() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 2, state: .finalized)
        try writeMeetingFinalizedTrack(layout: scratch.layout, feed: .localMic)
        let run = MeetingProcessingRun(sessionID: scratch.sessionID, updatedAt: Date())
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID],
                                                                 withAudioFilename: [scratch.sessionID],
                                                                 canonicals: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest, processingRun: run))

        XCTAssertTrue(plan.actions.contains(.recommitNode(sessionID: scratch.sessionID,
                                                          node: .finalize, state: .done)))
    }

    func testSidecarAnnotationsAdvanceTheAnnotateNode() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 2, state: .finalized)
        try writeMeetingFinalizedTrack(layout: scratch.layout, feed: .localMic)
        var run = MeetingProcessingRun(sessionID: scratch.sessionID, updatedAt: Date())
        run.nodeStates[.finalize] = .done
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID],
                                                                 withAudioFilename: [scratch.sessionID],
                                                                 canonicals: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest, processingRun: run,
                                         sidecarAnnotationFeeds: [.localMic]))

        XCTAssertTrue(plan.actions.contains(.recommitNode(sessionID: scratch.sessionID,
                                                          node: .annotate, state: .done)))
    }

    func testSubmittedAnnotationWithoutARequestIDIsFlaggedAsPossiblyBilled() throws {
        let scratch = MeetingScratch()
        let manifest = try manifestWithSegments(scratch, count: 2, state: .finalized)
        try writeMeetingFinalizedTrack(layout: scratch.layout, feed: .localMic)
        var run = MeetingProcessingRun(sessionID: scratch.sessionID, updatedAt: Date())
        run.nodeStates[.finalize] = .done
        var job = MeetingAnnotationChildJob(feed: .remoteMix, providerID: "elevenlabs", sourceSHA256: "abc")
        job.state = .running
        run.annotationJobs = [job]
        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID],
                                                                 withAudioFilename: [scratch.sessionID],
                                                                 canonicals: [scratch.sessionID]))

        let plan = reconciler.plan(input(scratch, manifest: manifest, processingRun: run))

        XCTAssertTrue(plan.notes.contains { $0.contains("possibly-billed") })
    }

    // MARK: - Reading from disk

    func testInputReadRecoversFromAnUnreadableManifest() throws {
        let scratch = MeetingScratch()
        try writeMeetingCommittedSegmentFile(layout: scratch.layout, feed: .localMic, index: 0, frameCount: 16_000)
        try Data("not json".utf8).write(to: scratch.layout.manifestURL)

        let read = MeetingReconciliationInput.read(layout: scratch.layout)
        XCTAssertNil(read.manifest)
        XCTAssertEqual(read.artifacts.committedSegments.count, 1)

        let reconciler = MeetingReconciler(probe: StubMeetingObjectProbe(rows: [scratch.sessionID]))
        var probeInput = read
        probeInput.isProcessRunning = nothingIsRunning
        let plan = reconciler.plan(probeInput)

        XCTAssertTrue(plan.actions.contains { if case .adoptSegments = $0 { return true }; return false },
                      "audio on disk must survive a lost manifest")
        XCTAssertTrue(plan.actions.contains { if case .finalizeRecovered = $0 { return true }; return false })
    }
}
