import Foundation
import XCTest
@testable import TalkieKit

final class MeetingRecorderStartupTransactionTests: XCTestCase {
    private enum ExpectedFailure: Error {
        case controlUnavailable
    }

    func testControlFailureRollsBackAutoResumableCapture() {
        let scratch = MeetingScratch()
        var cleanupCalls = 0
        var rollbackCalls = 0
        var captureStarted = false
        var captureLock: MeetingSessionLock?

        XCTAssertThrowsError(try MeetingRecorderStartupTransaction.run(
            startCapture: {
                captureStarted = true
                let sessionLock = MeetingSessionLock(layout: scratch.layout, ownerPID: 777)
                try sessionLock.acquire(isProcessRunning: { _ in false })
                captureLock = sessionLock
                let manifest = MeetingManifest(
                    sessionID: scratch.sessionID,
                    state: .recording,
                    createdAt: Date(),
                    epochHostSeconds: 0,
                    feeds: [])
                try MeetingManifestStore(layout: scratch.layout).save(manifest)
            },
            startControl: {
                throw ExpectedFailure.controlUnavailable
            },
            cleanupControl: {
                cleanupCalls += 1
            },
            rollbackCapture: {
                rollbackCalls += 1
                captureLock?.release()
                captureLock = nil
                try? FileManager.default.removeItem(at: scratch.layout.root)
            }
        )) { error in
            XCTAssertTrue(error is ExpectedFailure)
        }

        XCTAssertTrue(captureStarted)
        XCTAssertEqual(cleanupCalls, 1)
        XCTAssertEqual(rollbackCalls, 1)
        XCTAssertFalse(scratch.exists(scratch.layout.lockURL))
        XCTAssertFalse(scratch.exists(scratch.layout.manifestURL))
    }

    func testRejectedChallengerNeverTouchesIncumbentControlEndpoint() throws {
        let scratch = MeetingScratch()
        let incumbent = MeetingSessionLock(layout: scratch.layout, ownerPID: 111)
        try incumbent.acquire(isProcessRunning: { _ in true })
        defer { incumbent.release() }

        let endpoint = scratch.root.appendingPathComponent("incumbent-control.sock")
        let marker = Data("incumbent".utf8)
        try marker.write(to: endpoint)
        var controlStarted = false
        var controlCleaned = false
        var captureRolledBack = false

        XCTAssertThrowsError(try MeetingRecorderStartupTransaction.run(
            startCapture: {
                let challenger = MeetingSessionLock(layout: scratch.layout, ownerPID: 222)
                try challenger.acquire(isProcessRunning: { _ in true })
            },
            startControl: {
                controlStarted = true
                try FileManager.default.removeItem(at: endpoint)
            },
            cleanupControl: {
                controlCleaned = true
                try? FileManager.default.removeItem(at: endpoint)
            },
            rollbackCapture: {
                captureRolledBack = true
            }
        ))

        XCTAssertFalse(controlStarted)
        XCTAssertFalse(controlCleaned)
        XCTAssertFalse(captureRolledBack)
        XCTAssertEqual(try Data(contentsOf: endpoint), marker)
    }
}
