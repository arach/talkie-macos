//
//  MicSelectionCommand.swift
//  TalkieAgent
//
//  One entry point for choosing the dictation microphone from outside the
//  settings UI: the bridge route (`/v1/agent/mic`), the URL scheme
//  (`talkieagent://mic`), and anything Talkie.app forwards on their behalf.
//
//  Everything funnels into AudioDeviceManager so the persisted keys, the
//  published LiveSettings values, and the settings picker stay in agreement.
//  A raw `defaults write` would satisfy capture but leave the UI stale; this
//  path does not.
//

import Foundation
import TalkieKit

enum MicSelectionError: LocalizedError {
    case missingArgument
    case deviceNotFound(String)
    case ambiguous(String, candidates: [String])

    var errorDescription: String? {
        switch self {
        case .missingArgument:
            return "Pass a device name or uid, or default=true"
        case .deviceNotFound(let query):
            return "No input device matches '\(query)'"
        case .ambiguous(let query, let candidates):
            return "'\(query)' matches several input devices: \(candidates.joined(separator: ", "))"
        }
    }
}

@MainActor
enum MicSelectionCommand {

    private static let log = Log(.audio)

    /// Current state: persisted choice, what a recording would use now, and
    /// every input device the host can see. Refreshes the device list first so
    /// a device plugged in a moment ago is included.
    static func snapshot() -> [String: Any] {
        let manager = AudioDeviceManager.shared
        manager.refreshDevices()

        let settings = LiveSettings.shared
        var payload: [String: Any] = [
            "mode": settings.selectedMicrophoneMode.rawValue,
            "devices": manager.inputDevices.map(deviceDict),
        ]

        if settings.selectedMicrophoneMode == .fixedUID, let uid = settings.selectedMicrophoneUID {
            let name = settings.selectedMicrophoneName
                ?? manager.inputDevices.first(where: { $0.uid == uid })?.name
                ?? uid
            payload["selected"] = ["uid": uid, "name": name]
        } else {
            payload["selected"] = NSNull()
        }

        if let resolution = manager.resolveSelectedDevice() {
            var resolved = deviceDict(resolution.device)
            resolved["reason"] = resolution.reason.rawValue
            payload["resolved"] = resolved
        } else {
            payload["resolved"] = NSNull()
        }

        return payload
    }

    /// Apply a selection and return the resulting snapshot.
    ///
    /// `useDefault` wins when both are given. `device` is matched by exact uid,
    /// then case-insensitive name, then a case-insensitive substring that
    /// matches exactly one device.
    static func apply(device query: String?, useDefault: Bool) throws -> [String: Any] {
        let manager = AudioDeviceManager.shared

        if useDefault {
            manager.selectSystemDefault()
            log.info("Mic selection set to system default via command")
            return snapshot()
        }

        guard let query = query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
            throw MicSelectionError.missingArgument
        }

        manager.refreshDevices()
        let device = try match(query, in: manager.inputDevices)
        manager.selectDevice(device)
        log.info("Mic selection set via command", detail: "\(device.name) (\(device.uid))")
        return snapshot()
    }

    static func match(_ query: String, in devices: [AudioInputDevice]) throws -> AudioInputDevice {
        if let exact = devices.first(where: { $0.uid == query }) {
            return exact
        }

        let folded = query.lowercased()
        if let byName = devices.first(where: { $0.name.lowercased() == folded }) {
            return byName
        }

        let partial = devices.filter { $0.name.lowercased().contains(folded) }
        switch partial.count {
        case 0:
            throw MicSelectionError.deviceNotFound(query)
        case 1:
            return partial[0]
        default:
            throw MicSelectionError.ambiguous(query, candidates: partial.map(\.name))
        }
    }

    private static func deviceDict(_ device: AudioInputDevice) -> [String: Any] {
        [
            "uid": device.uid,
            "name": device.name,
            "isDefault": device.isDefault,
        ]
    }
}
