//
//  TOTranscriptSection.swift
//  Talkie
//
//  Transcript section — displays or edits the recording's text.
//  Notes get a full embedded compose editor (NoteComposeCard).
//  Other types use RecordingTranscriptCard (read-only or editable).
//

import SwiftUI
import TalkieKit

struct TOTranscriptSection: View {
    let slot: SectionSlot
    let recording: TalkieObject
    let settings: SettingsManager
    var isEditing: Bool = false
    @Binding var editedTranscript: String
    @Binding var showJSON: Bool
    var isRetranscribing: Bool = false
    var transcriptVersions: [TranscriptVersionModel] = []
    var onTranscriptChange: () -> Void = {}
    var onImmediateSave: () -> Void = {}
    var onRetranscribe: (String) -> Void = { _ in }
    var onCopy: () -> Void = {}
    var onContinueMemo: (() -> Void)? = nil
    /// Optional audio-seek hook propagated to RecordingTranscriptCard's
    /// paragraph timestamps. Takes absolute seconds.
    var onTimestampSeek: ((Double) -> Void)? = nil
    /// Current playback time, threaded into RecordingTranscriptCard so
    /// DocumentBody can render a "now playing" highlight on the
    /// matching paragraph.
    var currentTime: TimeInterval = 0

    private var needsTranscription: Bool {
        (recording.transcriptionStatus == .failed || recording.transcriptionStatus == .pending)
        && recording.hasAudio
    }

    private var hasUsableTranscript: Bool {
        guard let text = recording.text?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !text.isEmpty
    }

    private var shouldShowMeetingTranscriptGate: Bool {
        recording.hasAudio && !hasUsableTranscript
    }

    private var meetingCapture: MeetingCaptureInfo? {
        recording.metadata?.meeting
    }

    private var meetingLostFeeds: [MeetingFeedRole] {
        meetingCapture.map { MeetingCaptureDisplay.lostFeeds(in: $0) } ?? []
    }

    /// Heuristic: a freshly-created memo whose transcription hasn't
    /// landed yet is almost certainly being auto-transcribed in the
    /// background. Showing the manual CTA in that window suggests
    /// "stuck — click here", which is wrong. After ~2 minutes we
    /// assume the auto pass didn't run and surface the manual CTA.
    ///
    /// Meetings are excluded: ingest publishes the row as `.pending` and
    /// does not local-transcribe automatically. The 2-minute window would
    /// lie about a 40-minute meeting that is simply waiting for a click.
    private var isProbablyAutoTranscribing: Bool {
        guard recording.type != .meeting else { return false }
        guard recording.transcriptionStatus == .pending else { return false }
        guard recording.hasAudio else { return false }
        return Date().timeIntervalSince(recording.createdAt) < 120 || isRetranscribing
    }

    var body: some View {
        if recording.isNote {
            NoteComposeCard(
                recording: recording,
                editedTranscript: $editedTranscript,
                onTranscriptChange: onTranscriptChange,
                onImmediateSave: onImmediateSave,
                onCopy: onCopy
            )
        } else if recording.type == .meeting, shouldShowMeetingTranscriptGate {
            meetingTranscriptGate
        } else if isProbablyAutoTranscribing {
            transcribingActive
        } else if needsTranscription {
            transcriptionCTA
        } else if let text = recording.text, !text.isEmpty {
            if slot.chrome == .slip, !showJSON, !isEditing {
                TOSlipBody(
                    text: text,
                    isSheet: SlipLayout.isSheet(wordCount: recording.wordCount)
                )
            } else {
                RecordingTranscriptCard(
                    text: text,
                    recording: recording,
                    showJSON: $showJSON,
                    isEditing: isEditing,
                    editedTranscript: $editedTranscript,
                    isRetranscribing: isRetranscribing,
                    transcriptVersions: transcriptVersions,
                    onTranscriptChange: { onTranscriptChange() },
                    onRetranscribe: { modelId in onRetranscribe(modelId) },
                    onTimestampSeek: onTimestampSeek,
                    currentTime: currentTime
                )
            }
            // Continue-memo affordance moved into TOHeaderSection's
            // inlineActionRow as a real labeled chip. The previous
            // .overlay(alignment: .bottom) placement was clipping the
            // label and leaving a bare red dot floating between
            // sections; the new placement reads as "another action you
            // can take" alongside Copy/Share/Export, which is what it
            // is.
        } else if recording.hasAudio {
            transcriptionCTA
        } else {
            emptyState
        }
    }

    /// Meetings without a transcript: the tape, notes, and conversation
    /// sections all self-gate, so this card is the page. It has to say
    /// what was captured (MIC / SYS) and what to do next.
    @ViewBuilder
    private var meetingTranscriptGate: some View {
        if isRetranscribing {
            meetingTranscribingCard
        } else if recording.transcriptionStatus == .failed {
            meetingFailedCard
        } else {
            meetingPendingCard
        }
    }

    // MARK: - Transcription CTA

    private var transcriptionCTA: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("Transcript")
                .objectSectionEyebrow()

            VStack(spacing: Spacing.md) {
                VStack(spacing: Spacing.sm) {
                    Image(systemName: recording.transcriptionStatus == .failed ? "exclamationmark.triangle" : "clock")
                        .font(.system(size: 28, weight: .light))
                        .foregroundColor(recording.transcriptionStatus == .failed ? .orange : Theme.current.foregroundSecondary)

                    Text(recording.transcriptionStatus == .failed ? "Transcription Failed" : "Transcription Pending")
                        .font(Theme.current.fontSMBold)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    if let error = recording.transcriptionError {
                        Text(error)
                            .font(Theme.current.fontXS)
                            .foregroundColor(Theme.current.foregroundMuted)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                }

                if isRetranscribing {
                    HStack(spacing: Spacing.sm) {
                        BrailleSpinner(size: 12)
                        Text("Transcribing...")
                            .font(Theme.current.fontSMMedium)
                            .foregroundColor(Theme.current.foregroundSecondary)
                    }
                } else {
                    transcribeControls(label: "Transcribe")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.md)
                    .fill(Theme.current.foreground.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.md)
                    .stroke(Theme.current.foreground.opacity(0.08), lineWidth: 0.5)
            )
        }
    }

    // MARK: - Active Transcribing

    /// State for a freshly-recorded memo where the auto-transcribe
    /// pass is most likely still running. Replaces the manual CTA so
    /// users don't think the system is stuck and click "Transcribe"
    /// (which would queue a redundant pass).
    private var transcribingActive: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("Transcript")
                .objectSectionEyebrow()

            VStack(spacing: Spacing.md) {
                HStack(spacing: Spacing.sm) {
                    BrailleSpinner(size: 14)
                    Text(isRetranscribing ? "Transcribing…" : "Working on your transcript…")
                        .font(Theme.current.fontSMMedium)
                        .foregroundColor(Theme.current.foregroundSecondary)
                }
                Text(isRetranscribing
                     ? "Your selected model is running. The transcript will appear here when it's ready."
                     : "Auto-transcribe is running on your recording. This usually takes a few seconds.")
                    .font(Theme.current.fontXS)
                    .foregroundColor(Theme.current.foregroundMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.md)
                    .fill(Theme.current.foreground.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.md)
                    .stroke(Theme.current.foreground.opacity(0.08), lineWidth: 0.5)
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Transcript pending")
        }
    }

    // MARK: - Meeting pending / failed

    private var meetingPendingCard: some View {
        meetingInstrumentCard {
            VStack(alignment: .leading, spacing: Spacing.md) {
                meetingChannelRow

                Text(MeetingCaptureDisplay.pendingHeadline(duration: recording.duration))
                    .font(Theme.current.fontTitle)
                    .foregroundStyle(ThemedScopeInk.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(MeetingCaptureDisplay.pendingBody(lost: meetingLostFeeds))
                    .font(Theme.current.fontSM)
                    .foregroundStyle(ThemedScopeInk.muted)
                    .fixedSize(horizontal: false, vertical: true)

                transcribeControls(label: "Transcribe locally")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "Transcript pending. \(MeetingCaptureDisplay.pendingHeadline(duration: recording.duration))"
        )
    }

    private var meetingFailedCard: some View {
        meetingInstrumentCard {
            VStack(alignment: .leading, spacing: Spacing.md) {
                meetingChannelRow

                Text("Transcription failed")
                    .font(Theme.current.fontTitle)
                    .foregroundStyle(ThemedScopeInk.primary)

                if let error = recording.transcriptionError, !error.isEmpty {
                    Text(error)
                        .font(Theme.current.fontSM)
                        .foregroundStyle(ThemedScopeInk.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("The local pass did not finish. Try again, or pick a different model.")
                        .font(Theme.current.fontSM)
                        .foregroundStyle(ThemedScopeInk.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                transcribeControls(label: "Try again")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Transcription failed")
    }

    private var meetingTranscribingCard: some View {
        meetingInstrumentCard {
            VStack(alignment: .leading, spacing: Spacing.md) {
                meetingChannelRow

                HStack(spacing: Spacing.sm) {
                    BrailleSpinner(size: 14)
                    Text(MeetingCaptureDisplay.transcribingHeadline(duration: recording.duration))
                        .font(Theme.current.fontSMMedium)
                        .foregroundStyle(ThemedScopeInk.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("This can take a few minutes on a long meeting. Audio stays in the player below.")
                    .font(Theme.current.fontSM)
                    .foregroundStyle(ThemedScopeInk.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(MeetingCaptureDisplay.transcribingHeadline(duration: recording.duration))
    }

    private func meetingInstrumentCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("Transcript")
                .objectSectionEyebrow()

            content()
                .padding(Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.md)
                        .fill(ThemedScopeCanvas.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.md)
                        .stroke(Theme.current.foreground.opacity(0.08), lineWidth: 0.5)
                )
        }
    }

    private var meetingChannelRow: some View {
        HStack(spacing: Spacing.sm) {
            ForEach(MeetingCaptureDisplay.channels(in: meetingCapture), id: \.code) { channel in
                meetingChannelPip(channel)
            }
            Spacer(minLength: 0)
        }
    }

    private func meetingChannelPip(_ channel: MeetingCaptureDisplay.Channel) -> some View {
        HStack(spacing: 6) {
            PhosphorDot(
                color: channel.lost ? ThemedScopeAccent.brass : Accent.solid,
                size: 6
            )
            ChannelLabel(
                channel.code,
                color: channel.lost ? ThemedScopeInk.muted : Accent.solid,
                strokeColor: channel.lost
                    ? Theme.current.foreground.opacity(0.14)
                    : Accent.solid.opacity(0.35)
            )
            Text(channel.statusLabel)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(channel.lost ? ThemedScopeAccent.brass : ThemedScopeInk.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(channel.code) \(channel.statusLabel)")
    }

    @ViewBuilder
    private func transcribeControls(label: String) -> some View {
        HStack(spacing: Spacing.sm) {
            Button {
                onRetranscribe("parakeet:v3")
            } label: {
                Label(label, systemImage: "waveform")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .tint(Accent.solid)
            .help(label)

            Menu {
                Section("Parakeet") {
                    Button("V3 (25 languages, fast)") {
                        onRetranscribe("parakeet:v3")
                    }
                    Button("V2 (English, most accurate)") {
                        onRetranscribe("parakeet:v2")
                    }
                }
                Section("Whisper") {
                    Button("Small (balanced)") {
                        onRetranscribe("whisper:openai_whisper-small")
                    }
                    Button("Large V3 (best quality)") {
                        onRetranscribe("whisper:distil-whisper_distil-large-v3")
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(ThemedScopeInk.muted)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Theme.current.foreground.opacity(0.08))
                    )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose a transcription model")
            .accessibilityLabel("Choose a transcription model")
        }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: Spacing.sm) {
            Image(systemName: "waveform.circle")
                .font(settings.fontDisplay)
                .foregroundColor(Theme.current.foregroundSecondary.opacity(Opacity.half))
            Text("No transcript available")
                .font(Theme.current.fontSMBold)
                .foregroundColor(Theme.current.foregroundSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}
