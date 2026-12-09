import SwiftUI
import TalkieKit

struct AgentContextSettingsSection: View {
    @ObservedObject private var settings = LiveSettings.shared
    @State private var dictionary = AgentDictionarySettingsModel()
    @State private var trigger = ""
    @State private var replacement = ""

    private var trimmedTrigger: String { trigger.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedReplacement: String { replacement.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "character.book.closed",
                title: "Context",
                subtitle: "Your words and the context that accompanies them."
            )
        } content: {
            SettingsCard(title: "Personal dictionary") {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsToggleRow(
                        "Use dictionary replacements",
                        description: "Correct names, terms, and phrases after transcription. Shared with Talkie.",
                        isOn: $dictionary.isEnabled
                    )
                    HStack {
                        TextField("When I say…", text: $trigger)
                            .accessibilityLabel("Spoken word or phrase")
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        TextField("Write…", text: $replacement)
                            .accessibilityLabel("Replacement text")
                        Button("Add") { addEntry() }
                            .disabled(trimmedTrigger.isEmpty || trimmedReplacement.isEmpty || dictionary.isSaving)
                    }
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addEntry() }

                    if let entries = dictionary.dictionary?.entries, !entries.isEmpty {
                        ForEach(entries) { entry in
                            HStack(spacing: 12) {
                                Text(entry.trigger).frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                                Text(entry.replacement).frame(maxWidth: .infinity, alignment: .leading)
                                if !entry.isEnabled {
                                    Text("Off").font(SettingsType.caption).foregroundStyle(.secondary)
                                }
                                Button("Remove", systemImage: "minus.circle") {
                                    Task { await dictionary.delete(entry) }
                                }
                                .labelStyle(.iconOnly)
                                .help("Remove \(entry.trigger)")
                                .disabled(dictionary.isSaving)
                            }
                        }
                    } else if dictionary.isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(dictionary.isEnabled ? "Add a name or word that Talkie often mishears." : "Turn on dictionary replacements to use your saved words.")
                            .foregroundStyle(.secondary)
                    }
                    if let error = dictionary.error {
                        Text(error).font(SettingsType.caption).foregroundStyle(.red)
                    }
                }
            }

            SettingsCard(title: "Capture context") {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsRow("Include with recordings", description: settings.contextCaptureDetail.description) {
                        Picker("Include with recordings", selection: $settings.contextCaptureDetail) {
                            ForEach(ContextCaptureDetail.allCases, id: \.rawValue) { detail in
                                Text(detail.displayName).tag(detail)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    DisclosureGroup("More context options") {
                        VStack(alignment: .leading, spacing: 12) {
                            SettingsRow("App shown in history") {
                                Picker("App shown in history", selection: $settings.primaryContextSource) {
                                    ForEach(PrimaryContextSource.allCases, id: \.rawValue) { source in
                                        Text(source.displayName).tag(source)
                                    }
                                }
                                .labelsHidden()
                                .fixedSize()
                            }
                            SettingsToggleRow(
                                "Allow context capture this session",
                                description: "Resets when Agent quits.",
                                isOn: $settings.contextCaptureSessionAllowed
                            )
                        }
                        .padding(.top, 8)
                    }
                }
                .pickerStyle(.menu)
            }

            AgentFullSettingsLink(detail: "Additional dictionaries, processing rules, and custom actions.", section: "context", title: "Open Context settings in Talkie…")
        }
        .task { await dictionary.load() }
    }

    private func addEntry() {
        let word = trimmedTrigger
        let text = trimmedReplacement
        guard !word.isEmpty, !text.isEmpty, !dictionary.isSaving else { return }
        Task {
            if await dictionary.add(trigger: word, replacement: text) {
                trigger = ""
                replacement = ""
            }
        }
    }
}
