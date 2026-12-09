//
//  MeetingsSettingsView.swift
//  Talkie
//
//  TLK-039 M4: Settings → Meetings.
//
//  Three things live here, and all three exist to keep the prompt-only
//  contract legible: whether detection runs at all, which apps are allowed to
//  ask, and how long a recording keeps going after the meeting signal stops.
//
//  The per-app list is the named undo path for the "Never for this app" button
//  in the detection notification — the copy in that notification points here,
//  so this screen has to actually show it.
//

import SwiftUI
import TalkieKit

struct MeetingsSettingsView: View {

    @State private var service = MeetingPromptService.shared
    /// Bumped on every write so the value-type settings store re-reads.
    @State private var revision = 0
    @State private var showsAppPreferences = SettingsSearchNavigation.shared.destination?.anchor == "meetings.apps"
    @State private var showsCloudOptions = false

    private var settings: MeetingDetectionSettings { MeetingDetectionSettings() }

    var body: some View {
        SettingsPageContainer(contentMaxWidth: 860) {
            SettingsPageHeader(
                icon: "person.2.wave.2",
                title: "Meetings",
                subtitle: "Offer to record meetings. Always ask first."
            )
        } content: {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                liveStateCard
                detectionCard.settingsSearchAnchor("meetings.detection")
                autoStopCard
                cloudAnnotationCard
            }
            .id(revision)
        }
        .onChange(of: SettingsSearchNavigation.shared.revision) {
            if SettingsSearchNavigation.shared.destination?.anchor == "meetings.apps" {
                showsAppPreferences = true
            }
        }
    }

    // MARK: - Detection

    private var detectionCard: some View {
        let enabled = settings.detectionEnabled
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            SettingsSectionHeading(title: "Detection")

            toggleRow(
                title: "Detect meetings",
                detail: "Ask to record when a meeting app uses your microphone.",
                isOn: enabled
            ) { settings.detectionEnabled = $0 }

            Divider()

            toggleRow(
                title: "Re-ask after waking from sleep",
                detail: "After sleep, ask whether an active recording should continue.",
                isOn: settings.wakeRepromptEnabled
            ) { settings.wakeRepromptEnabled = $0 }

            Divider()

            DisclosureGroup("App preferences", isExpanded: $showsAppPreferences) {
                perAppList.padding(.top, Spacing.sm)
            }
            .font(Theme.current.typeRowTitle)
            .tint(.primary)
            .settingsSearchAnchor("meetings.apps")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsSectionCard(padding: Spacing.lg)
    }

    // MARK: - Live state

    private var liveStateCard: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SettingsSectionHeading(title: "Meeting recording")

            if let error = service.lastAgentError {
                statusLine(icon: "exclamationmark.triangle",
                           text: "Talkie Agent is not reachable — detection is paused. (\(error))",
                           tint: SemanticColor.warning)
            } else if service.isRecording {
                statusLine(icon: "record.circle.fill",
                           text: "Recording a meeting — \(MeetingPromptService.formatElapsed(service.recordingElapsed))",
                           tint: SemanticColor.error)
                Button("Stop and save") { Task { await service.stopRecording() } }
                    .buttonStyle(.bordered)
            } else if let candidate = service.latestReport?.candidate {
                statusLine(icon: "dot.radiowaves.left.and.right",
                           text: "Meeting detected in \(candidate.displayName) (\(candidate.confidence.rawValue))",
                           tint: Theme.current.accent)
                Text(candidate.evidence.joined(separator: " · "))
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Record this meeting") {
                    Task {
                        await service.startRecording(bundleID: candidate.bundleID,
                                                     tapBundleIDs: candidate.tapBundleIDs)
                    }
                }
                .buttonStyle(.borderedProminent)
            } else {
                statusLine(icon: "circle.dashed",
                           text: service.latestReport?.micInUse == true
                               ? "The microphone is in use, but not by a meeting app."
                               : "No meeting detected.",
                           tint: Theme.current.foregroundSecondary)
                Button("Start a meeting recording") {
                    Task { await service.startRecordingGlobalScope() }
                }
                .buttonStyle(.bordered)
                // Global scope with no detected app behind it, so say what that
                // captures before the button is pressed (review N5).
                Text(MeetingConsentCopy.globalScopeSentence)
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsSectionCard(padding: Spacing.lg)
    }

    // MARK: - Per-app preferences

    private var perAppList: some View {
        let apps = service.latestReport?.knownApps ?? MeetingAppCatalog.default.descriptors
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("\"Never for this app\" in a detection notification lands here. Set it back to \"Always ask\" to start being prompted again.")
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(apps) { app in
                HStack(spacing: Spacing.sm) {
                    Image(systemName: app.kind == .browser ? "globe" : "video")
                        .frame(width: 18)
                        .foregroundStyle(Theme.current.foregroundSecondary)

                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text(app.displayName)
                            .font(Theme.current.typeRowTitle)
                            .foregroundStyle(Theme.current.foreground)
                        Text(app.kind == .browser
                             ? "Recording also captures this browser's other tabs"
                             : app.bundleID)
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                        // "Never for this app" is wider than the meeting the
                        // prompt named; say so rather than let the user
                        // discover it (review S4).
                        if settings.preference(for: app.bundleID) == .never {
                            Text(MeetingConsentCopy.suppressionBreadth(for: app.kind))
                                .font(Theme.current.typeCaption)
                                .foregroundStyle(Theme.current.foregroundSecondary)
                        }
                    }

                    Spacer()

                    Picker("", selection: Binding(
                        get: { settings.preference(for: app.bundleID) },
                        set: { settings.setPreference($0, for: app.bundleID); revision += 1 }
                    )) {
                        ForEach(MeetingAppPreference.allCases) { preference in
                            Text(preference.displayName).tag(preference)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 160)
                }
                .padding(Spacing.sm)
                .background(Theme.current.surface1)
                .clipShape(.rect(cornerRadius: CornerRadius.sm))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Auto-stop

    private var autoStopCard: some View {
        let bound = settings.autoStopBoundSeconds
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            SettingsSectionHeading(title: "Auto-stop")
                .settingsSearchAnchor("meetings.stop")

            Text("When the meeting app releases the mic, Talkie asks whether to stop and waits this long for both feeds to stay quiet. Speech or a returning meeting restarts the timer.")
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Spacing.sm) {
                Slider(
                    value: Binding(
                        get: { bound },
                        set: { settings.autoStopBoundSeconds = $0; revision += 1 }
                    ),
                    in: MeetingDetectionSettings.autoStopBoundRange,
                    step: 30
                )
                Text(Self.formatBound(bound))
                    .font(Theme.current.typeRowTitle)
                    .monospacedDigit()
                    .frame(width: 90, alignment: .trailing)
            }

            if let autoStop = service.latestReport?.autoStop, autoStop.armed,
               let remaining = autoStop.remainingSeconds {
                statusLine(icon: "timer",
                           text: "Stopping in \(MeetingPromptService.formatElapsed(remaining)) unless the meeting resumes.",
                           tint: SemanticColor.warning)
            } else if service.latestReport?.autoStop.waitingForSilence == true {
                // The bound is not the whole rule, so a countdown must not be
                // shown when the silence half cannot be evaluated.
                statusLine(icon: "waveform",
                           text: "Waiting for both feeds to go quiet before Talkie will stop this on its own.",
                           tint: SemanticColor.warning)
            } else if service.latestReport?.autoStop.isSnoozed == true {
                // "Keep recording" was answered: no countdown is running, and
                // saying so is the difference between the promise and the fact.
                statusLine(icon: "pause.circle",
                           text: "You kept this recording going. Talkie will not stop it on its own until this meeting starts and ends again.",
                           tint: Theme.current.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsSectionCard(padding: Spacing.lg)
    }

    // MARK: - Cloud annotation (consent + cost)

    /// TLK-039 review S6. Separating speakers is a cloud step: the meeting's
    /// audio leaves the Mac. That is a consent decision and a billed one, so
    /// both facts live here, next to the switch that turns it off.
    private var cloudAnnotationCard: some View {
        let provider = MeetingAnnotationSettings.providerKind()
        let enabled = !Self.annotationDisabled
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            SettingsSectionHeading(title: "Cloud annotation")
                .settingsSearchAnchor("meetings.cloud")

            Text("Upload meeting audio for speaker labels. When off, recordings stay on this Mac without speaker labels.")
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
                .fixedSize(horizontal: false, vertical: true)

            toggleRow(
                title: "Separate speakers in the cloud",
                detail: "Sends the meeting's mic and system tracks to \(provider.displayName) after recording ends.",
                isOn: enabled
            ) { Self.setAnnotationEnabled($0) }

            statusLine(icon: "dollarsign.circle",
                       text: "About \(Self.costPerMeetingHour(provider)) per meeting-hour with \(provider.displayName). Both tracks are submitted: one meeting-hour is two audio-hours.",
                       tint: Theme.current.foregroundSecondary)

            Divider()

            DisclosureGroup("Cloud annotation options", isExpanded: $showsCloudOptions) {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    HStack(spacing: Spacing.sm) {
                        Text("Provider")
                            .font(Theme.current.typeRowTitle)
                            .foregroundStyle(Theme.current.foreground)
                        Spacer()
                        Picker("Provider", selection: Binding(
                            get: { provider },
                            set: { MeetingAnnotationSettings.setProviderKind($0); revision += 1 }
                        )) {
                            ForEach(AnnotationProviderKind.allCases) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 200)
                        .disabled(!enabled)
                    }
                    .padding(.vertical, Spacing.sm)

                    Divider()

                    toggleRow(
                        title: "Separate speakers on the mic track too",
                        detail: "For people sharing a room microphone. When off, the mic track is treated as one person: you.",
                        isOn: MeetingAnnotationSettings.diarizeMic()
                    ) { MeetingAnnotationSettings.setDiarizeMic($0) }
                }
                .padding(.top, Spacing.sm)
            }
            .font(Theme.current.typeRowTitle)
            .tint(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsSectionCard(padding: Spacing.lg)
    }

    /// The ingest service reads `meeting.ingest.disableAnnotation` from both the
    /// shared suite and the app's own defaults, so the consent toggle writes
    /// both — otherwise a value left in one suite would keep annotation off
    /// while the switch reads "on".
    private static var annotationDisabled: Bool {
        TalkieSharedSettings.bool(forKey: MeetingIngestService.disableAnnotationDefaultsKey)
            || UserDefaults.standard.bool(forKey: MeetingIngestService.disableAnnotationDefaultsKey)
    }

    private static func setAnnotationEnabled(_ enabled: Bool) {
        let key = MeetingIngestService.disableAnnotationDefaultsKey
        TalkieSharedSettings.set(!enabled, forKey: key)
        UserDefaults.standard.set(!enabled, forKey: key)
    }

    /// Both feeds are submitted, so a meeting-hour costs two audio-hours at the
    /// provider's rate. Derived from the provider constants, never a literal.
    private static func costPerMeetingHour(_ provider: AnnotationProviderKind) -> String {
        let perMeetingHour = provider.costPerAudioHourUSD * Double(MeetingFeedRole.allCases.count)
        return String(format: "$%.2f", perMeetingHour)
    }

    // MARK: - Building blocks

    private func toggleRow(title: String, detail: String,
                           isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(title).font(Theme.current.typeRowTitle)
                Text(detail)
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Toggle(title, isOn: Binding(get: { isOn }, set: { set($0); revision += 1 }))
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.vertical, Spacing.sm)
    }

    private func statusLine(icon: String, text: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            Image(systemName: icon)
                .frame(width: 18)
                .foregroundStyle(tint)
            Text(text)
                .font(Theme.current.typeCaption)
                .foregroundStyle(Theme.current.foregroundSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func formatBound(_ seconds: TimeInterval) -> String {
        let minutes = seconds / 60
        return minutes < 1
            ? "\(Int(seconds)) sec"
            : (minutes == minutes.rounded()
                ? "\(Int(minutes)) min"
                : String(format: "%.1f min", minutes))
    }
}
