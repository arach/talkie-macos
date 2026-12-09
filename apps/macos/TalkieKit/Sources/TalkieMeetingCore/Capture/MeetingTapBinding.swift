//
//  MeetingTapBinding.swift
//  TalkieKit
//
//  TLK-039 capture hardening: the arm → bind → lose → rebind state machine for
//  a process-scoped system-audio tap.
//
//  Why this exists as its own value type: FINDINGS 11 says a process that is
//  making no sound has no audio process object at all. The first version of
//  the tap treated that as a start failure and the session controller quietly
//  widened the tap to `.global` — which silently records every app on the
//  machine and collapses the local/remote separation the whole feature rests
//  on. The honest behaviour is to *arm* the scope: keep the requested bundle
//  IDs, watch `kAudioHardwarePropertyProcessObjectList`, and bind the moment a
//  matching process object appears. The same machine handles the mirror case —
//  the tapped helper exits mid-meeting and comes back as a new object ID.
//
//  Everything here is pure: it consumes the already-resolved object IDs and
//  answers with the effect the service must apply plus the manifest-shaped
//  event to record. No Core Audio calls, so the transition table is unit
//  testable without audio hardware or a TCC grant.
//
//  Event-kind mapping (`MeetingFeedEvent.Kind` is a contract enum, so these
//  transitions reuse the existing kinds rather than inventing new ones):
//    armed   → .feedLost      "the system feed is not delivering yet"
//    bound   → .feedRecovered (only when it follows an armed/lost state)
//    lost    → .feedLost
//    rebound → .tapRebound    (scope moved while the feed was live)
//

#if os(macOS)
import CoreAudio
import Foundation

/// Arm/bind bookkeeping for one process-scoped tap.
public struct MeetingTapBinding: Sendable, Equatable {

    /// Where the tap stands relative to its requested scope.
    public enum Phase: String, Sendable, Equatable, CaseIterable {
        /// Not started.
        case idle
        /// Scope requested, no matching audio process object exists yet.
        /// No tap chain is built and none will be until one appears.
        case armed
        /// A tap chain is live over `boundObjectIDs`.
        case bound
        /// Was bound; every matching process object went away. The chain is
        /// torn down and the scope stays armed for the process to return.
        case lost
    }

    /// What the service must do to the Core Audio chain.
    public enum Effect: Sendable, Equatable {
        case none
        /// Build the chain over the transition's object IDs (nothing is up).
        case bind
        /// Tear the chain down and build it again over the new object IDs.
        case rebind
        /// Tear the chain down; there is nothing to bind to.
        case unbind
    }

    public struct Transition: Sendable, Equatable {
        public var phase: Phase
        public var effect: Effect
        public var event: MeetingFeedEvent?
        /// The object IDs a `.bind` / `.rebind` must be built over.
        public var objectIDs: [AudioObjectID]

        public init(phase: Phase, effect: Effect, event: MeetingFeedEvent?, objectIDs: [AudioObjectID]) {
            self.phase = phase
            self.effect = effect
            self.event = event
            self.objectIDs = objectIDs
        }

        /// True when the service has nothing at all to do with this transition.
        public var isInert: Bool { effect == .none && event == nil }
    }

    public let feed: MeetingFeedRole
    /// The requested scope, kept verbatim. It never widens.
    public private(set) var bundleIDs: [String]
    public private(set) var phase: Phase = .idle
    public private(set) var boundObjectIDs: [AudioObjectID] = []
    /// How many times the chain was rebuilt because the scope moved.
    public private(set) var rebindCount: Int = 0
    /// How many times the tap bound after waiting (armed → bound, lost → bound).
    public private(set) var recoveryCount: Int = 0
    /// True once a `.feedLost` has been emitted and no chain has come up since.
    /// Keeps a scope that stays absent — or a bind Core Audio keeps refusing —
    /// from writing the same incident into the manifest on every poll.
    private var lossReported = false

    public init(feed: MeetingFeedRole = .remoteMix, bundleIDs: [String]) {
        self.feed = feed
        self.bundleIDs = bundleIDs
    }

    /// Back to `.idle`, keeping the scope. Called on `start()`.
    public mutating func reset(bundleIDs: [String]? = nil) {
        if let bundleIDs { self.bundleIDs = bundleIDs }
        phase = .idle
        boundObjectIDs = []
        rebindCount = 0
        recoveryCount = 0
        lossReported = false
    }

    public var isWaitingForProcess: Bool { phase == .armed || phase == .lost }

    private var scopeText: String {
        bundleIDs.isEmpty ? "(no scope)" : bundleIDs.joined(separator: ", ")
    }

    // MARK: - Transitions

    /// Feed the machine one resolution of the scope.
    ///
    /// - Parameters:
    ///   - resolved: object IDs currently matching the scope (may be empty).
    ///   - hostSeconds: host time to stamp any emitted event with.
    ///   - trigger: what prompted the check ("start", "process-list", "poll"),
    ///     carried into the event detail so the manifest says how we noticed.
    public mutating func observe(resolved: [AudioObjectID],
                                 at hostSeconds: TimeInterval,
                                 trigger: String = "process-list") -> Transition {
        // Order-independent identity: a bundle-ID scope can legitimately
        // resolve to several helper objects (FINDINGS 13) in any order.
        let incoming = Set(resolved)
        let current = Set(boundObjectIDs)

        switch phase {
        case .idle:
            guard !resolved.isEmpty else {
                phase = .armed
                lossReported = true
                return Transition(
                    phase: .armed, effect: .none,
                    event: event(.feedLost, hostSeconds,
                                 "armed on \(scopeText): no audio process object yet — waiting to bind, not falling back to a global tap"),
                    objectIDs: [])
            }
            phase = .bound
            boundObjectIDs = resolved
            // Binding immediately at start is the ordinary case; it is the
            // manifest's baseline, not an event.
            return Transition(phase: .bound, effect: .bind, event: nil, objectIDs: resolved)

        case .armed:
            guard !resolved.isEmpty else { return .inert(.armed) }
            phase = .bound
            boundObjectIDs = resolved
            recoveryCount += 1
            return Transition(
                phase: .bound, effect: .bind,
                event: event(.feedRecovered, hostSeconds,
                             "bound to \(scopeText) after arming (\(trigger)); \(resolved.count) process object(s)"),
                objectIDs: resolved)

        case .bound:
            guard !resolved.isEmpty else {
                phase = .lost
                boundObjectIDs = []
                lossReported = true
                return Transition(
                    phase: .lost, effect: .unbind,
                    event: event(.feedLost, hostSeconds,
                                 "no audio process object for \(scopeText) (\(trigger)) — tap unbound, scope stays armed"),
                    objectIDs: [])
            }
            guard incoming != current else { return .inert(.bound) }
            let previousCount = current.count
            phase = .bound
            boundObjectIDs = resolved
            rebindCount += 1
            return Transition(
                phase: .bound, effect: .rebind,
                event: event(.tapRebound, hostSeconds,
                             "\(trigger): \(previousCount) → \(resolved.count) process objects for \(scopeText)"),
                objectIDs: resolved)

        case .lost:
            guard !resolved.isEmpty else { return .inert(.lost) }
            phase = .bound
            boundObjectIDs = resolved
            rebindCount += 1
            recoveryCount += 1
            return Transition(
                phase: .bound, effect: .rebind,
                event: event(.feedRecovered, hostSeconds,
                             "rebound to \(scopeText) (\(trigger)); \(resolved.count) process object(s) reappeared"),
                objectIDs: resolved)
        }
    }

    /// The service built the chain the last transition asked for. Closes the
    /// open loss, so the next outage is reported as a fresh incident.
    public mutating func bindSucceeded() {
        lossReported = false
    }

    /// The service tried to build the chain for a `.bind` / `.rebind` and Core
    /// Audio refused. The scope stays armed: the next process-list change gets
    /// another attempt, and we never widen the scope to compensate.
    public mutating func bindFailed(at hostSeconds: TimeInterval, reason: String) -> Transition {
        let alreadyReported = lossReported
        phase = .lost
        boundObjectIDs = []
        lossReported = true
        return Transition(
            phase: .lost, effect: .none,
            event: alreadyReported ? nil : event(.feedLost, hostSeconds,
                                                 "could not bind tap to \(scopeText): \(reason)"),
            objectIDs: [])
    }

    /// Stop: forget the binding without emitting anything.
    public mutating func unbind() {
        phase = .idle
        boundObjectIDs = []
        lossReported = false
    }

    private func event(_ kind: MeetingFeedEvent.Kind,
                       _ hostSeconds: TimeInterval,
                       _ detail: String) -> MeetingFeedEvent {
        MeetingFeedEvent(kind: kind, feed: feed, atHostSeconds: hostSeconds, detail: detail)
    }
}

private extension MeetingTapBinding.Transition {
    static func inert(_ phase: MeetingTapBinding.Phase) -> Self {
        .init(phase: phase, effect: .none, event: nil, objectIDs: [])
    }
}
#endif
