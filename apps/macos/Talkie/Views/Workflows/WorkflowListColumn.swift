//
//  WorkflowListColumn.swift
//  Talkie macOS
//
//  Secondary navigation for Workflows. Same header, search field and
//  rows as the Settings sidebar; selecting a row opens that workflow's
//  conversation.
//

import SwiftUI
import TalkieKit
import WFKit

struct WorkflowListColumn: View {
    @Binding var selectedWorkflowID: UUID?
    @Binding var editingWorkflow: WorkflowDefinition?
    @Binding var columnVisibility: NavigationSplitViewVisibility

    private let workflowService = WorkflowService.shared
    private let fileRepo = WorkflowFileRepository.shared

    @State private var showingTemplatePicker = false
    @State private var isRefreshing = false

    @State private var searchQuery = ""
    @FocusState private var searchFocused: Bool

    private var filteredWorkflows: [Workflow] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return workflowService.workflows }
        return workflowService.workflows.filter {
            $0.definition.name.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        let workflows = filteredWorkflows
        let own = workflows.filter { !$0.isSystem }
        let builtIn = workflows.filter { $0.isSystem }

        VStack(spacing: 0) {
            searchRow

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: Spacing.lg) {
                    VStack(spacing: 2) {
                        // The landing is where new workflows start, the way
                        // a chat app puts "New chat" above its history.
                        SettingsSidebarItem(
                            icon: "square.and.pencil",
                            title: "New workflow",
                            isSelected: editingWorkflow == nil
                        ) {
                            selectedWorkflowID = nil
                            editingWorkflow = nil
                        }
                        ForEach(own) { row($0) }
                    }

                    if !builtIn.isEmpty {
                        SettingsSidebarSection(
                            title: "Built-in",
                            isActive: builtIn.contains { $0.id == selectedWorkflowID }
                        ) {
                            ForEach(builtIn) { row($0) }
                        }
                    }

                    if workflows.isEmpty {
                        Text(searchQuery.isEmpty ? "No workflows yet" : "No matches")
                            .font(.system(size: 12))
                            .foregroundStyle(Ink.faint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, Gutter.column)
                    }
                }
                .padding(.top, Spacing.xs)
                .padding(.bottom, Spacing.sm)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // A view background, not a ShapeStyle one: the ShapeStyle form
        // bleeds into the titlebar safe area, past the page header.
        .background { Surface.canvasAlt }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Stroke.faint)
                .frame(width: 1)
        }
        .contextMenu {
            Button("New Workflow…") { showingTemplatePicker = true }
            Button("Reload from Disk", action: refreshWorkflows)
                .disabled(isRefreshing)
        }
        .sheet(isPresented: $showingTemplatePicker) {
            WorkflowTemplatePicker(
                templates: fileRepo.loadTemplates(),
                onSelectBlank: {
                    createNewWorkflow(from: nil)
                    showingTemplatePicker = false
                },
                onSelectCode: {
                    createCodeWorkflow()
                    showingTemplatePicker = false
                },
                onSelectTemplate: { template in
                    createNewWorkflow(from: template)
                    showingTemplatePicker = false
                },
                onCancel: {
                    showingTemplatePicker = false
                }
            )
        }
    }

    private func row(_ registered: Workflow) -> some View {
        SettingsSidebarItem(
            icon: registered.definition.icon,
            title: registered.definition.name,
            isSelected: selectedWorkflowID == registered.id
        ) {
            selectWorkflow(registered)
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .help(registered.definition.name)
        .opacity(registered.definition.isEnabled ? 1 : 0.55)
    }

    // MARK: - Header

    /// Search with the column's two actions beside it, so the column
    /// starts on one row under the page header, like Settings.
    private var searchRow: some View {
        ColumnSearchField(
            prompt: "Search workflows",
            query: $searchQuery,
            focus: $searchFocused,
            onSubmit: {
                if let first = filteredWorkflows.first { selectWorkflow(first) }
            }
        ) {
            ColumnSearchAccessory(symbol: "plus", help: "New workflow") {
                showingTemplatePicker = true
            }
            ColumnSearchAccessory(symbol: "sidebar.left", help: "Hide workflows sidebar") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    columnVisibility = .detailOnly
                }
            }
        }
        .padding(.horizontal, Gutter.column)
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.xs)
    }

    // MARK: - Actions

    private func refreshWorkflows() {
        guard !isRefreshing else { return }

        let selectedSlug = selectedWorkflowID.flatMap {
            workflowService.workflow(byID: $0)?.slug
        }
        isRefreshing = true

        Task { @MainActor in
            await workflowService.reloadFromDisk()

            if let selectedSlug,
               let refreshedWorkflow = workflowService.workflow(bySlug: selectedSlug) {
                selectedWorkflowID = refreshedWorkflow.id
                editingWorkflow = refreshedWorkflow.definition
            }

            isRefreshing = false
        }
    }

    private func selectWorkflow(_ registered: Workflow) {
        selectedWorkflowID = registered.id
        editingWorkflow = registered.definition
    }

    private func createNewWorkflow(from template: WorkflowDefinition?) {
        let newWorkflow: WorkflowDefinition
        if let template = template {
            newWorkflow = WorkflowDefinition(
                id: UUID(),
                name: template.name,
                description: template.description,
                icon: template.icon,
                color: template.color,
                maintainer: template.maintainer,
                inputs: template.inputs,
                steps: template.steps.map { step in
                    WorkflowStep(
                        id: UUID(),
                        type: step.type,
                        config: step.config,
                        outputKey: step.outputKey,
                        isEnabled: step.isEnabled,
                        condition: step.condition
                    )
                },
                isEnabled: true,
                isPinned: false,
                autoRun: false,
                autoRunOrder: 0,
                createdAt: Date(),
                modifiedAt: Date()
            )
        } else {
            newWorkflow = WorkflowDefinition(
                name: "Untitled Workflow",
                description: ""
            )
        }
        editingWorkflow = newWorkflow
        selectedWorkflowID = newWorkflow.id
    }

    private func createCodeWorkflow() {
        Task { @MainActor in
            do {
                let workflow = try await workflowService.createCodeWorkflow(name: "Untitled Code Workflow")
                selectedWorkflowID = workflow.id
                editingWorkflow = workflow.definition
            } catch {
                Log(.workflow).error("Failed to create code workflow: \(error.localizedDescription)")
            }
        }
    }
}
