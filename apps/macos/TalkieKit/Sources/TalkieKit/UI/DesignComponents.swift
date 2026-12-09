//
//  DesignComponents.swift
//  TalkieKit
//
//  Small reusable shapes drawn from the oscilloscope vocabulary on
//  usetalkie.com. Each component is a thin convenience over native
//  SwiftUI — the goal is to keep the *vocabulary* portable, not to
//  hide structure behind heavy abstractions.
//
//  Pairs with DesignTokens.swift for tokens.
//

import SwiftUI

// MARK: - Graticule background

/// Cross-hatched grid background — the "oscilloscope screen" texture.
/// Drawn with a Canvas at a fixed grid pitch and trace-faint stroke.
///
/// Use as a `.background` or in a ZStack behind content. The grid is
/// non-interactive and respects accessibility (skipped under reduce
/// motion / transparency? — no, it's static, so always rendered).
public struct GraticuleBackground: View {
    /// Distance between gridlines in points. 24pt = fine (Security
    /// panel etc.), 48pt = section background.
    public let pitch: CGFloat
    /// Stroke color — defaults to `Accent.faint`.
    public let color: Color
    /// Overall opacity multiplier — section graticules typically run
    /// 0.30–0.55 in the homepage CSS.
    public let opacity: Double

    public init(
        pitch: CGFloat = 48,
        color: Color = Accent.faint,
        opacity: Double = 0.40
    ) {
        self.pitch = pitch
        self.color = color
        self.opacity = opacity
    }

    @Environment(\.displayScale) private var displayScale

    public var body: some View {
        Canvas { ctx, size in
            // One device pixel, centred on a pixel: a 1pt line on a whole
            // coordinate straddles two pixels on 1x and renders as a soft
            // 2px band.
            let px = 1 / max(displayScale, 1)
            var path = Path()
            var x: CGFloat = px / 2
            while x <= size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += pitch
            }
            var y: CGFloat = px / 2
            while y <= size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += pitch
            }
            ctx.stroke(path, with: .color(color), lineWidth: px)
        }
        .opacity(opacity)
        .allowsHitTesting(false)
    }
}

// MARK: - Eyebrow

/// Section label in sentence case — "Activity", "Top apps".
///
/// Neutral slate by default: section labels are structure, not signal.
/// Pass `color:` for the rare eyebrow that marks a live context.
public struct Eyebrow: View {
    public let text: String
    public let color: Color

    public init(_ text: String, color: Color = Ink.muted) {
        self.text = text
        self.color = color
    }

    public var body: some View {
        Text(text)
            .font(TypeScale.eyebrow)
            .foregroundStyle(color)
    }
}

// MARK: - ChannelLabel

/// Tiny bordered tag — the homepage's pin badge pattern
/// (`U1`, `CH-01`, `AG-01`). Rectangular, hairline stroke, no fill.
public struct ChannelLabel: View {
    public let text: String
    public let color: Color
    public let strokeColor: Color

    public init(
        _ text: String,
        color: Color = Accent.solid,
        strokeColor: Color = Stroke.faint
    ) {
        self.text = text
        self.color = color
        self.strokeColor = strokeColor
    }

    public var body: some View {
        Text(text)
            .font(TypeScale.channel)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(strokeColor, lineWidth: 0.5)
            )
    }
}

// MARK: - PhosphorDot

/// Flat status dot — the "trigger / live / armed" indicator.
public struct PhosphorDot: View {
    public let color: Color
    public let size: CGFloat

    public init(color: Color = Accent.solid, size: CGFloat = 6) {
        self.color = color
        self.size = size
    }

    public var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
    }
}

// MARK: - InsetStripe modifier

/// Left-edge accent stripe — the "lit row" / "armed channel" affordance.
/// CSS analog: `box-shadow: inset 2px 0 0 0 var(--trace)`.
///
/// Applied as an overlay so it doesn't push layout. Width is 2pt by
/// default; pass a different `Color.clear` to remove without restructuring.
public struct InsetStripe: ViewModifier {
    public let color: Color
    public let width: CGFloat

    public init(color: Color, width: CGFloat = 2) {
        self.color = color
        self.width = width
    }

    public func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            Rectangle()
                .fill(color)
                .frame(width: width)
                .allowsHitTesting(false)
        }
    }
}

public extension View {
    /// Apply a left-edge accent stripe (active / armed indicator).
    func insetStripe(_ color: Color, width: CGFloat = 2) -> some View {
        modifier(InsetStripe(color: color, width: width))
    }
}

// MARK: - Separator

/// Hairline gradient divider that fades at both ends — the homepage's
/// `.hairline` utility. Avoids the heavy "rule" feeling of a solid 1pt
/// line by tapering to transparent at the edges.
public struct Separator: View {
    public let color: Color
    public let height: CGFloat

    public init(color: Color = Stroke.faint, height: CGFloat = 1) {
        self.color = color
        self.height = height
    }

    public var body: some View {
        LinearGradient(
            colors: [.clear, color, .clear],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: height)
    }
}

// MARK: - TopBand
//
// The single, universal top row that every Scope-themed page renders
// at the very top of its detail column. Locks four things across all
// pages so the layout reads as one consistent shell:
//
// 1. 44pt vertical band height (matches the sidebar wordmark band).
// 2. Title baseline pinned to a constant Y from the top of the band,
//    so the bottoms of TALKIE (sidebar) and "Today" / "Drafts" / etc.
//    sit on exactly the same horizontal line regardless of font.
// 3. 32pt horizontal inset (matches every page's content grid).
// 4. Optional right-side chrome and trailing accessory slot — same
//    treatment everywhere (uppercase mono caption, hairline icon button
//    if used).
//
// Editorial pages (Home, Stats) may still render a larger in-page
// hero below — but the *top row* is owned by this band so the cross-
// column alignment with the wordmark is invariant.

/// Shared layout constants for the universal top band. Pinned here so
/// the sidebar wordmark and every page's title pull from the same
/// numbers — change them once and the whole shell moves together.
public enum TopBandLayout {
    /// 44pt — matches the sidebar wordmark frame.
    public static let height: CGFloat = 44
    /// 32pt — matches the standardized page horizontal padding. Must
    /// stay in lock-step with each Scope page's content `.padding`
    /// (Home, Drafts, Notes, etc. all use 32pt) so the band title
    /// aligns flush with the body beneath it. Earlier attempts to
    /// widen the title-to-pill gap by bumping this to 48pt broke that
    /// alignment and made the page read as "chrome misaligned" /
    /// non-Scope. If the title needs more room from the centered
    /// chrome pill, push the pill or the title individually — don't
    /// reach for this constant.
    public static let horizontalPadding: CGFloat = 32
    /// 30pt — vertical position of the text baseline measured from the
    /// top of the band. The wordmark anchors to the same value so the
    /// bottoms of the two glyph rows align across columns.
    public static let baselineFromTop: CGFloat = 30
    /// 7pt — top inset applied above the page-title band. Locked to
    /// `SidebarLayout.headerTopPadding` so the page title, sidebar
    /// wordmark, and the persistent GlobalActionBar overlay (also at
    /// `.padding(.top, 7)`) share one horizontal rail across the window.
    public static let topInset: CGFloat = 4
    /// 40pt — the slim toolbar row the band became once the window's
    /// page header took over the title.
    public static let toolbarHeight: CGFloat = 40
}

public struct TopBand<Trailing: View>: View {
    public let title: String
    public let titleWeight: Font.Weight
    public let breadcrumb: String?
    /// Quiet serif byline after the title — the draft slug, the open
    /// document's name. Unlike `breadcrumb` it carries no chevron and is
    /// not italic: it names the thing on the page rather than a filter.
    public let subtitle: String?
    public let chrome: String?
    public let horizontalPadding: CGFloat
    public let showsTitle: Bool
    private let trailing: () -> Trailing

    public init(
        title: String,
        titleWeight: Font.Weight = .regular,
        breadcrumb: String? = nil,
        subtitle: String? = nil,
        chrome: String? = nil,
        horizontalPadding: CGFloat = TopBandLayout.horizontalPadding,
        showsTitle: Bool = false,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.showsTitle = showsTitle
        self.titleWeight = titleWeight
        self.breadcrumb = breadcrumb
        self.subtitle = subtitle
        self.chrome = chrome
        self.horizontalPadding = horizontalPadding
        self.trailing = trailing
    }

    /// The window's page header already names the page, so the band no
    /// longer repeats it: it is a slim toolbar row for what the page adds
    /// (the open document, a count, the page's own controls). `showsTitle`
    /// keeps the title for surfaces presented outside the shell, like sheets.
    private var hasContent: Bool {
        showsTitle
            || !(breadcrumb ?? "").isEmpty
            || !(subtitle ?? "").isEmpty
            || !(chrome ?? "").isEmpty
            || Trailing.self != EmptyView.self
    }

    public var body: some View {
        if hasContent {
            HStack(alignment: .center, spacing: 10) {
                if showsTitle {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Ink.primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if let breadcrumb, !breadcrumb.isEmpty {
                    Text(breadcrumb)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Ink.primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Ink.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if let chrome, !chrome.isEmpty {
                    Text(chrome)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Ink.faint)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                trailing()
            }
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: .infinity, minHeight: TopBandLayout.toolbarHeight, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Stroke.faint)
                    .frame(height: 0.5)
            }
        }
    }
}

public extension TopBand where Trailing == EmptyView {
    /// Convenience initializer for bands with no trailing accessory.
    init(
        title: String,
        titleWeight: Font.Weight = .regular,
        breadcrumb: String? = nil,
        subtitle: String? = nil,
        chrome: String? = nil,
        horizontalPadding: CGFloat = TopBandLayout.horizontalPadding,
        showsTitle: Bool = false
    ) {
        self.init(
            title: title,
            titleWeight: titleWeight,
            breadcrumb: breadcrumb,
            subtitle: subtitle,
            chrome: chrome,
            horizontalPadding: horizontalPadding,
            showsTitle: showsTitle,
            trailing: { EmptyView() }
        )
    }
}

// MARK: - SignalPath

/// Two-node connector with a glowing gradient arrow — the homepage's
/// `SecurityArrow` pattern. Used between architecture diagram nodes.
public struct SignalPath: View {
    public let color: Color
    public let width: CGFloat

    public init(color: Color = Accent.solid, width: CGFloat = 40) {
        self.color = color
        self.width = width
    }

    public var body: some View {
        LinearGradient(
            colors: [color.opacity(0.10), color, color.opacity(0.10)],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: width, height: 1)
        .shadow(color: color.opacity(0.35), radius: 3)
    }
}
