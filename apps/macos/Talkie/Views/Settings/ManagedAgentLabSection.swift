//
//  ManagedAgentLabSection.swift
//  Talkie
//
//  Starter agent harness runner for Talkie's processing settings.
//

import SwiftUI
import TalkieKit

struct ManagedAgentLabSection: View {
    @Environment(SettingsManager.self) private var settings
    @State private var model = ManagedAgentConsoleModel()
    @State private var isExpanded = false

    var body: some View {
        @Bindable var model = model

        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {
                SettingsSectionHeading(title: "Agent lab")

                Spacer()

                Text(model.statusLabel)
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(statusColor)
            }

            HStack(alignment: .center, spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text("Run a managed harness when a cleanup change needs end-to-end testing.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foreground)

                    Text("The prepared workspace keeps prompts, context, config, and copied rule packs together.")
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(Theme.current.foregroundSecondary)
                }

                Spacer()

                Button(isExpanded ? "Close Lab" : "Open Lab", systemImage: isExpanded ? "chevron.up" : "chevron.down") {
                    isExpanded.toggle()
                }
                .settingsRoutineAction()
            }

            if isExpanded {
                Divider()

                HStack(alignment: .top, spacing: Spacing.md) {
                    VStack(alignment: .leading, spacing: Spacing.md) {
                        controls(model)
                        editors(model)
                    }
                    .frame(maxWidth: 420, alignment: .topLeading)

                    outputPanel(model)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .tint(Theme.current.foregroundSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusColor: Color {
        switch model.status {
        case .idle:
            Theme.current.foregroundSecondary
        case .preparing, .running:
            Theme.current.accent
        case .finished(let code):
            code == 0 ? Theme.current.foregroundSecondary : SemanticColor.error
        case .failed:
            SemanticColor.error
        }
    }

    private func controls(_ model: ManagedAgentConsoleModel) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(alignment: .center, spacing: Spacing.sm) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Harness")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Picker("", selection: Binding(
                        get: { model.selectedProfile },
                        set: { model.selectedProfile = $0 }
                    )) {
                        ForEach(AgentHarnessProfile.allCases) { profile in
                            Text(profile.displayName).tag(profile)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Spacer()

                Button("Reveal", systemImage: "folder") {
                    model.revealWorkspace()
                }
                .settingsRoutineAction()
                .disabled(model.workspace == nil)

                if model.isRunning {
                    Button("Stop", systemImage: "stop.fill") {
                        model.stop()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("Run", systemImage: "play.fill") {
                    model.run()
                }
                .buttonStyle(.borderedProminent)
                .tint(settings.resolvedAccentColor)
                .controlSize(.small)
                .disabled(!model.canRun)
            }

            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(model.selectedProfile.summary)
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foreground)

                if let availabilityNote = model.selectedProfile.availabilityNote {
                    Text(availabilityNote)
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(SemanticColor.warning)
                }

                Text(model.statusDetail)
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundSecondary)
            }
            .padding(Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.current.surface1)
            .cornerRadius(CornerRadius.sm)

            if let workspace = model.workspace {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text("Workspace")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Text(workspace.rootURL.path())
                        .font(Theme.current.typeTechnicalValue)
                        .foregroundColor(Theme.current.foreground)
                        .textSelection(.enabled)

                    if let startedAt = model.lastStartedAt {
                        Text("Last run: \(startedAt.formatted(date: .omitted, time: .standard))")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(Theme.current.foregroundSecondary)
                    }
                }
                .padding(Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.current.backgroundSecondary)
                .cornerRadius(CornerRadius.sm)
            }
        }
    }

    private func editors(_ model: ManagedAgentConsoleModel) -> some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            editorCard(
                title: "Prompt",
                caption: "This is sent to the selected harness.",
                text: Binding(
                    get: { model.prompt },
                    set: { model.prompt = $0 }
                ),
                minHeight: 110
            )

            editorCard(
                title: "Context notes",
                caption: "Written to `CONTEXT.md` in the generated workspace before each run.",
                text: Binding(
                    get: { model.notes },
                    set: { model.notes = $0 }
                ),
                minHeight: 140
            )
        }
    }

    private func outputPanel(_ model: ManagedAgentConsoleModel) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.sm) {
                Text("Output")
                    .font(Theme.current.typeTechnicalLabel)
                    .foregroundColor(Theme.current.foregroundSecondary)

                Spacer()

                if let finishedAt = model.lastFinishedAt {
                    Text(finishedAt, format: .dateTime.hour().minute().second())
                        .font(Theme.current.typeTechnicalValue)
                        .foregroundColor(Theme.current.foregroundMuted)
                }
            }

            ScrollView {
                Text(model.output.isEmpty ? "Run the harness to generate a Talkie agent workspace and stream its output here." : model.output)
                    .font(Theme.current.typeCode)
                    .foregroundColor(model.output.isEmpty ? Theme.current.foregroundSecondary : Theme.current.foreground)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.sm)
            }
            .frame(minHeight: 360)
            .background(Theme.current.surface1)
            .cornerRadius(CornerRadius.sm)
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.sm)
                    .stroke(Theme.current.divider, lineWidth: 1)
            )
        }
    }

    private func editorCard(
        title: String,
        caption: String,
        text: Binding<String>,
        minHeight: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(title)
                .font(Theme.current.typeTechnicalLabel)
                .foregroundColor(Theme.current.foregroundSecondary)

            Text(caption)
                .font(Theme.current.typeCaption)
                .foregroundColor(Theme.current.foregroundSecondary)

            TextEditor(text: text)
                .font(Theme.current.typeCode)
                .frame(minHeight: minHeight)
                .padding(Spacing.xs)
                .background(Theme.current.backgroundSecondary)
                .cornerRadius(CornerRadius.sm)
        }
    }
}
