import SwiftUI
import TalkieKit

struct AgentFullSettingsLink: View {
    let detail: String
    let section: String
    var title: String = "More settings in Talkie…"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(title, systemImage: "arrow.up.forward") {
                var components = URLComponents()
                components.scheme = TalkieEnvironment.current.talkieURLScheme
                components.host = "settings"
                components.path = "/\(section)"
                guard let url = components.url else { return }
                TalkieAppOpener.open(url)
            }
            Text(detail).font(SettingsType.caption).foregroundStyle(.secondary)
        }
    }
}
