import XCTest
@testable import TalkieKit

final class TalkieReleaseIdentityTests: XCTestCase {
    func testProductionAgentKeepsBundleAndServiceIdentitiesSeparate() {
        XCTAssertEqual(TalkieHelper.agent.bundleId(for: .production), "to.talkie.app.agent")
        XCTAssertEqual(TalkieHelper.agent.launchdLabel(for: .production), "to.talkie.agent")
        XCTAssertEqual(TalkieHelper.agent.xpcServiceName(for: .production), "to.talkie.agent.xpc")
    }

    func testOnlyLocalHelpersParticipateInLifecycleManagement() {
        XCTAssertEqual(Set(TalkieHelper.allCases), [.agent, .engine])
    }
}
