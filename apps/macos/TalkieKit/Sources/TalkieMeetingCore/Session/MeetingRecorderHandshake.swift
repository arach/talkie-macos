// TLK-039: the contract between the meeting-recorder process and its
// supervisor (TalkieAgent). Everything crosses over files in the session
// directory plus one unix control socket — no XPC, no launchd, nothing the
// durability ladder does not already trust:
//
//   <session root>/session.json   what to record (written once by the spawner)
//   <session root>/status.json    live status, rewritten atomically (recorder)
//   <session root>/stop.json      the stop result, written at finalize
//   <session root>/resume-blocked.json  durable sleep/power consent fence
//   /tmp/talkie-meeting-<uid>/<session>.sock   control socket (recorder listens)
//
// The lease (`session.lock`) stays the liveness source of truth; status.json
// is a convenience mirror for menus and CLIs, never an authority.

#if os(macOS)
import Foundation

// MARK: - Files

public enum MeetingRecorderFiles {
    public static func sessionConfigURL(sessionRoot: URL) -> URL {
        sessionRoot.appendingPathComponent("session.json")
    }

    public static func statusURL(sessionRoot: URL) -> URL {
        sessionRoot.appendingPathComponent("status.json")
    }

    public static func stopResultURL(sessionRoot: URL) -> URL {
        sessionRoot.appendingPathComponent("stop.json")
    }

    public static func resumeFenceURL(sessionRoot: URL) -> URL {
        sessionRoot.appendingPathComponent("resume-blocked.json")
    }

    /// Unix socket paths are capped at ~104 bytes, which the session directory
    /// under Application Support exceeds — so sockets live under a short,
    /// per-user /tmp directory keyed by session UUID.
    public static func controlSocketURL(sessionID: UUID) -> URL {
        let dir = URL(fileURLWithPath: "/tmp/talkie-meeting-\(getuid())", isDirectory: true)
        return dir.appendingPathComponent("\(sessionID.uuidString).sock")
    }

    public static func ensureControlSocketDirectory() throws {
        let dir = URL(fileURLWithPath: "/tmp/talkie-meeting-\(getuid())", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }
}

// MARK: - Spawn config

/// `session.json`: everything the recorder needs to run one session. Written
/// by the supervisor before spawn; read once by the recorder at launch. On a
/// respawn after a recorder crash the same file is reused — the session
/// resumes from the manifest.
public struct MeetingRecorderSessionConfig: Codable, Sendable {
    public var sessionID: UUID
    public var meetingRecordingsDirectory: URL
    /// Where the finalized playback canonical is promoted.
    public var audioDirectory: URL
    /// "global" taps everything but the recorder; "processes" scopes to
    /// `bundleIDs`.
    public var scopeKind: MeetingTapScopeKind
    public var bundleIDs: [String]
    public var title: String
    /// Core Audio device UID to pin the mic input to; `nil` records the system
    /// default input.
    public var micDeviceUID: String?
    /// The macOS boot that established the manifest's host-time epoch. Older
    /// configs decode nil and therefore fail closed instead of resuming across
    /// a reboot into a new `mach_absolute_time` epoch.
    public var bootSessionID: String?
    /// Hard ceiling on session duration. However supervision fails, the
    /// recorder never outlives this: it stops, finalizes, and exits.
    public var maxSessionSeconds: TimeInterval

    /// Long enough for any real meeting, short enough that a truly orphaned
    /// recorder is bounded to one working day's worth of audio, not forever.
    public static let defaultMaxSessionSeconds: TimeInterval = 8 * 60 * 60

    public init(sessionID: UUID,
                meetingRecordingsDirectory: URL,
                audioDirectory: URL,
                scopeKind: MeetingTapScopeKind,
                bundleIDs: [String],
                title: String = "Meeting",
                micDeviceUID: String? = nil,
                bootSessionID: String? = MeetingBootSession.currentIdentifier,
                maxSessionSeconds: TimeInterval = MeetingRecorderSessionConfig.defaultMaxSessionSeconds) {
        self.sessionID = sessionID
        self.meetingRecordingsDirectory = meetingRecordingsDirectory
        self.audioDirectory = audioDirectory
        self.scopeKind = scopeKind
        self.bundleIDs = bundleIDs
        self.title = title
        self.micDeviceUID = micDeviceUID
        self.bootSessionID = bootSessionID
        self.maxSessionSeconds = maxSessionSeconds
    }

    // Directories ride as plain filesystem paths so session.json stays
    // hand-readable and a path-style value never decodes into a schemeless URL.
    private enum CodingKeys: String, CodingKey {
        case sessionID, meetingRecordingsDirectory, audioDirectory, scopeKind,
             bundleIDs, title, micDeviceUID, bootSessionID, maxSessionSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(UUID.self, forKey: .sessionID)
        meetingRecordingsDirectory = URL(fileURLWithPath: try container.decode(String.self, forKey: .meetingRecordingsDirectory), isDirectory: true)
        audioDirectory = URL(fileURLWithPath: try container.decode(String.self, forKey: .audioDirectory), isDirectory: true)
        scopeKind = try container.decode(MeetingTapScopeKind.self, forKey: .scopeKind)
        bundleIDs = try container.decode([String].self, forKey: .bundleIDs)
        title = try container.decode(String.self, forKey: .title)
        micDeviceUID = try container.decodeIfPresent(String.self, forKey: .micDeviceUID)
        bootSessionID = try container.decodeIfPresent(String.self, forKey: .bootSessionID)
        maxSessionSeconds = try container.decode(TimeInterval.self, forKey: .maxSessionSeconds)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(meetingRecordingsDirectory.path, forKey: .meetingRecordingsDirectory)
        try container.encode(audioDirectory.path, forKey: .audioDirectory)
        try container.encode(scopeKind, forKey: .scopeKind)
        try container.encode(bundleIDs, forKey: .bundleIDs)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(micDeviceUID, forKey: .micDeviceUID)
        try container.encodeIfPresent(bootSessionID, forKey: .bootSessionID)
        try container.encode(maxSessionSeconds, forKey: .maxSessionSeconds)
    }

    public static func load(sessionRoot: URL) throws -> MeetingRecorderSessionConfig {
        let data = try Data(contentsOf: MeetingRecorderFiles.sessionConfigURL(sessionRoot: sessionRoot))
        return try MeetingManifestStore.decoder.decode(MeetingRecorderSessionConfig.self, from: data)
    }

    public func save(sessionRoot: URL) throws {
        let data = try MeetingManifestStore.encoder.encode(self)
        try DurableFile.writeAtomicSynced(data, to: MeetingRecorderFiles.sessionConfigURL(sessionRoot: sessionRoot))
    }
}

// MARK: - Status file

/// `status.json`: the recorder's live status, rewritten atomically on every
/// state change and on a short cadence. `updatedAt` is the staleness signal
/// for readers that cannot check the lease.
public struct MeetingRecorderStatusFile: Codable, Sendable {
    public var pid: Int32
    public var updatedAt: Date
    public var status: MeetingCaptureStatus
    /// A start or capture failure the supervisor should surface. The recorder
    /// exits non-zero after writing it.
    public var lastError: String?

    public init(pid: Int32, updatedAt: Date, status: MeetingCaptureStatus, lastError: String? = nil) {
        self.pid = pid
        self.updatedAt = updatedAt
        self.status = status
        self.lastError = lastError
    }

    public static func read(sessionRoot: URL) -> MeetingRecorderStatusFile? {
        guard let data = try? Data(contentsOf: MeetingRecorderFiles.statusURL(sessionRoot: sessionRoot)) else {
            return nil
        }
        return try? MeetingManifestStore.decoder.decode(MeetingRecorderStatusFile.self, from: data)
    }

    public func write(sessionRoot: URL) {
        guard let data = try? MeetingManifestStore.encoder.encode(self) else { return }
        // Atomic replace, no fsync: status is a mirror, never an authority.
        try? data.write(to: MeetingRecorderFiles.statusURL(sessionRoot: sessionRoot),
                        options: .atomic)
    }
}

// MARK: - Control protocol

/// The wire coder for the control socket. COMPACT output is load-bearing: the
/// protocol is one JSON object per line, so the manifest encoder's
/// pretty-printing (newlines inside the object) would truncate every read at
/// the first `{`.
public enum MeetingRecorderWire {
    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    public static var decoder: JSONDecoder { MeetingManifestStore.decoder }
}

/// One JSON object per line over the control socket; one response line back.
public enum MeetingRecorderCommand: String, Codable, Sendable {
    case status, pause, resume, stop, discard, addUserNote
}

public struct MeetingRecorderRequest: Codable, Sendable {
    public var cmd: MeetingRecorderCommand
    /// stop only: "user" (default) or "autoStopped".
    public var reason: MeetingStopReason?
    public var noteID: UUID?
    public var noteText: String?

    public init(cmd: MeetingRecorderCommand, reason: MeetingStopReason? = nil,
                noteID: UUID? = nil, noteText: String? = nil) {
        self.cmd = cmd
        self.reason = reason
        self.noteID = noteID
        self.noteText = noteText
    }
}

public struct MeetingRecorderResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    public var status: MeetingCaptureStatus?
    public var stopResult: MeetingCaptureStopResult?
    public var userNote: MeetingUserNote?

    public init(ok: Bool, error: String? = nil,
                status: MeetingCaptureStatus? = nil,
                stopResult: MeetingCaptureStopResult? = nil,
                userNote: MeetingUserNote? = nil) {
        self.ok = ok
        self.error = error
        self.status = status
        self.stopResult = stopResult
        self.userNote = userNote
    }
}
#endif
