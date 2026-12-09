//
//  ActionsSettingsView.swift
//  Talkie macOS
//
//  Context-aware actions that appear in interstitial and drafts
//  Now delegates to ActionsSettingsContent in ContextSettingsView.swift
//

import SwiftUI
import TalkieKit

private let log = Log(.ui)

// MARK: - Actions Settings View (Legacy wrapper)

struct ActionsSettingsView: View {
    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "sparkles",
                title: "Actions",
                subtitle: "Quick transformations for your transcriptions."
            )
        } content: {
            ActionsSettingsContent()
        }
    }
}

// MARK: - Context Toggle Style

struct ContextToggleStyle: ToggleStyle {
    let label: String

    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) {
            Text(label)
                .font(Theme.current.typeCaption)
                .fixedSize()
        }
        .toggleStyle(.checkbox)
    }
}
