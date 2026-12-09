import AppKit
import SwiftUI
import TalkieKit

// MARK: - ⌘-hold environment

/// While Command is held, quick-jump badges fade in over rows (⌘1–9) and
/// section links (⌘M/⌘D/⌘C/⌘N). The activity rows and section links read the same flag.
private struct HomeCommandKeyHeldKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var isCommandKeyHeld: Bool {
        get { self[HomeCommandKeyHeldKey.self] }
        set { self[HomeCommandKeyHeldKey.self] = newValue }
    }
}

// MARK: - Section

struct HomeSectionLink {
    let label: String
    var shortcut: Character?
    let action: () -> Void
}

/// A flat page section: sentence-case title, optional count, a trailing
/// link, one hairline, then the rows. No card, no fill.
struct HomeSection<Content: View>: View {
    let title: String
    var detail: String?
    var link: HomeSectionLink?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The shared section header; detail and link trail it.
            SectionHeader(title) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let detail {
                        Text(detail)
                            .font(TypeScale.caption.monospacedDigit())
                            .foregroundStyle(Ink.faint)
                    }
                    if let link { HomeLinkButton(link: link) }
                }
            }
            .padding(.bottom, 6)

            Hairline()

            VStack(alignment: .leading, spacing: 0) { content }
        }
    }
}

struct HomeLinkButton: View {
    let link: HomeSectionLink
    @Environment(\.isCommandKeyHeld) private var isCommandKeyHeld
    @State private var hovering = false

    var body: some View {
        Button(action: link.action) {
            HStack(spacing: 4) {
                Text(link.label)
                // The badge takes the chevron's place, so nothing overlaps.
                if isCommandKeyHeld, let key = link.shortcut {
                    HomeShortcutBadge(text: "⌘\(key)")
                } else {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .medium))
                }
            }
            .font(TypeScale.caption)
            .foregroundStyle(hovering ? Accent.solid : Ink.muted)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Home's metadata on the shared ladder: words at the caption role, data
/// (datelines, counts) in mono at the value step.
enum HomeTypography {
    static var meta: Font { TextRole.caption.font() }
    static var mono: Font { TypeScale.value }
}

/// Rows take a wash on hover and an amber wash with an accent edge while
/// pressed, so the click lands before the page changes.
struct HomeRowButtonStyle: ButtonStyle {
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Accent.wash : (hovering ? Ink.washSubtle : .clear))
            .overlay(alignment: .leading) {
                if hovering || configuration.isPressed { Rectangle().fill(Accent.solid).frame(width: 2) }
            }
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct HomeShortcutBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(Accent.onSolid)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(Accent.solid, in: RoundedRectangle(cornerRadius: 4))
            .transition(.opacity)
    }
}
