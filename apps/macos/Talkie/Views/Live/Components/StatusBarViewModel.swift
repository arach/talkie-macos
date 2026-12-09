//
//  StatusBarViewModel.swift
//  Talkie
//
//  Aggregates status from multiple services for StatusBar UI
//

import Foundation
import Observation
import TalkieKit

@MainActor
@Observable
final class StatusBarViewModel {
    // MARK: - Aggregated UI State

    var recordingState: LiveState = .idle
    var isRecording: Bool { recordingState != .idle }

    var engineStatus: EngineStatus?
    var engineConnected: Bool = false

    var microphoneName: String?

    var errorCount: Int = 0
    var warningCount: Int = 0
    var infoCount: Int = 0

    var processId: pid_t?
    // MARK: - Service References (for direct queries)

    @ObservationIgnored private let liveMonitor: AgentServiceState
    @ObservationIgnored private let engineClient: EngineClient
    @ObservationIgnored private let eventManager: SystemEventManager
    @ObservationIgnored private let audioDevices: AudioDeviceManager
    @ObservationIgnored private let liveSettings: AgentSettings

    // MARK: - Initialization

    @MainActor
    init(
        liveMonitor: AgentServiceState? = nil,
        engineClient: EngineClient? = nil,
        eventManager: SystemEventManager? = nil,
        audioDevices: AudioDeviceManager? = nil,
        liveSettings: AgentSettings? = nil
    ) {
        self.liveMonitor = liveMonitor ?? ServiceManager.shared.live
        self.engineClient = engineClient ?? .shared
        self.eventManager = eventManager ?? .shared
        self.audioDevices = audioDevices ?? .shared
        self.liveSettings = liveSettings ?? .shared

        refresh()
        observe()
    }

    // MARK: - Refresh Aggregated State

    func refresh() {
        // Recording state
        recordingState = liveMonitor.state
        processId = liveMonitor.processId

        // Engine status
        engineStatus = engineClient.status
        engineConnected = engineClient.connectionState == .connected

        // Audio device
        microphoneName = currentMicrophoneName()

        // Event counts
        errorCount = eventManager.events.filter { $0.type == .error }.count
        warningCount = eventManager.events.filter { $0.type == .workflow }.count
        infoCount = eventManager.events.filter {
            $0.type == .system || $0.type == .transcribe || $0.type == .sync || $0.type == .record
        }.count

    }

    private func observe() {
        withObservationTracking {
            _ = liveMonitor.state
            _ = liveMonitor.processId
            _ = engineClient.connectionState
            _ = engineClient.status
            _ = eventManager.events
            _ = audioDevices.inputDevices
            _ = liveSettings.selectedMicrophoneID
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.observe()
            }
        }
    }

    // MARK: - Private Helpers

    private func currentMicrophoneName() -> String? {
        if let device = audioDevices.inputDevices.first(where: { $0.id == audioDevices.selectedDeviceID }) {
            return device.name
        } else if let defaultDevice = audioDevices.inputDevices.first(where: { $0.isDefault }) {
            return defaultDevice.name
        }
        return nil
    }
}
