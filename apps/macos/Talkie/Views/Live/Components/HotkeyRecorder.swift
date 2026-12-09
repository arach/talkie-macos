//
//  HotkeyRecorder.swift
//  Talkie
//
//  Hotkey recording UI for Live settings
//  Ported from TalkieAgent with instrumentation
//

import SwiftUI
import Carbon.HIToolbox
import TalkieKit

private let logger = Log(.ui)

// MARK: - Recording Coordinator

@MainActor
final class HotkeyRecordingCoordinator {
    static let shared = HotkeyRecordingCoordinator()

    private var activeRecorderCount = 0

    var isRecording: Bool {
        activeRecorderCount > 0
    }

    private init() { }

    func beginRecording() {
        activeRecorderCount += 1
        guard activeRecorderCount == 1 else { return }
        NotificationCenter.default.post(name: .hotkeyRecordingStateDidChange, object: true)
        broadcast(isRecording: true)
    }

    func endRecording() {
        guard activeRecorderCount > 0 else { return }
        activeRecorderCount -= 1
        guard activeRecorderCount == 0 else { return }
        NotificationCenter.default.post(name: .hotkeyRecordingStateDidChange, object: false)
        broadcast(isRecording: false)
    }

    /// Talkie Agent watches bare modifier keys, so it has to stand down while a
    /// binding is being recorded here — otherwise pressing right ⌥ to record it
    /// also starts a dictation in the background.
    private func broadcast(isRecording: Bool) {
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("to.talkie.hotkeyRecordingDidChange"),
            object: isRecording ? "1" : "0",
            userInfo: nil,
            deliverImmediately: true
        )
    }
}

// MARK: - Hotkey Recorder Button

struct HotkeyRecorderButton: View {
    @Binding var hotkey: HotkeyConfig
    @Binding var isRecording: Bool
    var showReset: Bool = true
    var resetValue: HotkeyConfig = .default
    var usesSettingsStyle = false
    /// Set for rows whose registration path can take a single modifier key.
    /// Everywhere else the recorder waits for a chord.
    var allowsModifierOnly: Bool = false

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            // Main button
            Button(action: {
                isRecording.toggle()
                logger.debug("Hotkey recording \(isRecording ? "started" : "stopped")")
            }) {
                HStack(spacing: 6) {
                    Text(isRecording ? "Press keys..." : hotkey.displayString)
                        .foregroundStyle(usesSettingsStyle && !isRecording ? Theme.current.foreground : Theme.current.accent)


                }
                .font(usesSettingsStyle ? Theme.current.typeTechnicalValue : Theme.current.typeBody)
                .padding(.horizontal, Spacing.sm)
                .padding(.vertical, Spacing.xs)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.xs)
                        .fill(usesSettingsStyle && !isRecording ? (isHovered ? Theme.current.surfaceHover : Theme.current.surface1) : Theme.current.accent.opacity(Opacity.light))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.xs)
                        .strokeBorder(isRecording ? Theme.current.accent : (usesSettingsStyle ? Theme.current.divider : Color.clear), lineWidth: BorderWidth.thin)
                )
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }

            if isRecording {
                Button("Cancel shortcut recording", systemImage: "xmark") {
                    isRecording = false
                    logger.debug("Hotkey recording cancelled")
                }
                .labelStyle(.iconOnly)
                .settingsRoutineAction()
            }

            // Reset button (only when not recording and not default)
            if showReset && !isRecording && hotkey != resetValue {
                Button("Reset") {
                    hotkey = resetValue
                    logger.info("Hotkey reset to default: \(resetValue.displayString)")
                    NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
                }
                .settingsRoutineAction()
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
            Task { @MainActor in
                hotkey = newHotkey
                isRecording = false

                logger.info("Hotkey captured: \(hotkey.displayString)")

                // Notify AppDelegate to re-register hotkey
                NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
            }
        }
        view.onCancel = {
            Task { @MainActor in
                isRecording = false
                logger.debug("Key capture cancelled")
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
            if isCapturing && !oldValue {
                HotkeyRecordingCoordinator.shared.beginRecording()
                installMonitor()
            } else if !isCapturing && oldValue {
                removeMonitor()
                HotkeyRecordingCoordinator.shared.endRecording()
            }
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

    private var localMonitor: Any?

    override var acceptsFirstResponder: Bool { isCapturing }

    private func installMonitor() {
        removeMonitor()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.isCapturing else { return event }

            if event.type == .flagsChanged {
                self.handleFlagsChanged(event)
                return nil
            }

            let keyCode = UInt32(event.keyCode)

            // Escape cancels
            if keyCode == 53 {
                self.onCancel?()
                return nil
            }

            // A real key means the user is recording a chord, not a bare modifier.
            self.modifierCandidate = nil

            // Build Carbon modifiers
            var carbonModifiers: UInt32 = 0
            if event.modifierFlags.contains(.command) { carbonModifiers |= UInt32(cmdKey) }
            if event.modifierFlags.contains(.option) { carbonModifiers |= UInt32(optionKey) }
            if event.modifierFlags.contains(.control) { carbonModifiers |= UInt32(controlKey) }
            if event.modifierFlags.contains(.shift) { carbonModifiers |= UInt32(shiftKey) }

            self.onKeyCapture?(HotkeyConfig(keyCode: keyCode, modifiers: carbonModifiers))
            return nil // consume the event
        }
    }

    /// Records a modifier pressed and released on its own as a single-key
    /// binding — push-to-talk and the double-tap gestures.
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
            logger.info("Bare modifier captured: \(modifier.displayString)")
            onKeyCapture?(.modifier(modifier))
            return
        }

        // Only the first modifier of a chord is a candidate; a second one
        // means the user is building a combination.
        modifierCandidate = modifierCandidate == nil ? modifier : nil
    }

    private func removeMonitor() {
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
    }

    deinit {
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if isCapturing {
            Task { @MainActor in
                HotkeyRecordingCoordinator.shared.endRecording()
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        guard isCapturing else {
            super.keyDown(with: event)
            return
        }
        // Handled by local monitor
    }

    override func flagsChanged(with event: NSEvent) {
        // Swallow modifier changes when capturing
    }
}

// MARK: - Notification Names

extension Notification.Name {
    static let hotkeyDidChange = Notification.Name("hotkeyDidChange")
    static let captureChordDidChange = Notification.Name("captureChordDidChange")
    static let hotkeyRecordingStateDidChange = Notification.Name("hotkeyRecordingStateDidChange")
}
