//
//  TOPlaybackSection.swift
//  Talkie
//
//  Audio playback section — local player and reveal in Finder.
//  Self-gates: renders nothing if no audio.
//

import AVFoundation
import SwiftUI
import TalkieKit

struct TOPlaybackSection: View {
    let slot: SectionSlot
    let recording: TalkieObject
    let settings: SettingsManager

    // Playback state (managed by parent)
    var isPlaying: Bool = false
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var fetchedAudioURL: URL? = nil

    // Callbacks
    var onTogglePlayback: () -> Void = {}
    var onSeek: (Double) -> Void = { _ in }
    var onVolumeChange: (Float) -> Void = { _ in }
    var onRevealAudio: () -> Void = {}
    /// True when the caller hosts the player inside its own footer band
    /// (`objectFooterBand`) — the player then renders as just the
    /// transport, with no surface, padding or rule of its own.
    var bare: Bool = false
    /// Transport weight. `.auto` follows duration: a hairline under
    /// `SlipLayout.hairlineBelow`, the full waveform past it.
    var transportWeight: TransportWeight = .auto

    enum TransportWeight: Sendable {
        case auto
        case hairline
        case full
        /// Peaks read from the file itself, with timecodes and a playhead.
        case wave
    }

    private var hasAudio: Bool {
        recording.hasAudio || fetchedAudioURL != nil
    }

    private var audioFileExists: Bool {
        if let audioURL = fetchedAudioURL ?? recording.audioURL {
            return FileManager.default.fileExists(atPath: audioURL.path)
        }
        return false
    }

    var body: some View {
        if hasAudio {
            if audioFileExists {
                playerSection
            } else {
                unavailableAudioSection
            }
        }
    }

    // MARK: - Player
    //
    // Typesetter's bar at the foot of the document. No "PLAYBACK" header
    // (the player IS the affordance), no card chrome — a themed surface
    // band with a top hairline that reads as embedded in the page.

    private var resolvedDuration: TimeInterval {
        duration > 0 ? duration : recording.duration
    }

    private var usesHairline: Bool {
        switch transportWeight {
        case .hairline: return true
        case .full, .wave: return false
        case .auto: return SlipLayout.usesHairlineTransport(duration: resolvedDuration)
        }
    }

    private var playerSection: some View {
        // Studio mock pads the player rail with 36pt horizontal (`px-9`)
        // and 16pt vertical (`py-4`) inside the themed rail band. The
        // negative outer margin cancels the parent's 36pt body padding so
        // the band runs edge-to-edge of the document paper.
        // The playback footer is rendered by TalkieView's `bodyContent`
        // VStack — outside the body's 36pt padding wrap. So it's already
        // edge-to-edge on the document pane; no negative outer margin
        // needed.
        let transport: AnyView = {
            if transportWeight == .wave, let url = fetchedAudioURL ?? recording.audioURL {
                return AnyView(
                    AudioTransportWave(
                        url: url,
                        isPlaying: isPlaying,
                        currentTime: currentTime,
                        duration: max(resolvedDuration, 0),
                        onTogglePlayback: onTogglePlayback,
                        onSeek: onSeek
                    )
                )
            }
            if usesHairline {
                return AnyView(
                    AudioTransportHair(
                        isPlaying: isPlaying,
                        currentTime: currentTime,
                        duration: max(resolvedDuration, 0),
                        onTogglePlayback: onTogglePlayback,
                        onSeek: onSeek
                    )
                )
            }
            return AnyView(
                AudioPlayerCard(
                    isPlaying: isPlaying,
                    currentTime: currentTime,
                    duration: max(resolvedDuration, 0),
                    onTogglePlayback: onTogglePlayback,
                    onSeek: onSeek,
                    noInternalPadding: true
                )
            )
        }()

        return Group {
            if bare {
                transport
            } else {
                transport.objectFooterBand()
            }
        }
    }

    // MARK: - Unavailable Audio

    private var unavailableAudioSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("Audio")
                .objectSectionEyebrow()

            Label("Audio unavailable on this Mac", systemImage: "waveform.slash")
                .font(Theme.current.fontSM)
                .foregroundStyle(Theme.current.foregroundSecondary)
                .frame(maxWidth: .infinity)
                .padding(Spacing.lg)
                .modifier(TalkieContentCardModifier(cornerRadius: CornerRadius.card))
        }
    }

}

/// Play + position hairline + times. A clip under ~2 minutes is replayed,
/// not scrubbed — the waveform earns its height back past that.
private struct AudioTransportHair: View {
    let isPlaying: Bool
    let currentTime: TimeInterval
    let duration: TimeInterval
    let onTogglePlayback: () -> Void
    let onSeek: (Double) -> Void

    @State private var isPlayHovered = false

    private let playSize: CGFloat = 20

    private var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Button(action: onTogglePlayback) {
                ZStack {
                    Circle()
                        .fill(ThemedScopeCanvas.canvasAlt)
                        .frame(width: playSize, height: playSize)
                    Circle()
                        .stroke(ThemedScopeEdge.subtle, lineWidth: BorderWidth.thin)
                        .frame(width: playSize, height: playSize)
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(ThemedScopeInk.dim)
                        .offset(x: isPlaying ? 0 : 0.5)
                }
            }
            .buttonStyle(.plain)
            .onHover { isPlayHovered = $0 }
            .opacity(isPlayHovered ? 1 : 0.92)

            Text(formatTime(currentTime))
                .font(TypeScale.mono(size: 9, weight: .regular))
                .foregroundStyle(ThemedScopeInk.subtle)
                .monospacedDigit()
                .fixedSize()

            GeometryReader { geo in
                let thumb: CGFloat = 7
                let x = (geo.size.width - thumb) * progress
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Stroke.subtle)
                        .frame(height: 2)
                    Capsule()
                        .fill(ThemedScopeInk.dim)
                        .frame(width: max(thumb, geo.size.width * progress), height: 2)
                    Circle()
                        .fill(ThemedScopeInk.dim)
                        .frame(width: thumb, height: thumb)
                        .offset(x: x)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let seek = max(0, min(1, value.location.x / geo.size.width))
                            onSeek(seek)
                        }
                )
                .onContinuousHover { phase in
                    switch phase {
                    case .active: NSCursor.pointingHand.push()
                    case .ended: NSCursor.pop()
                    }
                }
            }
            .frame(height: 14)

            Text(formatTime(duration))
                .font(TypeScale.mono(size: 9, weight: .regular))
                .foregroundStyle(ThemedScopeInk.subtle)
                .monospacedDigit()
                .fixedSize()
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded()), 0)
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Waveform transport

/// Peak envelope of an audio file, read once per URL and cached.
enum TOAudioPeaks {
    static let bucketCount = 180

    @MainActor private static var cache: [URL: [Float]] = [:]

    @MainActor
    static func cached(_ url: URL) -> [Float]? { cache[url] }

    @MainActor
    static func load(_ url: URL) async -> [Float]? {
        if let hit = cache[url] { return hit }
        let peaks = await Task.detached(priority: .utility) { read(url) }.value
        if let peaks { cache[url] = peaks }
        return peaks
    }

    /// Max absolute sample per bucket, normalized to the loudest bucket.
    nonisolated private static func read(_ url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let total = AVAudioFrameCount(file.length)
        guard total > 0 else { return nil }
        let perBucket = max(1, Int(total) / bucketCount)
        let chunk: AVAudioFrameCount = 16_384
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return nil }

        var peaks = [Float](repeating: 0, count: bucketCount)
        var frame = 0
        while true {
            do { try file.read(into: buffer, frameCount: chunk) } catch { break }
            let n = Int(buffer.frameLength)
            guard n > 0, let channels = buffer.floatChannelData else { break }
            let channelCount = Int(format.channelCount)
            for i in 0..<n {
                var sample: Float = 0
                for c in 0..<channelCount { sample = max(sample, abs(channels[c][i])) }
                let bucket = min(bucketCount - 1, (frame + i) / perBucket)
                if sample > peaks[bucket] { peaks[bucket] = sample }
            }
            frame += n
        }
        guard let loudest = peaks.max(), loudest > 0 else { return nil }
        // Square root reads closer to loudness than raw amplitude, so
        // quiet speech still shows shape next to the loudest syllable.
        return peaks.map { ($0 / loudest).squareRoot() }
    }
}

/// Play, elapsed timecode, the file's peak envelope with a playhead, and
/// total length. Click or drag on the envelope to seek. Falls back to a
/// flat center line until (or if) the peaks can't be read.
private struct AudioTransportWave: View {
    let url: URL
    let isPlaying: Bool
    let currentTime: TimeInterval
    let duration: TimeInterval
    let onTogglePlayback: () -> Void
    let onSeek: (Double) -> Void

    @State private var peaks: [Float]?
    @State private var hoverX: CGFloat?

    private var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTogglePlayback) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(ThemedScopeInk.primary)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 5).fill(ThemedScopeCanvas.canvas))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(ThemedScopeEdge.normal))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isPlaying ? "Pause" : "Play")

            timecode(currentTime, tint: isPlaying || currentTime > 0 ? Theme.current.accent : ThemedScopeInk.muted)

            envelope
                .frame(height: 28)

            timecode(duration, tint: ThemedScopeInk.faint)
        }
        .task(id: url) {
            peaks = TOAudioPeaks.cached(url)
            if peaks == nil { peaks = await TOAudioPeaks.load(url) }
        }
    }

    private func timecode(_ seconds: TimeInterval, tint: Color) -> some View {
        Text(Self.format(seconds))
            .font(TypeScale.mono(size: 10))
            .foregroundStyle(tint)
            .monospacedDigit()
            .fixedSize()
    }

    private var envelope: some View {
        GeometryReader { geo in
            let played = Theme.current.accent
            let rest = ThemedScopeInk.faint.opacity(0.55)
            Canvas { ctx, size in
                let mid = size.height / 2
                let playX = size.width * progress
                if let peaks, !peaks.isEmpty {
                    let step = size.width / CGFloat(peaks.count)
                    let barWidth = max(1, step - 1)
                    for (index, peak) in peaks.enumerated() {
                        let x = CGFloat(index) * step
                        let h = max(1, CGFloat(peak) * (size.height - 2))
                        let rect = CGRect(x: x, y: mid - h / 2, width: barWidth, height: h)
                        ctx.fill(Path(rect), with: .color(x + barWidth <= playX ? played : rest))
                    }
                } else {
                    ctx.fill(Path(CGRect(x: 0, y: mid - 0.5, width: size.width, height: 1)), with: .color(rest))
                }
                if progress > 0 {
                    ctx.fill(Path(CGRect(x: playX - 0.5, y: 0, width: 1, height: size.height)), with: .color(played))
                }
                if let hoverX {
                    ctx.fill(
                        Path(CGRect(x: hoverX - 0.5, y: 0, width: 1, height: size.height)),
                        with: .color(ThemedScopeInk.muted.opacity(0.6))
                    )
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        onSeek(max(0, min(1, value.location.x / geo.size.width)))
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    if hoverX == nil { NSCursor.pointingHand.push() }
                    hoverX = point.x
                case .ended:
                    if hoverX != nil { NSCursor.pop() }
                    hoverX = nil
                }
            }
        }
    }

    private static func format(_ seconds: TimeInterval) -> String {
        let total = max(seconds, 0)
        let m = Int(total) / 60
        let s = Int(total) % 60
        let cs = Int((total - floor(total)) * 100)
        return String(format: "%d:%02d.%02d", m, s, cs)
    }
}
