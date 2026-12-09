//
//  SidebarInsetCard.swift
//
//  The trailing half of the `.inset` sidebar effect: the content area sits
//  as a rounded card on the window's chrome plane, like Codex. The card
//  starts below the titlebar band — traffic lights, nav chevrons and the
//  TALKIE pill all sit on the frame, never on the card — and is inset a few
//  points from the other window edges with corners concentric to the window
//  corner. In full screen there is no window corner to follow, so the card
//  goes flush and keeps only its leading hairline against the sidebar.
//

import SwiftUI

public enum SidebarInsetCardLayout {
    /// macOS 26 titled-window corner radius (continuous), measured.
    public static let windowCornerRadius: CGFloat = 16
    /// Gap between the card and the window edge.
    public static let inset: CGFloat = 6
    /// Concentric with the window corner across the inset gap.
    public static var cornerRadius: CGFloat { windowCornerRadius - inset }
}

public struct SidebarInsetCard<Content: View>: View {
    private let isEnabled: Bool
    private let isWindowed: Bool
    private let hasLeadingSidebar: Bool
    private let content: Content
    @Environment(\.sidebarTopContentInset) private var chromeBand

    /// - Parameters:
    ///   - isEnabled: `false` passes content through untouched (other effects).
    ///   - isWindowed: `false` in full screen — card goes flush.
    ///   - hasLeadingSidebar: `false` when the sidebar is hidden, so the card
    ///     also insets from the window's leading edge.
    public init(
        isEnabled: Bool,
        isWindowed: Bool,
        hasLeadingSidebar: Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.isEnabled = isEnabled
        self.isWindowed = isWindowed
        self.hasLeadingSidebar = hasLeadingSidebar
        self.content = content()
    }

    public var body: some View {
        if isEnabled {
            let inset = isWindowed ? SidebarInsetCardLayout.inset : 0
            let radius = isWindowed ? SidebarInsetCardLayout.cornerRadius : 0
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

            content
                .clipShape(shape)
                .overlay {
                    if isWindowed {
                        shape.strokeBorder(Stroke.subtle, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .leading) {
                    if !isWindowed {
                        Rectangle()
                            .fill(Stroke.subtle)
                            .frame(width: 0.5)
                            .allowsHitTesting(false)
                    }
                }
                // Windowed: the card itself clears the chrome band, so the
                // columns inside must not reserve it again.
                .environment(\.sidebarTopContentInset, isWindowed ? 0 : chromeBand)
                .padding(.top, isWindowed ? chromeBand : 0)
                .padding(.trailing, inset)
                .padding(.bottom, inset)
                .padding(.leading, hasLeadingSidebar ? 0 : inset)
                .background {
                    Surface.canvasAlt
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}
