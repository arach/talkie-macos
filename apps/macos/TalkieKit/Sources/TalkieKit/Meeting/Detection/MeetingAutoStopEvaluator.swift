//
//  MeetingAutoStopEvaluator.swift
//  TalkieKit
//
//  TLK-039 M4: the only path by which a meeting recording stops without the
//  user touching anything.
//
//  The rule, stated once: a recording auto-stops only when the meeting-end
//  signal for *the app being recorded* has persisted for the full bound AND
//  both feeds have been silent for a sustained window. Any return of the
//  signal, any scope mismatch, any missing end signal, any audible audio on
//  either feed — all of them mean "keep recording". Silence alone never stops a
//  session; there must be an end signal, and it must survive the whole bound.
//
//  SILENCE GATE (TLK-039 review B4). The end signal says the meeting app let go
//  of the mic. It does not say the conversation ended: a Zoom call that moved
//  to the room, a browser that swapped tabs, or a client that crashed and was
//  reopened all look identical to it. So the bound is necessary and not
//  sufficient — the recording also has to be capturing nothing. Feed silence
//  arrives as "seconds since this feed last carried audible audio"
//  (`MeetingFeedActivityTracker`); any audible packet on either feed pushes the
//  due time back out by the full silence window, so the countdown restarts
//  rather than resuming.
//
//  THE BOUND (TLK-039 review B4, second half). Two source documents disagreed:
//  the spec says an unanswered prompt for **10 minutes** with silence on both
//  feeds (`docs/specs/tlk-039-meeting-note-taker.md:378-383`); the day-2
//  execution plan said a two-minute default. The spec wins — it is the source
//  of truth for this ticket — so the default bound is 600 s. The range stays
//  30 s to 15 min, so anyone who wants the plan's two minutes can still set it.
//
//  SNOOZE (TLK-039 review B1). "Keep recording" on the meeting-ended prompt
//  has to actually keep it. The chosen semantic is **snooze-per-end-signal**:
//  the user's answer applies to the end signal they were asked about, and to
//  that one only. Concretely:
//
//    - the snooze is keyed by `endKey(for:)` — candidate id + the instant the
//      end debounce elapsed;
//    - while the held end signal still carries that key, auto-stop reports
//      `.snoozed` and never stops the session, no matter how long the signal
//      stays gone. There is no second countdown running behind the user's back;
//    - re-arming needs a NEW end cycle: the meeting signal has to resume (a
//      fresh candidate) and end again, which mints a new key. Starting or
//      ending a session clears the snooze too.
//
//  So the honest sentence for the UI is "Talkie will not stop this recording on
//  its own again unless the meeting starts and ends again" — not "we will ask
//  you again in N minutes", which no timer here would back up.
//

import Foundation

/// Decides whether an end signal has aged into an auto-stop.
public struct MeetingAutoStopEvaluator: Sendable, Equatable {

    /// Default bound between "the meeting app let go of the mic" and "stop the
    /// recording on the user's behalf": ten minutes, per
    /// `docs/specs/tlk-039-meeting-note-taker.md:378-383`. See the file header
    /// for why this is 600 and not the day-2 plan's 120.
    public static let defaultBoundSeconds: TimeInterval = 600

    /// How long both feeds must have been silent before the bound is allowed to
    /// fire. Short relative to the bound: it is the "and both feeds show
    /// silence" clause, not a second waiting period, and a meeting that is
    /// genuinely over goes quiet within a minute of the app letting go.
    public static let defaultSilenceWindowSeconds: TimeInterval = 60

    /// Bound in seconds. Clamped on the way in: a zero or negative bound would
    /// make auto-stop instantaneous, which is exactly the behaviour the
    /// prompt-only contract forbids.
    public private(set) var bound: TimeInterval

    /// Sustained-silence window in seconds, clamped the same way.
    public private(set) var silenceWindow: TimeInterval

    public init(bound: TimeInterval = MeetingAutoStopEvaluator.defaultBoundSeconds,
                silenceWindow: TimeInterval = MeetingAutoStopEvaluator.defaultSilenceWindowSeconds) {
        self.bound = max(1, bound)
        self.silenceWindow = max(1, silenceWindow)
    }

    public struct Input: Sendable, Equatable {
        /// Whether a meeting session is currently recording.
        public var isRecording: Bool
        /// The tap scope of the running session, as reported by
        /// `GET /meeting/status`. Empty means a global scope, which never
        /// auto-stops: a global tap is not attributable to one app.
        public var recordingScopeBundleIDs: [String]
        /// The end signal held by the monitor, if any.
        public var end: MeetingSignalEnd?
        /// Whether a candidate is live again. Cancels a pending auto-stop.
        public var signalResumed: Bool
        /// The end signal the user answered "Keep recording" to, as
        /// `MeetingAutoStopEvaluator.endKey(for:)`. Auto-stop stays disarmed
        /// while the held end signal still has this key.
        public var snoozedEndKey: String?
        /// How long the mic feed has carried no audible audio. `nil` means the
        /// Agent could not measure the feed, which holds auto-stop off: a
        /// missing measurement is never evidence of silence.
        public var secondsSinceMicActivity: TimeInterval?
        /// The same for the system-audio feed.
        public var secondsSinceSystemActivity: TimeInterval?
        public var now: Date

        public init(isRecording: Bool,
                    recordingScopeBundleIDs: [String],
                    end: MeetingSignalEnd?,
                    signalResumed: Bool,
                    snoozedEndKey: String? = nil,
                    secondsSinceMicActivity: TimeInterval? = nil,
                    secondsSinceSystemActivity: TimeInterval? = nil,
                    now: Date) {
            self.isRecording = isRecording
            self.recordingScopeBundleIDs = recordingScopeBundleIDs
            self.end = end
            self.signalResumed = signalResumed
            self.snoozedEndKey = snoozedEndKey
            self.secondsSinceMicActivity = secondsSinceMicActivity
            self.secondsSinceSystemActivity = secondsSinceSystemActivity
            self.now = now
        }
    }

    public enum Decision: Sendable, Equatable {
        /// Nothing to do — not recording, no end signal, scope mismatch, or the
        /// signal came back.
        case idle
        /// The bound is running down. `remaining` is what is left of it.
        case armed(dueAt: Date, remaining: TimeInterval)
        /// The user answered "Keep recording" to this end signal. No countdown
        /// runs; only a fresh end cycle can arm one again.
        case snoozed(end: MeetingSignalEnd)
        /// The end signal is held and in scope, but feed silence cannot be
        /// measured, so there is no honest due time to show. Auto-stop is off
        /// until the Agent reports both feeds.
        case waitingForSilence(end: MeetingSignalEnd)
        /// The bound elapsed with the signal still gone and both feeds silent
        /// for the whole silence window. Stop the session.
        case stop(end: MeetingSignalEnd)
    }

    /// Identity of one end signal: which candidate ended, and when the end
    /// debounce elapsed. A meeting that resumes and ends again produces a
    /// different key, which is what re-arms auto-stop after a snooze.
    public static func endKey(for end: MeetingSignalEnd) -> String {
        "\(end.candidate.id)@\(end.endedAt.timeIntervalSince1970)"
    }

    public func evaluate(_ input: Input) -> Decision {
        guard input.isRecording, !input.signalResumed, let end = input.end else { return .idle }
        guard !input.recordingScopeBundleIDs.isEmpty else { return .idle }
        guard Self.scope(input.recordingScopeBundleIDs, covers: end.candidate) else { return .idle }
        // Checked after the scope guards so a snooze can never be credited to a
        // session the evaluator would not have stopped anyway.
        guard input.snoozedEndKey != Self.endKey(for: end) else { return .snoozed(end: end) }

        // An unmeasured feed is not a silent feed. Holding here is the same
        // safety direction the whole evaluator takes: auto-stop fires on
        // evidence, never on the absence of it.
        guard let micSilence = input.secondsSinceMicActivity,
              let systemSilence = input.secondsSinceSystemActivity else {
            return .waitingForSilence(end: end)
        }

        // The due time is the latest of the three clauses, so a late packet on
        // either feed pushes it back out by the whole silence window rather
        // than resuming a part-served countdown.
        let boundDueAt = end.endedAt.addingTimeInterval(bound)
        let micDueAt = input.now.addingTimeInterval(silenceWindow - max(0, micSilence))
        let systemDueAt = input.now.addingTimeInterval(silenceWindow - max(0, systemSilence))
        let dueAt = max(boundDueAt, micDueAt, systemDueAt)

        let remaining = dueAt.timeIntervalSince(input.now)
        return remaining > 0 ? .armed(dueAt: dueAt, remaining: remaining) : .stop(end: end)
    }

    /// Scope match is substring-symmetric because the session may have been
    /// started with the app's bundle ID while the tap resolved a helper's
    /// (`com.google.Chrome` vs `com.google.Chrome.helper`).
    public static func scope(_ scopeBundleIDs: [String],
                             covers candidate: MeetingSignalCandidate) -> Bool {
        let needles = candidate.tapBundleIDs + [candidate.bundleID]
        return scopeBundleIDs.contains { scoped in
            needles.contains { needle in
                scoped.localizedCaseInsensitiveContains(needle)
                    || needle.localizedCaseInsensitiveContains(scoped)
            }
        }
    }
}

/// Serialized auto-stop state for `GET /meeting/signals`.
public struct MeetingAutoStopState: Codable, Sendable, Equatable {
    public var armed: Bool
    public var boundSeconds: TimeInterval
    public var dueAt: Date?
    public var remainingSeconds: TimeInterval?
    /// Set while the user's "Keep recording" is holding auto-stop off. Optional
    /// so a report encoded by an older Agent still decodes.
    public var snoozedEndKey: String?
    /// How long both feeds must be silent before the bound may fire.
    public var silenceWindowSeconds: TimeInterval
    /// True when an end signal is held in scope but feed silence could not be
    /// measured, so no countdown is running and none can be quoted.
    public var waitingForSilence: Bool
    /// Last measured silence per feed, so the settings surface can say which
    /// feed is holding the countdown open instead of guessing.
    public var secondsSinceMicActivity: TimeInterval?
    public var secondsSinceSystemActivity: TimeInterval?

    /// True when the running session will not auto-stop until a new meeting-end
    /// cycle happens.
    public var isSnoozed: Bool { snoozedEndKey != nil }

    public init(armed: Bool,
                boundSeconds: TimeInterval,
                dueAt: Date? = nil,
                remainingSeconds: TimeInterval? = nil,
                snoozedEndKey: String? = nil,
                silenceWindowSeconds: TimeInterval = MeetingAutoStopEvaluator.defaultSilenceWindowSeconds,
                waitingForSilence: Bool = false,
                secondsSinceMicActivity: TimeInterval? = nil,
                secondsSinceSystemActivity: TimeInterval? = nil) {
        self.armed = armed
        self.boundSeconds = boundSeconds
        self.dueAt = dueAt
        self.remainingSeconds = remainingSeconds
        self.snoozedEndKey = snoozedEndKey
        self.silenceWindowSeconds = silenceWindowSeconds
        self.waitingForSilence = waitingForSilence
        self.secondsSinceMicActivity = secondsSinceMicActivity
        self.secondsSinceSystemActivity = secondsSinceSystemActivity
    }

    /// Hand-written so the fields added for the silence gate are tolerated as
    /// absent: an Agent that has not been relaunched yet still encodes the old
    /// shape, and the app must keep decoding its reports.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        armed = try container.decodeIfPresent(Bool.self, forKey: .armed) ?? false
        boundSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .boundSeconds)
            ?? MeetingAutoStopEvaluator.defaultBoundSeconds
        dueAt = try container.decodeIfPresent(Date.self, forKey: .dueAt)
        remainingSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .remainingSeconds)
        snoozedEndKey = try container.decodeIfPresent(String.self, forKey: .snoozedEndKey)
        silenceWindowSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .silenceWindowSeconds)
            ?? MeetingAutoStopEvaluator.defaultSilenceWindowSeconds
        waitingForSilence = try container.decodeIfPresent(Bool.self, forKey: .waitingForSilence) ?? false
        secondsSinceMicActivity = try container.decodeIfPresent(TimeInterval.self, forKey: .secondsSinceMicActivity)
        secondsSinceSystemActivity = try container.decodeIfPresent(TimeInterval.self, forKey: .secondsSinceSystemActivity)
    }
}

// MARK: - Bridge payload

/// The body of `GET /v1/agent/meeting/signals`. Shared so the Agent encodes and
/// the Talkie app decodes exactly the same shape.
public struct MeetingSignalReport: Codable, Sendable, Equatable {
    /// Whether the monitor is running.
    public var enabled: Bool
    /// False on hosts below macOS 14.4, where the monitor cannot run at all.
    public var available: Bool
    public var micInUse: Bool
    public var lastEvaluatedAt: Date?
    public var startDebounceSeconds: TimeInterval
    public var endDebounceSeconds: TimeInterval
    /// The active candidate, if a meeting appears to be underway.
    public var candidate: MeetingSignalCandidate?
    /// A candidate serving its start debounce. Informational.
    public var pending: MeetingSignalCandidate?
    public var lastEnded: MeetingSignalEnd?
    public var autoStop: MeetingAutoStopState
    /// The catalog, so the settings per-app list needs no duplicate table.
    public var knownApps: [MeetingAppDescriptor]
    /// Recent transitions, newest last, so a poller that missed a tick can
    /// still reconstruct what happened.
    public var recentEvents: [MeetingSignalEventRecord]

    public init(enabled: Bool,
                available: Bool,
                micInUse: Bool,
                lastEvaluatedAt: Date?,
                startDebounceSeconds: TimeInterval,
                endDebounceSeconds: TimeInterval,
                candidate: MeetingSignalCandidate?,
                pending: MeetingSignalCandidate?,
                lastEnded: MeetingSignalEnd?,
                autoStop: MeetingAutoStopState,
                knownApps: [MeetingAppDescriptor],
                recentEvents: [MeetingSignalEventRecord]) {
        self.enabled = enabled
        self.available = available
        self.micInUse = micInUse
        self.lastEvaluatedAt = lastEvaluatedAt
        self.startDebounceSeconds = startDebounceSeconds
        self.endDebounceSeconds = endDebounceSeconds
        self.candidate = candidate
        self.pending = pending
        self.lastEnded = lastEnded
        self.autoStop = autoStop
        self.knownApps = knownApps
        self.recentEvents = recentEvents
    }

    public static func unavailable() -> MeetingSignalReport {
        MeetingSignalReport(
            enabled: false,
            available: false,
            micInUse: false,
            lastEvaluatedAt: nil,
            startDebounceSeconds: MeetingSignalStateMachine.Configuration.startDebounceDefault,
            endDebounceSeconds: MeetingSignalStateMachine.Configuration.endDebounceDefault,
            candidate: nil,
            pending: nil,
            lastEnded: nil,
            autoStop: MeetingAutoStopState(armed: false,
                                           boundSeconds: MeetingAutoStopEvaluator.defaultBoundSeconds),
            knownApps: MeetingAppCatalog.default.descriptors,
            recentEvents: []
        )
    }
}

/// One transition, flattened for transport.
public struct MeetingSignalEventRecord: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case started
        case upgraded
        case ended
        case autoStopped
    }
    public var kind: Kind
    public var at: Date
    public var bundleID: String
    public var displayName: String
    public var confidence: MeetingSignalConfidence

    public init(kind: Kind, at: Date, bundleID: String, displayName: String,
                confidence: MeetingSignalConfidence) {
        self.kind = kind
        self.at = at
        self.bundleID = bundleID
        self.displayName = displayName
        self.confidence = confidence
    }

    public init(_ event: MeetingSignalStateMachine.Event) {
        switch event {
        case .candidateStarted(let candidate):
            self.init(kind: .started, at: candidate.detectedAt, bundleID: candidate.bundleID,
                      displayName: candidate.displayName, confidence: candidate.confidence)
        case .candidateUpgraded(let candidate):
            self.init(kind: .upgraded, at: candidate.detectedAt, bundleID: candidate.bundleID,
                      displayName: candidate.displayName, confidence: candidate.confidence)
        case .candidateEnded(let end):
            self.init(kind: .ended, at: end.endedAt, bundleID: end.candidate.bundleID,
                      displayName: end.candidate.displayName, confidence: end.candidate.confidence)
        }
    }
}
