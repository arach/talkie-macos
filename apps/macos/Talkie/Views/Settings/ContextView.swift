// Consumer Dictionary page: replacements, cleanup, per-app behavior and a try-it field on
// one page. The heavier editors (match types, rule packs, engines) stay in Settings › Context.

import AppKit
import SwiftUI
import TalkieKit

struct ContextView: View {
    // Older call sites still pass a tab; the page shows everything at once.
    init(initialTab: ContextTab = .overview) {}

    var body: some View {
        VStack(spacing: 0) {
            TopBand(title: "Dictionary", titleWeight: .light)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsPageHeader(
                        icon: "character.book.closed",
                        title: "Dictionary",
                        subtitle: "Words Talkie should change, and how it tidies what you say."
                    )
                    .padding(.bottom, Spacing.lg)

                    DictionaryReplacementsSection()
                    DictionaryCleanupSection()
                    DictionaryAppsSection()
                    DictionaryTrySection()

                    Button("Advanced controls…") {
                        NavigationState.shared.navigateToSettings(.context)
                    }
                    .buttonStyle(.link)
                    .font(TextRole.caption.font())
                    .padding(.top, Spacing.lg)
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, TopBandLayout.horizontalPadding)
                .padding(.top, Spacing.lg)
                .padding(.bottom, Spacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.current.background)
    }
}

// MARK: - Section chrome

/// Hairline section with a label column on the left, as in the dictation inspector.
private struct DictionarySection<Content: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Theme.current.borderSubtle)
                .frame(height: BorderWidth.thin)
            HStack(alignment: .top, spacing: Spacing.lg) {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(title)
                        .font(TextRole.section.font())
                        .foregroundStyle(Theme.current.foreground)
                    Text(detail)
                        .font(TextRole.caption.font())
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 150, alignment: .leading)

                VStack(alignment: .leading, spacing: 0) {
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, Spacing.md)
        }
    }
}

private struct DictionaryToggleRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(title)
                    .font(TextRole.rowTitle.font())
                    .foregroundStyle(Theme.current.foreground)
                Text(detail)
                    .font(TextRole.caption.font())
                    .foregroundStyle(Theme.current.foregroundSecondary)
            }
            Spacer(minLength: Spacing.md)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(.vertical, Spacing.xs)
    }
}

// MARK: - Replacements

private struct DictionaryReplacementsSection: View {
    @ObservedObject private var dictionary = DictionaryManager.shared
    @State private var newTrigger = ""
    @State private var newReplacement = ""
    @FocusState private var triggerFocused: Bool

    private var entries: [DictionaryEntry] {
        (dictionary.defaultDictionary?.entries ?? [])
            .sorted { $0.trigger.localizedCaseInsensitiveCompare($1.trigger) == .orderedAscending }
    }

    var body: some View {
        DictionarySection(
            title: "Replacements",
            detail: "When Talkie hears the word on the left, it writes the one on the right."
        ) {
            VStack(alignment: .leading, spacing: 0) {
                addRow
                ForEach(entries) { entry in
                    DictionaryReplacementRow(entry: entry) { updated in
                        guard let id = dictionary.defaultDictionary?.id else { return }
                        Task { await dictionary.updateEntry(in: id, entry: updated) }
                    } onDelete: {
                        guard let id = dictionary.defaultDictionary?.id else { return }
                        Task { await dictionary.deleteEntry(from: id, entry: entry) }
                    }
                }
                if entries.isEmpty {
                    Text("No replacements yet. Try “talky” → “Talkie”.")
                        .font(TextRole.caption.font())
                        .foregroundStyle(Theme.current.foregroundSecondary)
                        .padding(.vertical, Spacing.sm)
                }
            }
        }
        .task {
            if !dictionary.isLoaded { await dictionary.load() }
            await dictionary.ensureDefaultDictionary()
        }
    }

    private var addRow: some View {
        HStack(spacing: Spacing.sm) {
            TextField("Heard as", text: $newTrigger)
                .focused($triggerFocused)
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .light))
                .foregroundStyle(Theme.current.foregroundSecondary)
            TextField("Write as", text: $newReplacement)
                .onSubmit(add)
            Button("Add", action: add)
                .controlSize(.small)
                .disabled(trimmedTrigger.isEmpty || trimmedReplacement.isEmpty)
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.small)
        .font(TextRole.rowTitle.font())
        .padding(.bottom, Spacing.sm)
    }

    private var trimmedTrigger: String { newTrigger.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedReplacement: String { newReplacement.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func add() {
        guard !trimmedTrigger.isEmpty, !trimmedReplacement.isEmpty else { return }
        let entry = DictionaryEntry(trigger: trimmedTrigger, replacement: trimmedReplacement)
        Task {
            await dictionary.ensureDefaultDictionary()
            guard let id = dictionary.defaultDictionary?.id else { return }
            await dictionary.addEntry(to: id, entry: entry)
        }
        newTrigger = ""
        newReplacement = ""
        triggerFocused = true
    }
}

private struct DictionaryReplacementRow: View {
    let entry: DictionaryEntry
    let onUpdate: (DictionaryEntry) -> Void
    let onDelete: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Text(entry.trigger)
                .font(TextRole.rowTitle.font())
                .foregroundStyle(entry.isEnabled ? Theme.current.foregroundSecondary : Theme.current.foregroundMuted)
                .lineLimit(1)
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .light))
                .foregroundStyle(Theme.current.foregroundMuted)
            Text(entry.replacement)
                .font(TextRole.rowTitle.font())
                .foregroundStyle(entry.isEnabled ? Theme.current.foreground : Theme.current.foregroundMuted)
                .lineLimit(1)
            Spacer(minLength: Spacing.md)
            if isHovered {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .light))
                }
                .buttonStyle(.borderless)
                .help("Delete replacement")
            }
            Text(entry.usageCount == 1 ? "1 use" : "\(entry.usageCount) uses")
                .font(TextRole.caption.font().monospacedDigit())
                .foregroundStyle(Theme.current.foregroundMuted)
            Toggle("Enabled", isOn: Binding(
                get: { entry.isEnabled },
                set: { newValue in
                    var updated = entry
                    updated.isEnabled = newValue
                    onUpdate(updated)
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
        .padding(.vertical, Spacing.xs)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.trigger) becomes \(entry.replacement)")
    }
}

// MARK: - Cleanup

private struct DictionaryCleanupSection: View {
    @ObservedObject private var dictionary = DictionaryManager.shared

    var body: some View {
        DictionarySection(
            title: "Cleanup",
            detail: "Small fixes Talkie makes before text lands."
        ) {
            DictionaryToggleRow(
                title: "Use replacements",
                detail: "Apply the list above to dictation.",
                isOn: $dictionary.isGloballyEnabled
            )
            DictionaryToggleRow(
                title: "Remove filler words",
                detail: "Drop um, uh and like.",
                isOn: $dictionary.isFillerRemovalEnabled
            )
            DictionaryToggleRow(
                title: "Spoken symbols",
                detail: "“open paren” becomes (.",
                isOn: $dictionary.isSymbolicMappingEnabled
            )
        }
    }
}

// MARK: - Apps

private struct DictionaryAppsSection: View {
    @State private var rules: [ContextRule] = []
    @State private var isEnabled = ContextRuleStore.shared.isEnabled
    @State private var showingPicker = false

    var body: some View {
        DictionarySection(
            title: "Apps",
            detail: "Change how Talkie writes in a particular app."
        ) {
            DictionaryToggleRow(
                title: "Use app styles",
                detail: rules.isEmpty ? "No apps yet." : "A style applies when its app is in front.",
                isOn: Binding(
                    get: { isEnabled },
                    set: { newValue in
                        ContextRuleStore.shared.isEnabled = newValue
                        isEnabled = newValue
                    }
                )
            )
            VStack(spacing: 0) {
                ForEach(rules) { rule in
                    DictionaryAppRuleRow(rule: rule)
                    Rectangle()
                        .fill(Theme.current.borderSubtle)
                        .frame(height: BorderWidth.thin)
                        .padding(.leading, 34)
                }
            }
            .opacity(isEnabled ? 1 : 0.5)
            .padding(.top, Spacing.xs)

            Button {
                showingPicker = true
            } label: {
                Label("Add app…", systemImage: "plus")
                    .font(TextRole.rowTitle.font())
            }
            .buttonStyle(.borderless)
            .padding(.top, Spacing.sm)
            .popover(isPresented: $showingPicker, arrowEdge: .bottom) {
                DictionaryAppPicker(excluded: Set(rules.flatMap(\.appBundleIDs))) { app in
                    showingPicker = false
                    let preset = ContextRulePreset.cleanup
                    ContextRuleStore.shared.add(ContextRule(
                        name: preset.name,
                        appBundleIDs: [app.bundleID],
                        behavior: preset.behavior,
                        prompt: preset.prompt
                    ))
                }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .contextRulesDidChange)) { _ in
            refresh()
        }
    }

    private func refresh() {
        rules = ContextRuleStore.shared.rules
        isEnabled = ContextRuleStore.shared.isEnabled
    }
}

/// App name and icon, resolved from a bundle ID and cached.
private struct DictionaryAppInfo: Identifiable, Hashable {
    let bundleID: String
    let name: String
    let url: URL?

    var id: String { bundleID }

    @MainActor private static var iconCache: [String: NSImage] = [:]

    @MainActor var icon: NSImage? {
        if let cached = Self.iconCache[bundleID] { return cached }
        guard let url else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        Self.iconCache[bundleID] = image
        return image
    }

    init(bundleID: String, name: String? = nil, url: URL? = nil) {
        self.bundleID = bundleID
        let resolved = url ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        self.url = resolved
        self.name = name ?? resolved.map {
            FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "")
        } ?? bundleID
    }
}

private struct DictionaryAppIcon: View {
    let app: DictionaryAppInfo?
    let fallback: String
    var size: CGFloat = 24

    var body: some View {
        if let image = app?.icon {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Text(String(fallback.prefix(1)).uppercased())
                .font(TextRole.caption.font(weight: .medium))
                .foregroundStyle(Theme.current.foregroundSecondary)
                .frame(width: size - 4, height: size - 4)
                .background(Theme.current.surface2, in: .rect(cornerRadius: 5))
                .frame(width: size, height: size)
        }
    }
}

private struct DictionaryAppRuleRow: View {
    let rule: ContextRule

    private var apps: [DictionaryAppInfo] {
        rule.appBundleIDs.map { DictionaryAppInfo(bundleID: $0) }
    }

    private var title: String {
        let names = apps.map(\.name)
        guard let first = names.first else { return rule.name.isEmpty ? "Any app" : rule.name }
        return names.count == 1 ? first : "\(first) +\(names.count - 1)"
    }

    private var preset: ContextRulePreset? {
        ContextRulePreset.allCases.first { $0.prompt == rule.prompt }
    }

    private var styleLabel: String {
        if let preset { return Self.shortName(preset) }
        return rule.name.isEmpty ? "Custom" : rule.name
    }

    private var detail: String {
        let prompt = rule.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return prompt.isEmpty ? "No instructions yet." : prompt
    }

    var body: some View {
        HStack(spacing: Spacing.sm) {
            DictionaryAppIcon(app: apps.first, fallback: title)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(TextRole.rowTitle.font(weight: .medium))
                    .foregroundStyle(Theme.current.foreground)
                    .lineLimit(1)
                Text(detail)
                    .font(TextRole.caption.font())
                    .foregroundStyle(Theme.current.foregroundSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(detail)
            }
            Spacer(minLength: Spacing.md)
            Menu {
                ForEach(ContextRulePreset.allCases, id: \.name) { preset in
                    Button(Self.shortName(preset)) { apply(preset) }
                }
                Divider()
                Button("Edit instructions…") {
                    NavigationState.shared.navigateToSettings(.context)
                }
            } label: {
                Text(styleLabel)
                    .font(TextRole.caption.font())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Toggle("Enabled", isOn: Binding(
                get: { rule.isEnabled },
                set: { newValue in
                    var updated = rule
                    updated.isEnabled = newValue
                    updated.updatedAt = Date()
                    ContextRuleStore.shared.update(updated)
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
        .frame(minHeight: 40)
        .contextMenu {
            Button("Remove", role: .destructive) {
                ContextRuleStore.shared.delete(id: rule.id)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(styleLabel)")
    }

    private func apply(_ preset: ContextRulePreset) {
        var updated = rule
        updated.name = preset.name
        updated.prompt = preset.prompt
        updated.behavior = preset.behavior
        updated.updatedAt = Date()
        ContextRuleStore.shared.update(updated)
    }

    static func shortName(_ preset: ContextRulePreset) -> String {
        switch preset {
        case .casual: "Casual"
        case .professional: "Professional"
        case .technical: "Technical"
        case .cleanup: "Light cleanup"
        case .bashDictation: "Shell commands"
        }
    }
}

/// Searchable list of installed apps; running apps come first.
private struct DictionaryAppPicker: View {
    let excluded: Set<String>
    let onPick: (DictionaryAppInfo) -> Void

    @State private var apps: [DictionaryAppInfo] = []
    @State private var query = ""

    private var filtered: [DictionaryAppInfo] {
        let available = apps.filter { !excluded.contains($0.bundleID) }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return available }
        return available.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .light))
                    .foregroundStyle(Theme.current.foregroundSecondary)
                TextField("Find an app", text: $query)
                    .textFieldStyle(.plain)
                    .font(TextRole.rowTitle.font())
                    .onSubmit { if let first = filtered.first { onPick(first) } }
            }
            .padding(.horizontal, Spacing.sm)
            .frame(height: 32)
            Rectangle().fill(Theme.current.borderSubtle).frame(height: BorderWidth.thin)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { app in
                        DictionaryAppPickerRow(app: app) { onPick(app) }
                    }
                }
                .padding(Spacing.xs)
            }
        }
        .frame(width: 280, height: 340)
        .task { apps = await Self.loadApps() }
    }

    private static func loadApps() async -> [DictionaryAppInfo] {
        let running = await MainActor.run {
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }
                .compactMap(\.bundleIdentifier)
        }
        let installed: [(String, String, URL)] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let roots = ["/Applications", "/System/Applications", "/Applications/Utilities",
                         NSHomeDirectory() + "/Applications"]
            var seen = Set<String>()
            var found: [(String, String, URL)] = []
            for root in roots {
                guard let names = try? fm.contentsOfDirectory(atPath: root) else { continue }
                for name in names where name.hasSuffix(".app") {
                    let url = URL(fileURLWithPath: root).appendingPathComponent(name)
                    guard let id = Bundle(url: url)?.bundleIdentifier, seen.insert(id).inserted else { continue }
                    found.append((id, String(name.dropLast(4)), url))
                }
            }
            return found
        }.value
        let runningSet = Set(running)
        return installed
            .map { DictionaryAppInfo(bundleID: $0.0, name: $0.1, url: $0.2) }
            .sorted { lhs, rhs in
                let l = runningSet.contains(lhs.bundleID), r = runningSet.contains(rhs.bundleID)
                if l != r { return l }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }
}

private struct DictionaryAppPickerRow: View {
    let app: DictionaryAppInfo
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.sm) {
                DictionaryAppIcon(app: app, fallback: app.name, size: 18)
                Text(app.name)
                    .font(TextRole.rowTitle.font())
                    .foregroundStyle(Theme.current.foreground)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.xs)
            .frame(height: 26)
            .background(isHovered ? Theme.current.surfaceHover : .clear, in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Try it

private struct DictionaryTrySection: View {
    @ObservedObject private var dictionary = DictionaryManager.shared
    @State private var sample = "um so open paren talky close paren is like ready"

    private var result: String {
        ContextPlaygroundProcessor.process(text: sample, dictionaryManager: dictionary).processedText
    }

    var body: some View {
        DictionarySection(
            title: "Try it",
            detail: "Type what you'd say. The line below shows what Talkie writes."
        ) {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                TextField("Say something", text: $sample)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .font(TextRole.rowTitle.font())
                Text(result.isEmpty ? " " : result)
                    .font(TextRole.rowTitle.font())
                    .foregroundStyle(Theme.current.foreground)
                    .textSelection(.enabled)
            }
        }
    }
}
