//
//  MeetingDetectionSettings.swift
//  TalkieKit
//
//  TLK-039 M4: the detection preferences, in the shared suite so TalkieAgent
//  (which runs the monitor) and Talkie (which owns the Settings UI and the
//  prompt) read exactly the same values.
//
//  Keys are namespaced `meeting.*` and declared here rather than in
//  `AgentSettingsKey`, so the meeting lane owns its own surface.
//
//  Nothing in here is a credential, so the plaintext shared mirror is fine.
//

import Foundation

/// What to do when a given app is detected in a meeting.
public enum MeetingAppPreference: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Prompt every time. The default, and the only behaviour that can start a
    /// recording — and only after the user says yes.
    case ask
    /// Never prompt for this app again. Detection still runs; the prompt is
    /// suppressed. Undoable in Settings → Meetings.
    case never

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ask: return "Always ask"
        case .never: return "Never for this app"
        }
    }
}

public enum MeetingSettingsKey {
    /// Bool. Master switch for the signal monitor (default: true).
    public static let detectionEnabled = "meeting.detectionEnabled"
    /// Double, seconds. How long an end signal must persist before a recording
    /// stops on the user's behalf (default: 600, per
    /// `docs/specs/tlk-039-meeting-note-taker.md:378-383`). The bound is
    /// necessary, not sufficient — both feeds must also be silent; see
    /// `MeetingAutoStopEvaluator`.
    public static let autoStopBoundSeconds = "meeting.autoStopBoundSeconds"
    /// JSON `[bundleID: MeetingAppPreference.rawValue]`. Absent means `.ask`.
    public static let appPreferences = "meeting.appPreferences"
    /// Bool. Re-prompt after wake when a meeting session is still recording
    /// (default: true).
    public static let wakeRepromptEnabled = "meeting.wakeRepromptEnabled"
}

/// Reader/writer over the shared suite. Cheap enough to read per poll; there is
/// no in-memory cache on purpose, so a change made in Talkie is visible to the
/// Agent on its next tick without any notification plumbing.
/// `@unchecked` because `UserDefaults` is thread-safe but not annotated.
public struct MeetingDetectionSettings: @unchecked Sendable {

    public static let autoStopBoundRange: ClosedRange<TimeInterval> = 30...900

    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? TalkieSharedSettings
    }

    public var detectionEnabled: Bool {
        get { defaults.object(forKey: MeetingSettingsKey.detectionEnabled) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: MeetingSettingsKey.detectionEnabled) }
    }

    public var wakeRepromptEnabled: Bool {
        get { defaults.object(forKey: MeetingSettingsKey.wakeRepromptEnabled) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: MeetingSettingsKey.wakeRepromptEnabled) }
    }

    /// Clamped on read as well as write: a hand-edited plist must not be able
    /// to make auto-stop instantaneous.
    public var autoStopBoundSeconds: TimeInterval {
        get {
            let stored = defaults.object(forKey: MeetingSettingsKey.autoStopBoundSeconds) as? Double
            guard let stored else { return MeetingAutoStopEvaluator.defaultBoundSeconds }
            return min(max(stored, Self.autoStopBoundRange.lowerBound), Self.autoStopBoundRange.upperBound)
        }
        nonmutating set {
            let clamped = min(max(newValue, Self.autoStopBoundRange.lowerBound),
                              Self.autoStopBoundRange.upperBound)
            defaults.set(clamped, forKey: MeetingSettingsKey.autoStopBoundSeconds)
        }
    }

    // MARK: Per-app preferences

    public var appPreferences: [String: MeetingAppPreference] {
        get {
            guard let raw = defaults.string(forKey: MeetingSettingsKey.appPreferences),
                  let data = raw.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String: MeetingAppPreference].self, from: data)
            else { return [:] }
            return decoded
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue),
                  let raw = String(data: data, encoding: .utf8) else { return }
            defaults.set(raw, forKey: MeetingSettingsKey.appPreferences)
        }
    }

    public func preference(for bundleID: String) -> MeetingAppPreference {
        appPreferences[bundleID] ?? .ask
    }

    public func setPreference(_ preference: MeetingAppPreference, for bundleID: String) {
        var current = appPreferences
        if preference == .ask {
            current.removeValue(forKey: bundleID)
        } else {
            current[bundleID] = preference
        }
        appPreferences = current
    }

    /// Whether a candidate is allowed to reach the user at all.
    public func shouldPrompt(for candidate: MeetingSignalCandidate) -> Bool {
        detectionEnabled && preference(for: candidate.bundleID) == .ask
    }
}
