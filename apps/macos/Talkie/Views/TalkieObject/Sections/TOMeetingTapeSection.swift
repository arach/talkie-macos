//
//  TOMeetingTapeSection.swift
//  Talkie
//
//  The meeting detail navigator: fable's two-track tape, hosted as HTML.
//
//  This replaces the SwiftUI chapters section. The drawing moved to
//  Resources/MeetingTape so the same markup can serve the detail tape, the
//  player rail and the Home thumbnail, and so it can be developed by opening
//  index.html in a browser instead of rebuilding the app.
//
//  This view derives NOTHING. It reads the digest already cached on the object
//  by `MeetingDigestService` — which is why the tape draws with the bun server
//  down, and why the app, the studio and the user's own copy of the JSON all
//  agree about where the passages are.
//

import AppKit
import ApplicationServices
import EventKit
import SwiftUI
import TalkieKit

struct TOMeetingTapeSection: View {
    let slot: SectionSlot
    let recording: TalkieObject
    let settings: SettingsManager
    let currentTime: TimeInterval
    let duration: TimeInterval
    let onSeek: (TimeInterval) -> Void
    let onRenameSpeakers: (
        [String: String],
        [String: MeetingSpeakerCorrection.Source]
    ) async throws -> Void

    @State private var showingSpeakerEditor = false

    private var turns: [MeetingSpeakerTurn] {
        recording.assets?.speakerTurns ?? []
    }

    private var speakers: [MeetingAudioPayload.Speaker] {
        MeetingAudioPayloadBuilder.speakers(from: turns)
    }

    /// The cached digest, if this meeting has a CURRENT one.
    ///
    /// Absent for a meeting captured before the digest stage existed, or one
    /// whose digest could not be computed at merge time. `MeetingDigestService`
    /// backfills both on its next sweep, so absence here is temporary and the
    /// section simply stands down rather than showing a broken instrument.
    ///
    /// Gated on `isCurrent`, the same check the Home beam applies — a digest
    /// computed against turns that have since been re-enriched describes a
    /// conversation that no longer exists, and a navigator built from it
    /// seeks to the wrong places while looking perfectly confident. Standing
    /// down until the reconcile sweep recomputes is honest; the window is
    /// normally one sweep. (Composer review of PR #213 caught the two views
    /// disagreeing about this.)
    private var digestJSON: String? {
        guard let json = recording.assets?.meetingDigestJSON, !json.isEmpty,
              MeetingDigestEnvelope.isCurrent(in: recording.assets) else { return nil }
        return json
    }

    var body: some View {
        if !speakers.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                speakerBar

                if let digestJSON {
                    MeetingTapeWebView(
                        digestJSON: digestJSON,
                        mode: "detail",
                        currentTime: currentTime,
                        identityLimit: MeetingSpeakerPalette.identityLimit,
                        onSeekSeconds: onSeek
                    )
                    // The page sizes its own instrument band from its lane constants;
                    // this is the room the section gives it — the tape plus its ruler,
                    // passage strip and readout.
                    .frame(minHeight: 320)
                    // The digest is injected once, at document start; the host never
                    // re-injects (updateNSView pushes only the playhead). So a digest
                    // that changes while this view is on screen — the reconcile sweep
                    // recomputing after a schema bump or re-enrichment — must recreate
                    // the web view. Digest changes are rare; a full reload is correct
                    // and cheap, and it is the identity change that makes it happen.
                    .id(digestJSON.hashValue)
                }
            }
            .sheet(isPresented: $showingSpeakerEditor) {
                MeetingSpeakerEditor(
                    recording: recording,
                    speakers: speakers,
                    turns: turns,
                    onSave: onRenameSpeakers
                )
            }
        }
    }

    private var speakerBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: Spacing.sm) {
                Text("People")
                    .objectSectionEyebrow()

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        let tints = MeetingSpeakerPalette.tints(for: turns)
                        ForEach(speakers, id: \.id) { speaker in
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(tints[speaker.id] ?? ThemedScopeInk.muted)
                                    .frame(width: 6, height: 6)
                                Text(speaker.label)
                                    .lineLimit(1)
                            }
                            .font(.system(size: 11, weight: .light))
                            .foregroundStyle(Theme.current.foreground)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(ThemedScopeCanvas.surface)
                            .clipShape(.capsule)
                            .overlay(
                                Capsule()
                                    .stroke(ThemedScopeEdge.faint, lineWidth: 1)
                            )
                        }
                    }
                }

                Spacer(minLength: Spacing.sm)

                Button {
                    showingSpeakerEditor = true
                } label: {
                    Label("Name speakers", systemImage: "person.crop.circle.badge.plus")
                        .font(.system(size: 11, weight: .light))
                        .foregroundStyle(Theme.current.foregroundSecondary)
                }
                .buttonStyle(.plain)
                .help("Rename speakers and look for participant names")
                .accessibilityIdentifier("meeting-name-speakers")
            }

            ThemedScopeRule(.subtle)
        }
    }
}

// MARK: - Speaker editor

private struct MeetingSpeakerEditor: View {
    let recording: TalkieObject
    let speakers: [MeetingAudioPayload.Speaker]
    let turns: [MeetingSpeakerTurn]
    let onSave: (
        [String: String],
        [String: MeetingSpeakerCorrection.Source]
    ) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var labels: [String: String] = [:]
    @State private var sources: [String: MeetingSpeakerCorrection.Source] = [:]
    @State private var suggestions: [MeetingNameSuggestion] = []
    @State private var contextNotices: [String] = []
    @State private var isFindingNames = false
    @State private var isSaving = false
    @State private var saveError: String?

    private var hasChanges: Bool {
        speakers.contains { speaker in
            let label = labels[speaker.id, default: speaker.label]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return !label.isEmpty && label != speaker.label
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            ThemedScopeRule(.subtle)

            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.lg) {
                    Text("Use the names you know, or ask Talkie to look for candidates in this transcript, the matching calendar event, and visible meeting windows. Nothing is assigned until you choose it.")
                        .font(Theme.current.fontSM)
                        .foregroundStyle(ThemedScopeInk.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 0) {
                        let tints = MeetingSpeakerPalette.tints(for: turns)
                        ForEach(speakers, id: \.id) { speaker in
                            speakerRow(
                                speaker,
                                tint: tints[speaker.id] ?? ThemedScopeInk.muted
                            )
                            if speaker.id != speakers.last?.id {
                                ThemedScopeRule(.subtle)
                            }
                        }
                    }
                    .background(ThemedScopeCanvas.surface)
                    .clipShape(.rect(cornerRadius: CornerRadius.md))
                    .overlay(
                        RoundedRectangle(cornerRadius: CornerRadius.md)
                            .stroke(ThemedScopeEdge.faint, lineWidth: 1)
                    )

                    contextControls

                    if let saveError {
                        Label(saveError, systemImage: "exclamationmark.triangle")
                            .font(Theme.current.fontSM)
                            .foregroundStyle(Color.red)
                    }
                }
                .padding(Spacing.xl)
            }

            ThemedScopeRule(.subtle)

            footer
        }
        .frame(width: 560, height: 470)
        .background(ThemedScopeCanvas.canvas)
        .onAppear {
            if labels.isEmpty {
                labels = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0.label) })
            }
        }
    }

    private var header: some View {
        HStack(spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Name speakers")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ThemedScopeInk.primary)
                Text("\(speakers.count) voices in this meeting")
                    .font(Theme.current.fontSM)
                    .foregroundStyle(ThemedScopeInk.faint)
            }

            Spacer()

            Button("Close", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(ThemedScopeInk.muted)
                .help("Close")
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.lg)
    }

    private func speakerRow(
        _ speaker: MeetingAudioPayload.Speaker,
        tint: Color
    ) -> some View {
        HStack(spacing: Spacing.md) {
            Circle()
                .fill(tint)
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 3) {
                Text(speaker.label)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(ThemedScopeInk.faint)

                TextField(
                    "Speaker name",
                    text: Binding(
                        get: { labels[speaker.id, default: speaker.label] },
                        set: { value in
                            labels[speaker.id] = value
                            sources[speaker.id] = .manual
                        }
                    )
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ThemedScopeInk.primary)
                .accessibilityLabel("Name for \(speaker.label)")
            }

            let choices = suggestionsForSpeaker(speaker.id)
            if !choices.isEmpty {
                Menu {
                    ForEach(choices) { suggestion in
                        Button {
                            labels[speaker.id] = suggestion.name
                            sources[speaker.id] = suggestion.source
                        } label: {
                            Label(suggestion.name, systemImage: suggestion.source.systemImage)
                        }
                    }
                } label: {
                    Label("Suggestions", systemImage: "sparkles")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(ThemedScopeAccent.brass)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(choices.map { "\($0.name) — \($0.detail)" }.joined(separator: "\n"))
            }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
    }

    private var contextControls: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.sm) {
                Button {
                    findNames()
                } label: {
                    if isFindingNames {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Looking for names…")
                        }
                    } else {
                        Label("Find names from context", systemImage: "person.text.rectangle")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isFindingNames)

                if !suggestions.isEmpty {
                    Text("Found \(suggestions.count) candidate\(suggestions.count == 1 ? "" : "s")")
                        .font(Theme.current.fontSM)
                        .foregroundStyle(ThemedScopeInk.muted)
                }
            }

            Text("The check runs locally and keeps only the name you confirm—not calendar details or Accessibility text.")
                .font(.system(size: 10))
                .foregroundStyle(ThemedScopeInk.faint)

            ForEach(contextNotices, id: \.self) { notice in
                Text(notice)
                    .font(.system(size: 10))
                    .foregroundStyle(ThemedScopeInk.faint)
            }
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button {
                save()
            } label: {
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text("Save names")
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!hasChanges || isSaving)
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.md)
    }

    private func suggestionsForSpeaker(_ speakerID: String) -> [MeetingNameSuggestion] {
        suggestions
            .filter { $0.speakerID == nil || $0.speakerID == speakerID }
            .sorted { lhs, rhs in
                if (lhs.speakerID == speakerID) != (rhs.speakerID == speakerID) {
                    return lhs.speakerID == speakerID
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    private func findNames() {
        isFindingNames = true
        contextNotices = []
        saveError = nil

        Task {
            let result = await MeetingNameSuggestionService.find(for: recording, turns: turns)
            suggestions = result.suggestions
            contextNotices = result.notices
            isFindingNames = false
        }
    }

    private func save() {
        isSaving = true
        saveError = nil
        Task {
            do {
                try await onSave(labels, sources)
                dismiss()
            } catch {
                saveError = "Names could not be saved. \(error.localizedDescription)"
                isSaving = false
            }
        }
    }
}

// MARK: - Local context suggestions

private struct MeetingNameSuggestion: Identifiable, Hashable, Sendable {
    var name: String
    var source: MeetingSpeakerCorrection.Source
    var speakerID: String?
    var detail: String

    var id: String {
        "\(speakerID ?? "any")|\(source.rawValue)|\(name.localizedLowercase)"
    }
}

private struct MeetingNameSuggestionResult: Sendable {
    var suggestions: [MeetingNameSuggestion]
    var notices: [String]
}

private extension MeetingSpeakerCorrection.Source {
    var systemImage: String {
        switch self {
        case .manual: return "pencil"
        case .transcript: return "quote.bubble"
        case .calendar: return "calendar"
        case .accessibility: return "macwindow"
        }
    }
}

private enum MeetingNameSuggestionService {
    static func find(
        for recording: TalkieObject,
        turns: [MeetingSpeakerTurn]
    ) async -> MeetingNameSuggestionResult {
        var suggestions = transcriptSuggestions(from: turns)
        var notices: [String] = []

        let calendar = await calendarSuggestions(for: recording)
        suggestions.append(contentsOf: calendar.suggestions)
        if let notice = calendar.notice { notices.append(notice) }

        let accessibility = accessibilitySuggestions(for: recording)
        suggestions.append(contentsOf: accessibility.suggestions)
        if let notice = accessibility.notice { notices.append(notice) }

        var seen: Set<String> = []
        suggestions = suggestions.filter { suggestion in
            let key = "\(suggestion.speakerID ?? "any")|\(suggestion.name.localizedLowercase)"
            return seen.insert(key).inserted
        }

        if suggestions.isEmpty {
            notices.insert("No confident names found. You can still enter each name directly.", at: 0)
        }

        return MeetingNameSuggestionResult(suggestions: suggestions, notices: notices)
    }

    private static func transcriptSuggestions(
        from turns: [MeetingSpeakerTurn]
    ) -> [MeetingNameSuggestion] {
        MeetingParticipantNameExtractor.transcriptCandidates(from: turns).compactMap { candidate in
            guard let turn = turns.first(where: { $0.speakerID == candidate.speakerID }) else { return nil }
            return MeetingNameSuggestion(
                name: candidate.name,
                source: .transcript,
                speakerID: candidate.speakerID,
                detail: "Said by \(turn.speakerLabel)"
            )
        }
    }

    private static func calendarSuggestions(
        for recording: TalkieObject
    ) async -> (suggestions: [MeetingNameSuggestion], notice: String?) {
        let store = EKEventStore()
        let status = EKEventStore.authorizationStatus(for: .event)
        let hasAccess: Bool

        do {
            if status == .notDetermined {
                hasAccess = try await store.requestFullAccessToEvents()
            } else {
                hasAccess = status == .fullAccess
            }
        } catch {
            return ([], "Calendar could not be checked: \(error.localizedDescription)")
        }

        guard hasAccess else {
            return ([], "Calendar access is off, so invitees were not checked.")
        }

        let start = recording.createdAt.addingTimeInterval(-5 * 60)
        let end = recording.createdAt.addingTimeInterval(max(recording.duration, 60) + 5 * 60)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let event = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.startDate < end && $0.endDate > start }
            .max { overlap(of: $0, from: start, to: end) < overlap(of: $1, from: start, to: end) }

        guard let event else {
            return ([], "No calendar event overlapped this meeting.")
        }

        var candidates = (event.attendees ?? [])
            .filter { !$0.isCurrentUser }
            .compactMap(\.name)
        if let organizer = event.organizer, !organizer.isCurrentUser, let name = organizer.name {
            candidates.append(name)
        }

        let suggestions = candidates.compactMap { rawName -> MeetingNameSuggestion? in
            guard let name = MeetingParticipantNameExtractor.calendarName(from: rawName) else { return nil }
            return MeetingNameSuggestion(
                name: name,
                source: .calendar,
                speakerID: nil,
                detail: "Invitee on \(event.title ?? "the matching event")"
            )
        }
        return (suggestions, nil)
    }

    private static func accessibilitySuggestions(
        for recording: TalkieObject
    ) -> (suggestions: [MeetingNameSuggestion], notice: String?) {
        guard AXIsProcessTrusted() else {
            return ([], "Accessibility access is off, so visible meeting windows were not checked.")
        }

        let bundleIDs = Set(recording.metadata?.meeting?.tapScope ?? [])
            .subtracting(["global", Bundle.main.bundleIdentifier ?? ""])
        guard !bundleIDs.isEmpty else {
            return ([], "This meeting does not identify a meeting app to check on screen.")
        }

        var suggestions: [MeetingNameSuggestion] = []
        for app in NSWorkspace.shared.runningApplications {
            guard let bundleID = app.bundleIdentifier, bundleIDs.contains(bundleID) else { continue }
            let values = accessibilityStrings(for: app.processIdentifier)
            for value in values {
                guard let name = MeetingParticipantNameExtractor.accessibilityName(from: value) else { continue }
                suggestions.append(MeetingNameSuggestion(
                    name: name,
                    source: .accessibility,
                    speakerID: nil,
                    detail: "Visible in \(app.localizedName ?? "the meeting app")"
                ))
            }
        }

        let notice = suggestions.isEmpty
            ? "No confident participant names were visible in the meeting app."
            : nil
        return (suggestions, notice)
    }

    private static func accessibilityStrings(for processID: pid_t) -> [String] {
        let application = AXUIElementCreateApplication(processID)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            application,
            kAXWindowsAttribute as CFString,
            &windowsRef
        ) == .success,
        let windows = windowsRef as? [AXUIElement] else { return [] }

        var queue = Array(windows.prefix(2).map { ($0, 0) })
        var cursor = 0
        var values: [String] = []

        while cursor < queue.count && cursor < 1_000 {
            let (element, depth) = queue[cursor]
            cursor += 1

            for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
                var valueRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, attribute as CFString, &valueRef) == .success,
                   let value = valueRef as? String,
                   value.count <= 120 {
                    values.append(value)
                }
            }

            guard depth < 8 else { continue }
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(
                element,
                kAXChildrenAttribute as CFString,
                &childrenRef
            ) == .success,
            let children = childrenRef as? [AXUIElement] {
                queue.append(contentsOf: children.prefix(100).map { ($0, depth + 1) })
            }
        }

        return values
    }

    private static func overlap(of event: EKEvent, from start: Date, to end: Date) -> TimeInterval {
        max(0, min(event.endDate, end).timeIntervalSince(max(event.startDate, start)))
    }

}
