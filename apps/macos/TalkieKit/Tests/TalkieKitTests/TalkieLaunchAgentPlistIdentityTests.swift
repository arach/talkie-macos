import Foundation
import XCTest
@testable import TalkieKit

final class TalkieLaunchAgentPlistIdentityTests: XCTestCase {
    func testLegacyAgentBundleAssociationDiffersFromCurrentIdentity() throws {
        let legacy = try identity(
            associatedBundleIdentifiers: ["to.talkie.app.mac", "to.talkie.agent"]
        )
        let current = try identity(
            associatedBundleIdentifiers: ["to.talkie.app.mac", "to.talkie.app.agent"]
        )

        XCTAssertNotEqual(legacy, current)
        XCTAssertEqual(current.label, "to.talkie.agent")
    }

    func testNonIdentityConfigurationDoesNotAffectIdentityComparison() throws {
        let first = try identity(programArgument: "/Applications/Talkie.app/agent")
        let second = try identity(programArgument: "/Users/example/Talkie.app/agent")

        XCTAssertEqual(first, second)
    }

    func testMalformedPropertyListHasNoLaunchAgentIdentity() {
        XCTAssertNil(TalkieLaunchAgentPlistIdentity(propertyListData: Data("not a plist".utf8)))
    }

    private func identity(
        associatedBundleIdentifiers: [String] = ["to.talkie.app.mac", "to.talkie.app.agent"],
        programArgument: String = "/Applications/Talkie.app/agent"
    ) throws -> TalkieLaunchAgentPlistIdentity {
        let propertyList: [String: Any] = [
            "Label": "to.talkie.agent",
            "AssociatedBundleIdentifiers": associatedBundleIdentifiers,
            "MachServices": ["to.talkie.agent.xpc": true],
            "ProgramArguments": [programArgument],
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: propertyList,
            format: .xml,
            options: 0
        )
        return try XCTUnwrap(TalkieLaunchAgentPlistIdentity(propertyListData: data))
    }
}
