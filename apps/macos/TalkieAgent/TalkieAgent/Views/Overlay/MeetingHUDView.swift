import SwiftUI
import TalkieKit

/// During surface for a live meeting. Navy bay, two meters, recording red
/// only on the live pip. Tokens are DESIGN.md Instrument Chassis bay values.
@available(macOS 14.4, *)
struct MeetingHUDView: View {
    @ObservedObject var model: MeetingHUDModel
    var onPause: () -> Void
    var onResume: () -> Void
    var onStop: () -> Void
    var onDiscard: () -> Void
    var onKeep: () -> Void
    var onHide: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pipPulse = false
    @State private var heldMic = 0.16
    @State private var heldSys = 0.16

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            scopeLine
                .padding(.top, 8)
                .padding(.bottom, 10)
            meters
                .padding(.bottom, 12)
            if model.phase == .discard {
                discardRow
            } else {
                actionRow
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: MeetingHUDModel.width)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(HUD.bay)
            graticule
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(HUD.edge, lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 4)
        .onAppear {
            heldMic = model.micLevel
            heldSys = model.sysLevel
            guard !reduceMotion, model.phase == .recording else { return }
            pipPulse = true
        }
        .onChange(of: model.phase) { _, phase in
            pipPulse = !reduceMotion && phase == .recording
        }
        .onChange(of: model.micLevel) { _, value in
            heldMic = model.phase == .paused ? 0.03 : max(value, heldMic * 0.9)
        }
        .onChange(of: model.sysLevel) { _, value in
            heldSys = model.phase == .paused ? 0.03 : max(value, heldSys * 0.9)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("· Meeting")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(pipColor)
                .shadow(color: pipColor.opacity(0.45), radius: 4)
            Spacer(minLength: 8)
            Button("Hide", action: onHide)
                .buttonStyle(HUDHeaderButtonStyle())
                .help("Discreet — menu bar only")
                .accessibilityLabel("Hide meeting HUD")
            elapsed
        }
    }

    private var elapsed: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(pipColor)
                .frame(width: 6, height: 6)
                .shadow(color: pipColor.opacity(0.55), radius: 4)
                .scaleEffect(pipPulse ? 0.86 : 1)
                .opacity(pipPulse ? 0.65 : 1)
                .animation(
                    reduceMotion || model.phase != .recording
                        ? nil
                        : .easeInOut(duration: 1.1).repeatForever(autoreverses: true),
                    value: pipPulse
                )
            Text(MeetingHUDModel.formatElapsed(model.elapsed))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(HUD.ink)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            model.phase == .paused
                ? "Paused \(MeetingHUDModel.formatElapsed(model.elapsed))"
                : "Recording \(MeetingHUDModel.formatElapsed(model.elapsed))"
        )
    }

    private var scopeLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(model.appName)
                .fontWeight(.medium)
                .foregroundStyle(HUD.inkDim)
            Text(" · \(model.scopeLine)")
                .foregroundStyle(HUD.inkFaint)
        }
        .font(.system(size: 12, weight: .regular))
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var meters: some View {
        VStack(spacing: 6) {
            meter(code: "MIC", value: heldMic, health: model.micHealth, calibrated: false)
            meter(code: "SYS", value: heldSys, health: model.sysHealth, calibrated: true)
        }
    }

    private func meter(code: String, value: Double, health: MeetingHUDFeedHealth, calibrated: Bool) -> some View {
        let active = model.phase != .paused && health != .dead
        let fill = health == .dead ? 0 : min(1, max(0.02, value))
        let fillColor: Color = {
            switch health {
            case .dead, .low: return HUD.fail
            case .ok: return active ? HUD.cobalt : HUD.inkFaint
            }
        }()
        let status: String = {
            switch health {
            case .dead: return "no tap"
            case .low: return "too low"
            case .ok: return "in range"
            }
        }()

        return HStack(spacing: 8) {
            Text(code)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(active ? HUD.cobalt : HUD.inkFaint)
                .frame(width: 36, height: 16)
                .background(
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(active ? HUD.cobalt.opacity(0.18) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .stroke(active ? HUD.cobalt.opacity(0.35) : HUD.edge, lineWidth: 0.5)
                )

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(HUD.bayDeep)
                    if calibrated {
                        Rectangle()
                            .fill(Color.white.opacity(0.28))
                            .frame(width: 1)
                            .offset(x: geo.size.width * 0.28)
                    }
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(fillColor)
                        .frame(width: max(2, geo.size.width * fill))
                        .shadow(color: health == .dead ? .clear : fillColor.opacity(0.55), radius: 3)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .stroke(HUD.edge, lineWidth: 0.5)
                )
            }
            .frame(height: 8)
            .accessibilityLabel("\(code) level")
            .accessibilityValue(status)

            Text(status)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(health == .ok ? HUD.inkFaint : HUD.fail)
                .frame(width: 64, alignment: .trailing)
        }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button(model.phase == .paused ? "Resume" : "Pause") {
                if model.phase == .paused { onResume() } else { onPause() }
            }
            .buttonStyle(HUDActionStyle(kind: .secondary))
            .accessibilityLabel(model.phase == .paused ? "Resume meeting recording" : "Pause meeting recording")

            Button("Stop", action: onStop)
                .buttonStyle(HUDActionStyle(kind: .primary))
                .accessibilityLabel("Stop meeting recording")

            Spacer(minLength: 8)

            Button("Discard", action: onDiscard)
                .buttonStyle(HUDActionStyle(kind: .ghost))
        }
    }

    private var discardRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Discard this meeting recording?")
                .font(.system(size: 12))
                .foregroundStyle(HUD.inkDim)
            HStack(spacing: 8) {
                Button("Discard", action: onDiscard)
                    .buttonStyle(HUDActionStyle(kind: .danger))
                Button("Keep recording", action: onKeep)
                    .buttonStyle(HUDActionStyle(kind: .secondary))
            }
        }
    }

    private var pipColor: Color {
        model.phase == .paused ? HUD.cobalt : HUD.rec
    }

    private var graticule: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = 0
            while x <= size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += 24
            }
            var y: CGFloat = 0
            while y <= size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += 24
            }
            context.stroke(path, with: .color(HUD.cobalt.opacity(0.06)), lineWidth: 1)
        }
        .opacity(0.55)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .allowsHitTesting(false)
    }
}

@available(macOS 14.4, *)
@MainActor
final class MeetingHUDModel: ObservableObject {
    static let width: CGFloat = 292

    enum Phase { case recording, paused, discard }

    @Published var phase: Phase = .recording
    @Published var elapsed: TimeInterval = 0
    @Published var appName: String = "Meeting"
    @Published var scopeLine: String = "mic + meeting-app audio"
    @Published var micLevel: Double = 0.16
    @Published var sysLevel: Double = 0.16
    @Published var micHealth: MeetingHUDFeedHealth = .ok
    @Published var sysHealth: MeetingHUDFeedHealth = .ok

    static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    static func meterLevel(rms: Double?) -> Double {
        guard let rms, rms > 0 else { return 0.08 }
        return min(1, max(0.08, pow(rms / 0.18, 0.55)))
    }
}

enum MeetingHUDFeedHealth {
    case ok, low, dead
}

private enum HUD {
    static let bay = Color(.sRGB, red: 20 / 255, green: 34 / 255, blue: 56 / 255)
    static let bayAlt = Color(.sRGB, red: 16 / 255, green: 29 / 255, blue: 48 / 255)
    static let bayDeep = Color(.sRGB, red: 8 / 255, green: 17 / 255, blue: 31 / 255)
    static let ink = Color(.sRGB, red: 243 / 255, green: 247 / 255, blue: 252 / 255)
    static let inkDim = Color(.sRGB, red: 214 / 255, green: 225 / 255, blue: 237 / 255)
    static let inkFaint = Color(.sRGB, red: 142 / 255, green: 162 / 255, blue: 184 / 255)
    static let cobalt = Color(.sRGB, red: 120 / 255, green: 166 / 255, blue: 255 / 255)
    static let rec = Color(.sRGB, red: 255 / 255, green: 59 / 255, blue: 48 / 255)
    static let fail = Color(.sRGB, red: 217 / 255, green: 117 / 255, blue: 87 / 255)
    static let edge = Color.white.opacity(0.14)
}

private struct HUDActionStyle: ButtonStyle {
    enum Kind { case primary, secondary, ghost, danger }
    var kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                if kind == .secondary {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.22), lineWidth: 0.5)
                }
            }
            .foregroundStyle(foreground)
            .opacity(configuration.isPressed ? 0.86 : 1)
    }

    private var background: Color {
        switch kind {
        case .primary: HUD.cobalt
        case .secondary: HUD.bayAlt
        case .ghost: Color.clear
        case .danger: HUD.fail
        }
    }

    private var foreground: Color {
        switch kind {
        case .primary, .danger: HUD.bayDeep
        case .secondary: HUD.ink
        case .ghost: HUD.inkFaint
        }
    }
}

private struct HUDHeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 7)
            .frame(height: 20)
            .foregroundStyle(HUD.inkFaint)
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(HUD.edge, lineWidth: 0.5)
            }
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
