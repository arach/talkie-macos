// TLK-039 (Durability ladder, layer 4): the session lease.
//
// `session.lock` answers one question for the recovery sweep: is somebody still
// recording this, or did the owner die? TalkieAgent is the sole writer; Talkie
// only ever reads. The JSON lease is diagnostic. Mutation authority comes from
// a stable advisory-lock inode held for the owner's whole lifetime, so recovery
// can never take over merely because a live recorder missed a heartbeat.

import Foundation
#if canImport(Darwin)
import Darwin
#endif

private let log = Log(.audio)

public enum MeetingSessionLockError: Error, CustomStringConvertible {
    case heldByLiveOwner(MeetingSessionLease)
    case heldByActiveOwner
    case notHeld

    public var description: String {
        switch self {
        case .heldByLiveOwner(let lease):
            return "session.lock is held by live owner pid \(lease.ownerPID) (\(lease.ownerBundleID))"
        case .heldByActiveOwner:
            return "session.lock advisory guard is held by another owner"
        case .notHeld:
            return "session.lock is not held by this process"
        }
    }
}

public final class MeetingSessionLock: @unchecked Sendable {

    public let lockURL: URL
    public let ownerPID: Int32
    public let ownerBundleID: String
    public let ownerToken: UUID

    private let lock = NSLock()
    private var held = false
    private var guardDescriptor: Int32?
    /// `session.lock` is atomically replaced, so it cannot also be the advisory
    /// lock inode. This stable sidecar serializes check-and-replace across old
    /// and new recorder processes for the lifetime of the session directory.
    private var guardURL: URL {
        lockURL.deletingLastPathComponent().appending(path: ".session.lock.guard")
    }

    public init(layout: MeetingStorageLayout,
                ownerPID: Int32 = getpid(),
                ownerBundleID: String = MeetingSessionLock.defaultBundleID,
                ownerToken: UUID = UUID()) {
        self.lockURL = layout.lockURL
        self.ownerPID = ownerPID
        self.ownerBundleID = ownerBundleID
        self.ownerToken = ownerToken
    }

    public init(lockURL: URL,
                ownerPID: Int32 = getpid(),
                ownerBundleID: String = MeetingSessionLock.defaultBundleID,
                ownerToken: UUID = UUID()) {
        self.lockURL = lockURL
        self.ownerPID = ownerPID
        self.ownerBundleID = ownerBundleID
        self.ownerToken = ownerToken
    }

    public static var defaultBundleID: String {
        Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    }

    // MARK: - Reading

    /// Nil when there is no lock file or it is unreadable.
    public static func read(at url: URL) -> MeetingSessionLease? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? MeetingManifestStore.decoder.decode(MeetingSessionLease.self, from: data)
    }

    public func readLease() -> MeetingSessionLease? { Self.read(at: lockURL) }

    /// Does a process with this PID exist? `EPERM` counts as alive: the process
    /// is there, we just do not own it.
    public static func processExists(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// A live PID is always treated as a live owner, even when its heartbeat is
    /// stale. Recovery proves exclusive ownership by acquiring the advisory
    /// guard before it mutates anything; heartbeat age is health information,
    /// not permission to fence out a process that may still be recording.
    public static func isAlive(_ lease: MeetingSessionLease,
                               now: Date = Date(),
                               isProcessRunning: (Int32) -> Bool = MeetingSessionLock.processExists) -> Bool {
        _ = now
        return isProcessRunning(lease.ownerPID)
    }

    public static func isStale(_ lease: MeetingSessionLease,
                               now: Date = Date(),
                               isProcessRunning: (Int32) -> Bool = MeetingSessionLock.processExists) -> Bool {
        !isAlive(lease, now: now, isProcessRunning: isProcessRunning)
    }

    // MARK: - Writing

    /// Take the lease and retain the stable advisory-lock descriptor until
    /// `release()` or process death. The nonblocking `flock` closes the empty-
    /// session race: a second contender fails even while the winner is still
    /// between acquiring the guard and publishing its JSON lease.
    @discardableResult
    public func acquire(now: Date = Date(),
                        isProcessRunning: (Int32) -> Bool = MeetingSessionLock.processExists) throws -> MeetingSessionLease {
        try lock.withLock {
            if held,
               guardDescriptor != nil,
               let existing = readLease(),
               existing.ownerPID == ownerPID,
               existing.ownerToken == ownerToken {
                return existing
            }

            try FileManager.default.createDirectory(
                at: guardURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
#if canImport(Darwin)
            let descriptor = open(
                guardURL.path,
                O_CREAT | O_RDWR | O_CLOEXEC,
                S_IRUSR | S_IWUSR)
            guard descriptor >= 0 else { throw posixError() }

            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                close(descriptor)
                if code == EWOULDBLOCK || code == EAGAIN {
                    // The kernel guard is the ownership proof. Do not infer
                    // which process holds it from a JSON lease that may still
                    // be between replacement writes.
                    throw MeetingSessionLockError.heldByActiveOwner
                }
                throw posixError(code)
            }
#else
            let descriptor: Int32 = -1
#endif

            do {
                if let existing = readLease(),
                   existing.ownerPID != ownerPID || existing.ownerToken != ownerToken {
                    // Successfully acquiring the guard proves that a tokened
                    // current-protocol lease no longer has an owner, even if
                    // its PID has since been reused by another recorder. A
                    // tokenless legacy owner never promised to hold this guard,
                    // so its live PID must remain fail-closed.
                    if existing.ownerToken == nil,
                       isProcessRunning(existing.ownerPID) {
                        throw MeetingSessionLockError.heldByLiveOwner(existing)
                    }
                    log.warning("Taking over a dead meeting session lease",
                                detail: "pid \(existing.ownerPID), heartbeat \(existing.heartbeatAt)")
                }
                let lease = MeetingSessionLease(
                    ownerPID: ownerPID,
                    ownerBundleID: ownerBundleID,
                    ownerToken: ownerToken,
                    heartbeatAt: now)
                try write(lease)
                held = true
                guardDescriptor = descriptor
                return lease
            } catch {
#if canImport(Darwin)
                _ = flock(descriptor, LOCK_UN)
                close(descriptor)
#endif
                throw error
            }
        }
    }

    /// Refresh the heartbeat. Call at least twice per staleness window.
    @discardableResult
    public func heartbeat(now: Date = Date()) throws -> MeetingSessionLease {
        try lock.withLock {
            guard held,
                  guardDescriptor != nil,
                  readLease()?.ownerToken == ownerToken else {
                releaseGuardDescriptor()
                throw MeetingSessionLockError.notHeld
            }
            let lease = MeetingSessionLease(
                ownerPID: ownerPID,
                ownerBundleID: ownerBundleID,
                ownerToken: ownerToken,
                heartbeatAt: now)
            try write(lease)
            return lease
        }
    }

    /// Recommended heartbeat cadence: half the staleness window, so one missed
    /// beat never declares a live session dead.
    public static var heartbeatInterval: TimeInterval { MeetingSessionLease.staleAfter / 2 }

    /// Remove the lock file. Safe to call when not held.
    public func release() {
        lock.withLock {
            guard guardDescriptor != nil else {
                held = false
                return
            }
            if readLease()?.ownerToken == ownerToken {
                do {
                    try FileManager.default.removeItem(at: lockURL)
                } catch CocoaError.fileNoSuchFile {
                    // Idempotent release.
                } catch {
                    log.error("Could not remove meeting session lease", detail: "\(error)")
                }
            }
            releaseGuardDescriptor()
        }
    }

    public var isHeldByThisProcess: Bool {
        lock.withLock { held && guardDescriptor != nil }
    }

    private func write(_ lease: MeetingSessionLease) throws {
        let data = try MeetingManifestStore.encoder.encode(lease)
        try FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try DurableFile.writeAtomicSynced(data, to: lockURL)
    }

    /// Caller must hold `lock`. Closing the descriptor releases `flock`; the
    /// kernel performs the same cleanup if this process crashes.
    private func releaseGuardDescriptor() {
        held = false
        guard let descriptor = guardDescriptor else { return }
        guardDescriptor = nil
#if canImport(Darwin)
        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
#endif
    }

    private func posixError(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    deinit {
        release()
    }
}
