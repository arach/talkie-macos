//
//  OnboardingSheet.swift
//  Talkie
//
//  First run in one sheet: what Talkie is, microphone access, the speech
//  model, and the shortcut. Drawn with the app's own Scope tokens.
//
//  Three layouts are kept side by side while one is chosen; the debug
//  command `onboarding-sheets` renders each in every state.
//

import SwiftUI
import TalkieKit

/// The facts the sheet shows. A plain value so the debug renderer can pin a state.
struct OnboardingSheetState: Equatable {
    var micGranted: Bool
    /// nil before the download starts; 0...1 while it runs.
    var downloadProgress: Double?
    var modelReady: Bool
    var hotkey: String
    var pushToTalk: String

    var isReady: Bool { micGranted && modelReady }

    static let fresh = OnboardingSheetState(micGranted: false, downloadProgress: nil, modelReady: false, hotkey: "⌥⌘T", pushToTalk: "Right ⌃")
    static let downloading = OnboardingSheetState(micGranted: true, downloadProgress: 0.62, modelReady: false, hotkey: "⌥⌘T", pushToTalk: "Right ⌃")
    static let ready = OnboardingSheetState(micGranted: true, downloadProgress: nil, modelReady: true, hotkey: "⌥⌘T", pushToTalk: "Right ⌃")
}

enum OnboardingSheetLayout: String, CaseIterable {
    case invite, checklist, harness
}

struct OnboardingSheet: View {
    let layout: OnboardingSheetLayout
    let state: OnboardingSheetState
    var onAllowMic: () -> Void = {}
    var onDownload: () -> Void = {}
    var onStart: () -> Void = {}

    static let size = CGSize(width: 560, height: 420)

    var body: some View {
        Group {
            switch layout {
            case .invite: InviteLayout(sheet: self)
            case .checklist: ChecklistLayout(sheet: self)
            case .harness: HarnessLayout(sheet: self)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Surface.canvas)
    }

    // MARK: Shared copy

    static let pitch = "Talk, and Talkie writes it down. Dictate into any app, keep voice memos, and hand work to agents. Speech is transcribed on this Mac."
    static let micDetail = "Talkie listens only while you record."
    static let modelDetail = "Parakeet v3 · runs on this Mac"

    var micStep: StepStatus { state.micGranted ? .done : .todo }
    var modelStep: StepStatus {
        if state.modelReady { return .done }
        if let p = state.downloadProgress { return .running(p) }
        return .todo
    }
}

enum StepStatus: Equatable {
    case todo, running(Double), done
}

// MARK: - Shared pieces

/// Uppercase mono label, as on the Library overview.
private func specLabel(_ text: String) -> some View {
    Text(text.uppercased())
        .font(TypeScale.mono(size: 10, weight: .medium))
        .tracking(0.6)
        .foregroundStyle(Ink.faint)
        .lineLimit(1)
}

/// The Library's start chip, reused for actions.
private struct SheetChip: View {
    let label: String
    var hint: String? = nil
    var primary = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(disabled ? Ink.subtle : Ink.primary)
                if let hint {
                    Text(hint)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Ink.subtle)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(primary && !disabled ? Accent.wash : Surface.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(primary && !disabled ? Accent.solid.opacity(0.28) : Stroke.normal, lineWidth: 0.6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

/// Trailing control for a step: a button, a progress readout, or a check.
private struct StepControl: View {
    let status: StepStatus
    let actionLabel: String
    let action: () -> Void

    var body: some View {
        switch status {
        case .todo:
            SheetChip(label: actionLabel, primary: true, action: action)
        case .running(let p):
            HStack(spacing: 10) {
                ThinBar(progress: p).frame(width: 96)
                Text("\(Int(p * 100))%")
                    .font(TypeScale.mono(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Ink.muted)
                    .frame(width: 34, alignment: .trailing)
            }
        case .done:
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Positive.solid)
                Text("Ready")
                    .font(TypeScale.caption)
                    .foregroundStyle(Ink.muted)
            }
        }
    }
}

private struct ThinBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Stroke.subtle)
                Capsule().fill(Accent.solid).frame(width: geo.size.width * progress)
            }
        }
        .frame(height: 3)
    }
}

private struct Keycap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Ink.dim)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Surface.surface))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Stroke.normal, lineWidth: 0.6))
    }
}

private struct ShortcutLine: View {
    let state: OnboardingSheetState

    var body: some View {
        HStack(spacing: 6) {
            Keycap(text: state.hotkey)
            Text("starts and stops dictation anywhere. Or hold")
                .foregroundStyle(Ink.faint)
            Keycap(text: state.pushToTalk)
        }
        .font(TypeScale.caption)
    }
}

// MARK: - A. Invite
// The Library's empty state grown into a welcome: tape at rest, one line,
// two steps in a quiet group, and Start.

private struct InviteLayout: View {
    let sheet: OnboardingSheet

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Rectangle()
                    .fill(Accent.solid.opacity(sheet.state.isReady ? 0.8 : 0.45))
                    .frame(width: 200, height: 1.5)
                Circle()
                    .fill(Surface.canvas)
                    .frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(Ink.dim, lineWidth: 1.5))
            }
            .frame(height: 24)
            .padding(.top, 40)

            Text("Welcome to Talkie")
                .font(TypeScale.heroCompact.weight(.semibold))
                .foregroundStyle(Ink.primary)
                .padding(.top, 22)

            Text(OnboardingSheet.pitch)
                .font(TypeScale.body)
                .foregroundStyle(Ink.faint)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .frame(maxWidth: 400)
                .padding(.top, 10)

            VStack(spacing: 0) {
                row("Microphone", OnboardingSheet.micDetail, sheet.micStep, "Allow", sheet.onAllowMic)
                Rectangle().fill(Stroke.subtle).frame(height: 0.5).padding(.leading, 16)
                row("Speech model", OnboardingSheet.modelDetail, sheet.modelStep, "Download", sheet.onDownload)
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Surface.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Stroke.subtle, lineWidth: 0.6))
            .frame(width: 440)
            .padding(.top, 26)

            Spacer(minLength: 0)

            ShortcutLine(state: sheet.state)

            SheetChip(label: "Start using Talkie", hint: "↩", primary: true, disabled: !sheet.state.isReady, action: sheet.onStart)
                .padding(.top, 16)
                .padding(.bottom, 30)
        }
        .frame(maxWidth: .infinity)
    }

    private func row(_ title: String, _ detail: String, _ status: StepStatus, _ verb: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(TypeScale.rowTitle).foregroundStyle(Ink.primary)
                Text(detail).font(TypeScale.caption).foregroundStyle(Ink.faint)
            }
            Spacer(minLength: 8)
            StepControl(status: status, actionLabel: verb, action: action)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - B. Checklist
// Settings-style: a left-aligned header, numbered rows on a pane, and a
// footer bar that holds the shortcut and Start.

private struct ChecklistLayout: View {
    let sheet: OnboardingSheet

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                specLabel("Talkie · Setup")
                Text("Two things before you start")
                    .font(TypeScale.heroCompact.weight(.semibold))
                    .foregroundStyle(Ink.primary)
                    .padding(.top, 10)
                Text(OnboardingSheet.pitch)
                    .font(TypeScale.body)
                    .foregroundStyle(Ink.faint)
                    .lineSpacing(2)
                    .frame(maxWidth: 440, alignment: .leading)
                    .padding(.top, 8)
            }
            .padding(.horizontal, 32)
            .padding(.top, 32)

            VStack(spacing: 0) {
                row(1, "mic", "Allow the microphone", OnboardingSheet.micDetail, sheet.micStep, "Allow", sheet.onAllowMic)
                Rectangle().fill(Stroke.subtle).frame(height: 0.5)
                row(2, "waveform", "Download the speech model", OnboardingSheet.modelDetail, sheet.modelStep, "Download", sheet.onDownload)
            }
            .background(Surface.pane)
            .overlay(
                VStack { Rectangle().fill(Stroke.subtle).frame(height: 0.5); Spacer(); Rectangle().fill(Stroke.subtle).frame(height: 0.5) }
            )
            .padding(.top, 26)

            Spacer(minLength: 0)

            HStack {
                ShortcutLine(state: sheet.state)
                Spacer()
                SheetChip(label: "Start", hint: "↩", primary: true, disabled: !sheet.state.isReady, action: sheet.onStart)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(Surface.canvasAlt)
            .overlay(alignment: .top) { Rectangle().fill(Stroke.subtle).frame(height: 0.5) }
        }
    }

    private func row(_ n: Int, _ glyph: String, _ title: String, _ detail: String, _ status: StepStatus, _ verb: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .strokeBorder(status == .done ? Positive.solid.opacity(0.5) : Stroke.normal, lineWidth: 1)
                    .frame(width: 24, height: 24)
                if status == .done {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Positive.solid)
                } else {
                    Text("\(n)").font(TypeScale.mono(size: 11, weight: .medium)).foregroundStyle(Ink.muted)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(TypeScale.title).foregroundStyle(Ink.primary)
                Text(detail).font(TypeScale.caption).foregroundStyle(Ink.faint)
            }
            Spacer(minLength: 8)
            StepControl(status: status, actionLabel: verb, action: action)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 16)
    }
}

// MARK: - C. Harness
// The app's console look: a title strip, a short status table in mono,
// and Start in the footer. Reads like a tool checking itself.

private struct HarnessLayout: View {
    let sheet: OnboardingSheet

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(sheet.state.isReady ? Positive.solid : Signal.solid).frame(width: 6, height: 6)
                Text("talkie · first run")
                    .font(TypeScale.mono(size: 11, weight: .medium))
                    .foregroundStyle(Ink.muted)
                Spacer()
                Text(sheet.state.isReady ? "ready" : "setting up")
                    .font(TypeScale.mono(size: 10, weight: .medium))
                    .foregroundStyle(Ink.subtle)
            }
            .padding(.horizontal, 18)
            .frame(height: 34)
            .background(Surface.canvasAlt)
            .overlay(alignment: .bottom) { Rectangle().fill(Stroke.subtle).frame(height: 0.5) }

            VStack(alignment: .leading, spacing: 0) {
                Text("Talkie")
                    .font(TypeScale.display(size: 30, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                Text(OnboardingSheet.pitch)
                    .font(TypeScale.body)
                    .foregroundStyle(Ink.faint)
                    .lineSpacing(2)
                    .frame(maxWidth: 440, alignment: .leading)
                    .padding(.top, 8)

                VStack(spacing: 0) {
                    line("mic", value: micValue, detail: OnboardingSheet.micDetail, status: sheet.micStep, verb: "Allow", action: sheet.onAllowMic)
                    line("model", value: modelValue, detail: OnboardingSheet.modelDetail, status: sheet.modelStep, verb: "Download", action: sheet.onDownload)
                    line("hotkey", value: sheet.state.hotkey, detail: "Starts and stops dictation. Hold \(sheet.state.pushToTalk) to talk.", status: nil, verb: "", action: {})
                }
                .padding(.top, 24)
            }
            .padding(.horizontal, 28)
            .padding(.top, 26)

            Spacer(minLength: 0)

            HStack {
                Text(sheet.state.isReady ? "Press \(sheet.state.hotkey) anywhere to try it." : "Start opens once both checks pass.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Ink.faint)
                Spacer()
                SheetChip(label: "Start", hint: "↩", primary: true, disabled: !sheet.state.isReady, action: sheet.onStart)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .overlay(alignment: .top) { Rectangle().fill(Stroke.subtle).frame(height: 0.5) }
        }
    }

    private var micValue: String { sheet.state.micGranted ? "granted" : "not granted" }
    private var modelValue: String {
        switch sheet.modelStep {
        case .done: return "parakeet-v3"
        case .running: return "downloading"
        case .todo: return "not installed"
        }
    }

    private func line(_ key: String, value: String, detail: String, status: StepStatus?, verb: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 0) {
            Text(key)
                .font(TypeScale.mono(size: 11, weight: .medium))
                .foregroundStyle(Ink.subtle)
                .frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(TypeScale.mono(size: 12, weight: .medium))
                    .foregroundStyle(status == .todo ? Signal.text : Ink.primary)
                Text(detail).font(TypeScale.caption).foregroundStyle(Ink.faint)
            }
            Spacer(minLength: 8)
            if let status {
                StepControl(status: status, actionLabel: verb, action: action)
            }
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { Rectangle().fill(Stroke.subtle).frame(height: 0.5) }
    }
}
