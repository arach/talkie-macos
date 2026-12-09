// TLK-039 (Durability ladder, layer 1): the POSIX primitives behind every
// durable write in the meeting recorder.
//
// Everything that must survive `kill -9` or a power cut goes through this file:
// write → F_FULLFSYNC the descriptor → atomically rename into place → fsync the
// parent directory so the rename itself is durable. `fsync` alone is not enough
// on Apple hardware; only F_FULLFSYNC pushes the drive's write cache.

import Foundation
#if canImport(Darwin)
import Darwin
#endif

private let log = Log(.audio)

/// Failure of a durable file operation. `storageExhausted` is separated out
/// because the spec requires capture to stop cleanly rather than retry when the
/// volume fills (TLK-039, "Writer backpressure contract").
public enum DurableFileError: Error, CustomStringConvertible, Equatable {
    case openFailed(path: String, code: Int32)
    case writeFailed(path: String, code: Int32)
    case syncFailed(path: String, code: Int32)
    case renameFailed(from: String, to: String, code: Int32)
    case storageExhausted(path: String, code: Int32)

    public var isStorageExhausted: Bool {
        if case .storageExhausted = self { return true }
        return false
    }

    public var description: String {
        switch self {
        case .openFailed(let path, let code):
            return "open failed for \(path): \(Self.strerror(code))"
        case .writeFailed(let path, let code):
            return "write failed for \(path): \(Self.strerror(code))"
        case .syncFailed(let path, let code):
            return "fsync failed for \(path): \(Self.strerror(code))"
        case .renameFailed(let from, let to, let code):
            return "rename \(from) → \(to) failed: \(Self.strerror(code))"
        case .storageExhausted(let path, let code):
            return "storage exhausted writing \(path): \(Self.strerror(code))"
        }
    }

    static func strerror(_ code: Int32) -> String {
        String(cString: Darwin.strerror(code)) + " (\(code))"
    }
}

/// Durable file operations. Stateless; safe to call from the writer thread.
public enum DurableFile {

    // MARK: - Descriptors

    /// Open (creating if needed) for writing. Truncates by default.
    public static func openForWriting(_ url: URL, truncate: Bool = true) throws -> Int32 {
        let flags = O_WRONLY | O_CREAT | (truncate ? O_TRUNC : 0)
        let fd = retrying { open(url.path, flags, 0o644) }
        guard fd >= 0 else { throw failure(path: url.path, code: errno, kind: .open) }
        return fd
    }

    public static func openForReading(_ url: URL) throws -> Int32 {
        let fd = retrying { open(url.path, O_RDONLY) }
        guard fd >= 0 else { throw DurableFileError.openFailed(path: url.path, code: errno) }
        return fd
    }

    public static func closeDescriptor(_ fd: Int32) {
        guard fd >= 0 else { return }
        _ = retrying { close(fd) }
    }

    // MARK: - Writing

    /// Append `bytes` at the current offset, looping over short writes.
    public static func write(_ bytes: UnsafeRawBufferPointer, to fd: Int32, path: String) throws {
        guard let base = bytes.baseAddress, bytes.count > 0 else { return }
        var offset = 0
        while offset < bytes.count {
            let written = retrying { Darwin.write(fd, base.advanced(by: offset), bytes.count - offset) }
            if written < 0 { throw failure(path: path, code: errno, kind: .write) }
            if written == 0 { throw DurableFileError.writeFailed(path: path, code: EIO) }
            offset += written
        }
    }

    public static func write(_ data: Data, to fd: Int32, path: String) throws {
        try data.withUnsafeBytes { try write($0, to: fd, path: path) }
    }

    /// Positional write, used to patch a WAV header in place after the data
    /// chunk is complete.
    public static func writeAt(_ data: Data, offset: off_t, fd: Int32, path: String) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var done = 0
            while done < raw.count {
                let written = retrying {
                    Darwin.pwrite(fd, base.advanced(by: done), raw.count - done, offset + off_t(done))
                }
                if written < 0 { throw failure(path: path, code: errno, kind: .write) }
                if written == 0 { throw DurableFileError.writeFailed(path: path, code: EIO) }
                done += written
            }
        }
    }

    // MARK: - Syncing

    /// F_FULLFSYNC: push the file's data through the drive's write cache.
    public static func fullSync(fd: Int32, path: String) throws {
        if retrying({ fcntl(fd, F_FULLFSYNC) }) == -1 {
            let fullSyncCode = errno
            // Some filesystems (network volumes, some simulators) reject
            // F_FULLFSYNC; fall back to fsync rather than failing the commit.
            if retrying({ fsync(fd) }) == -1 {
                throw failure(path: path, code: errno == 0 ? fullSyncCode : errno, kind: .sync)
            }
        }
    }

    /// Sync a directory so a `rename` into it is durable.
    public static func syncDirectory(_ url: URL) throws {
        let fd = retrying { open(url.path, O_RDONLY) }
        guard fd >= 0 else { throw DurableFileError.syncFailed(path: url.path, code: errno) }
        defer { closeDescriptor(fd) }
        if retrying({ fcntl(fd, F_FULLFSYNC) }) == -1 {
            if retrying({ fsync(fd) }) == -1 {
                let code = errno
                // Directory syncing is unsupported on a few volume types; a
                // failure there must not fail an otherwise-committed segment.
                if code != ENOTSUP && code != EINVAL && code != ENOTTY {
                    throw DurableFileError.syncFailed(path: url.path, code: code)
                }
            }
        }
    }

    // MARK: - Atomic placement

    public static func rename(from source: URL, to destination: URL) throws {
        if retrying({ Darwin.rename(source.path, destination.path) }) != 0 {
            let code = errno
            if code == ENOSPC || code == EDQUOT {
                throw DurableFileError.storageExhausted(path: destination.path, code: code)
            }
            throw DurableFileError.renameFailed(from: source.path, to: destination.path, code: code)
        }
    }

    /// Write `data` to `url` and F_FULLFSYNC it before returning.
    public static func writeSynced(_ data: Data, to url: URL) throws {
        let fd = try openForWriting(url)
        defer { closeDescriptor(fd) }
        try write(data, to: fd, path: url.path)
        try fullSync(fd: fd, path: url.path)
    }

    /// The synced-temp-file-and-rename protocol: write a sibling temp file,
    /// F_FULLFSYNC it, rename it over the target, then sync the directory.
    /// A reader either sees the whole old file or the whole new one.
    public static func writeAtomicSynced(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(
            ".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        do {
            try writeSynced(data, to: temporary)
            try rename(from: temporary, to: url)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        try syncDirectory(directory)
    }

    // MARK: - Helpers

    private enum FailureKind { case open, write, sync }

    private static func failure(path: String, code: Int32, kind: FailureKind) -> DurableFileError {
        if code == ENOSPC || code == EDQUOT || code == EFBIG {
            return .storageExhausted(path: path, code: code)
        }
        switch kind {
        case .open: return .openFailed(path: path, code: code)
        case .write: return .writeFailed(path: path, code: code)
        case .sync: return .syncFailed(path: path, code: code)
        }
    }

    /// Retry a syscall that was interrupted by a signal.
    private static func retrying<T: BinaryInteger>(_ body: () -> T) -> T {
        while true {
            errno = 0
            let result = body()
            if result == -1 && errno == EINTR { continue }
            return result
        }
    }

    /// Best-effort file size, 0 when unavailable.
    public static func fileSize(of url: URL) -> Int {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? Int else { return 0 }
        return size
    }

    /// Quarantine an artifact that failed validation, per the TLK-032 `.problem`
    /// retention rule. Returns the quarantined URL, or nil if it could not be moved.
    @discardableResult
    public static func quarantine(_ url: URL) -> URL? {
        let destination = url.deletingPathExtension().appendingPathExtension("problem")
        try? FileManager.default.removeItem(at: destination)
        do {
            try rename(from: url, to: destination)
            log.warning("Quarantined meeting artifact", detail: destination.lastPathComponent)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }
}
