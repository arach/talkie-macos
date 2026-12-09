//
//  APISettings.swift
//  Talkie macOS
//
//  Extracted from SettingsView.swift
//

import SwiftUI
import TalkieKit

private let logger = Log(.ui)

// MARK: - API Settings View
struct APISettingsView: View {
    @Environment(SettingsManager.self) private var settingsManager: SettingsManager
    @State private var editingProvider: String?
    @State private var editingProviderIdInput = ""
    @State private var editingKeyInput = ""
    @State private var isKeyRevealed = false
    @State private var additionalProviderIDs: [String] = []
    @State private var isRefreshingModels = false

    private var slots: [APIKeyStore.ProviderSlot] {
        settingsManager.apiKeySlots(additionalProviderIDs: additionalProviderIDs)
    }

    // Provider directory: readable names and configuration state, with keys only in the editor.
    // Uses the existing theme; configuration state never implies key validation.
    var body: some View {
        SettingsPageContainer(contentMaxWidth: 860) {
            SettingsPageHeader(
                icon: "key",
                title: "Providers",
                subtitle: "API keys for models and workflows."
            )
        } content: {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                // Apple Intelligence needs setup, not a key — same row anatomy,
                // its own section so the key directory stays about keys.
                ProviderDirectorySection(title: "On this Mac") {
                    AppleIntelligenceStatusRow()
                }

                ProviderDirectorySection(title: "Connected", count: connectedSlots.count) {
                    if connectedSlots.isEmpty {
                        Text("No keys yet. Add one below to use cloud models.")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                            .padding(.horizontal, Spacing.md)
                            .padding(.vertical, Spacing.md)
                    } else {
                        rows(connectedSlots)
                    }
                } trailing: {
                    APIKeyDirectoryActions(
                        isRefreshing: isRefreshingModels,
                        onRefresh: { Task { await refreshAllModels() } },
                        onAddCustom: { addCustomSlot() }
                    )
                }

                if !availableSlots.isEmpty {
                    ProviderDirectorySection(title: "Available", count: availableSlots.count) {
                        rows(availableSlots)
                    }
                }

                Label("Keys are encrypted on this Mac",
                      systemImage: "lock.shield")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Spacing.xs)
                    .help("Keys are encrypted with AES-GCM and shared locally with Talkie workflows.")
            }
        }
        .onDisappear(perform: stopEditing)
    }

    /// A slot being edited stays in its current section until saved, so the
    /// row doesn't jump while you type.
    private var connectedSlots: [APIKeyStore.ProviderSlot] {
        slots.filter { settingsManager.hasAPIKey(forProviderId: $0.id) }
    }

    private var availableSlots: [APIKeyStore.ProviderSlot] {
        slots.filter { !settingsManager.hasAPIKey(forProviderId: $0.id) }
    }

    @ViewBuilder
    private func rows(_ list: [APIKeyStore.ProviderSlot]) -> some View {
        ForEach(list) { slot in
            APIKeyRow(
                slot: slot,
                isConfigured: settingsManager.hasAPIKey(forProviderId: slot.id),
                isEditing: editingProvider == slot.id,
                isRevealed: isKeyRevealed,
                showsSeparator: slot.id != list.last?.id,
                editingProviderId: $editingProviderIdInput,
                editingKey: $editingKeyInput,
                onEdit: { startEditing(slot) },
                onSave: { saveSlot(previousProviderId: slot.id) },
                onCancel: { stopEditing() },
                onReveal: { isKeyRevealed.toggle() },
                onDelete: { deleteSlot(slot.id) }
            )
        }
    }

    private func startEditing(_ slot: APIKeyStore.ProviderSlot) {
        let providerId = APIKeyStore.normalizeProviderId(slot.id)
        editingProvider = providerId
        editingProviderIdInput = providerId
        editingKeyInput = settingsManager.fetchAPIKey(forProviderId: providerId) ?? ""
        isKeyRevealed = false

        if !additionalProviderIDs.contains(providerId), !slots.contains(where: { $0.id == providerId }) {
            additionalProviderIDs.append(providerId)
        }
    }

    private func addCustomSlot() {
        let base = "custom_provider"
        var candidate = base
        var index = 2
        let existingIDs = Set(slots.map(\.id) + additionalProviderIDs)

        while existingIDs.contains(candidate) {
            candidate = "\(base)_\(index)"
            index += 1
        }

        additionalProviderIDs.append(candidate)
        startEditing(APIKeyStore.providerSlot(forProviderId: candidate))
    }

    private func saveSlot(previousProviderId: String) {
        let providerId = APIKeyStore.normalizeProviderId(editingProviderIdInput)
        guard !providerId.isEmpty else { return }

        settingsManager.setAPIKey(editingKeyInput, forProviderId: providerId)

        if previousProviderId != providerId {
            settingsManager.setAPIKey(nil, forProviderId: previousProviderId)
        }

        if !additionalProviderIDs.contains(providerId), !slots.contains(where: { $0.id == providerId }) {
            additionalProviderIDs.append(providerId)
        }

        stopEditing()
        Task { await refreshAllModels() }
    }

    private func stopEditing() {
        editingProvider = nil
        editingProviderIdInput = ""
        editingKeyInput = ""
        isKeyRevealed = false
    }

    private func deleteSlot(_ providerId: String) {
        settingsManager.setAPIKey(nil, forProviderId: providerId)
        additionalProviderIDs.removeAll { $0 == providerId }
    }

    // MARK: - Model Refresh

    private func refreshAllModels() async {
        isRefreshingModels = true
        defer { isRefreshingModels = false }

        await LLMProviderRegistry.shared.refreshModels(force: true)

        let models = LLMProviderRegistry.shared.allModels
        logger.info("Refreshed models: \(models.count) total")
    }
}

/// Heading, count, and optional actions over one rounded list card. Every
/// section on the page uses it, so rows line up across sections.
struct ProviderDirectorySection<Content: View, Trailing: View>: View {
    let title: String
    var count: Int? = nil
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing

    init(title: String, count: Int? = nil,
         @ViewBuilder content: () -> Content,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.count = count
        self.content = content()
        self.trailing = trailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(alignment: .center, spacing: Spacing.sm) {
                Text(title)
                    .font(Theme.current.typeSectionTitle)
                    .foregroundStyle(Theme.current.foreground)
                if let count {
                    Text("\(count)")
                        .font(Theme.current.typeCaption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.current.foregroundMuted)
                }
                Spacer(minLength: Spacing.sm)
                trailing
            }
            .padding(.horizontal, Spacing.xs)
            .frame(minHeight: 24)

            VStack(spacing: 0) { content }
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Theme.current.borderSubtle)
                        .frame(height: BorderWidth.thin)
                }
        }
    }
}

private struct APIKeyDirectoryActions: View {
    let isRefreshing: Bool
    let onRefresh: () -> Void
    let onAddCustom: () -> Void

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Button(action: onRefresh) {
                Label(isRefreshing ? "Refreshing…" : "Refresh models", systemImage: "arrow.clockwise")
            }
            .settingsRoutineAction()
            .disabled(isRefreshing)
            .help("Fetch latest models from all configured providers")
            Button("Add custom provider", systemImage: "plus", action: onAddCustom)
                .settingsRoutineAction()
        }
        .controlSize(.small)
    }
}

// MARK: - Row metrics

/// Shared columns for every row on the Providers page (keys and Apple
/// Intelligence): values start on one line, actions end on another.
enum ProviderRowMetrics {
    static let iconColumn: CGFloat = 22
    static let nameColumn: CGFloat = 220
    static let actionsColumn: CGFloat = 150
    static let rowHeight: CGFloat = 50
}

// MARK: - API Key Row Component

/// Identity, configuration state, and one management control per provider.
/// Key material is loaded only when editing and cleared when the editor closes.
private struct APIKeyRow: View {
    let slot: APIKeyStore.ProviderSlot
    let isConfigured: Bool
    let isEditing: Bool
    let isRevealed: Bool
    let showsSeparator: Bool
    @Binding var editingProviderId: String
    @Binding var editingKey: String
    let onEdit: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void
    let onReveal: () -> Void
    let onDelete: () -> Void

    /// Icon column plus its gap — dividers and inline editors align to this.
    static let textColumnInset: CGFloat = Spacing.md + 22 + Spacing.sm
    /// Provider names share a column so configuration states align down the list.
    private static let nameColumn: CGFloat = ProviderRowMetrics.nameColumn
    static let rowHeight: CGFloat = ProviderRowMetrics.rowHeight

    @FocusState private var keyIsFocused: Bool
    @State private var confirmingRemoval = false

    private var isCustom: Bool {
        !APIKeyStore.Provider.allCases.contains { $0.rawValue == slot.id }
    }

    private var canSave: Bool {
        !APIKeyStore.normalizeProviderId(editingProviderId).isEmpty
    }

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Group {
                if let logo = slot.logo {
                    Image(logo)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .opacity(isConfigured ? 1 : 0.55)
                } else {
                    Image(systemName: slot.icon)
                        .font(.system(size: 14, weight: .light))
                }
            }
            .foregroundStyle(isConfigured ? Theme.current.foreground : Theme.current.foregroundSecondary)
            .frame(width: 22, height: 20)
            .accessibilityHidden(true)

            if isEditing { editor } else { directoryEntry }
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        .frame(minHeight: Self.rowHeight)
        .background(isEditing ? Theme.current.surface1 : Color.clear)
        // Drawn over the row rather than stacked between rows: a 0.5pt rule in
        // the layout gives every row a fractional pitch and half the hairlines
        // fall off the pixel grid.
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle()
                    .fill(Theme.current.borderSubtle)
                    .frame(height: BorderWidth.thin)
                    .padding(.leading, Self.textColumnInset)
            }
        }
    }

    // MARK: Resting state

    private var directoryEntry: some View {
        HStack(spacing: Spacing.sm) {
            providerName

            if isConfigured {
                Label("Configured", systemImage: "checkmark")
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
            } else if isCustom {
                Text(slot.id)
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: Spacing.sm)

            // One fixed trailing column, shared with every row on the page.
            Group {
                if isConfigured {
                    manageMenu
                } else {
                    Button("Add key", action: onEdit)
                        .settingsRoutineAction()
                        .accessibilityLabel("Add \(slot.displayName) API key")
                }
            }
            .frame(width: ProviderRowMetrics.actionsColumn, alignment: .trailing)
        }
        .controlSize(.regular)
    }

    private var providerName: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(slot.displayName)
                .font(Theme.current.typeRowTitle)
                .foregroundStyle(Theme.current.foreground)
                .lineLimit(1)
            if let purpose = slot.purpose {
                Text(purpose)
                    .font(Theme.current.typeCaption)
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .lineLimit(1)
            }
        }
        .frame(width: Self.nameColumn, alignment: .leading)
    }

    private var manageMenu: some View {
        Menu("Manage…") {
            Button("Edit key…", systemImage: "pencil", action: onEdit)
            Divider()
            Button("Remove key…", systemImage: "trash", role: .destructive) {
                confirmingRemoval = true
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .tint(.primary)
        .font(Theme.current.typeBody)
        .accessibilityLabel("Manage \(slot.displayName) API key")
        .confirmationDialog(
            "Remove the \(slot.displayName) API key?",
            isPresented: $confirmingRemoval,
            titleVisibility: .visible
        ) {
            Button("Remove key", role: .destructive, action: onDelete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Talkie features that use \(slot.displayName) stop working until you add a key again.")
        }
    }

    private var revealButton: some View {
        Button(action: onReveal) {
            Image(systemName: isRevealed ? "eye.slash" : "eye")
                .font(.system(size: 11))
                .frame(width: 20, height: 18)
        }
        .buttonStyle(.borderless)
        .tint(.primary)
        .accessibilityLabel("\(isRevealed ? "Hide" : "Reveal") \(slot.displayName) API key")
        .help(isRevealed ? "Hide API key" : "Reveal API key")
    }

    // MARK: Editing state

    private var editor: some View {
        HStack(spacing: Spacing.sm) {
            // Built-in providers own their id; only a custom slot names itself.
            if isCustom {
                TextField("provider_id", text: $editingProviderId)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: Self.nameColumn)
                    .accessibilityLabel("Provider ID")
            } else {
                providerName
            }

            Group {
                if isRevealed {
                    TextField(slot.placeholder, text: $editingKey)
                } else {
                    SecureField(slot.placeholder, text: $editingKey)
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(Theme.current.typeTechnicalValue)
            .focused($keyIsFocused)
            .accessibilityLabel("API key")
            .onSubmit { if canSave { onSave() } }

            revealButton

            if let helpURL = slot.helpURL {
                Link("Get key", destination: helpURL)
                    .font(Theme.current.typeCaption)
                    .help("Open this provider's API key page")
            }

            Button("Cancel", action: onCancel)
                .settingsRoutineAction()
                .keyboardShortcut(.cancelAction)
            Button("Save", action: onSave)
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .accessibilityLabel("Save \(slot.displayName) API key")
        }
        .controlSize(.small)
        .task {
            await Task.yield()
            keyIsFocused = true
        }
    }
}
