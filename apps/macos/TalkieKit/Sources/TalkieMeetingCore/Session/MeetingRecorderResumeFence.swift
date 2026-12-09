// Automatic recorder respawn is safe only inside the boot session that
// created the capture timeline, and only until a system power transition.
// `mach_absolute_time` resets across reboot, while sleep is an explicit
// consent boundary: waking must require a fresh user action.

#if os(macOS)
import Darwin
import Foundation

public enum MeetingBootSession {
    /// Stable for one macOS boot and different after reboot. Failure is
    /// represented as nil so callers can fail closed instead of risking a
    /// cross-epoch resume.
    public static var currentIdentifier: String? {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        let result = sysctlbyname("kern.boottime", &bootTime, &size, nil, 0)
        guard result == 0, size == MemoryLayout<timeval>.size else { return nil }
        return "\(bootTime.tv_sec).\(bootTime.tv_usec)"
    }
}

/// Durable, session-scoped marker that forbids automatic respawn. It is never
/// cleared: continuing after sleep creates a new user-authorized session.
public enum MeetingRecorderResumeFence {
    public enum Reason: String, Codable, Sendable {
        case systemSleep
        case powerOff
    }

    private struct Marker: Codable {
        var reason: Reason
        var createdAt: Date
        var bootSessionID: String?
    }

    public static func block(
        sessionRoot: URL,
        reason: Reason,
        createdAt: Date = Date(),
        bootSessionID: String? = MeetingBootSession.currentIdentifier
    ) throws {
        try FileManager.default.createDirectory(
            at: sessionRoot,
            withIntermediateDirectories: true)
        let marker = Marker(
            reason: reason,
            createdAt: createdAt,
            bootSessionID: bootSessionID)
        let data = try MeetingManifestStore.encoder.encode(marker)
        try DurableFile.writeAtomicSynced(
            data,
            to: MeetingRecorderFiles.resumeFenceURL(sessionRoot: sessionRoot))
    }

    /// Marker presence is authoritative even if its diagnostic payload was
    /// damaged. A corrupt marker must never turn automatic capture back on.
    public static func isBlocked(sessionRoot: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: MeetingRecorderFiles.resumeFenceURL(sessionRoot: sessionRoot).path)
    }

    public static func permitsAutomaticResume(
        recordedBootSessionID: String?,
        currentBootSessionID: String?,
        isPowerTransitionBlocked: Bool
    ) -> Bool {
        guard !isPowerTransitionBlocked,
              let recordedBootSessionID,
              let currentBootSessionID else { return false }
        return recordedBootSessionID == currentBootSessionID
    }
}
#endif
