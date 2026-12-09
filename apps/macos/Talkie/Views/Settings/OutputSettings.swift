//
//  OutputSettings.swift
//  Talkie macOS
//
//  Extracted from SettingsView.swift
//

import SwiftUI
import TalkieKit

private let logger = Log(.ui)

// MARK: - Output Settings View

struct OutputSettingsView: View {
    @State private var outputDirectory: String = SaveFileStepConfig.defaultOutputDirectory
    @State private var showingFolderPicker = false
    @State private var statusMessage: String?

    // Path aliases
    @State private var pathAliases: [String: String] = SaveFileStepConfig.pathAliases
    @State private var newAliasName: String = ""
    @State private var newAliasPath: String = ""
    @State private var showingAliasFolderPicker = false
    private let settings = SettingsManager.shared

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "arrow.down.doc",
                title: "Output",
                subtitle: "Configure default output location and path aliases for workflows."
            )
        } content: {
            // MARK: - Default Output Folder Section
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    Text("Default output folder")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()
                }

                VStack(alignment: .leading, spacing: Spacing.sm) {
                    HStack(spacing: Spacing.sm) {
                        TextField(TalkieEnvironment.current.documentsDirectory().path, text: $outputDirectory)
                            .textFieldStyle(.roundedBorder)
                            .font(Theme.current.typeCode)

                        Button(action: { showingFolderPicker = true }) {
                            Image(systemName: "folder")
                                .font(Theme.current.typeCaption)
                        }
                        .buttonStyle(.bordered)
                        .help("Browse for folder")

                        Button(action: saveDirectory) {
                            Text("Save")
                                .font(Theme.current.typeCaption)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    // Current value display
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "folder.fill")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(settings.resolvedAccentColor)
                        Text(SaveFileStepConfig.defaultOutputDirectory)
                            .font(Theme.current.typeCode)
                            .foregroundColor(Theme.current.foregroundSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer()

                        if let message = statusMessage {
                            HStack(spacing: Spacing.xs) {
                                Image(systemName: message.contains("✓") ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                    .foregroundColor(message.contains("✓") ? SemanticColor.positive : SemanticColor.warning)
                                Text(message)
                                    .font(Theme.current.typeCaption)
                                    .foregroundColor(message.contains("✓") ? SemanticColor.positive : SemanticColor.warning)
                            }
                        }
                    }
                    .padding(Spacing.sm)
                    .background(Theme.current.surface1)
                    .cornerRadius(CornerRadius.xs)

                    // Quick actions row
                    HStack(spacing: Spacing.sm) {
                        Button(action: openInFinder) {
                            HStack(spacing: Spacing.xs) {
                                Image(systemName: "folder.badge.gearshape")
                                Text("Open in Finder")
                            }
                            .font(Theme.current.typeCaption)
                        }
                        .buttonStyle(.bordered)

                        Button(action: createDirectory) {
                            HStack(spacing: Spacing.xs) {
                                Image(systemName: "folder.badge.plus")
                                Text("Create Folder")
                            }
                            .font(Theme.current.typeCaption)
                        }
                        .buttonStyle(.bordered)

                        Button(action: resetToDefault) {
                            HStack(spacing: Spacing.xs) {
                                Image(systemName: "arrow.counterclockwise")
                                Text("Reset")
                            }
                            .font(Theme.current.typeCaption)
                        }
                        .buttonStyle(.bordered)

                        Spacer()
                    }
                }
                .padding(Spacing.sm)
                .background(Theme.current.surface1)
                .cornerRadius(CornerRadius.sm)
            }
            .settingsSectionCard(padding: Spacing.md)

            // MARK: - Path Aliases Section
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(spacing: Spacing.sm) {

                    Text("Path aliases")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    Spacer()

                    if !pathAliases.isEmpty {
                        Text("\(pathAliases.count) defined")
                            .font(Theme.current.typeTechnicalLabel)
                            .foregroundStyle(Theme.current.foregroundSecondary.opacity(Opacity.prominent))
                    }
                }

                Text("Define shortcuts like @Obsidian, @Notes to use in file paths")
                    .font(Theme.current.typeCaption)
                    .foregroundColor(Theme.current.foregroundSecondary.opacity(Opacity.prominent))

                // Existing aliases
                if !pathAliases.isEmpty {
                    VStack(spacing: Spacing.xs) {
                        ForEach(pathAliases.sorted(by: { $0.key < $1.key }), id: \.key) { alias, path in
                            HStack(spacing: Spacing.sm) {
                                // Alias name with icon
                                HStack(spacing: Spacing.xs) {
                                    Image(systemName: "at")
                                        .font(Theme.current.typeTechnicalLabel)
                                        .foregroundStyle(Theme.current.foregroundSecondary)
                                    Text(alias)
                                        .font(Theme.current.typeTechnicalLabel)
                                }
                                .frame(width: 100, alignment: .leading)

                                // Arrow
                                Image(systemName: "arrow.right")
                                    .font(Theme.current.typeTechnicalLabel)
                                    .foregroundColor(Theme.current.foregroundSecondary.opacity(Opacity.half))

                                // Path
                                Text(path)
                                    .font(Theme.current.typeCode)
                                    .foregroundColor(Theme.current.foregroundSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer()

                                // Delete button
                                Button(action: { removeAlias(alias) }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(Theme.current.typeCaption)
                                        .foregroundStyle(SemanticColor.error.opacity(Opacity.half))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(Spacing.sm)
                            .background(Theme.current.surface1)
                            .cornerRadius(CornerRadius.xs)
                        }
                    }
                }

                // Add new alias
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Text("Add new alias")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    HStack(spacing: Spacing.sm) {
                        HStack(spacing: Spacing.xxs) {
                            Text("@")
                                .font(Theme.current.typeCode)
                                .foregroundStyle(Theme.current.foregroundSecondary)
                            TextField("Obsidian", text: $newAliasName)
                                .textFieldStyle(.roundedBorder)
                                .font(Theme.current.typeCode)
                                .frame(width: 100)
                        }

                        TextField("/path/to/folder", text: $newAliasPath)
                            .textFieldStyle(.roundedBorder)
                            .font(Theme.current.typeCode)

                        Button(action: { showingAliasFolderPicker = true }) {
                            Image(systemName: "folder")
                                .font(Theme.current.typeCaption)
                        }
                        .buttonStyle(.bordered)

                        Button(action: addAlias) {
                            Text("Add")
                                .font(Theme.current.typeCaption)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(newAliasName.isEmpty || newAliasPath.isEmpty)
                    }
                }
                .padding(Spacing.sm)
                .background(Theme.current.surface1)
                .cornerRadius(CornerRadius.sm)

                // Usage hint
                HStack(spacing: Spacing.sm) {
                    Image(systemName: "lightbulb.fill")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.accent)
                    Text("Use in Save File step directory: @Obsidian/Voice Notes")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(Theme.current.foregroundSecondary)
                }
                .padding(Spacing.sm)
                .background(Theme.current.foreground.opacity(Opacity.light))
                .cornerRadius(CornerRadius.xs)
            }
            .settingsSectionCard(padding: Spacing.md)
        }
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    outputDirectory = url.path
                    saveDirectory()
                }
            case .failure(let error):
                statusMessage = "Error: \(error.localizedDescription)"
            }
        }
        .fileImporter(
            isPresented: $showingAliasFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    newAliasPath = url.path
                }
            case .failure(let error):
                statusMessage = "Error: \(error.localizedDescription)"
            }
        }
        .onAppear {
            outputDirectory = SaveFileStepConfig.defaultOutputDirectory
            pathAliases = SaveFileStepConfig.pathAliases
        }
    }

    private func saveDirectory() {
        let path = outputDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            statusMessage = "Path cannot be empty"
            return
        }

        // Expand ~ to home directory
        let expandedPath: String
        if path.hasPrefix("~") {
            expandedPath = NSString(string: path).expandingTildeInPath
        } else {
            expandedPath = path
        }

        SaveFileStepConfig.defaultOutputDirectory = expandedPath
        outputDirectory = expandedPath
        statusMessage = "✓ Output directory saved"

        // Clear status after delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if statusMessage == "✓ Output directory saved" {
                statusMessage = nil
            }
        }
    }

    private func openInFinder() {
        let path = SaveFileStepConfig.defaultOutputDirectory
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        } else {
            statusMessage = "Folder doesn't exist yet. Create it first."
        }
    }

    private func createDirectory() {
        do {
            try SaveFileStepConfig.ensureDefaultDirectoryExists()
            statusMessage = "✓ Folder created"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if statusMessage == "✓ Folder created" {
                    statusMessage = nil
                }
            }
        } catch {
            statusMessage = "Error: \(error.localizedDescription)"
        }
    }

    private func resetToDefault() {
        let defaultPath = TalkieEnvironment.current.documentsDirectory().path
        outputDirectory = defaultPath
        SaveFileStepConfig.defaultOutputDirectory = defaultPath
        statusMessage = "✓ Reset to \(defaultPath)"
    }

    private func addAlias() {
        let name = newAliasName.trimmingCharacters(in: .whitespacesAndNewlines)
        var path = newAliasPath.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !name.isEmpty, !path.isEmpty else { return }

        // Expand ~ to home directory
        if path.hasPrefix("~") {
            path = NSString(string: path).expandingTildeInPath
        }

        SaveFileStepConfig.setPathAlias(name, path: path)
        pathAliases = SaveFileStepConfig.pathAliases
        newAliasName = ""
        newAliasPath = ""
        statusMessage = "✓ Added @\(name)"

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if statusMessage == "✓ Added @\(name)" {
                statusMessage = nil
            }
        }
    }

    private func removeAlias(_ name: String) {
        SaveFileStepConfig.removePathAlias(name)
        pathAliases = SaveFileStepConfig.pathAliases
    }
}
