import Foundation
import XCTest
@testable import TalkieKit
#if canImport(Darwin)
import Darwin
#endif

/// TLK-039 Lane A: the `session.lock` lease. The JSON heartbeat describes
/// health; the stable advisory guard is the exclusive mutation authority.
final class MeetingSessionLockTests: XCTestCase {

    private let deadPID: Int32 = 0x7FFF_FFFE
    private let now = Date(timeIntervalSince1970: 2_000_000)

    private func lease(pid: Int32, ageSeconds: TimeInterval) -> MeetingSessionLease {
        MeetingSessionLease(ownerPID: pid, ownerBundleID: "to.talkie.app.agent",
                            heartbeatAt: now.addingTimeInterval(-ageSeconds))
    }

    func testAcquireWritesALeaseThatReadsBack() throws {
        let scratch = MeetingScratch()
        let lock = MeetingSessionLock(layout: scratch.layout, ownerPID: 4_242,
                                      ownerBundleID: "to.talkie.app.agent")

        let written = try lock.acquire(now: now, isProcessRunning: { _ in false })

        XCTAssertTrue(lock.isHeldByThisProcess)
        let read = try XCTUnwrap(MeetingSessionLock.read(at: scratch.layout.lockURL))
        XCTAssertEqual(read.ownerPID, 4_242)
        XCTAssertEqual(read.ownerBundleID, "to.talkie.app.agent")
        XCTAssertEqual(read.ownerToken, lock.ownerToken)
        XCTAssertEqual(read.heartbeatAt.timeIntervalSince1970,
                       written.heartbeatAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(scratch.contents(of: scratch.layout.root),
                       [".session.lock.guard", "session.lock"],
                       "the lease is atomic and its stable advisory-lock inode is retained")
        lock.release()
    }

    func testLivePIDFailsClosedEvenWhenHeartbeatIsStale() {
        let fresh = lease(pid: deadPID, ageSeconds: 5)
        let stale = lease(pid: deadPID, ageSeconds: MeetingSessionLease.staleAfter + 1)

        XCTAssertTrue(MeetingSessionLock.isAlive(fresh, now: now, isProcessRunning: { _ in true }))
        XCTAssertFalse(MeetingSessionLock.isAlive(fresh, now: now, isProcessRunning: { _ in false }),
                       "a fresh heartbeat from a dead PID is a dead lease")
        XCTAssertTrue(MeetingSessionLock.isAlive(stale, now: now, isProcessRunning: { _ in true }),
                      "recovery must not fence out a live recorder because its heartbeat is stale")
        XCTAssertFalse(MeetingSessionLock.isStale(stale, now: now, isProcessRunning: { _ in true }))
    }

    func testThisProcessIsAliveAndAnAbsurdPIDIsNot() {
        XCTAssertTrue(MeetingSessionLock.processExists(getpid()))
        XCTAssertFalse(MeetingSessionLock.processExists(deadPID))
        XCTAssertFalse(MeetingSessionLock.processExists(0))
        XCTAssertFalse(MeetingSessionLock.processExists(-1))
    }

    func testAcquireRefusesALiveOwnerAndTakesOverADeadOne() throws {
        let scratch = MeetingScratch()
        let incumbent = MeetingSessionLock(layout: scratch.layout, ownerPID: 111,
                                           ownerBundleID: "to.talkie.app.agent")
        try incumbent.acquire(now: now, isProcessRunning: { _ in false })

        let challenger = MeetingSessionLock(layout: scratch.layout, ownerPID: 222,
                                            ownerBundleID: "to.talkie.app.agent")
        XCTAssertThrowsError(try challenger.acquire(now: now, isProcessRunning: { _ in false })) { error in
            guard case MeetingSessionLockError.heldByActiveOwner = error else {
                return XCTFail("expected heldByActiveOwner, got \(error)")
            }
        }

        // A crashed process loses the advisory guard but leaves its JSON lease.
        incumbent.release()
        try writeLease(MeetingSessionLease(
            ownerPID: 111,
            ownerBundleID: "to.talkie.app.agent",
            ownerToken: incumbent.ownerToken,
            heartbeatAt: now),
            to: scratch.layout.lockURL)

        let taken = try challenger.acquire(now: now, isProcessRunning: { _ in false })
        XCTAssertEqual(taken.ownerPID, 222)
        XCTAssertEqual(MeetingSessionLock.read(at: scratch.layout.lockURL)?.ownerPID, 222)
        challenger.release()
    }

    func testFreeGuardOverridesLiveReusedPIDForTokenedLease() throws {
        let scratch = MeetingScratch()
        let staleToken = UUID()
        try writeLease(MeetingSessionLease(
            ownerPID: 111,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: staleToken,
            heartbeatAt: now),
            to: scratch.layout.lockURL)
        let challenger = MeetingSessionLock(
            layout: scratch.layout,
            ownerPID: 222,
            ownerBundleID: "to.talkie.recorder")

        let replacement = try challenger.acquire(
            now: now.addingTimeInterval(1),
            isProcessRunning: { pid in pid == 111 })

        XCTAssertEqual(replacement.ownerPID, 222)
        XCTAssertNotEqual(replacement.ownerToken, staleToken)
        XCTAssertTrue(challenger.isHeldByThisProcess)
        challenger.release()
    }

    func testFreeGuardStillFailsClosedForLiveTokenlessLegacyLease() throws {
        let scratch = MeetingScratch()
        let legacy = MeetingSessionLease(
            ownerPID: 111,
            ownerBundleID: "to.talkie.recorder",
            heartbeatAt: now)
        try writeLease(legacy, to: scratch.layout.lockURL)
        let challenger = MeetingSessionLock(
            layout: scratch.layout,
            ownerPID: 222,
            ownerBundleID: "to.talkie.recorder")

        XCTAssertThrowsError(try challenger.acquire(
            now: now.addingTimeInterval(1),
            isProcessRunning: { pid in pid == 111 })) { error in
            guard case MeetingSessionLockError.heldByLiveOwner(let held) = error else {
                return XCTFail("expected heldByLiveOwner, got \(error)")
            }
            XCTAssertEqual(held.ownerPID, 111)
            XCTAssertNil(held.ownerToken)
        }
        XCTAssertFalse(challenger.isHeldByThisProcess)
    }

    func testTwoContendersCannotBothAcquireTheSameEmptyLease() {
        let scratch = MeetingScratch()
        // Deliberately share a PID: PID equality is not ownership. The unique
        // token must still make one contender observe the other's live lease.
        let first = MeetingSessionLock(layout: scratch.layout, ownerPID: 777,
                                       ownerBundleID: "to.talkie.recorder")
        let second = MeetingSessionLock(layout: scratch.layout, ownerPID: 777,
                                        ownerBundleID: "to.talkie.recorder")
        let results = AcquireRaceResults()
        let contenders = [first, second]

        DispatchQueue.concurrentPerform(iterations: contenders.count) { index in
            do {
                let lease = try contenders[index].acquire(
                    now: now,
                    isProcessRunning: { _ in true })
                results.recordSuccess(lease)
            } catch {
                results.recordFailure(error)
            }
        }

        XCTAssertEqual(results.successes.count, 1)
        XCTAssertEqual(results.failures.count, 1)
        XCTAssertEqual(MeetingSessionLock.read(at: scratch.layout.lockURL)?.ownerToken,
                       results.successes.first?.ownerToken)
        guard let failure = results.failures.first else {
            return XCTFail("the losing contender must fail atomically")
        }
        switch failure {
        case MeetingSessionLockError.heldByLiveOwner,
             MeetingSessionLockError.heldByActiveOwner:
            break
        default:
            XCTFail("unexpected acquisition failure: \(failure)")
        }
        first.release()
        second.release()
    }

    func testOwnerTokenMismatchCannotHeartbeatOrDeleteReplacementLease() throws {
        let scratch = MeetingScratch()
        let incumbent = MeetingSessionLock(layout: scratch.layout, ownerPID: 111,
                                           ownerBundleID: "to.talkie.recorder")
        try incumbent.acquire(now: now, isProcessRunning: { _ in false })

        // Deliberately violate the advisory protocol to prove the token remains
        // a second fence against an old callback after external replacement.
        let replacement = MeetingSessionLease(
            ownerPID: 222,
            ownerBundleID: "to.talkie.recorder",
            ownerToken: UUID(),
            heartbeatAt: now.addingTimeInterval(1))
        try writeLease(replacement, to: scratch.layout.lockURL)

        XCTAssertThrowsError(try incumbent.heartbeat(now: now.addingTimeInterval(40))) { error in
            guard case MeetingSessionLockError.notHeld = error else {
                return XCTFail("expected stale heartbeat to lose ownership, got \(error)")
            }
        }
        incumbent.release()

        let surviving = try XCTUnwrap(MeetingSessionLock.read(at: scratch.layout.lockURL))
        XCTAssertEqual(surviving.ownerToken, replacement.ownerToken)
        XCTAssertEqual(surviving.ownerPID, 222)
    }

#if canImport(Darwin)
    func testLifetimeGuardExcludesAContenderInAnotherProcess() throws {
        let scratch = MeetingScratch()
        let owner = MeetingSessionLock(layout: scratch.layout, ownerPID: getpid(),
                                       ownerBundleID: "to.talkie.recorder")
        let guardURL = scratch.layout.root.appending(path: ".session.lock.guard")
        try owner.acquire()
        defer { owner.release() }

        let output = Pipe()
        let contender = Process()
        contender.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        contender.arguments = [
            "python3", "-c",
            "import fcntl, os, sys; "
                + "fd=os.open(sys.argv[1], os.O_CREAT|os.O_RDWR, 0o600); "
                + "ok=1; "
                + "\ntry: fcntl.flock(fd, fcntl.LOCK_EX|fcntl.LOCK_NB)"
                + "\nexcept BlockingIOError: ok=0"
                + "\nprint(ok)",
            guardURL.path,
        ]
        contender.standardOutput = output
        try contender.run()
        contender.waitUntilExit()
        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

        XCTAssertEqual(contender.terminationStatus, 0)
        XCTAssertEqual(result.trimmingCharacters(in: .whitespacesAndNewlines), "0",
                       "another process must not acquire the guard before owner release")
    }
#endif

    func testTokenlessLegacyLeaseStillDecodes() throws {
        let legacy = MeetingSessionLease(
            ownerPID: 123,
            ownerBundleID: "to.talkie.app.agent",
            heartbeatAt: now)
        let data = try MeetingManifestStore.encoder.encode(legacy)

        let decoded = try MeetingManifestStore.decoder.decode(
            MeetingSessionLease.self,
            from: data)

        XCTAssertNil(decoded.ownerToken)
        XCTAssertEqual(decoded.ownerPID, legacy.ownerPID)
    }

    func testHeartbeatRefreshesTheLease() throws {
        let scratch = MeetingScratch()
        let lock = MeetingSessionLock(layout: scratch.layout, ownerPID: 333,
                                      ownerBundleID: "to.talkie.app.agent")
        try lock.acquire(now: now, isProcessRunning: { _ in false })

        let later = now.addingTimeInterval(20)
        try lock.heartbeat(now: later)

        let read = try XCTUnwrap(MeetingSessionLock.read(at: scratch.layout.lockURL))
        XCTAssertEqual(read.heartbeatAt.timeIntervalSince1970, later.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertTrue(MeetingSessionLock.isAlive(read, now: later, isProcessRunning: { _ in true }))
        XCTAssertLessThan(MeetingSessionLock.heartbeatInterval, MeetingSessionLease.staleAfter,
                          "one missed beat must not declare a live session dead")
        lock.release()
    }

    func testReleaseRemovesTheLockFile() throws {
        let scratch = MeetingScratch()
        let lock = MeetingSessionLock(layout: scratch.layout, ownerPID: 444,
                                      ownerBundleID: "to.talkie.app.agent")
        try lock.acquire(now: now, isProcessRunning: { _ in false })
        lock.release()

        XCTAssertFalse(scratch.exists(scratch.layout.lockURL))
        XCTAssertNil(MeetingSessionLock.read(at: scratch.layout.lockURL))
        XCTAssertFalse(lock.isHeldByThisProcess)
        lock.release()   // idempotent
    }

    func testUnreadableLockFileReadsAsNoLease() throws {
        let scratch = MeetingScratch()
        try Data("garbage".utf8).write(to: scratch.layout.lockURL)
        XCTAssertNil(MeetingSessionLock.read(at: scratch.layout.lockURL))
    }

    private func writeLease(_ lease: MeetingSessionLease, to url: URL) throws {
        let data = try MeetingManifestStore.encoder.encode(lease)
        try data.write(to: url, options: .atomic)
    }
}

private final class AcquireRaceResults: @unchecked Sendable {
    private let lock = NSLock()
    private var storedSuccesses: [MeetingSessionLease] = []
    private var storedFailures: [Error] = []

    var successes: [MeetingSessionLease] { lock.withLock { storedSuccesses } }
    var failures: [Error] { lock.withLock { storedFailures } }

    func recordSuccess(_ lease: MeetingSessionLease) {
        lock.withLock { storedSuccesses.append(lease) }
    }

    func recordFailure(_ error: Error) {
        lock.withLock { storedFailures.append(error) }
    }
}
