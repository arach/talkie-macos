import Foundation

/// Per-engine packet fence for microphone route changes.
///
/// The engine opens the gate only after its post-start device identity check.
/// A Core Audio configuration notification invalidates it synchronously before
/// restart work is queued, so callbacks from the retiring engine cannot be
/// attributed to the prior route after the route has changed.
public final class MeetingMicRouteDeliveryGate: @unchecked Sendable {
    private enum State {
        case pending
        case open
        case invalidated
    }

    private let lock = NSLock()
    private var state: State = .pending

    public init() {}

    /// Opens delivery only if no route-change notification won the race.
    @discardableResult
    public func open() -> Bool {
        lock.withLock {
            guard state == .pending else { return false }
            state = .open
            return true
        }
    }

    public func invalidate() {
        lock.withLock { state = .invalidated }
    }

    /// Performs the final delivery handoff while holding the same fence used
    /// by `invalidate()`. Once invalidation returns, no retiring-engine packet
    /// can still be enqueued behind a packet from the replacement engine.
    @discardableResult
    public func performIfOpen(_ operation: () -> Void) -> Bool {
        lock.withLock {
            guard state == .open else { return false }
            operation()
            return true
        }
    }

    public var allowsDelivery: Bool {
        lock.withLock { state == .open }
    }
}

/// Pure route matching for the recorder's AVAudioEngine input transport.
///
/// A fixed microphone may be represented either by its concrete Core Audio
/// device or by Apple's synthetic default-input aggregate. The aggregate is
/// accepted only when the current system-default identity still resolves to
/// the exact selected UID; otherwise a fixed selection must be rebound or
/// treated as unavailable instead of silently falling back.
public enum MeetingMicInputRoutePolicy {
    public enum Match: Equatable, Sendable {
        case exactDevice
        case appleDefaultAggregate
        case mismatch
    }

    public static func fixedSelectionMatch(
        selectedDeviceID: UInt32,
        selectedDeviceUID: String,
        engineDeviceID: UInt32,
        engineIsAppleDefaultAggregate: Bool,
        defaultDeviceID: UInt32?,
        defaultDeviceUID: String?
    ) -> Match {
        if engineDeviceID == selectedDeviceID {
            return .exactDevice
        }
        guard engineIsAppleDefaultAggregate,
              defaultDeviceID == selectedDeviceID,
              defaultDeviceUID == selectedDeviceUID else {
            return .mismatch
        }
        return .appleDefaultAggregate
    }

    public static func systemDefaultMatch(
        defaultDeviceID: UInt32,
        engineDeviceID: UInt32,
        engineIsAppleDefaultAggregate: Bool
    ) -> Match {
        if engineDeviceID == defaultDeviceID {
            return .exactDevice
        }
        return engineIsAppleDefaultAggregate ? .appleDefaultAggregate : .mismatch
    }
}

/// Suppresses AVAudioEngine's own startup configuration notifications while
/// retaining an observation revision that closes the observer-install race.
///
/// The caller captures a ticket immediately before its post-observer route
/// verification. Opening succeeds only if no notification arrived during that
/// verification. Once open, later notifications are forwarded normally.
public final class MeetingMicRouteObservationGate: @unchecked Sendable {
    public struct VerificationTicket: Equatable, Sendable {
        fileprivate let revision: UInt64
    }

    private enum State {
        case starting
        case open
        case cancelled
    }

    private let lock = NSLock()
    private var state: State = .starting
    private var revision: UInt64 = 0

    public init() {}

    public func makeVerificationTicket() -> VerificationTicket? {
        lock.withLock {
            guard state == .starting else { return nil }
            return VerificationTicket(revision: revision)
        }
    }

    @discardableResult
    public func open(ifUnchangedSince ticket: VerificationTicket) -> Bool {
        lock.withLock {
            guard state == .starting, revision == ticket.revision else { return false }
            state = .open
            return true
        }
    }

    public func configurationChanged(_ operation: () -> Void) {
        let shouldForward = lock.withLock {
            switch state {
            case .starting:
                revision &+= 1
                return false
            case .open:
                revision &+= 1
                return true
            case .cancelled:
                return false
            }
        }
        if shouldForward {
            operation()
        }
    }

    public func cancel() {
        lock.withLock { state = .cancelled }
    }
}

/// Generation fence for restart work that can block inside Core Audio.
/// Cancellation only takes this small lock; it never joins the route worker.
/// Work must recheck its ticket after every potentially blocking operation.
public final class MeetingMicRestartGate: @unchecked Sendable {
    public struct Ticket: Equatable, Sendable {
        fileprivate let generation: UInt64
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var isActive = false

    public init() {}

    public func begin() -> Ticket {
        lock.withLock {
            generation &+= 1
            isActive = true
            return Ticket(generation: generation)
        }
    }

    public func advance() -> Ticket? {
        lock.withLock {
            guard isActive else { return nil }
            generation &+= 1
            return Ticket(generation: generation)
        }
    }

    public func cancel() {
        lock.withLock {
            generation &+= 1
            isActive = false
        }
    }

    public func isCurrent(_ ticket: Ticket) -> Bool {
        lock.withLock {
            isActive && generation == ticket.generation
        }
    }
}
