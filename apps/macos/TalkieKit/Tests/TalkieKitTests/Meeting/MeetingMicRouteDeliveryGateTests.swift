import XCTest
@testable import TalkieKit

final class MeetingMicRouteDeliveryGateTests: XCTestCase {
    func testRouteChangeBeforePublicationCannotReopenDelivery() {
        let gate = MeetingMicRouteDeliveryGate()

        gate.invalidate()

        XCTAssertFalse(gate.open())
        XCTAssertFalse(gate.allowsDelivery)
    }

    func testRouteChangeClosesAnAlreadyPublishedEngine() {
        let gate = MeetingMicRouteDeliveryGate()

        XCTAssertTrue(gate.open())
        XCTAssertTrue(gate.allowsDelivery)

        gate.invalidate()

        XCTAssertFalse(gate.allowsDelivery)
        XCTAssertFalse(gate.open())
    }

    func testInvalidationCannotOvertakeAnAdmittedDeliveryHandoff() {
        let gate = MeetingMicRouteDeliveryGate()
        XCTAssertTrue(gate.open())

        let operationEntered = DispatchSemaphore(value: 0)
        let releaseOperation = DispatchSemaphore(value: 0)
        let operationFinished = DispatchSemaphore(value: 0)
        let invalidationFinished = DispatchSemaphore(value: 0)

        DispatchQueue.global().async {
            gate.performIfOpen {
                operationEntered.signal()
                XCTAssertEqual(releaseOperation.wait(timeout: .now() + 2), .success)
            }
            operationFinished.signal()
        }
        XCTAssertEqual(operationEntered.wait(timeout: .now() + 2), .success)

        DispatchQueue.global().async {
            gate.invalidate()
            invalidationFinished.signal()
        }
        XCTAssertEqual(invalidationFinished.wait(timeout: .now() + 0.05), .timedOut)

        releaseOperation.signal()
        XCTAssertEqual(operationFinished.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(invalidationFinished.wait(timeout: .now() + 2), .success)
        XCTAssertFalse(gate.allowsDelivery)
    }

    func testFixedSelectionAcceptsAppleAggregateOnlyForExactDefaultIdentity() {
        XCTAssertEqual(
            MeetingMicInputRoutePolicy.fixedSelectionMatch(
                selectedDeviceID: 41,
                selectedDeviceUID: "blue-uid",
                engineDeviceID: 900,
                engineIsAppleDefaultAggregate: true,
                defaultDeviceID: 41,
                defaultDeviceUID: "blue-uid"),
            .appleDefaultAggregate)

        XCTAssertEqual(
            MeetingMicInputRoutePolicy.fixedSelectionMatch(
                selectedDeviceID: 41,
                selectedDeviceUID: "blue-uid",
                engineDeviceID: 900,
                engineIsAppleDefaultAggregate: true,
                defaultDeviceID: 42,
                defaultDeviceUID: "airpods-uid"),
            .mismatch)

        XCTAssertEqual(
            MeetingMicInputRoutePolicy.fixedSelectionMatch(
                selectedDeviceID: 41,
                selectedDeviceUID: "blue-uid",
                engineDeviceID: 900,
                engineIsAppleDefaultAggregate: true,
                defaultDeviceID: 41,
                defaultDeviceUID: "reused-id-other-uid"),
            .mismatch)
    }

    func testFixedSelectionStillAcceptsItsConcreteDeviceOffDefault() {
        XCTAssertEqual(
            MeetingMicInputRoutePolicy.fixedSelectionMatch(
                selectedDeviceID: 41,
                selectedDeviceUID: "blue-uid",
                engineDeviceID: 41,
                engineIsAppleDefaultAggregate: false,
                defaultDeviceID: 42,
                defaultDeviceUID: "airpods-uid"),
            .exactDevice)
    }

    func testStartupNotificationsAreSuppressedAndRevisionFenced() {
        let gate = MeetingMicRouteObservationGate()
        var forwarded = 0
        let staleTicket = gate.makeVerificationTicket()

        gate.configurationChanged { forwarded += 1 }

        XCTAssertEqual(forwarded, 0)
        guard let staleTicket else {
            XCTFail("Expected a startup verification ticket")
            return
        }
        XCTAssertFalse(gate.open(ifUnchangedSince: staleTicket))

        let verifiedTicket = gate.makeVerificationTicket()
        guard let verifiedTicket else {
            XCTFail("Expected a replacement verification ticket")
            return
        }
        XCTAssertTrue(gate.open(ifUnchangedSince: verifiedTicket))

        gate.configurationChanged { forwarded += 1 }
        XCTAssertEqual(forwarded, 1)
    }

    func testCancellationDoesNotJoinBlockedRestartAndStaleWorkCannotDeliver() {
        let restartGate = MeetingMicRestartGate()
        let deliveryGate = MeetingMicRouteDeliveryGate()
        let ticket = restartGate.begin()
        XCTAssertTrue(deliveryGate.open())

        let routeOperationEntered = DispatchSemaphore(value: 0)
        let releaseRouteOperation = DispatchSemaphore(value: 0)
        let staleOperationFinished = DispatchSemaphore(value: 0)
        let result = MeetingLockedValue((recovered: false, deliveredPackets: 0))

        DispatchQueue.global().async {
            routeOperationEntered.signal()
            _ = releaseRouteOperation.wait(timeout: .now() + 2)
            if restartGate.isCurrent(ticket) {
                result.mutate { $0.recovered = true }
                deliveryGate.performIfOpen {
                    result.mutate { $0.deliveredPackets += 1 }
                }
            }
            staleOperationFinished.signal()
        }
        XCTAssertEqual(routeOperationEntered.wait(timeout: .now() + 2), .success)

        let cancellationStarted = ContinuousClock().now
        restartGate.cancel()
        deliveryGate.invalidate()
        let cancellationDuration = cancellationStarted.duration(to: ContinuousClock().now)

        XCTAssertLessThan(cancellationDuration, .milliseconds(100))
        XCTAssertNil(restartGate.advance())

        releaseRouteOperation.signal()
        XCTAssertEqual(staleOperationFinished.wait(timeout: .now() + 2), .success)
        XCTAssertFalse(result.value.recovered)
        XCTAssertEqual(result.value.deliveredPackets, 0)
    }
}
