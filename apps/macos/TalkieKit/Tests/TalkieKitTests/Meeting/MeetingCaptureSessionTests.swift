#if os(macOS)
import AVFoundation
import Foundation
import XCTest
@testable import TalkieKit

@available(macOS 14.4, *)
final class MeetingCaptureSessionTests: XCTestCase {
    func testSystemTapStartFailureKeepsMicRecordingAndFinalizesMicOnly() throws {
        let scratch = MeetingScratch()
        let audioDirectory = scratch.root.appendingPathComponent("Audio", isDirectory: true)
        let mic = StubMeetingMicSource()
        let tap = FailingMeetingSystemAudioTap(
            scope: .processes(bundleIDs: ["com.example.meeting"])
        )
        let session = MeetingCaptureSession(
            configuration: .init(
                sessionID: scratch.sessionID,
                meetingRecordingsDirectory: scratch.root,
                audioDirectory: audioDirectory,
                scope: .processes(bundleIDs: ["com.example.meeting"]),
                scopedBundleIDs: ["com.example.meeting"]
            ),
            micSource: mic,
            systemAudioTapFactory: { _ in tap }
        )

        XCTAssertNoThrow(try session.start())
        XCTAssertTrue(session.isRecording)
        XCTAssertTrue(mic.isStarted)
        XCTAssertEqual(tap.startCallCount, 1)

        let recordingManifest = try XCTUnwrap(
            MeetingManifestStore(layout: scratch.layout).load()
        )
        let startLoss = try XCTUnwrap(recordingManifest.events.first {
            $0.kind == .feedLost && $0.feed == .remoteMix
        })
        XCTAssertTrue(startLoss.detail.contains("continuing mic-only"))
        XCTAssertTrue(recordingManifest.feeds.contains {
            $0.feed == .remoteMix && $0.enabled
        }, "the stable two-feed layout stays declared while the system track is lost")

        let degradedStatus = session.status()
        XCTAssertEqual(degradedStatus.state, "recording")
        XCTAssertEqual(degradedStatus.tapBinding, MeetingTapBinding.Phase.lost.rawValue)
        XCTAssertEqual(degradedStatus.tapPacketCount, 0)
        XCTAssertEqual(degradedStatus.systemSegments, 0)
        XCTAssertEqual(degradedStatus.events, 1)

        mic.emit(makeMeetingCanonicalRateBuffer(frameCount: 16_000))
        XCTAssertEqual(session.status().micPacketCount, 1)

        let result = try session.stop()

        XCTAssertFalse(session.isRecording)
        XCTAssertTrue(mic.isStopped)
        XCTAssertEqual(tap.stopCallCount, 1)
        XCTAssertEqual(result.micSegments, 1)
        XCTAssertEqual(result.systemSegments, 0)
        XCTAssertEqual(result.outcome, MeetingCaptureOutcome.oneFeedLost.rawValue)
        XCTAssertEqual(result.lostFeeds, [MeetingFeedRole.remoteMix.rawValue])
        XCTAssertEqual(Set(result.trackFilenames), ["mic.m4a", "system.m4a"])

        let finalManifest = try XCTUnwrap(
            MeetingManifestStore(layout: scratch.layout).load()
        )
        XCTAssertEqual(finalManifest.state, .finalized)
        XCTAssertEqual(finalManifest.captureOutcome, .oneFeedLost)
        XCTAssertEqual(finalManifest.segments(for: .localMic).count, 1)
        XCTAssertTrue(finalManifest.segments(for: .remoteMix).isEmpty)

        let playbackURL = audioDirectory.appendingPathComponent(result.playbackFilename)
        let micTrackURL = scratch.layout.trackURL(for: .localMic)
        let systemTrackURL = scratch.layout.trackURL(for: .remoteMix)
        XCTAssertTrue(FileManager.default.fileExists(atPath: playbackURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: micTrackURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: systemTrackURL.path))

        let micTrack = try AVAudioFile(forReading: micTrackURL)
        let systemTrack = try AVAudioFile(forReading: systemTrackURL)
        XCTAssertGreaterThan(micTrack.length, 0)
        XCTAssertEqual(systemTrack.length, micTrack.length,
                       "the missing system feed is silence-filled to the surviving mic timeline")
    }

    func testMicRouteLossAndRecoveryAreDurableNonterminalFeedHealth() throws {
        let scratch = MeetingScratch()
        let mic = StubMeetingMicSource()
        let tap = StubMeetingSystemAudioTap(scope: .global)
        let session = makeSession(scratch: scratch, mic: mic, tap: tap)

        try session.start()
        XCTAssertEqual(session.status().micBinding, MeetingTapBinding.Phase.bound.rawValue)

        mic.emitHealth(.lost("route restart failed"))
        XCTAssertTrue(session.isRecording)
        XCTAssertEqual(session.status().micBinding, MeetingTapBinding.Phase.lost.rawValue)
        var manifest = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(manifest.events.last?.kind, .feedLost)
        XCTAssertEqual(manifest.events.last?.feed, .localMic)

        mic.emitHealth(.recovered)
        XCTAssertTrue(session.isRecording)
        XCTAssertEqual(session.status().micBinding, MeetingTapBinding.Phase.bound.rawValue)
        manifest = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(manifest.events.suffix(2).map(\.kind), [.feedLost, .feedRecovered])

        try session.discard()
    }

    func testMicRouteLossReplayDuringHandlerRegistrationDoesNotDeadlock() throws {
        let scratch = MeetingScratch()
        let mic = StubMeetingMicSource(healthOnRegistration: .lost("route unavailable"))
        let session = makeSession(
            scratch: scratch,
            mic: mic,
            tap: StubMeetingSystemAudioTap(scope: .global)
        )
        let completion = expectation(description: "meeting start returned")
        let result = MeetingStartResult()

        DispatchQueue.global().async {
            result.capture { try session.start() }
            completion.fulfill()
        }

        let waitResult = XCTWaiter.wait(for: [completion], timeout: 2)
        XCTAssertEqual(waitResult, .completed)
        guard waitResult == .completed else { return }
        XCTAssertNil(result.error)
        XCTAssertTrue(session.isRecording)
        XCTAssertEqual(session.status().micBinding, MeetingTapBinding.Phase.lost.rawValue)
        let manifest = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertTrue(manifest.events.contains {
            $0.kind == .feedLost && $0.feed == .localMic
        })

        try session.discard()
    }

    func testMicRouteSwitchPersistsConcreteDeviceClockRuns() throws {
        let scratch = MeetingScratch()
        let mic = StubMeetingMicSource()
        let session = makeSession(
            scratch: scratch,
            mic: mic,
            tap: StubMeetingSystemAudioTap(scope: .global)
        )

        try session.start()
        mic.emit(
            makeMeetingCanonicalRateBuffer(frameCount: 8_000),
            deviceName: "MacBook Pro Microphone",
            deviceUID: "builtin-mic",
            formatGeneration: 0)
        mic.emit(
            makeMeetingCanonicalRateBuffer(frameCount: 8_000),
            deviceName: "Arach's AirPods",
            deviceUID: "airpods-mic",
            formatGeneration: 1)
        _ = try session.stop()

        let manifest = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        let micRuns = manifest.clockRuns.filter { $0.feed == .localMic }
        XCTAssertEqual(micRuns.map(\.deviceName), ["MacBook Pro Microphone", "Arach's AirPods"])
        XCTAssertEqual(micRuns.map(\.deviceUID), ["builtin-mic", "airpods-mic"])
        XCTAssertEqual(Set(manifest.segments(for: .localMic).map(\.clockRunID)),
                       Set(micRuns.map(\.id)))
        XCTAssertTrue(manifest.events.contains {
            $0.kind == .deviceSwitched
                && $0.feed == .localMic
                && $0.detail == "MacBook Pro Microphone → Arach's AirPods"
        })
    }

    func testSystemSleepFinalizesCommittedCaptureAsInterrupted() throws {
        let scratch = MeetingScratch()
        let mic = StubMeetingMicSource()
        let session = makeSession(
            scratch: scratch,
            mic: mic,
            tap: StubMeetingSystemAudioTap(scope: .global)
        )

        try session.start()
        mic.emit(makeMeetingCanonicalRateBuffer(frameCount: 8_000))
        let result = try session.stop(reason: .systemSleep)

        XCTAssertEqual(result.outcome, MeetingCaptureOutcome.interrupted.rawValue)
        let manifest = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(manifest.state, .finalized)
        XCTAssertEqual(manifest.captureOutcome, .interrupted)
    }

    func testBlockedTapTeardownStaysInDurableCaptureDrainPhase() throws {
        let scratch = MeetingScratch()
        let stopEntered = DispatchSemaphore(value: 0)
        let releaseStop = DispatchSemaphore(value: 0)
        let mic = StubMeetingMicSource()
        let tap = StubMeetingSystemAudioTap(
            scope: .global,
            stopEntered: stopEntered,
            releaseStop: releaseStop)
        let session = makeSession(
            scratch: scratch,
            mic: mic,
            tap: tap
        )
        let completion = expectation(description: "meeting stop returned")
        let invocation = MeetingStopInvocation()

        try session.start()
        DispatchQueue.global().async {
            invocation.capture { try session.stop() }
            completion.fulfill()
        }

        XCTAssertEqual(stopEntered.wait(timeout: .now() + 2), .success)
        defer { releaseStop.signal() }

        let stoppingManifest = try XCTUnwrap(
            MeetingManifestStore(layout: scratch.layout).load()
        )
        XCTAssertEqual(stoppingManifest.state, .finalizing)
        XCTAssertEqual(stoppingManifest.finalizationPhase, .drainingCapture)
        XCTAssertFalse(session.isRecording, "capture authority is detached before teardown")
        XCTAssertEqual(session.status().state, "finalizing",
                       "a blocked teardown must not publish false idle state")
        XCTAssertEqual(session.status().finalizationPhase, .drainingCapture,
                       "blocked capture teardown must remain on the short stop deadline")

        releaseStop.signal()
        wait(for: [completion], timeout: 5)

        XCTAssertNil(invocation.error)
        XCTAssertEqual(invocation.result?.outcome, MeetingCaptureOutcome.discarded.rawValue)
        let terminalManifest = try XCTUnwrap(
            MeetingManifestStore(layout: scratch.layout).load()
        )
        XCTAssertEqual(terminalManifest.state, .discarded)
    }

    func testFinalizingPersistFailureQuiescesCaptureBeforeLeaseRelease() throws {
        let scratch = MeetingScratch()
        let failure = OneShotManifestFailure(failingSave: 2)
        let guardHeldDuringTeardown = MeetingLockedValue(false)
        let mic = StubMeetingMicSource(onStop: {
            guardHeldDuringTeardown.mutate {
                $0 = meetingSessionGuardIsHeld(layout: scratch.layout)
            }
        })
        let tap = StubMeetingSystemAudioTap(scope: .global)
        let session = makeSession(
            scratch: scratch,
            mic: mic,
            tap: tap,
            segmentJournalFactory: { store, manifest in
                MeetingSegmentJournal(manifest: manifest) { value in
                    try failure.save(value, to: store)
                }
            }
        )

        try session.start()

        XCTAssertThrowsError(try session.stop()) { error in
            XCTAssertTrue(error is InjectedManifestError)
        }
        XCTAssertTrue(mic.isStopped)
        XCTAssertEqual(tap.stopCallCount, 1)
        XCTAssertTrue(guardHeldDuringTeardown.value,
                      "capture teardown must complete before lifetime ownership is released")
        XCTAssertEqual(session.status().state, "finalizing")

        let persisted = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(persisted.state, .recording,
                       "the failed finalizing transition must remain recoverable from its last durable state")
        let recoveryOwner = MeetingSessionLock(layout: scratch.layout)
        XCTAssertNoThrow(try recoveryOwner.acquire())
        recoveryOwner.release()
    }

    func testFinalizingKeepsLeaseHeartbeatFreshWhileFinalizerIsBlocked() throws {
        let scratch = MeetingScratch()
        let heartbeat = ManualMeetingSessionHeartbeat()
        let finalizerEntered = DispatchSemaphore(value: 0)
        let releaseFinalizer = DispatchSemaphore(value: 0)
        let mic = StubMeetingMicSource()
        let session = makeSession(
            scratch: scratch,
            mic: mic,
            tap: StubMeetingSystemAudioTap(scope: .global),
            heartbeatFactory: { handler in
                heartbeat.install(handler)
                return heartbeat
            },
            finalizer: { manifest, layout, playbackURL in
                finalizerEntered.signal()
                _ = releaseFinalizer.wait(timeout: .now() + 5)
                return try MeetingFinalizer().finalize(
                    manifest: manifest,
                    layout: layout,
                    playbackURL: playbackURL)
            }
        )
        let completion = expectation(description: "blocked finalizer completed")
        let invocation = MeetingStopInvocation()

        try session.start()
        let initialLease = try XCTUnwrap(MeetingSessionLock.read(at: scratch.layout.lockURL))
        mic.emit(makeMeetingCanonicalRateBuffer(frameCount: 8_000))
        DispatchQueue.global().async {
            invocation.capture { try session.stop() }
            completion.fulfill()
        }

        XCTAssertEqual(finalizerEntered.wait(timeout: .now() + 2), .success)
        defer { releaseFinalizer.signal() }
        XCTAssertEqual(session.status().state, "finalizing")
        XCTAssertEqual(session.status().finalizationPhase, .encoding)
        let encodingManifest = try XCTUnwrap(
            MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(encodingManifest.state, .finalizing)
        XCTAssertEqual(encodingManifest.finalizationPhase, .encoding,
                       "the long allowance begins only after both writer joins")

        let afterOriginalStalenessWindow = initialLease.heartbeatAt.addingTimeInterval(
            MeetingSessionLease.staleAfter + 1)
        heartbeat.fire(at: afterOriginalStalenessWindow)
        let refreshedLease = try XCTUnwrap(MeetingSessionLock.read(at: scratch.layout.lockURL))
        XCTAssertEqual(
            refreshedLease.heartbeatAt.timeIntervalSince1970,
            afterOriginalStalenessWindow.timeIntervalSince1970,
            accuracy: 0.001)
        XCTAssertFalse(heartbeat.isCancelled,
                       "finalization must retain a live lease heartbeat")

        releaseFinalizer.signal()
        wait(for: [completion], timeout: 5)

        XCTAssertNil(invocation.error)
        XCTAssertTrue(heartbeat.isCancelled)
        XCTAssertNil(MeetingSessionLock.read(at: scratch.layout.lockURL))
    }

    func testZeroAudioStopSucceedsAsTerminalDiscardedSession() throws {
        let scratch = MeetingScratch()
        let session = makeSession(
            scratch: scratch,
            mic: StubMeetingMicSource(),
            tap: StubMeetingSystemAudioTap(scope: .global)
        )

        try session.start()
        let result = try session.stop()

        XCTAssertEqual(result.durationSeconds, 0)
        XCTAssertEqual(result.micSegments, 0)
        XCTAssertEqual(result.systemSegments, 0)
        XCTAssertTrue(result.trackFilenames.isEmpty)
        XCTAssertEqual(result.outcome, MeetingCaptureOutcome.discarded.rawValue)
        XCTAssertEqual(session.status().state, "idle")

        let manifest = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(manifest.state, .discarded)
        XCTAssertEqual(manifest.captureOutcome, .discarded)
        XCTAssertEqual(manifest.recovered, false)
        XCTAssertFalse(manifest.segments.contains { $0.frameCount > 0 })
        let playbackURL = scratch.root
            .appendingPathComponent("Audio", isDirectory: true)
            .appendingPathComponent(result.playbackFilename)
        XCTAssertFalse(FileManager.default.fileExists(atPath: playbackURL.path),
                       "an empty stop must not manufacture canonical audio")
    }

    func testStopWithNoNewPacketsFinalizesResumedCommittedAudio() throws {
        let scratch = MeetingScratch()
        let segmentURL = try writeMeetingCommittedSegmentFile(
            layout: scratch.layout, feed: .localMic, index: 0, frameCount: 8_000)
        var manifest = makeMeetingTestManifest(sessionID: scratch.sessionID)
        manifest.clockRuns = [MeetingClockRun(
            id: 1,
            feed: .localMic,
            deviceName: "Previous mic",
            deviceUID: "previous-mic",
            sampleRate: 16_000,
            channelCount: 1,
            firstHostSeconds: 100,
            firstSampleTime: 0,
            lastHostSeconds: 100.5,
            lastSampleTime: 8_000
        )]
        manifest.segments = [MeetingCommittedSegment(
            feed: .localMic,
            index: 0,
            filename: segmentURL.lastPathComponent,
            frameCount: 8_000,
            byteCount: DurableFile.fileSize(of: segmentURL),
            clockRunID: 1,
            firstHostSeconds: 100,
            lastHostSeconds: 100.5
        )]
        try MeetingManifestStore(layout: scratch.layout).save(manifest)
        let session = makeSession(
            scratch: scratch,
            mic: StubMeetingMicSource(),
            tap: StubMeetingSystemAudioTap(scope: .global)
        )

        try session.start()
        let result = try session.stop()

        XCTAssertEqual(result.micSegments, 1)
        XCTAssertGreaterThan(result.durationSeconds, 0)
        XCTAssertFalse(result.trackFilenames.isEmpty)
        let finalized = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(finalized.state, .finalized)
        XCTAssertEqual(finalized.segments(for: .localMic).map(\.index), [0])
        let playbackURL = scratch.root
            .appendingPathComponent("Audio", isDirectory: true)
            .appendingPathComponent(result.playbackFilename)
        XCTAssertTrue(FileManager.default.fileExists(atPath: playbackURL.path))
    }

    func testEarlyTapEventManifestFailureStopsFinalizesAndReportsInterrupted() throws {
        let scratch = MeetingScratch()
        let mic = StubMeetingMicSource()
        let tap = StubMeetingSystemAudioTap(scope: .global, emitsEventOnStart: true)
        let failure = OneShotManifestFailure(failingSave: 2)
        let completion = expectation(description: "capture failure finalized")
        let callbackEntered = DispatchSemaphore(value: 0)
        let releaseCallback = DispatchSemaphore(value: 0)
        let result = CaptureFailureResult()
        let session = makeSession(
            scratch: scratch,
            mic: mic,
            tap: tap,
            segmentJournalFactory: { store, manifest in
                MeetingSegmentJournal(manifest: manifest) { value in
                    try failure.save(value, to: store)
                }
            }
        )
        session.onCaptureFailure = { error in
            callbackEntered.signal()
            XCTAssertEqual(releaseCallback.wait(timeout: .now() + 2), .success)
            result.record(error: error) {
                try session.stop(reason: .captureFailed)
            }
            completion.fulfill()
        }

        try session.start()
        XCTAssertEqual(callbackEntered.wait(timeout: .now() + 2), .success)
        mic.emit(makeMeetingCanonicalRateBuffer(frameCount: 8_000))
        releaseCallback.signal()
        wait(for: [completion], timeout: 5)

        XCTAssertEqual(result.callbackCount, 1)
        XCTAssertNotNil(result.error)
        XCTAssertEqual(result.stopResult?.outcome, MeetingCaptureOutcome.interrupted.rawValue)
        XCTAssertFalse(session.isRecording)
        let manifest = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(manifest.state, .finalized)
        XCTAssertEqual(manifest.captureOutcome, .interrupted)
    }

    func testInjectedWriterStorageFailureUsesSameTerminalPath() throws {
        let scratch = MeetingScratch()
        let mic = StubMeetingMicSource()
        let tap = StubMeetingSystemAudioTap(scope: .global)
        let completion = expectation(description: "writer failure finalized")
        let result = CaptureFailureResult()
        let session = makeSession(
            scratch: scratch,
            mic: mic,
            tap: tap,
            writerConfigurationFactory: { feed in
                var configuration = CommittedSegmentWriterConfiguration()
                configuration.segmentInterval = 0.5
                guard feed == .localMic else { return configuration }
                configuration.makeSegmentFile = { url in
                    let index = MeetingSessionArtifacts.segmentIndex(from: url.lastPathComponent) ?? 0
                    if index >= 1 {
                        throw DurableFileError.storageExhausted(path: url.path, code: ENOSPC)
                    }
                    return try MeetingWAVWriter(url: url, format: .canonical)
                }
                return configuration
            }
        )
        session.onCaptureFailure = { error in
            result.record(error: error) {
                try session.stop(reason: .captureFailed)
            }
            completion.fulfill()
        }

        try session.start()
        mic.emit(makeMeetingCanonicalRateBuffer(frameCount: 16_000))
        mic.emit(makeMeetingCanonicalRateBuffer(frameCount: 16_000))
        wait(for: [completion], timeout: 5)

        XCTAssertEqual(result.callbackCount, 1)
        XCTAssertEqual(result.stopResult?.outcome, MeetingCaptureOutcome.interrupted.rawValue)
        XCTAssertFalse(session.isRecording)
        let manifest = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(manifest.state, .finalized)
        XCTAssertEqual(manifest.captureOutcome, .interrupted)
        XCTAssertTrue(manifest.events.contains { $0.kind == .storageExhausted && $0.feed == .localMic })
    }

    func testStartRefusesToOverwriteFinalizingAndTerminalManifests() throws {
        let cases: [(MeetingSessionState, MeetingFinalizationPhase?)] = [
            (.finalizing, .drainingCapture),
            (.finalizing, .encoding),
            (.finalized, nil),
            (.discarded, nil),
        ]

        for (state, phase) in cases {
            let scratch = MeetingScratch()
            var manifest = makeMeetingTestManifest(sessionID: scratch.sessionID)
            manifest.state = state
            manifest.finalizationPhase = phase
            manifest.segments = [MeetingCommittedSegment(
                feed: .localMic,
                index: 7,
                filename: "segment-0007.wav",
                frameCount: 8_000,
                byteCount: 16_044,
                clockRunID: 3,
                firstHostSeconds: 100,
                lastHostSeconds: 100.5
            )]
            let store = MeetingManifestStore(layout: scratch.layout)
            try store.save(manifest)
            let originalBytes = try Data(contentsOf: scratch.layout.manifestURL)
            let mic = StubMeetingMicSource()
            let tap = StubMeetingSystemAudioTap(scope: .global)
            let session = makeSession(scratch: scratch, mic: mic, tap: tap)

            XCTAssertThrowsError(try session.start()) { error in
                guard case MeetingCaptureSessionError.captureFailed(let detail) = error else {
                    return XCTFail("expected fail-closed capture error, got \(error)")
                }
                XCTAssertTrue(detail.contains(state.rawValue))
            }

            XCTAssertFalse(session.isRecording)
            XCTAssertFalse(mic.isStarted)
            XCTAssertEqual(tap.startCallCount, 0)
            XCTAssertEqual(try Data(contentsOf: scratch.layout.manifestURL), originalBytes)
            let preserved = try XCTUnwrap(store.load())
            XCTAssertEqual(preserved.state, state)
            XCTAssertEqual(preserved.finalizationPhase, phase)
            XCTAssertEqual(preserved.segments, manifest.segments)
            let recoveryOwner = MeetingSessionLock(layout: scratch.layout)
            XCTAssertNoThrow(try recoveryOwner.acquire())
            recoveryOwner.release()
        }
    }

    func testStartRefusesToReplaceCorruptExistingManifest() throws {
        let scratch = MeetingScratch()
        try FileManager.default.createDirectory(
            at: scratch.layout.root,
            withIntermediateDirectories: true)
        let corruptBytes = Data("{not-json".utf8)
        try corruptBytes.write(to: scratch.layout.manifestURL)
        let mic = StubMeetingMicSource()
        let tap = StubMeetingSystemAudioTap(scope: .global)
        let session = makeSession(scratch: scratch, mic: mic, tap: tap)

        XCTAssertThrowsError(try session.start())
        XCTAssertFalse(session.isRecording)
        XCTAssertFalse(mic.isStarted)
        XCTAssertEqual(tap.startCallCount, 0)
        XCTAssertEqual(try Data(contentsOf: scratch.layout.manifestURL), corruptBytes)
        let recoveryOwner = MeetingSessionLock(layout: scratch.layout)
        XCTAssertNoThrow(try recoveryOwner.acquire())
        recoveryOwner.release()
    }

    func testStartRefusesToResumeManifestForDifferentSession() throws {
        let scratch = MeetingScratch()
        var manifest = makeMeetingTestManifest(sessionID: UUID())
        manifest.state = .recording
        manifest.segments = [MeetingCommittedSegment(
            feed: .localMic,
            index: 7,
            filename: "segment-0007.wav",
            frameCount: 8_000,
            byteCount: 16_044,
            clockRunID: 3,
            firstHostSeconds: 100,
            lastHostSeconds: 100.5
        )]
        let store = MeetingManifestStore(layout: scratch.layout)
        try store.save(manifest)
        let originalBytes = try Data(contentsOf: scratch.layout.manifestURL)
        let mic = StubMeetingMicSource()
        let tap = StubMeetingSystemAudioTap(scope: .global)
        let session = makeSession(scratch: scratch, mic: mic, tap: tap)

        XCTAssertThrowsError(try session.start()) { error in
            guard case MeetingCaptureSessionError.captureFailed(let detail) = error else {
                return XCTFail("expected fail-closed capture error, got \(error)")
            }
            XCTAssertTrue(detail.contains("identity"))
        }

        XCTAssertFalse(session.isRecording)
        XCTAssertFalse(mic.isStarted)
        XCTAssertEqual(tap.startCallCount, 0)
        XCTAssertEqual(try Data(contentsOf: scratch.layout.manifestURL), originalBytes)
        let preserved = try XCTUnwrap(store.load())
        XCTAssertEqual(preserved.sessionID, manifest.sessionID)
        XCTAssertEqual(preserved.segments, manifest.segments)
        let recoveryOwner = MeetingSessionLock(layout: scratch.layout)
        XCTAssertNoThrow(try recoveryOwner.acquire())
        recoveryOwner.release()
    }

    func testFreshStartupRollbackDiscardsSessionRoot() throws {
        let scratch = MeetingScratch()
        let session = makeSession(
            scratch: scratch,
            mic: StubMeetingMicSource(),
            tap: StubMeetingSystemAudioTap(scope: .global)
        )

        try session.start()
        try session.rollbackStartup()

        XCTAssertFalse(session.isRecording)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.layout.root.path))
    }

    func testAdoptedStartupRollbackFinalizesAndPreservesCommittedSegments() throws {
        let scratch = MeetingScratch()
        let segmentURL = try writeMeetingCommittedSegmentFile(
            layout: scratch.layout, feed: .localMic, index: 0, frameCount: 8_000)
        var manifest = makeMeetingTestManifest(sessionID: scratch.sessionID)
        manifest.clockRuns = [MeetingClockRun(
            id: 1,
            feed: .localMic,
            deviceName: "Previous mic",
            deviceUID: nil,
            sampleRate: 16_000,
            channelCount: 1,
            firstHostSeconds: 100,
            firstSampleTime: 0,
            lastHostSeconds: 100.5,
            lastSampleTime: 8_000
        )]
        manifest.segments = [MeetingCommittedSegment(
            feed: .localMic,
            index: 0,
            filename: segmentURL.lastPathComponent,
            frameCount: 8_000,
            byteCount: DurableFile.fileSize(of: segmentURL),
            clockRunID: 1,
            firstHostSeconds: 100,
            lastHostSeconds: 100.5
        )]
        try MeetingManifestStore(layout: scratch.layout).save(manifest)
        let session = makeSession(
            scratch: scratch,
            mic: StubMeetingMicSource(),
            tap: StubMeetingSystemAudioTap(scope: .global)
        )

        try session.start()
        try session.rollbackStartup()

        XCTAssertFalse(session.isRecording)
        XCTAssertTrue(FileManager.default.fileExists(atPath: scratch.layout.root.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: segmentURL.path))
        let finalized = try XCTUnwrap(MeetingManifestStore(layout: scratch.layout).load())
        XCTAssertEqual(finalized.state, .finalized)
        XCTAssertEqual(finalized.captureOutcome, .interrupted)
        XCTAssertEqual(finalized.segments(for: .localMic).map(\.index), [0])
    }

    /// A recovered meeting whose feeds both captured audio must not report a
    /// lost microphone. Guarded recovery used to mark the interruption with a
    /// synthetic `feedLost` on the mic, and every recovered meeting then told
    /// the user their side of the call was missing when it was on disk.
    func testLegacyGuardedRecoveryMarkerDoesNotCountAsALostFeed() throws {
        var manifest = MeetingManifest(
            sessionID: UUID(),
            state: .finalized,
            createdAt: Date(),
            epochHostSeconds: 0,
            feeds: [
                MeetingFeedConfig(feed: .localMic, enabled: true),
                MeetingFeedConfig(feed: .remoteMix, enabled: true),
            ]
        )
        manifest.events.append(MeetingFeedEvent(
            kind: .feedLost,
            feed: .localMic,
            atHostSeconds: 120,
            detail: MeetingFeedEvent.legacyGuardedRecoveryDetail
        ))

        XCTAssertTrue(MeetingCaptureSession.lostFeeds(in: manifest).isEmpty)

        // A genuine loss on the same feed is still reported.
        manifest.events.append(MeetingFeedEvent(
            kind: .feedLost,
            feed: .localMic,
            atHostSeconds: 60,
            detail: "feed delivered no audio for the whole session"
        ))
        XCTAssertEqual(MeetingCaptureSession.lostFeeds(in: manifest), [.localMic])
    }

    private func makeSession(
        scratch: MeetingScratch,
        mic: StubMeetingMicSource,
        tap: MeetingCaptureSession.SystemAudioTap,
        segmentJournalFactory: @escaping MeetingCaptureSession.SegmentJournalFactory = { store, manifest in
            MeetingSegmentJournal(store: store, manifest: manifest)
        },
        writerConfigurationFactory: @escaping MeetingCaptureSession.WriterConfigurationFactory = { _ in .init() },
        heartbeatFactory: MeetingCaptureSession.HeartbeatFactory? = nil,
        finalizer: @escaping MeetingCaptureSession.Finalizer = { manifest, layout, playbackURL in
            try MeetingFinalizer().finalize(
                manifest: manifest,
                layout: layout,
                playbackURL: playbackURL)
        }
    ) -> MeetingCaptureSession {
        MeetingCaptureSession(
            configuration: .init(
                sessionID: scratch.sessionID,
                meetingRecordingsDirectory: scratch.root,
                audioDirectory: scratch.root.appendingPathComponent("Audio", isDirectory: true),
                scope: .global,
                scopedBundleIDs: []
            ),
            micSource: mic,
            systemAudioTapFactory: { _ in tap },
            segmentJournalFactory: segmentJournalFactory,
            writerConfigurationFactory: writerConfigurationFactory,
            heartbeatFactory: heartbeatFactory,
            finalizer: finalizer
        )
    }
}

@available(macOS 14.4, *)
private final class StubMeetingMicSource: MeetingMicSource, @unchecked Sendable {
    private var consumer: (@Sendable (MeetingMicPacket) -> Void)?
    private var healthHandler: (@Sendable (MeetingMicSourceHealth) -> Void)?
    private(set) var isStarted = false
    private(set) var isStopped = false
    private let healthOnRegistration: MeetingMicSourceHealth?
    private let stopEntered: DispatchSemaphore?
    private let releaseStop: DispatchSemaphore?
    private let onStop: (@Sendable () -> Void)?

    init(healthOnRegistration: MeetingMicSourceHealth? = nil,
         stopEntered: DispatchSemaphore? = nil,
         releaseStop: DispatchSemaphore? = nil,
         onStop: (@Sendable () -> Void)? = nil) {
        self.healthOnRegistration = healthOnRegistration
        self.stopEntered = stopEntered
        self.releaseStop = releaseStop
        self.onStop = onStop
    }

    func start(_ consumer: @escaping @Sendable (MeetingMicPacket) -> Void) throws {
        self.consumer = consumer
        isStarted = true
    }

    func stop() {
        stopEntered?.signal()
        if let releaseStop {
            _ = releaseStop.wait(timeout: .now() + 5)
        }
        onStop?()
        isStopped = true
        consumer = nil
    }

    func setHealthEventHandler(_ handler: (@Sendable (MeetingMicSourceHealth) -> Void)?) {
        healthHandler = handler
        if let handler, let healthOnRegistration {
            handler(healthOnRegistration)
        }
    }

    func emit(_ buffer: AVAudioPCMBuffer, deviceName: String = "Test Microphone",
              deviceUID: String? = "test-mic", formatGeneration: Int = 0) {
        consumer?(MeetingMicPacket(
            buffer: buffer,
            hostTime: MeetingHostClock.now,
            sampleTime: 0,
            formatGeneration: formatGeneration,
            deviceName: deviceName,
            deviceUID: deviceUID
        ))
    }

    func emitHealth(_ health: MeetingMicSourceHealth) {
        healthHandler?(health)
    }
}

private final class MeetingStopInvocation: @unchecked Sendable {
    private let lock = NSLock()
    private var storedResult: MeetingCaptureStopResult?
    private var storedError: Error?

    var result: MeetingCaptureStopResult? { lock.withLock { storedResult } }
    var error: Error? { lock.withLock { storedError } }

    func capture(_ operation: () throws -> MeetingCaptureStopResult) {
        do {
            let result = try operation()
            lock.withLock { storedResult = result }
        } catch {
            lock.withLock { storedError = error }
        }
    }
}

private final class MeetingStartResult: @unchecked Sendable {
    private let lock = NSLock()
    private var capturedError: Error?

    var error: Error? { lock.withLock { capturedError } }

    func capture(_ operation: () throws -> Void) {
        do {
            try operation()
        } catch {
            lock.withLock { capturedError = error }
        }
    }
}

@available(macOS 14.4, *)
private final class ManualMeetingSessionHeartbeat: MeetingCaptureSession.Heartbeat,
                                                   @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (Date) -> Void)?
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func install(_ handler: @escaping @Sendable (Date) -> Void) {
        lock.withLock {
            self.handler = handler
            cancelled = false
        }
    }

    func fire(at date: Date) {
        let callback = lock.withLock { cancelled ? nil : handler }
        callback?(date)
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            handler = nil
        }
    }
}

@available(macOS 14.4, *)
private final class StubMeetingSystemAudioTap: MeetingCaptureSession.SystemAudioTap,
                                                 @unchecked Sendable {
    var onPacket: ((MeetingCapturePacket) -> Void)?
    var onHealth: ((MeetingCaptureHealthMonitor.Health) -> Void)?
    var onFeedEvent: ((MeetingFeedEvent) -> Void)?

    private let snapshotSource: SystemAudioTapService
    private let emitsEventOnStart: Bool
    private let stopEntered: DispatchSemaphore?
    private let releaseStop: DispatchSemaphore?
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0

    init(scope: SystemAudioTapService.Scope,
         emitsEventOnStart: Bool = false,
         stopEntered: DispatchSemaphore? = nil,
         releaseStop: DispatchSemaphore? = nil) {
        snapshotSource = SystemAudioTapService(configuration: .init(scope: scope))
        self.emitsEventOnStart = emitsEventOnStart
        self.stopEntered = stopEntered
        self.releaseStop = releaseStop
    }

    func start() throws {
        startCallCount += 1
        if emitsEventOnStart {
            onFeedEvent?(MeetingFeedEvent(
                kind: .tapRebound,
                feed: .remoteMix,
                atHostSeconds: MeetingHostClock.nowSeconds,
                detail: "startup tap event"
            ))
        }
    }
    func stop() {
        stopCallCount += 1
        stopEntered?.signal()
        if let releaseStop {
            _ = releaseStop.wait(timeout: .now() + 5)
        }
    }
    func snapshot() -> SystemAudioTapService.Snapshot { snapshotSource.snapshot() }
}

private func meetingSessionGuardIsHeld(layout: MeetingStorageLayout) -> Bool {
    let contender = MeetingSessionLock(layout: layout)
    do {
        _ = try contender.acquire()
        contender.release()
        return false
    } catch MeetingSessionLockError.heldByActiveOwner {
        return true
    } catch {
        return false
    }
}

private enum InjectedManifestError: Error { case failed }

private final class OneShotManifestFailure: @unchecked Sendable {
    private let lock = NSLock()
    private let failingSave: Int
    private var saveCount = 0

    init(failingSave: Int) {
        self.failingSave = failingSave
    }

    func save(_ manifest: MeetingManifest, to store: MeetingManifestStore) throws {
        let shouldFail = lock.withLock {
            saveCount += 1
            return saveCount == failingSave
        }
        if shouldFail { throw InjectedManifestError.failed }
        try store.save(manifest)
    }
}

private final class CaptureFailureResult: @unchecked Sendable {
    private let lock = NSLock()
    private var storedCallbackCount = 0
    private var storedError: Error?
    private var storedStopResult: MeetingCaptureStopResult?

    var callbackCount: Int { lock.withLock { storedCallbackCount } }
    var error: Error? { lock.withLock { storedError } }
    var stopResult: MeetingCaptureStopResult? { lock.withLock { storedStopResult } }

    func record(error: Error, stop: () throws -> MeetingCaptureStopResult) {
        lock.withLock {
            storedCallbackCount += 1
            storedError = error
        }
        let result = try? stop()
        lock.withLock { storedStopResult = result }
    }
}

@available(macOS 14.4, *)
private final class FailingMeetingSystemAudioTap: MeetingCaptureSession.SystemAudioTap,
                                                   @unchecked Sendable {
    private enum StartError: LocalizedError {
        case permissionDenied

        var errorDescription: String? {
            "System audio capture permission is unavailable"
        }
    }

    var onPacket: ((MeetingCapturePacket) -> Void)?
    var onHealth: ((MeetingCaptureHealthMonitor.Health) -> Void)?
    var onFeedEvent: ((MeetingFeedEvent) -> Void)?

    private let snapshotSource: SystemAudioTapService
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0

    init(scope: SystemAudioTapService.Scope) {
        snapshotSource = SystemAudioTapService(configuration: .init(scope: scope))
    }

    func start() throws {
        startCallCount += 1
        throw StartError.permissionDenied
    }

    func stop() {
        stopCallCount += 1
    }

    func snapshot() -> SystemAudioTapService.Snapshot {
        snapshotSource.snapshot()
    }
}
#endif
