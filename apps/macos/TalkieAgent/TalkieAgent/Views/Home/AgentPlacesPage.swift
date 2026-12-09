//
//  AgentPlacesPage.swift
//  TalkieAgent
//
//  Agent Home's front page: the places the user dictates into, as a way
//  back into them. A strip of recent places, then every place, paged and
//  narrowable by app.
//

import AppKit
import SwiftUI
import TalkieKit

struct AgentPlacesPage: View {
    private static let recentWindow: TimeInterval = 7 * 24 * 60 * 60
    private static let recentLimit = 12
    private static let pageSize = 12
    private static let appFilterLimit = 6

    @State private var store = PlaceStore.shared
    @State private var pageIndex = 0
    @State private var appFilter: String?

    private var recent: [Place] {
        let recent = store.recent(since: Date().addingTimeInterval(-Self.recentWindow), limit: Self.recentLimit)
        return recent.isEmpty ? Array(store.places.prefix(Self.recentLimit)) : recent
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OpsSpacing.huge) {
                if store.places.isEmpty {
                    emptyState
                } else {
                    recentSection
                    allSection
                }
            }
            .padding(.horizontal, OpsSpacing.huge)
            .padding(.top, OpsSpacing.xxl)
            .padding(.bottom, OpsSpacing.huge)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(OpsInk.bg)
        .onAppear { store.ingestNew() }
        .onChange(of: appFilter) { _, _ in pageIndex = 0 }
    }

    // MARK: - Recent

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: OpsSpacing.lg) {
            AgentPlacesSectionLabel(title: "Recent", detail: nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: OpsSpacing.xl) {
                    ForEach(recent) { place in
                        AgentPlaceCard(place: place, onForget: { store.forget(place) })
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - All places

    private var allSection: some View {
        let page = store.page(pageIndex, size: Self.pageSize, bundleID: appFilter)
        return VStack(alignment: .leading, spacing: OpsSpacing.lg) {
            HStack(alignment: .firstTextBaseline) {
                AgentPlacesSectionLabel(title: "All places", detail: "\(page.total)")
                Spacer()
                appFilters
            }

            VStack(spacing: 0) {
                ForEach(Array(page.places.enumerated()), id: \.element.id) { offset, place in
                    if offset > 0 {
                        Rectangle().fill(OpsHairline.subtle).frame(height: 1)
                    }
                    AgentPlaceRow(place: place, onForget: { store.forget(place) })
                }
            }
            .background(
                RoundedRectangle(cornerRadius: OpsRadius.card, style: .continuous).fill(OpsInk.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: OpsRadius.card, style: .continuous)
                    .strokeBorder(OpsInk.border, lineWidth: OpsStroke.standard)
            )

            if page.pageCount > 1 {
                pager(page)
            }
        }
    }

    private var appFilters: some View {
        HStack(spacing: OpsSpacing.xs) {
            AgentPlacesChip(title: "All", count: nil, isSelected: appFilter == nil) { appFilter = nil }
            ForEach(store.apps.prefix(Self.appFilterLimit)) { app in
                AgentPlacesChip(
                    title: app.appName,
                    count: app.placeCount,
                    icon: AgentPlaceIcons.appIcon(app.bundleID),
                    isSelected: appFilter == app.bundleID
                ) { appFilter = app.bundleID }
            }
        }
    }

    private func pager(_ page: PlacePage) -> some View {
        HStack(spacing: OpsSpacing.md) {
            Spacer()
            pagerButton("chevron.left", enabled: page.index > 0) { pageIndex = page.index - 1 }
            Text("\(page.index + 1) / \(page.pageCount)")
                .font(OpsType.mono(OpsSize.xs, weight: .medium))
                .foregroundStyle(OpsInk.muted)
                .monospacedDigit()
            pagerButton("chevron.right", enabled: page.index < page.pageCount - 1) { pageIndex = page.index + 1 }
        }
    }

    private func pagerButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(OpsType.ui(OpsSize.xs, weight: .semibold))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? OpsInk.ink : OpsInk.dim)
        .disabled(!enabled)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: OpsSpacing.sm) {
            AgentPlacesSectionLabel(title: "Places", detail: nil)
            Text(store.isIngesting ? "Reading your dictation history…" : "Dictate somewhere and it shows up here, one click from getting back to it.")
                .font(OpsType.ui(OpsSize.base))
                .foregroundStyle(OpsInk.muted)
        }
    }
}

// MARK: - Recent card

private struct AgentPlaceCard: View {
    let place: Place
    let onForget: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button { PlaceNavigator.open(place) } label: {
            VStack(alignment: .leading, spacing: 0) {
                AgentPlaceShot(place: place)
                    .frame(width: 240, height: 128)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(OpsInk.border).frame(height: OpsStroke.standard)
                    }
                details
            }
            .frame(width: 240, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: OpsRadius.card, style: .continuous)
                    .fill(isHovering ? OpsSurface.hover : OpsInk.surface)
            )
            .clipShape(RoundedRectangle(cornerRadius: OpsRadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OpsRadius.card, style: .continuous)
                    .strokeBorder(isHovering ? AgentTheme.accent.opacity(0.5) : OpsInk.border, lineWidth: OpsStroke.standard)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(AgentPlaceFormat.help(place))
        .contextMenu { AgentPlaceMenu(place: place, onForget: onForget) }
    }

    private var details: some View {
            VStack(alignment: .leading, spacing: OpsSpacing.md) {
                HStack(spacing: OpsSpacing.sm) {
                    AgentPlaceBadge(place: place, size: 22)
                    Text(place.appName)
                        .font(OpsType.mono(OpsSize.micro, weight: .semibold))
                        .foregroundStyle(OpsInk.dim)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(AgentPlaceFormat.ago(place.lastSeenAt))
                        .font(OpsType.mono(OpsSize.micro, weight: .medium))
                        .foregroundStyle(OpsInk.dim)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(place.title)
                        .font(OpsType.ui(OpsSize.base, weight: .semibold))
                        .foregroundStyle(OpsInk.ink)
                        .lineLimit(1)
                    Text(AgentPlaceFormat.cardDetail(place) ?? " ")
                        .font(OpsType.mono(OpsSize.xxs))
                        .foregroundStyle(OpsInk.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Text(place.lastSnippet.isEmpty ? " " : "“\(place.lastSnippet)”")
                    .font(OpsType.ui(OpsSize.sm))
                    .foregroundStyle(OpsInk.muted)
                    .lineLimit(3, reservesSpace: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(OpsSpacing.xl)
    }
}

/// The window as it looked when the user last dictated there; the app's
/// icon on a quiet field when there is no screenshot.
private struct AgentPlaceShot: View {
    let place: Place

    var body: some View {
        if let image = AgentPlaceIcons.shot(place) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            ZStack {
                OpsSurface.inset
                Image(nsImage: AgentPlaceIcons.appIcon(place.bundleID))
                    .resizable()
                    .frame(width: 40, height: 40)
                    .opacity(0.55)
            }
        }
    }
}

// MARK: - List row

private struct AgentPlaceRow: View {
    let place: Place
    let onForget: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button { PlaceNavigator.open(place) } label: {
            HStack(spacing: OpsSpacing.xl) {
                AgentPlaceBadge(place: place, size: 26)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: OpsSpacing.sm) {
                        Text(place.title)
                            .font(OpsType.ui(OpsSize.base, weight: .medium))
                            .foregroundStyle(OpsInk.ink)
                            .lineLimit(1)
                        Text(AgentPlaceFormat.subtitle(place))
                            .font(OpsType.mono(OpsSize.xxs))
                            .foregroundStyle(OpsInk.dim)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(place.lastSnippet)
                        .font(OpsType.ui(OpsSize.sm))
                        .foregroundStyle(OpsInk.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: OpsSpacing.xl)

                Text("\(place.dictationCount)×")
                    .font(OpsType.mono(OpsSize.xxs, weight: .medium))
                    .foregroundStyle(OpsInk.dim)
                    .monospacedDigit()
                Text(AgentPlaceFormat.ago(place.lastSeenAt))
                    .font(OpsType.mono(OpsSize.xxs, weight: .medium))
                    .foregroundStyle(OpsInk.muted)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 72, alignment: .trailing)
            }
            .padding(.horizontal, OpsSpacing.xl)
            .frame(height: 52)
            .background(isHovering ? OpsSurface.hover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(AgentPlaceFormat.help(place))
        .contextMenu { AgentPlaceMenu(place: place, onForget: onForget) }
    }
}

private struct AgentPlaceMenu: View {
    let place: Place
    let onForget: () -> Void

    var body: some View {
        Button("Open") { PlaceNavigator.open(place) }
        if let target = place.target {
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(target, forType: .string)
            }
        }
        if !place.lastSnippet.isEmpty {
            Button("Copy Last Dictation") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(place.lastSnippet, forType: .string)
            }
        }
        Divider()
        Button("Forget Place", role: .destructive, action: onForget)
    }
}

// MARK: - Icon badge

/// The app's icon; pages wear their site's favicon on the corner.
private struct AgentPlaceBadge: View {
    let place: Place
    let size: CGFloat

    var body: some View {
        Image(nsImage: AgentPlaceIcons.appIcon(place.bundleID))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if place.kind == .page, let favicon = AgentPlaceIcons.faviconURL(place) {
                    AsyncImage(url: favicon) { image in
                        image.resizable().interpolation(.high)
                    } placeholder: {
                        Color.clear
                    }
                    .frame(width: size * 0.55, height: size * 0.55)
                    .background(RoundedRectangle(cornerRadius: 3).fill(OpsInk.surface))
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .offset(x: size * 0.12, y: size * 0.12)
                }
            }
    }
}

@MainActor
enum AgentPlaceIcons {
    private static var cache: [String: NSImage] = [:]

    static func appIcon(_ bundleID: String) -> NSImage {
        if let cached = cache[bundleID] { return cached }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            ?? NSImage()
        cache[bundleID] = icon
        return icon
    }

    private static var shots: [String: (at: Date, image: NSImage)] = [:]

    /// The place's screenshot, reread only when a newer one is taken.
    static func shot(_ place: Place) -> NSImage? {
        guard let shotAt = place.shotAt else { return nil }
        if let cached = shots[place.id], cached.at == shotAt { return cached.image }
        guard let image = NSImage(contentsOf: PlaceShots.fileURL(for: place.id)) else { return nil }
        shots[place.id] = (shotAt, image)
        return image
    }

    /// The site's own favicon; nothing goes through a third-party service.
    static func faviconURL(_ place: Place) -> URL? {
        guard let target = place.target, var components = URLComponents(string: target) else { return nil }
        components.path = "/favicon.ico"
        components.query = nil
        components.fragment = nil
        return components.url
    }
}

// MARK: - Small pieces

private struct AgentPlacesSectionLabel: View {
    let title: String
    let detail: String?

    var body: some View {
        HStack(spacing: OpsSpacing.sm) {
            Text(title)
                .font(OpsType.mono(OpsSize.micro, weight: .bold))
                .foregroundStyle(OpsInk.muted)
            if let detail {
                Text(detail)
                    .font(OpsType.mono(OpsSize.micro, weight: .medium))
                    .foregroundStyle(OpsInk.dim)
            }
        }
    }
}

private struct AgentPlacesChip: View {
    let title: String
    let count: Int?
    var icon: NSImage?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: OpsSpacing.xs) {
                if let icon {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                }
                Text(title)
                    .font(OpsType.ui(OpsSize.xs, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                if let count {
                    Text("\(count)")
                        .font(OpsType.mono(OpsSize.micro))
                        .foregroundStyle(OpsInk.dim)
                }
            }
            .foregroundStyle(isSelected ? OpsInk.ink : OpsInk.muted)
            .padding(.horizontal, OpsSpacing.md)
            .frame(height: 24)
            .background(
                Capsule().fill(isSelected ? OpsSurface.press : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

enum AgentPlaceFormat {
    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func ago(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 60 { return "now" }
        return relative.localizedString(for: date, relativeTo: Date())
    }

    /// What distinguishes the place under its title: host, folder, app.
    static func subtitle(_ place: Place) -> String {
        switch place.kind {
        case .page, .document: return place.detail ?? place.appName
        case .folder: return place.windowTitle ?? place.appName
        case .window, .app: return place.kind == .app ? "App" : place.appName
        }
    }

    /// The card already names the app; only say more when there is more.
    static func cardDetail(_ place: Place) -> String? {
        let detail = subtitle(place)
        return detail == place.appName || place.kind == .app ? nil : detail
    }

    static func help(_ place: Place) -> String {
        [place.title, place.target, "\(place.dictationCount) dictations"].compactMap { $0 }.joined(separator: "\n")
    }
}
