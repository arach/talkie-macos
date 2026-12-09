//
//  QuickActionsSettings.swift
//  Talkie macOS
//
//  Extracted from SettingsView.swift
//

import SwiftUI

// MARK: - Quick Actions Settings View

struct QuickActionsSettingsView: View {
    private let workflowService = WorkflowService.shared
    @State private var selectedWorkflow: Workflow?
    @State private var showingWorkflowEditor = false

    var body: some View {
        SettingsPageContainer {
                SettingsPageHeader(
                    icon: "bolt",
                    title: "Quick actions",
                    subtitle: "Pin workflows to show them as quick actions when viewing a memo. Pinned workflows are saved in workflows/config.json on this Mac."
                )
        } content: {
            // MARK: - Pinned Workflows
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    Text("Pinned workflows")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()

                    if !pinnedWorkflows.isEmpty {
                        Text("\(pinnedWorkflows.count) pinned")
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundStyle(SemanticColor.warning.opacity(Opacity.prominent))
                    }
                }

                if pinnedWorkflows.isEmpty {
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "pin.slash")
                            .font(Theme.current.typeSectionTitle)
                            .foregroundColor(Theme.current.foregroundSecondary.opacity(Opacity.half))

                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            Text("No workflows pinned")
                                .font(Theme.current.typeRowTitle)
                                .foregroundColor(Theme.current.foreground)
                            Text("Pin workflows from the list below to show them as quick actions.")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                        }
                    }
                    .padding(Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)
                } else {
                    VStack(spacing: Spacing.xs) {
                        ForEach(pinnedWorkflows) { workflow in
                            workflowRow(workflow, isPinned: true)
                        }
                    }
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Available Workflows
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    Text("Available workflows")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()

                    if !unpinnedWorkflows.isEmpty {
                        Text("\(unpinnedWorkflows.count) available")
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundColor(Theme.current.foregroundSecondary.opacity(Opacity.prominent))
                    }
                }

                if unpinnedWorkflows.isEmpty {
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(Theme.current.typeSectionTitle)
                            .foregroundColor(SemanticColor.positive)

                        VStack(alignment: .leading, spacing: Spacing.xxs) {
                            Text("All workflows are pinned")
                                .font(Theme.current.typeRowTitle)
                                .foregroundColor(Theme.current.foreground)
                            Text("All your workflows are showing as quick actions.")
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundSecondary)
                        }
                    }
                    .padding(Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.sm)
                } else {
                    VStack(spacing: Spacing.xs) {
                        ForEach(unpinnedWorkflows) { workflow in
                            workflowRow(workflow, isPinned: false)
                        }
                    }
                }
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Info
            HStack(spacing: Spacing.sm) {
                Image(systemName: "pin")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(SemanticColor.pin)

                Text("Pinned workflows appear as quick actions when you view a memo.")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundSecondary)
            }
            .padding(Spacing.sm)
            .background(SemanticColor.pin.opacity(Opacity.light))
            .cornerRadius(CornerRadius.sm)
        }
        .sheet(isPresented: $showingWorkflowEditor) {
            if let workflow = selectedWorkflow {
                WorkflowEditorSheet(
                    workflow: workflow.definition,
                    isNew: false,
                    onSave: { updatedWorkflow in
                        Task {
                            try? await workflowService.save(updatedWorkflow)
                        }
                        showingWorkflowEditor = false
                    },
                    onCancel: {
                        showingWorkflowEditor = false
                    }
                )
                .frame(minWidth: 600, minHeight: 500)
            }
        }
    }

    private var pinnedWorkflows: [Workflow] {
        workflowService.pinnedWorkflows
    }

    private var unpinnedWorkflows: [Workflow] {
        workflowService.workflows.filter { !$0.isPinned }
    }

    @ViewBuilder
    private func workflowRow(_ workflow: Workflow, isPinned: Bool) -> some View {
        HStack(spacing: Spacing.sm) {
            // Icon
            Image(systemName: workflow.icon)
                .font(Theme.current.typeSectionTitle)
                .foregroundColor(workflow.color.color)
                .frame(width: 28, height: 28)
                .background(workflow.color.color.opacity(Opacity.medium))
                .cornerRadius(CornerRadius.xs)

            // Name and description
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(workflow.name)
                    .font(Theme.current.typeRowTitle)
                    .foregroundColor(Theme.current.foreground)
                Text(workflow.description.isEmpty ? "\(workflow.steps.count) step(s)" : workflow.description)
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundSecondary)
                    .lineLimit(1)
            }

            Spacer()

            // Status badge
            if !workflow.isEnabled {
                Text("Disabled")
                    .font(Theme.current.typeTechnicalLabel)
                    .foregroundColor(Theme.current.foregroundSecondary)
                    .padding(.horizontal, Spacing.xs)
                    .padding(.vertical, Spacing.xxs)
                    .background(Theme.current.foregroundSecondary.opacity(Opacity.medium))
                    .cornerRadius(CornerRadius.xs)
            }

            // Edit button
            Button(action: { editWorkflow(workflow) }) {
                Image(systemName: "pencil")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundSecondary)
                    .frame(width: 24, height: 24)
                    .background(Theme.current.surface2)
                    .cornerRadius(CornerRadius.xs)
            }
            .buttonStyle(.plain)
            .help("Edit workflow")

            // Pin/unpin button
            TalkieButtonSync("TogglePin", section: "Settings") {
                togglePin(workflow)
            } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(isPinned ? SemanticColor.warning : Theme.current.foregroundSecondary)
                    .frame(width: 28, height: 28)
                    .background(isPinned ? SemanticColor.warning.opacity(Opacity.medium) : Theme.current.surface2)
                    .cornerRadius(CornerRadius.xs)
            }
            .buttonStyle(.plain)
            .help(isPinned ? "Unpin from quick actions" : "Pin to quick actions")
        }
        .padding(Spacing.sm)
        .background(Theme.current.surface1)
        .cornerRadius(CornerRadius.sm)
    }

    private func editWorkflow(_ workflow: Workflow) {
        selectedWorkflow = workflow
        showingWorkflowEditor = true
    }

    private func togglePin(_ workflow: Workflow) {
        Task {
            try? await workflowService.setPinned(!workflow.isPinned, for: workflow.id)
        }
    }
}
