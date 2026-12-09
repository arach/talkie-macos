//
//  HotkeyRecorder.swift
//  TalkieAgent
//
//  Hotkey recording UI components for settings
//

import SwiftUI
import Carbon.HIToolbox
import TalkieKit

// MARK: - Hotkey Recorder Row

struct HotkeyRecorderRow: View {
    @ObservedObject var settings: LiveSettings
    @State private var isRecording = false

    var body: some View {
        LabeledContent("Shortcut") {
            HotkeyRecorderButton(
                hotkey: $settings.hotkey,
                isRecording: $isRecording
            )
        }
    }
}

// MARK: - Hotkey Recorder Button

struct HotkeyRecorderButton: View {
    @Binding var hotkey: HotkeyConfig
    @Binding var isRecording: Bool
    var showReset: Bool = true
    /// Set for rows whose registration path can take a single modifier key.
    /// Everywhere else the recorder waits for a chord.
    var allowsModifierOnly: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                isRecording.toggle()
            } label: {
                // A shared minimum keeps short and long bindings on one column.
                Text(isRecording ? "Press keys…" : hotkey.displayString)
                    .frame(minWidth: 96)
            }
            .font(SettingsType.body.monospaced())
            .settingsRoutineAction()
            .accessibilityLabel(isRecording ? "Recording shortcut" : "Change shortcut: \(hotkey.displayString)")
            .help(isRecording ? "Press a shortcut, or Escape to cancel" : "Record a new shortcut")

            if isRecording {
                Button("Cancel") { isRecording = false }
                    .settingsRoutineAction()
                    .controlSize(.small)
            }

            if showReset && !isRecording && hotkey != .default {
                Button("Reset") {
                    hotkey = .default
                    NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
                }
                .settingsRoutineAction()
                .controlSize(.small)
            }
        }
        .background(
            HotkeyRecorderNSView(
                isRecording: $isRecording,
                hotkey: $hotkey,
                allowsModifierOnly: allowsModifierOnly
            )
            .frame(width: 0, height: 0)
        )
    }
}

// MARK: - NSView Wrapper for Key Capture

struct HotkeyRecorderNSView: NSViewRepresentable {
    @Binding var isRecording: Bool
    @Binding var hotkey: HotkeyConfig
    var allowsModifierOnly: Bool = false

    func makeNSView(context: Context) -> KeyCaptureView {
        let view = KeyCaptureView()
        view.allowsModifierOnly = allowsModifierOnly
        view.onKeyCapture = { newHotkey in
            DispatchQueue.main.async {
                AgentConsole.info("[HotkeyRecorder] 🔑 Captured hotkey: \(newHotkey.displayString) (keyCode=\(newHotkey.keyCode), modifiers=\(newHotkey.modifiers), modifierKey=\(newHotkey.modifierKey?.rawValue ?? "-"))")
                hotkey = newHotkey
                isRecording = false

                // Notify AppDelegate to re-register hotkey
                AgentConsole.info("[HotkeyRecorder] 📢 Posting .hotkeyDidChange notification")
                NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
            }
        }
        view.onCancel = {
            DispatchQueue.main.async {
                isRecording = false
            }
        }
        return view
    }

    func updateNSView(_ nsView: KeyCaptureView, context: Context) {
        nsView.allowsModifierOnly = allowsModifierOnly
        nsView.isCapturing = isRecording
        if isRecording {
            nsView.window?.makeFirstResponder(nsView)
        }
    }
}

// MARK: - Key Capture View

class KeyCaptureView: NSView {
    var isCapturing = false {
        didSet {
            // The binding being recorded must not also fire the gesture it is
            // replacing — right ⌥ would start recording while being recorded.
            ModifierGestureMonitor.shared.setSuspended(isCapturing)
        }
    }
    var onKeyCapture: ((HotkeyConfig) -> Void)?
    var onCancel: (() -> Void)?
    /// False for rows that can only register a chord: a lone modifier is
    /// ignored there, so the recorder keeps waiting for a real combination.
    var allowsModifierOnly = false

    /// The modifier the user is holding on its own. A second modifier, or any
    /// real key, turns the gesture into a chord and clears this.
    private var modifierCandidate: HotkeyModifierKey?

    override var acceptsFirstResponder: Bool { isCapturing }

    deinit {
        // A recorder that disappears mid-capture must not leave gestures
        // suspended for the rest of the session.
        if isCapturing {
            Task { @MainActor in
                ModifierGestureMonitor.shared.setSuspended(false)
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        guard isCapturing else {
            super.keyDown(with: event)
            return
        }

        let keyCode = UInt32(event.keyCode)
        AgentConsole.info("[KeyCaptureView] 🎹 keyDown: keyCode=\(keyCode)")

        // Escape key (53) cancels recording
        if keyCode == 53 {
            onCancel?()
            return
        }

        // A real key means the user is recording a chord, not a bare modifier.
        modifierCandidate = nil

        // Build Carbon modifiers
        var carbonModifiers: UInt32 = 0
        if event.modifierFlags.contains(.command) {
            carbonModifiers |= UInt32(cmdKey)
        }
        if event.modifierFlags.contains(.option) {
            carbonModifiers |= UInt32(optionKey)
        }
        if event.modifierFlags.contains(.control) {
            carbonModifiers |= UInt32(controlKey)
        }
        if event.modifierFlags.contains(.shift) {
            carbonModifiers |= UInt32(shiftKey)
        }

        onKeyCapture?(HotkeyConfig(keyCode: keyCode, modifiers: carbonModifiers))
    }

    override func flagsChanged(with event: NSEvent) {
        guard isCapturing else {
            // Don't call super - swallow modifier changes
            return
        }
        handleFlagsChanged(event)
    }

    /// Records a modifier pressed and released on its own as a single-key
    /// binding — the push-to-talk and double-tap gestures.
    private func handleFlagsChanged(_ event: NSEvent) {
        guard allowsModifierOnly,
              let modifier = HotkeyModifierKey.from(keyCode: event.keyCode) else { return }

        let isDown = event.modifierFlags.contains(modifier.nsModifierFlag)
        guard isDown else {
            guard modifierCandidate == modifier else {
                modifierCandidate = nil
                return
            }
            modifierCandidate = nil
            AgentConsole.info("[KeyCaptureView] 🔑 Captured bare modifier: \(modifier.displayString)")
            onKeyCapture?(.modifier(modifier))
            return
        }

        // Only the first modifier of a chord is a candidate; a second one
        // means the user is building a combination.
        modifierCandidate = modifierCandidate == nil ? modifier : nil
    }
}

// MARK: - Notification Names

extension Notification.Name {
    static let hotkeyDidChange = Notification.Name("hotkeyDidChange")
}
