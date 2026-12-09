//
//  ConsoleTabEditor.swift
//  Talkie
//
//  Sheet for creating and editing console tab definitions.
//

import SwiftUI
import AppKit
import TalkieKit

private enum TabEditorType {
    static var eyebrow: Font { TypeScale.mono(size: 10, weight: .regular) }
    static let title = Font.system(size: 18, weight: .light)
    static let label = Font.system(size: 11, weight: .light)
    static let body = Font.system(size: 13, weight: .light)
    static let caption = Font.system(size: 11, weight: .light)
    static var path: Font { TypeScale.mono(size: 11, weight: .regular) }
    static var field: Font { TypeScale.mono(size: 12, weight: .regular) }
}

struct ConsoleTabEditor: View {
    enum Mode {
        case create
        case edit(TabDefinition)
    }

    let mode: Mode
    let onSave: (TabDefinition) -> Void
    let onCancel: () -> Void

    @State private var id: String = ""
    @State private var label: String = ""
    @State private var icon: String = "sparkles"
    @State private var order: Int = 50
    @State private var harness: TabHarness = .claudeCode
    @State private var model: String = ""
    @State private var provider: String = ""
    @State private var systemPrompt: String = ""
    @State private var cwd: String = "~/dev/talkie"
    @State private var launchArgs: String = ""
    @State private var envEntries: [EnvEntry] = []
    @State private var useTmux: Bool = false
    @State private var tmuxSessionName: String = ""
    @State private var shellProgram: String = "/bin/zsh"
    @State private var shellInitScript: String = ""

    struct EnvEntry: Identifiable {
        let id = UUID()
        var key: String
        var value: String
        var type: EnvType

        enum EnvType: String, CaseIterable {
            case literal = "Literal"
            case envRef = "env:"
            case fileRef = "file:"
            case keychainRef = "keychain:"
        }
    }

    init(mode: Mode, onSave: @escaping (TabDefinition) -> Void, onCancel: @escaping () -> Void) {
        self.mode = mode
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            tabEditorRule

            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    identitySection
                    harnessSection
                    promptSection
                    environmentSection
                    if harness == .shell {
                        shellSection
                    }
                }
                .padding(Spacing.xl)
            }

            tabEditorRule

            footer
        }
        .frame(minWidth: 560, minHeight: 600)
        .background(Theme.current.surfaceBase)
        .onAppear { loadFromMode() }
        .onExitCommand(perform: onCancel)
    }

    private var tabEditorRule: some View {
        Rectangle()
            .fill(Theme.current.divider)
            .frame(height: BorderWidth.thin)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(isCreating ? "New tab" : "Edit tab")
                    .font(TabEditorType.eyebrow)
                    .foregroundStyle(Theme.current.foregroundSecondary)

                Text(label.isEmpty ? (isCreating ? "New console tab" : "Untitled") : label)
                    .font(TabEditorType.title)
                    .foregroundStyle(Theme.current.foreground)
                    .lineLimit(1)
            }

            Spacer()

            if case .edit(let tab) = mode, let url = tab.sourceURL {
                quietButton("Reveal in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.lg)
    }

    // MARK: - Identity

    private var identitySection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            sectionEyebrow("Identity")

            if isCreating {
                editorField("ID", text: $id, placeholder: "my-tab")
            }

            editorField("Label", text: $label, placeholder: "My Tab")

            HStack(alignment: .bottom, spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    fieldLabel("Icon")
                    iconChipRow
                }

                Spacer(minLength: 0)

                VStack(alignment: .leading, spacing: Spacing.xs) {
                    fieldLabel("Order")

                    TextField("", value: $order, format: .number)
                        .textFieldStyle(.plain)
                        .font(TabEditorType.field)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 72)
                        .modifier(TabEditorFieldWell())
                        .accessibilityLabel("Order")
                }
            }
        }
    }

    private var iconChipRow: some View {
        HStack(spacing: Spacing.xs) {
            ForEach(Self.iconChoices, id: \.symbol) { choice in
                let selected = icon == choice.symbol
                Button {
                    icon = choice.symbol
                } label: {
                    Image(systemName: choice.symbol)
                        .font(.system(size: 12, weight: .light))
                        .foregroundStyle(selected ? Theme.current.accent : Theme.current.foregroundSecondary)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous)
                                .fill(selected ? Theme.current.accent.opacity(0.12) : Theme.current.surface1)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CornerRadius.xs, style: .continuous)
                                .strokeBorder(
                                    selected ? Theme.current.accent.opacity(0.4) : Theme.current.divider,
                                    lineWidth: BorderWidth.thin
                                )
                        )
                }
                .buttonStyle(.plain)
                .help(choice.name)
                .accessibilityLabel(choice.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: - Harness

    private var harnessSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            sectionEyebrow("Harness")

            labeledControl("Harness") {
                Menu {
                    ForEach(TabHarness.allCases, id: \.self) { h in
                        Button {
                            harness = h
                        } label: {
                            Text(h.comingSoon ? "\(h.displayName) (coming soon)" : h.displayName)
                        }
                    }
                } label: {
                    HStack(spacing: Spacing.xs) {
                        Image(systemName: TabHarnessIcon.symbolName(for: harness))
                            .font(.system(size: 11, weight: .light))
                            .foregroundStyle(Theme.current.foregroundSecondary)
                        Text(harness.displayName)
                            .font(TabEditorType.body)
                            .foregroundStyle(Theme.current.foreground)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .light))
                            .foregroundStyle(Theme.current.foregroundMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(TabEditorFieldWell())
                }
                .menuStyle(.borderlessButton)
                .frame(maxWidth: 240)
                .accessibilityLabel("Harness")
                .accessibilityValue(harness.displayName)
            }

            if harness != .shell {
                modelProviderSection
            }

            if harness == .claudeCode {
                agentHomeSection
            } else {
                editorField("Working Directory", text: $cwd, placeholder: "~/dev/talkie")
            }

            editorField("Launch Args", text: $launchArgs, placeholder: "space-separated args")

            Toggle(isOn: $useTmux) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wrap in tmux")
                        .font(TabEditorType.body)
                    Text("Keeps the session alive when you switch tabs.")
                        .font(TabEditorType.caption)
                        .foregroundStyle(Theme.current.foregroundMuted)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!AgentHarnessProfile.consoleTmuxAvailable)

            if useTmux {
                editorField("Session Name", text: $tmuxSessionName, placeholder: "talkie-\(id)")
            }
        }
    }

    // MARK: - Model & Provider

    private var modelProviderSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            if harness == .pi {
                labeledControl("Provider") {
                    Menu {
                        Button("Default") { provider = "" }
                        ForEach(Self.piProviders, id: \.self) { p in
                            Button(p.capitalized) { provider = p }
                        }
                    } label: {
                        HStack(spacing: Spacing.xs) {
                            Text(provider.isEmpty ? "Default" : provider.capitalized)
                                .font(TabEditorType.body)
                                .foregroundStyle(Theme.current.foreground)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .light))
                                .foregroundStyle(Theme.current.foregroundMuted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(TabEditorFieldWell())
                    }
                    .menuStyle(.borderlessButton)
                    .frame(maxWidth: 240)
                    .accessibilityLabel("Provider")
                    .accessibilityValue(provider.isEmpty ? "Default" : provider)
                }
            }

            labeledControl("Model") {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    HStack(spacing: 0) {
                        TextField(modelPlaceholder, text: $model)
                            .textFieldStyle(.plain)
                            .font(TabEditorType.field)

                        Menu {
                            ForEach(modelPresets, id: \.label) { preset in
                                Button(preset.label) {
                                    model = preset.value
                                    if !preset.provider.isEmpty {
                                        provider = preset.provider
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .light))
                                .foregroundStyle(Theme.current.foregroundSecondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .help("Model presets")
                        .accessibilityLabel("Model presets")
                    }
                    .modifier(TabEditorFieldWell())

                    if !model.isEmpty {
                        Text("Passed as --model \(model)\(harness == .pi && !provider.isEmpty ? " --provider \(provider)" : "")")
                            .font(TabEditorType.path)
                            .foregroundStyle(Theme.current.foregroundMuted)
                    }
                }
            }
        }
    }

    private var modelPlaceholder: String {
        switch harness {
        case .claudeCode: "opus"
        case .pi: "gemini-2.5-pro"
        case .opencode: "claude-opus-4-8"
        case .shell: ""
        }
    }

    private struct ModelPreset {
        let label: String
        let value: String
        let provider: String
    }

    private var modelPresets: [ModelPreset] {
        switch harness {
        case .claudeCode:
            return [
                ModelPreset(label: "Opus (latest)", value: "opus", provider: ""),
                ModelPreset(label: "Opus 4.8", value: "claude-opus-4-8", provider: ""),
                ModelPreset(label: "Sonnet (latest)", value: "sonnet", provider: ""),
                ModelPreset(label: "Sonnet 4.6", value: "claude-sonnet-4-6", provider: ""),
                ModelPreset(label: "Haiku 4.5", value: "claude-haiku-4-5-20251001", provider: ""),
            ]
        case .pi:
            return [
                ModelPreset(label: "Gemini 3.8 Flash", value: "gemini-3.8-flash", provider: "google"),
                ModelPreset(label: "Gemini 3.8 Pro", value: "gemini-3.8-pro", provider: "google"),
                ModelPreset(label: "Gemini 2.5 Pro", value: "gemini-2.5-pro", provider: "google"),
                ModelPreset(label: "Gemini 2.5 Flash", value: "gemini-2.5-flash", provider: "google"),
                ModelPreset(label: "Claude Opus 4.8", value: "claude-opus-4-8", provider: "anthropic"),
                ModelPreset(label: "Claude Sonnet 4.6", value: "claude-sonnet-4-6", provider: "anthropic"),
                ModelPreset(label: "GPT-4.1", value: "gpt-4.1", provider: "openai"),
                ModelPreset(label: "o3", value: "o3", provider: "openai"),
                ModelPreset(label: "Copilot (GPT-4.1)", value: "gpt-4.1", provider: "copilot"),
            ]
        case .opencode:
            return [
                ModelPreset(label: "Claude Opus 4.8", value: "claude-opus-4-8", provider: ""),
                ModelPreset(label: "Claude Sonnet 4.6", value: "claude-sonnet-4-6", provider: ""),
                ModelPreset(label: "GPT-4.1", value: "gpt-4.1", provider: ""),
            ]
        case .shell:
            return []
        }
    }

    private static let piProviders = [
        "google", "anthropic", "openai", "copilot", "groq", "openrouter",
    ]

    // MARK: - Prompt

    private var agentHomeSection: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            fieldLabel("Agent Home")

            Text("The Talkie agent boots in its durable home and instantiates with the CLAUDE.md / SYSTEM_PROMPT.md there. Those files are yours to edit — your changes persist across launches.")
                .font(TabEditorType.caption)
                .foregroundStyle(Theme.current.foregroundMuted)
                .fixedSize(horizontal: false, vertical: true)

            Text(ConsoleSessionPool.shared.agentHomeURL.path(percentEncoded: false))
                .font(TabEditorType.path)
                .foregroundStyle(Theme.current.foreground)
                .textSelection(.enabled)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(TabEditorFieldWell())

            HStack(spacing: Spacing.md) {
                quietButton("Reveal in Finder", systemImage: "folder", action: revealAgentHome)
                quietButton("Reset prompts to defaults", systemImage: "arrow.counterclockwise") {
                    ConsoleSessionPool.shared.resetAgentHomePrompts()
                }
            }
        }
    }

    private func revealAgentHome() {
        let url = ConsoleSessionPool.shared.agentHomeURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
        }
    }

    private var promptSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            sectionEyebrow("System prompt")

            if harness == .claudeCode {
                Text("Seeds the durable agent home's SYSTEM_PROMPT.md on first launch (or after Reset). After that, edit the file directly — your edits win.")
                    .font(TabEditorType.caption)
                    .foregroundStyle(Theme.current.foregroundMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ZStack(alignment: .topLeading) {
                if systemPrompt.isEmpty {
                    Text("Optional seed prompt")
                        .font(TabEditorType.field)
                        .foregroundStyle(Theme.current.foregroundMuted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $systemPrompt)
                    .font(TabEditorType.field)
                    .scrollContentBackground(.hidden)
                    .padding(4)
            }
            .frame(minHeight: 112)
            .modifier(TabEditorFieldWell())
            .accessibilityLabel("System prompt")
        }
    }

    // MARK: - Environment

    private var environmentSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                sectionEyebrow("Environment")

                Spacer()

                quietButton("Add", systemImage: "plus") {
                    envEntries.append(EnvEntry(key: "", value: "", type: .literal))
                }
                .accessibilityLabel("Add environment variable")
            }

            if envEntries.isEmpty {
                Text("No environment variables")
                    .font(TabEditorType.caption)
                    .foregroundStyle(Theme.current.foregroundMuted)
            } else {
                VStack(spacing: Spacing.xs) {
                    ForEach($envEntries) { $entry in
                        HStack(spacing: Spacing.xs) {
                            TextField("KEY", text: $entry.key)
                                .textFieldStyle(.plain)
                                .font(TabEditorType.path)
                                .frame(width: 132)
                                .modifier(TabEditorFieldWell(compact: true))
                                .accessibilityLabel("Environment key")

                            Menu {
                                ForEach(EnvEntry.EnvType.allCases, id: \.self) { t in
                                    Button(t.rawValue) { $entry.wrappedValue.type = t }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(entry.type.rawValue)
                                        .font(TabEditorType.caption)
                                        .foregroundStyle(Theme.current.foreground)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 8, weight: .light))
                                        .foregroundStyle(Theme.current.foregroundMuted)
                                }
                                .frame(width: 88, alignment: .leading)
                                .modifier(TabEditorFieldWell(compact: true))
                            }
                            .menuStyle(.borderlessButton)
                            .accessibilityLabel("Value type")
                            .accessibilityValue(entry.type.rawValue)

                            TextField("value", text: $entry.value)
                                .textFieldStyle(.plain)
                                .font(TabEditorType.path)
                                .modifier(TabEditorFieldWell(compact: true))
                                .accessibilityLabel("Environment value")

                            Button {
                                envEntries.removeAll { $0.id == entry.id }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .light))
                                    .foregroundStyle(Theme.current.foregroundMuted)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Remove")
                            .accessibilityLabel("Remove environment variable")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Shell

    private var shellSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            sectionEyebrow("Shell")

            editorField("Program", text: $shellProgram, placeholder: "/bin/zsh")
            editorField("Init Script", text: $shellInitScript, placeholder: TabPresets.talkieShellInitScriptPath)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button("Cancel", action: onCancel)
                .buttonStyle(.plain)
                .font(TabEditorType.body)
                .foregroundStyle(Theme.current.foregroundSecondary)
                .keyboardShortcut(.cancelAction)

            Spacer()

            Button(isCreating ? "Create" : "Save") {
                let tab = buildDefinition()
                onSave(tab)
            }
            .buttonStyle(.borderedProminent)
            .font(TabEditorType.body)
            .tint(Theme.current.accent)
            .disabled(id.isEmpty || label.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.lg)
    }

    // MARK: - Helpers

    private var isCreating: Bool {
        if case .create = mode { return true }
        return false
    }

    private func loadFromMode() {
        switch mode {
        case .create:
            id = "new-\(Int(Date().timeIntervalSince1970))"
        case .edit(let tab):
            id = tab.id
            label = tab.label
            icon = tab.icon
            order = tab.order
            harness = tab.harness
            model = tab.model ?? ""
            provider = tab.provider ?? ""
            systemPrompt = tab.systemPrompt
            cwd = tab.cwd
            launchArgs = tab.launchArgs.joined(separator: " ")
            useTmux = tab.useTmux
            tmuxSessionName = tab.tmuxSessionName ?? ""
            envEntries = tab.env.map { key, value in
                let (type, cleanValue) = parseEnvValue(value)
                return EnvEntry(key: key, value: cleanValue, type: type)
            }.sorted { $0.key < $1.key }
            shellProgram = tab.shell?.program ?? "/bin/zsh"
            shellInitScript = tab.shell?.initScript ?? ""
        }
    }

    private func buildDefinition() -> TabDefinition {
        var env: [String: String] = [:]
        for entry in envEntries where !entry.key.isEmpty {
            let value: String
            switch entry.type {
            case .literal: value = entry.value
            case .envRef: value = "${env:\(entry.value)}"
            case .fileRef: value = "${file:\(entry.value)}"
            case .keychainRef: value = "${keychain:\(entry.value)}"
            }
            env[entry.key] = value
        }

        var shell: TabDefinition.ShellConfig?
        if harness == .shell {
            shell = TabDefinition.ShellConfig(
                program: shellProgram.isEmpty ? "/bin/zsh" : shellProgram,
                initScript: shellInitScript.isEmpty ? nil : shellInitScript
            )
        }

        let args = launchArgs
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }

        return TabDefinition(
            id: id,
            label: label,
            icon: icon,
            order: order,
            harness: harness,
            model: model.isEmpty ? nil : model,
            provider: provider.isEmpty ? nil : provider,
            systemPrompt: systemPrompt,
            cwd: cwd,
            launchArgs: args,
            readOnly: false,
            useTmux: useTmux,
            tmuxSessionName: tmuxSessionName.isEmpty ? nil : tmuxSessionName,
            env: env,
            shell: shell,
            sourceURL: nil
        )
    }

    private func parseEnvValue(_ value: String) -> (EnvEntry.EnvType, String) {
        if value.hasPrefix("${env:") && value.hasSuffix("}") {
            return (.envRef, String(value.dropFirst(6).dropLast(1)))
        }
        if value.hasPrefix("${file:") && value.hasSuffix("}") {
            return (.fileRef, String(value.dropFirst(7).dropLast(1)))
        }
        if value.hasPrefix("${keychain:") && value.hasSuffix("}") {
            return (.keychainRef, String(value.dropFirst(11).dropLast(1)))
        }
        return (.literal, value)
    }

    private func editorField(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        labeledControl(title) {
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(TabEditorType.field)
                .modifier(TabEditorFieldWell())
                .accessibilityLabel(title)
        }
    }

    private func labeledControl<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            fieldLabel(title)
            content()
        }
    }

    private func sectionEyebrow(_ title: String) -> some View {
        Text(title)
            .font(TabEditorType.eyebrow)
            .foregroundStyle(Theme.current.foregroundSecondary)
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(TabEditorType.label)
            .foregroundStyle(Theme.current.foregroundSecondary)
    }

    private func quietButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(TabEditorType.caption)
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.current.foregroundSecondary)
    }

    private static let iconChoices: [(name: String, symbol: String)] = [
        ("Sparkles", "sparkles"),
        ("Terminal", "apple.terminal"),
        ("Circle Grid", "circle.grid.cross"),
        ("Bolt", "bolt"),
        ("Gear", "gear"),
        ("Wand", "wand.and.stars"),
        ("Code", "chevron.left.forwardslash.chevron.right"),
    ]
}

private struct TabEditorFieldWell: ViewModifier {
    var compact: Bool = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 5 : 7)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                    .fill(Theme.current.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.sm, style: .continuous)
                    .strokeBorder(Theme.current.divider, lineWidth: BorderWidth.thin)
            )
    }
}
