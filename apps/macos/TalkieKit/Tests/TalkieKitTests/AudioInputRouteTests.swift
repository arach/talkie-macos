import Testing
@testable import TalkieKit

struct AudioInputRouteTests {
    private let builtIn = AudioInputRoute(deviceID: 10, uid: "built-in")
    private let usb = AudioInputRoute(deviceID: 20, uid: "usb-mic")
    private let aggregate = AudioInputRoute(deviceID: 90, uid: "temporary-aggregate")

    @Test func unrelatedInventoryChangesDoNotRequestRecovery() {
        var changes = AudioInputRouteChangeTracker()
        let initial = resolve([builtIn, usb], defaultID: usb.deviceID)
        expectChange(false, from: &changes, route: initial, announce: false)

        // HAL preparation can add an aggregate and reorder the inventory.
        let expanded = resolve([aggregate, usb, builtIn], defaultID: usb.deviceID)
        expectChange(false, from: &changes, route: expanded, announce: true)
        let removed = resolve([usb, builtIn], defaultID: usb.deviceID)
        expectChange(false, from: &changes, route: removed, announce: true)
    }

    @Test func followingSystemDefaultRequestsRecoveryOncePerRoute() {
        var changes = AudioInputRouteChangeTracker()
        expectChange(false, from: &changes, route: resolve([builtIn, usb], defaultID: builtIn.deviceID), announce: false)
        let next = resolve([builtIn, usb], defaultID: usb.deviceID)
        expectChange(true, from: &changes, route: next, announce: true)
        expectChange(false, from: &changes, route: next, announce: true)
    }

    @Test func fixedMicrophoneIgnoresUnrelatedDefaultChanges() {
        var changes = AudioInputRouteChangeTracker()
        expectChange(false, from: &changes, route: resolve([builtIn, usb], defaultID: usb.deviceID, preferredUID: usb.uid), announce: false)
        let next = resolve([builtIn, aggregate, usb], defaultID: builtIn.deviceID, preferredUID: usb.uid)
        #expect(next == usb)
        expectChange(false, from: &changes, route: next, announce: true)
    }

    @Test func fixedMicrophoneRemovalAndReconnectionRequestRecovery() {
        var changes = AudioInputRouteChangeTracker()
        expectChange(false, from: &changes, route: usb, announce: false)
        let fallback = resolve([builtIn], defaultID: builtIn.deviceID, preferredUID: usb.uid)
        #expect(fallback == builtIn)
        expectChange(true, from: &changes, route: fallback, announce: true)

        let reconnected = AudioInputRoute(deviceID: 21, uid: usb.uid)
        let restored = resolve([builtIn, reconnected], defaultID: builtIn.deviceID, preferredUID: usb.uid)
        #expect(restored == reconnected)
        expectChange(true, from: &changes, route: restored, announce: true)
    }

    @Test func reconnectBetweenSnapshotsStillRequestsRecovery() {
        var changes = AudioInputRouteChangeTracker()
        expectChange(false, from: &changes, route: usb, announce: false)
        // A coalesced hardware callback can omit the intermediate removal.
        let reconnected = AudioInputRoute(deviceID: 21, uid: usb.uid)
        expectChange(true, from: &changes, route: reconnected, announce: true)
    }

    @Test func noInputAndFallbackUseTheSameResolutionAsCapture() {
        var changes = AudioInputRouteChangeTracker()
        expectChange(false, from: &changes, route: nil, announce: false)
        #expect(resolve([], defaultID: 0, preferredUID: usb.uid) == nil)
        let fallback = resolve([builtIn], defaultID: 0, preferredUID: usb.uid)
        #expect(fallback == builtIn)
        expectChange(true, from: &changes, route: fallback, announce: true)
        expectChange(true, from: &changes, route: nil, announce: true)
        expectChange(false, from: &changes, route: nil, announce: true)
    }

    @Test func silentRefreshDoesNotConsumeHardwareNotification() {
        var changes = AudioInputRouteChangeTracker()
        expectChange(false, from: &changes, route: builtIn, announce: false)
        expectChange(false, from: &changes, route: usb, announce: false)
        expectChange(true, from: &changes, route: usb, announce: true)
        expectChange(false, from: &changes, route: usb, announce: true)
    }

    @Test func selectionChangeIsAcknowledgedBeforeAnUnrelatedInventoryEvent() {
        var changes = AudioInputRouteChangeTracker()
        expectChange(false, from: &changes, route: builtIn, announce: false)
        let selected = resolve([builtIn, usb], defaultID: builtIn.deviceID, preferredUID: usb.uid)
        expectChange(true, from: &changes, route: selected, announce: true)
        let refreshed = resolve([aggregate, builtIn, usb], defaultID: builtIn.deviceID, preferredUID: usb.uid)
        expectChange(false, from: &changes, route: refreshed, announce: true)
    }

    private func expectChange(
        _ expected: Bool,
        from changes: inout AudioInputRouteChangeTracker,
        route: AudioInputRoute?,
        announce: Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let changed = changes.update(route: route, announce: announce)
        #expect(changed == expected, sourceLocation: sourceLocation)
    }

    private func resolve(
        _ devices: [AudioInputRoute],
        defaultID: UInt32,
        preferredUID: String? = nil
    ) -> AudioInputRoute? {
        AudioInputRoute.resolve(
            devices: devices,
            defaultDeviceID: defaultID,
            preferredDeviceUID: preferredUID
        )
    }
}
