/// The hardware identity used for the next capture. A persistent UID identifies
/// the microphone; the live device ID also changes when that microphone reconnects.
public struct AudioInputRoute: Equatable, Sendable {
    public let deviceID: UInt32
    public let uid: String

    public init(deviceID: UInt32, uid: String) {
        self.deviceID = deviceID
        self.uid = uid
    }

    /// A missing fixed microphone falls back to the system default, then the
    /// first available input, matching recording's existing selection behavior.
    public static func resolve(
        devices: [Self],
        defaultDeviceID: UInt32,
        preferredDeviceUID: String?
    ) -> Self? {
        if let preferredDeviceUID,
           let preferred = devices.first(where: { $0.uid == preferredDeviceUID }) {
            return preferred
        }
        return devices.first(where: { $0.deviceID == defaultDeviceID }) ?? devices.first
    }
}

/// Separates inventory refreshes from capture-route changes. In particular,
/// temporary aggregate devices must not make audio recovery rebuild itself.
public struct AudioInputRouteChangeTracker: Sendable {
    private var initialized = false
    private var announcedRoute: AudioInputRoute?

    public init() {}

    /// The first snapshot establishes a baseline without requesting recovery.
    /// A silent UI refresh must not acknowledge a change before the hardware
    /// listener gets its turn to announce it.
    public mutating func update(route: AudioInputRoute?, announce: Bool) -> Bool {
        guard initialized else {
            initialized = true
            announcedRoute = route
            return false
        }
        guard announce, route != announcedRoute else { return false }
        announcedRoute = route
        return true
    }
}
