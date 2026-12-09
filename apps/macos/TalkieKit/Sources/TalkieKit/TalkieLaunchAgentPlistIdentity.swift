//
//  TalkieLaunchAgentPlistIdentity.swift
//  TalkieKit
//

import Foundation

/// The identity-bearing fields in a launchd property list.
///
/// Runtime settings such as `KeepAlive` and `ProgramArguments` are deliberately
/// excluded so callers can distinguish an identity migration from an unrelated
/// launch-agent configuration change.
public struct TalkieLaunchAgentPlistIdentity: Equatable, Sendable {
    public let label: String
    public let associatedBundleIdentifiers: [String]
    public let machServices: [String: Bool]

    public init?(propertyListData data: Data) {
        guard let propertyList = try? PropertyListSerialization.propertyList(
            from: data,
            format: nil
        ) as? [String: Any],
        let label = propertyList["Label"] as? String,
        let associatedBundleIdentifiers = propertyList["AssociatedBundleIdentifiers"] as? [String],
        let machServices = propertyList["MachServices"] as? [String: Bool] else {
            return nil
        }

        self.label = label
        self.associatedBundleIdentifiers = associatedBundleIdentifiers
        self.machServices = machServices
    }
}
