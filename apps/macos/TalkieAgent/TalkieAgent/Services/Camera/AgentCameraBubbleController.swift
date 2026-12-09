//
//  AgentCameraBubbleController.swift
//  TalkieAgent
//
//  Orchestrates Agent's capturable camera bubble.
//

import Foundation
import TalkieKit

private let agentCameraControllerLog = Log(.system)

@MainActor
@Observable
final class AgentCameraBubbleController {
    static let shared = AgentCameraBubbleController()

    enum State: Equatable {
        case hidden
        case previewing
    }

    private(set) var state: State = .hidden

    @ObservationIgnored
    private let panel = AgentCameraBubblePanel()
    @ObservationIgnored
    private var showGeneration = 0

    private init() {}

    @discardableResult
    func showForScreenRecording() async -> Bool {
        if state == .previewing {
            return await AgentCameraCaptureService.shared.startPreviewAsync()
        }
        guard state == .hidden else { return false }
        state = .previewing
        showGeneration += 1
        let generation = showGeneration
        return await preparePreview(generation: generation)
    }

    func toggle() {
        switch state {
        case .hidden:
            show()
        case .previewing:
            hide()
        }
    }

    func show() {
        guard state == .hidden else { return }
        state = .previewing
        showGeneration += 1
        let generation = showGeneration

        Task {
            _ = await preparePreview(generation: generation)
        }
    }

    private func preparePreview(generation: Int) async -> Bool {
        let capture = AgentCameraCaptureService.shared
        guard await capture.requestPermission() else {
            guard showGeneration == generation else { return false }
            agentCameraControllerLog.warning("Camera permission denied, cannot show Agent camera bubble")
            state = .hidden
            return false
        }

        guard await capture.startPreviewAsync() else {
            guard showGeneration == generation else { return false }
            agentCameraControllerLog.error("Agent camera bubble preview failed to start")
            state = .hidden
            return false
        }

        guard showGeneration == generation, state == .previewing else {
            capture.stopPreview()
            return false
        }
        panel.show()
        return true
    }

    func hide() {
        guard state != .hidden else {
            AgentCameraCaptureService.shared.stopPreview()
            return
        }
        showGeneration += 1
        AgentCameraCaptureService.shared.stopPreview()
        panel.dismiss()
        state = .hidden
    }

    func teardown() {
        panel.dismiss()
        AgentCameraCaptureService.shared.teardown()
        state = .hidden
    }
}
