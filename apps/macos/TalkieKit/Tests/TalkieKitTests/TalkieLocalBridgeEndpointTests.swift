import Foundation
import XCTest
@testable import TalkieKit

final class TalkieLocalBridgeEndpointTests: XCTestCase {
    private func endpoint(_ address: String, port: Int = 19825, service: String = "talkie-bridge") -> TalkieLocalBridgeEndpoint? {
        let data = Data("{\"service\":\"\(service)\",\"bindAddress\":\"\(address)\",\"port\":\(port)}".utf8)
        return TalkieLocalBridgeEndpoint(manifestData: data)
    }

    func testNearbyDevAndTailscaleProductionOnSamePortStaySeparate() {
        XCTAssertEqual(endpoint("0.0.0.0")?.host, "127.0.0.1")
        XCTAssertEqual(endpoint("100.123.16.74")?.host, "100.123.16.74")
        XCTAssertNotEqual(endpoint("0.0.0.0"), endpoint("100.123.16.74"))
    }

    func testLocalAndRelocatedServices() {
        XCTAssertEqual(endpoint("127.0.0.1", port: 19829)?.port, 19829)
        XCTAssertEqual(endpoint("127.0.0.1")?.host, "127.0.0.1")
        XCTAssertEqual(endpoint("::")?.host, "[::1]")
        XCTAssertEqual(endpoint("::1")?.host, "[::1]")
    }

    func testInvalidManifestCannotSelectAnEndpoint() {
        XCTAssertNil(endpoint("", port: 19825))
        XCTAssertNil(endpoint("127.0.0.1", port: 0))
        XCTAssertNil(endpoint("127.0.0.1", port: 65536))
        XCTAssertNil(endpoint("127.0.0.1", service: "other-service"))
        XCTAssertNil(endpoint("localhost/path"))
        XCTAssertNil(TalkieLocalBridgeEndpoint(manifestData: Data("{}".utf8)))
    }
}
