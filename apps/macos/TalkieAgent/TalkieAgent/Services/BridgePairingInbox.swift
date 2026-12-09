//
//  BridgePairingInbox.swift
//  TalkieAgent
//
//  Live in-flight Mac Bridge pairing requests. TalkieAgentServerSupervisor
//  writes here as it polls /pair/pending; Agent Home and Mac Bridge settings
//  read it so a request stays visible after the system alert is dismissed.
//

import Foundation
import Observation

@MainActor @Observable
final class BridgePairingInbox {
    struct Request: Identifiable, Equatable {
        var id: String { deviceId }
        let deviceId: String
        let name: String
        let requestedAt: Date?
        let isExistingDevice: Bool
    }

    static let shared = BridgePairingInbox()

    private(set) var requests: [Request] = []

    private init() {}

    func replace(_ requests: [Request]) {
        guard self.requests != requests else { return }
        self.requests = requests
    }
}
