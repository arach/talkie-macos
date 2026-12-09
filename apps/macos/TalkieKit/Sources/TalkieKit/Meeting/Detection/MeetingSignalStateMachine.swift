//
//  MeetingSignalStateMachine.swift
//  TalkieKit
//
//  TLK-039 M4 detection: the debounce state machine that turns a stream of
//  sampled snapshots into start candidates and end signals.
//
//  Pure and deterministic — time arrives inside the snapshot, never from
//  `Date()` — so the whole thing is unit-testable without CoreAudio.
//
//  Contract: emitting `.candidateStarted` earns the right to *ask*. It never
//  starts a recording. The app owns the prompt, and the user owns the answer.
//

import Foundation

/// Rolls sampled snapshots into debounced meeting start/end signals.
public struct MeetingSignalStateMachine: Sendable {

    // MARK: - Configuration

    public struct Configuration: Sendable, Equatable {
        /// A candidate must hold the mic this long before it is worth asking
        /// about. Guards against a mic tap-and-release (a notification chime,
        /// a browser permission probe) turning into a prompt.
        public var startDebounce: TimeInterval
        /// A candidate must have released the mic this long before the meeting
        /// counts as over. Guards against device switches and tap rebinds.
        public var endDebounce: TimeInterval
        /// Candidates below this are not surfaced at all.
        public var minimumConfidence: MeetingSignalConfidence

        public static let startDebounceDefault: TimeInterval = 3
        public static let endDebounceDefault: TimeInterval = 8

        public init(startDebounce: TimeInterval = Configuration.startDebounceDefault,
                    endDebounce: TimeInterval = Configuration.endDebounceDefault,
                    minimumConfidence: MeetingSignalConfidence = .possible) {
            self.startDebounce = startDebounce
            self.endDebounce = endDebounce
            self.minimumConfidence = minimumConfidence
        }
    }

    // MARK: - Events

    public enum Event: Sendable, Equatable {
        /// A candidate cleared the start debounce. Prompt-worthy.
        case candidateStarted(MeetingSignalCandidate)
        /// The active candidate's confidence rose (Zoom's `CptHost` appeared
        /// after the mic grab, a browser started playing remote audio). Lets
        /// the app sharpen an already-shown prompt without re-asking.
        case candidateUpgraded(MeetingSignalCandidate)
        /// The active candidate cleared the end debounce. Drives the
        /// "meeting ended?" prompt and arms auto-stop.
        case candidateEnded(MeetingSignalEnd)
    }

    // MARK: - State

    public struct Pending: Sendable, Equatable {
        public var candidate: MeetingSignalCandidate
        public var firstSeenAt: Date
    }

    public private(set) var configuration: Configuration
    public private(set) var catalog: MeetingAppCatalog

    /// The candidate currently believed to be a live meeting.
    public private(set) var active: MeetingSignalCandidate?
    /// A candidate serving out its start debounce.
    public private(set) var pending: Pending?
    /// First sample in which the active candidate stopped holding the mic.
    public private(set) var signalLostSince: Date?
    /// The most recent end signal, retained so a poller that missed the event
    /// can still see it (and so auto-stop has something to arm against).
    public private(set) var lastEnded: MeetingSignalEnd?
    public private(set) var lastSnapshotAt: Date?
    public private(set) var micInUse: Bool = false

    public init(catalog: MeetingAppCatalog = .default,
                configuration: Configuration = Configuration()) {
        self.catalog = catalog
        self.configuration = configuration
    }

    public mutating func apply(configuration: Configuration) {
        self.configuration = configuration
    }

    // MARK: - Ingest

    /// Folds one sampling pass into the machine and returns what changed.
    @discardableResult
    public mutating func ingest(_ snapshot: MeetingSignalSnapshot) -> [Event] {
        lastSnapshotAt = snapshot.at
        micInUse = snapshot.micInUse

        let candidates = catalog.classify(snapshot)
            .filter { $0.confidence >= configuration.minimumConfidence }

        if active != nil {
            return ingestWhileActive(candidates, at: snapshot.at)
        }
        return ingestWhileIdle(candidates, at: snapshot.at)
    }

    private mutating func ingestWhileActive(_ candidates: [MeetingSignalCandidate],
                                            at now: Date) -> [Event] {
        guard var current = active else { return [] }
        // A second app never starts while one meeting is live: the user is in
        // one meeting, and a second prompt on top of an unanswered one is noise.
        pending = nil

        guard let match = candidates.first(where: { $0.bundleID == current.bundleID }) else {
            if signalLostSince == nil { signalLostSince = now }
            guard let lostAt = signalLostSince,
                  now.timeIntervalSince(lostAt) >= configuration.endDebounce else { return [] }
            let end = MeetingSignalEnd(candidate: current, signalLostAt: lostAt, endedAt: now)
            active = nil
            signalLostSince = nil
            lastEnded = end
            return [.candidateEnded(end)]
        }

        // Signal is back (or never really went): the end debounce resets.
        signalLostSince = nil
        guard match.confidence > current.confidence else { return [] }
        current.confidence = match.confidence
        current.evidence = match.evidence
        active = current
        return [.candidateUpgraded(current)]
    }

    private mutating func ingestWhileIdle(_ candidates: [MeetingSignalCandidate],
                                          at now: Date) -> [Event] {
        guard let best = candidates.first else {
            pending = nil
            return []
        }

        if var existing = pending, existing.candidate.bundleID == best.bundleID {
            // Same app, still counting down. Keep the strongest reading so the
            // prompt copy reflects everything seen during the debounce.
            if best.confidence > existing.candidate.confidence {
                existing.candidate.confidence = best.confidence
                existing.candidate.evidence = best.evidence
            }
            pending = existing
        } else {
            pending = Pending(candidate: best, firstSeenAt: now)
        }

        guard let counting = pending,
              now.timeIntervalSince(counting.firstSeenAt) >= configuration.startDebounce else { return [] }

        var started = counting.candidate
        started.detectedAt = counting.firstSeenAt
        started.id = MeetingSignalCandidate.makeID(bundleID: started.bundleID,
                                                   detectedAt: counting.firstSeenAt)
        active = started
        pending = nil
        signalLostSince = nil
        return [.candidateStarted(started)]
    }

    // MARK: - External transitions

    /// Drops the active candidate without emitting an end signal. Used when the
    /// user starts recording from the prompt (the app now owns the session) or
    /// when detection is turned off.
    public mutating func reset() {
        active = nil
        pending = nil
        signalLostSince = nil
    }

    /// Forgets the retained end signal once the app has acted on it, so a
    /// stale end never re-arms auto-stop after the user chose to keep going.
    public mutating func clearLastEnded() {
        lastEnded = nil
    }
}
