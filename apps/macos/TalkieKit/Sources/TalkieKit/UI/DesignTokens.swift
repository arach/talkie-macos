//
//  DesignTokens.swift
//  TalkieKit
//
//  Oscilloscope / lab-instrument design tokens, re-grounded on
//  usetalkie.com's cool `modern` + `slate` chassis for light mode
//  and its universal `html.dark` chassis as the reference for
//  panel surfaces. Additive: lives alongside TalkieTheme /
//  MidnightSurface, doesn't replace either. The tokens share the
//  Porcelain family's off-white chassis, navy bays, and amber
//  signal so the default desktop and mobile products read as one system.
//
//  2026-09-06: the light ink ladder, hairlines, and secondary chrome moved
//  from navy-tinted slate to neutral graphite (anchored on the agent bay's
//  `porcelain` scheme). Cobalt is the only blue left on the page, and it
//  is spent on marks and lines — never on area washes.
//

import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

// MARK: - Hex helper

public extension Color {
    /// Build a Color from a 6-digit hex string. No validation — this is
    /// an internal token helper, the strings are checked at write time.
    static func hex(_ hex: String) -> Color {
        var rgb: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&rgb)
        let r = Double((rgb & 0xFF0000) >> 16) / 255
        let g = Double((rgb & 0x00FF00) >> 8) / 255
        let b = Double( rgb & 0x0000FF) / 255
        return Color(red: r, green: g, blue: b)
    }
}

private extension Color {
    static func adaptive(light lightHex: String, dark darkHex: String) -> Color {
        adaptive(key: "", light: lightHex, dark: darkHex)
    }

    /// Adaptive color that consults `TokenOverrides` for `key` on every
    /// resolve, falling back to the baked-in hexes.
    static func adaptive(key: String, light lightHex: String, dark darkHex: String) -> Color {
        #if canImport(AppKit)
        return Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let resolved: NSColor
            if let override = NSColor.tokenOverride(key: key, isDark: isDark) {
                resolved = override.color
            } else {
                resolved = NSColor(tokenHex: isDark ? darkHex : lightHex)
            }
            // Window transparency: page planes let the desktop through.
            if TokenOverrides.planeKeys.contains(key) {
                let planeAlpha = TokenOverrides.planeAlpha
                if planeAlpha < 1 {
                    return resolved.withAlphaComponent(resolved.alphaComponent * planeAlpha)
                }
            }
            return resolved
        }))
        #else
        return Color.hex(lightHex)
        #endif
    }

    static func adaptive(
        light lightHex: String, lightAlpha: Double,
        dark darkHex: String, darkAlpha: Double
    ) -> Color {
        adaptive(key: "", light: lightHex, lightAlpha: lightAlpha, dark: darkHex, darkAlpha: darkAlpha)
    }

    /// Adaptive color where each mode carries its own hue AND alpha. Used for
    /// hairlines/edges so dark mode can run a lighter, slightly stronger line
    /// while light mode stays crisp against the porcelain chassis. An override
    /// without an alpha byte keeps the token's alpha; one with it wins outright.
    static func adaptive(
        key: String,
        light lightHex: String, lightAlpha: Double,
        dark darkHex: String, darkAlpha: Double
    ) -> Color {
        #if canImport(AppKit)
        return Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let alpha = isDark ? darkAlpha : lightAlpha
            if let override = NSColor.tokenOverride(key: key, isDark: isDark) {
                return override.explicitAlpha ? override.color : override.color.withAlphaComponent(alpha)
            }
            return isDark
                ? NSColor(tokenHex: darkHex).withAlphaComponent(darkAlpha)
                : NSColor(tokenHex: lightHex).withAlphaComponent(lightAlpha)
        }))
        #else
        return Color.hex(lightHex).opacity(lightAlpha)
        #endif
    }
}

#if canImport(AppKit)
private extension NSColor {
    convenience init(tokenHex hex: String) {
        var rgb: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&rgb)
        self.init(
            srgbRed: CGFloat((rgb & 0xFF0000) >> 16) / 255,
            green: CGFloat((rgb & 0x00FF00) >> 8) / 255,
            blue: CGFloat(rgb & 0x0000FF) / 255,
            alpha: 1
        )
    }
}
#endif

// MARK: - Live token overrides

/// Live override table for the Scope palette. The app's `ThemeOverlayStore`
/// fills it from the `scope` block of theme-overlay.json; every adaptive token
/// in this file consults it inside its dynamic color provider, so an override
/// takes effect on the next resolve — no call-site changes, no rebuild.
///
/// Keys are dotted token names (`ink.primary`, `edge.normal`, `brass.solid`).
/// Values are hex strings per appearance — `RRGGBB` keeps the token's own
/// alpha, `RRGGBBAA` replaces it. `knownKeys` is the accepted vocabulary.
public enum TokenOverrides {
    public struct Value: Equatable, Sendable {
        public var light: String
        public var dark: String
        public init(light: String, dark: String) {
            self.light = light
            self.dark = dark
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var table: [String: Value] = [:]

    /// Replace the whole table. Pass an empty dictionary to revert to stock.
    public static func set(_ overrides: [String: Value]) {
        lock.lock(); defer { lock.unlock() }
        table = overrides
    }

    public static func value(for key: String) -> Value? {
        lock.lock(); defer { lock.unlock() }
        return table[key]
    }

    public static var isEmpty: Bool {
        lock.lock(); defer { lock.unlock() }
        return table.isEmpty
    }

    /// Alpha multiplier for the page planes (`planeKeys`). The app sets it
    /// from the overlay's window opacity so Scope canvases let the desktop
    /// show through along with the Theme's own background slots. 1 = solid.
    nonisolated(unsafe) private static var planeAlphaValue: Double = 1

    public static var planeAlpha: Double {
        lock.lock(); defer { lock.unlock() }
        return planeAlphaValue
    }

    public static func setPlaneAlpha(_ alpha: Double) {
        lock.lock(); defer { lock.unlock() }
        planeAlphaValue = min(1, max(0, alpha))
    }

    /// Tokens that paint the window-filling page planes. Raised panels
    /// (`canvas.pane`, `canvas.surface`) stay solid on purpose.
    public static let planeKeys: Set<String> = ["canvas.canvas", "canvas.canvasAlt"]

    /// Every token key that reads the table.
    public static let knownKeys: [String] = [
        "canvas.canvas",
        "canvas.canvasAlt",
        "canvas.pane",
        "canvas.paneHover",
        "canvas.surface",
        "canvas.canvasOverlay",
        "ink.primary",
        "ink.dim",
        "ink.muted",
        "ink.faint",
        "ink.subtle",
        "edge.strong",
        "edge.normal",
        "edge.faint",
        "edge.subtle",
        "trace.solid",
        "trace.glow",
        "trace.dim",
        "trace.faint",
        "ember.solid",
        "ember.text",
        "danger.solid", "ok.solid",
        "danger.text",
        "kind.memo",
        "kind.dict",
        "kind.note",
        "kind.capture",
        "panel.bg",
        "panel.bgAlt",
        "panel.bgDeep",
        "panel.ink",
        "panel.inkDim",
        "panel.inkMuted",
        "panel.inkFaint",
        "panel.inkSubtle",
        "panel.trace",
    ]
}

#if canImport(AppKit)
private extension NSColor {
    /// Parses an override hex (`RRGGBB` / `RRGGBBAA`, leading `#` optional).
    /// `explicitAlpha` is true when the value carried its own alpha byte.
    static func tokenOverride(_ raw: String) -> (color: NSColor, explicitAlpha: Bool)? {
        var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
        if hex.count == 8 {
            let color = NSColor(
                srgbRed: CGFloat((v >> 24) & 0xFF) / 255,
                green: CGFloat((v >> 16) & 0xFF) / 255,
                blue: CGFloat((v >> 8) & 0xFF) / 255,
                alpha: CGFloat(v & 0xFF) / 255
            )
            return (color, true)
        }
        return (NSColor(tokenHex: hex), false)
    }

    static func tokenOverride(key: String, isDark: Bool) -> (color: NSColor, explicitAlpha: Bool)? {
        guard !key.isEmpty, let value = TokenOverrides.value(for: key) else { return nil }
        return tokenOverride(isDark ? value.dark : value.light)
    }
}
#endif


// MARK: - Surfaces

/// Page-level surfaces. Cool-neutral chassis: near-white with the
/// merest blue undertone, no warm/cream bias. Sourced from the
/// website's `modern` + `slate` variants.
///
/// The earlier cream-paper warmth read as loud and dated in dense
/// app contexts (lists, sidebars, packed panels). The cooler ladder
/// keeps the "off-white instrument cover" feel without the
/// parchment heat.
public enum Surface {
    /// Primary page background — cool-gray page substrate from the
    /// 2026-05-21 Scope canon. Frosted instrument case; never blue.
    ///
    /// Dark mode: the deepest step of the ladder. The rest of the
    /// surface ladder (bay → card → pane → hover) is now spaced in
    /// clear, even luminance steps ABOVE this page so cards and panels
    /// read as lifted instrument surfaces rather than black-on-black.
    /// A faint blue-over-red cast keeps the gunmetal feel; never a
    /// saturated blue.
    public static let canvas = Color.adaptive(key: "canvas.canvas", light: "FAFBFC", dark: "121212")
    /// "Bay" — sidebar / embedded structural surface. Lifted a clear
    /// step above the page so the sidebar reads as its own bay, no
    /// yellow. Mapped to `tacticalBackgroundSecondary` in SettingsManager.
    public static let canvasAlt = Color.adaptive(key: "canvas.canvasAlt", light: "F3F4F6", dark: "171717")
    /// Raised Home panel — mirrors Studio's `SCOPE.pane` in light mode
    /// and uses an opaque gunmetal pane in dark mode. Sits above the
    /// card surface so raised panels visibly separate from the page.
    public static let pane = Color.adaptive(key: "canvas.pane", light: "FFFFFF", dark: "242424")
    /// Hover lift for pane-backed rows and cards — top of the ladder.
    public static let paneHover = Color.adaptive(key: "canvas.paneHover", light: "F4F6F8", dark: "2A2A2A")
    /// Card surface — cool neutral pane lift / mild emphasis. Now a
    /// genuine lift above canvas + bay so list cards stop sinking into
    /// the page (the old value read a touch darker than the bay).
    public static let surface = Color.adaptive(key: "canvas.surface", light: "FFFFFF", dark: "1C1C1C")
    /// 85% canvas — for floating overlays / pill chrome.
    public static let canvasOverlay = Color.adaptive(key: "canvas.canvasOverlay", light: "FAFBFC", dark: "121212").opacity(0.85)
}

// MARK: - Ink (text)

/// Text hierarchy. 5 levels, each a step darker/grayer than the next.
/// Neutral graphite ladder in light mode — no blue cast, no warm
/// undertone — matching the agent bay's `porcelain` scheme so the page
/// and the bay read as one chassis. Dark mode keeps its cool-white steps
/// against the navy bays.
public enum Ink {
    /// Headline / primary text. Graphite near-black.
    public static let primary  = Color.adaptive(key: "ink.primary", light: "1B1F23", dark: "F5F5F5")
    /// Subheadline / body lead.
    public static let dim      = Color.adaptive(key: "ink.dim", light: "2F343A", dark: "DADADA")
    /// Body / paragraph — neutral graphite.
    public static let muted    = Color.adaptive(key: "ink.muted", light: "5C6168", dark: "B0B0B0")
    /// Secondary / captions — neutral mid. Dark step lifted slightly and
    /// de-browned so captions stay legible against the lifted card ladder
    /// without climbing into body-text territory.
    public static let faint    = Color.adaptive(key: "ink.faint", light: "787D84", dark: "8C8C8C")
    /// Tertiary / metadata — neutral light. Dark step lifted just enough
    /// that timestamps/counts read as present-but-quiet rather than lost.
    public static let subtle   = Color.adaptive(key: "ink.subtle", light: "9A9FA6", dark: "6E6E6E")

    /// Neutral selection wash — the fill under a selected row or card.
    /// Selection is announced by the accent bar or dot; the wash only
    /// grounds it, so it stays ink-gray and never tints the page blue.
    public static let wash       = primary.opacity(0.05)
    /// Neutral hover wash — one step quieter than `wash`.
    public static let washSubtle = primary.opacity(0.035)
}

// MARK: - Edges (hairlines)

/// Hairline opacities relative to the ink color. 4 levels matching the
/// homepage edge-* tokens. Derived from the neutral graphite base so
/// hairlines carry neither warm-brown nor navy tint.
///
/// Light mode runs one step stronger than the homepage values. The
/// porcelain chassis put the card fill (`FFFFFF`) within ~2% luminance
/// of the page (`FAFBFC`), so the edge — not the fill — is what tells
/// the eye where a card stops. At the old alphas the outline dissolved
/// into the paper and cards read as flat regions of the page.
public enum Stroke {
    // Dark mode runs the cool-white line one step stronger so edges remain
    // visible against the navy surface ladder without competing with the accent.
    private static let lightBase = "14181C"
    private static let darkBase  = "E0E0E0"

    /// 44% — strong, framed cards.
    public static let strong  = Color.adaptive(key: "edge.strong", light: lightBase, lightAlpha: 0.44, dark: darkBase, darkAlpha: 0.32)
    /// 32% — default card / row border.
    public static let normal  = Color.adaptive(key: "edge.normal", light: lightBase, lightAlpha: 0.32, dark: darkBase, darkAlpha: 0.22)
    /// 22% — section divider.
    public static let faint   = Color.adaptive(key: "edge.faint", light: lightBase, lightAlpha: 0.22, dark: darkBase, darkAlpha: 0.16)
    /// 13% — graticule lines, ultra-subtle dividers.
    public static let subtle  = Color.adaptive(key: "edge.subtle", light: lightBase, lightAlpha: 0.13, dark: darkBase, darkAlpha: 0.10)
}

// MARK: - Scope Rule — reusable hairline view
//
// Single source of truth for divider rendering across Scope surfaces.
// Calibrated to render visibly on porcelain panels. Replaces hand-rolled
// `Rectangle().fill(opacity).frame(height: 0.5)` cocktails, which
// disappeared on translucent backgrounds.
//
// The role names below map to specific visual values. Call sites use
// the role; the visual tuning happens here in one place. The role
// vocabulary is intentional — each one names where it belongs, not how
// loud it is.
//
//   .section      — strong inner break. Under panel titles, before
//                   footer links, between major subsections.
//   .row          — divider between peer rows in a list. The default.
//   .subtle       — tertiary separation where the rhythm carries the
//                   weight and the rule is just a whisper.
//   .action       — accent-tinted rule for action contexts. The
//                   selection marker under an active tab,
//                   the leading edge of a primary-action row.
//
// For card outer borders (rounded rectangles), use the
// `.cardBorder()` View modifier defined below — that's a stroke,
// not a rule, and has its own role on the page.
public struct SectionRule: View {

    public enum Role {
        case section
        case row
        case subtle
        case action
    }

    public enum Axis { case horizontal, vertical }

    private let role: Role
    private let axis: Axis
    @Environment(\.displayScale) private var displayScale

    public init(_ role: Role = .row, axis: Axis = .horizontal) {
        self.role = role
        self.axis = axis
    }

    public var body: some View {
        Rectangle()
            .fill(color)
            .frame(
                width: axis == .vertical ? thickness : nil,
                height: axis == .horizontal ? thickness : nil
            )
    }

    private var color: Color {
        switch role {
        // Porcelain hairlines (2026-10-05): one device pixel at these
        // weights reads as a line, not a rule. Was 22 / 16 / 10.
        case .section: return Ink.primary.opacity(0.10)
        case .row:     return Ink.primary.opacity(0.08)
        case .subtle:  return Ink.primary.opacity(0.06)
        case .action:  return Ink.muted.opacity(0.85)
        }
    }

    private var thickness: CGFloat {
        // Action rules are stronger by their accent color but
        // thinner so they read as a marker, not a heavy bar.
        // Everything else is one device pixel, like HairlineBorder.
        role == .action ? 1.5 : 1 / max(displayScale, 1)
    }
}

// MARK: - Scope Card Border — outer border modifier
//
// For rounded card / panel outer borders. Use instead of hand-rolled
// `.overlay(RoundedRectangle(cornerRadius: r).stroke(opacity, lineWidth: w))`.
// One place to tune card-edge rendering across all surfaces.

public extension View {
    /// Standard outer border for a Scope card or panel container.
    /// Uses the same calibrated cool-ink color family as `SectionRule`.
    func cardBorder(
        cornerRadius: CGFloat = 6,
        emphasis: CardEmphasis = .normal
    ) -> some View {
        self.overlay(HairlineBorder(cornerRadius: cornerRadius, color: emphasis.color))
    }
}

/// One device pixel, drawn inside the shape. A centred 0.5pt stroke
/// straddles a pixel boundary on 1x screens and smears into two grey
/// half-pixels; an inset stroke of 1/scale lands on exactly one.
public struct HairlineBorder: View {
    public let cornerRadius: CGFloat
    public let color: Color
    @Environment(\.displayScale) private var displayScale

    public init(cornerRadius: CGFloat, color: Color) {
        self.cornerRadius = cornerRadius
        self.color = color
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .strokeBorder(color, lineWidth: 1 / max(displayScale, 1))
    }
}

// MARK: - Scope Lift — card elevation
//
// Cards sit flat: the hairline from `cardBorder` is the whole
// edge, the way the agent's `OpsCard` draws it. Shadows stacked on
// every plate read as haze, not depth (retired 2026-10-04).
//
// Floating chrome — popovers, HUD pills, menus — still has to clear
// whatever is underneath it, so it keeps one tight shadow.
//
// Only apply this to views that paint an opaque background. On a
// transparent container the shadow renders behind the text itself.

public enum Lift {
    /// Standard page card — list panes, section panels, strips. Flat.
    case card
    /// Floating chrome that must read clearly off the page —
    /// popovers, HUD pills, menus.
    case floating
    /// The one hero component on a page (Home's Now pane): a hairline
    /// plus a soft two-layer lift. Never more than one per page.
    case raised

    var color: Color {
        switch self {
        case .card:
            return .clear
        case .floating, .raised:
            return .adaptive(light: "14181C", lightAlpha: 0.12, dark: "000000", darkAlpha: 0.36)
        }
    }

    var radius: CGFloat { self == .card ? 0 : 4 }
    var offsetY: CGFloat { self == .card ? 0 : 2 }
}

public extension View {
    /// Raise a filled Scope container off the canvas. Pair with
    /// `cardBorder` — the border draws the plate's edge. Cards
    /// stay flat; only `.floating` casts a shadow.
    @ViewBuilder
    func cardLift(_ level: Lift = .card) -> some View {
        if level == .card {
            self
        } else if level == .raised {
            self
                .shadow(color: .adaptive(light: "14181C", lightAlpha: 0.05, dark: "000000", darkAlpha: 0.30), radius: 1, y: 1)
                .shadow(color: .adaptive(light: "14181C", lightAlpha: 0.06, dark: "000000", darkAlpha: 0.28), radius: 12, y: 8)
        } else {
            self.shadow(color: level.color, radius: level.radius, y: level.offsetY)
        }
    }
}

public enum CardEmphasis {
    /// Default container edge — visible but quiet.
    case normal
    /// Hover or focused state — reads as "this card is alive."
    case strong
    /// Disabled / dimmed state.
    case muted

    public var color: Color {
        switch self {
        case .normal: return Stroke.normal
        case .strong: return Stroke.strong
        case .muted:  return Stroke.subtle
        }
    }
}

// MARK: - Trace (phosphor / signal line)

/// The accent is Talkie's amber, the one branded interaction hue across the
/// light chassis and dark instrument bays. Light runs a deepened step so a
/// white label still reads on a filled control; dark runs the lit step.
public enum Accent {
    /// Solid trace — the active signal.
    public static let solid  = Color.adaptive(key: "trace.solid", light: "C96F22", dark: "F0A462")
    /// Glow halo around active traces.
    public static let glow   = Color.adaptive(key: "trace.glow", light: "C96F22", dark: "F0A462").opacity(0.18)
    /// Dim trace — recently active.
    public static let dim    = Color.adaptive(key: "trace.dim", light: "C96F22", dark: "F0A462").opacity(0.28)
    /// Faint trace — graticule, idle states.
    public static let faint  = Color.adaptive(key: "trace.faint", light: "C96F22", dark: "F0A462").opacity(0.08)
    /// Wash — the quiet fill behind a selected or hovered mark.
    public static let wash   = solid.opacity(0.05)
    /// Text and glyphs on a `solid` fill: white on the light amber, near-black on the dark one.
    public static let onSolid = Color.adaptive(key: "trace.onSolid", light: "FFFFFF", dark: "1B1206")
}

// MARK: - Ember (warm signal — the system acting)

/// The accent's sibling in the same warm family. The accent marks the user's
/// material — selection, primary actions, content traces. Signal marks the
/// system acting: the agent running, a recording in flight, a workflow
/// armed or firing, the console session that is live right now. Promoted
/// from the agent bay's private scheme accents so every "alive" mark on
/// any surface draws from one family. Dosage is marks and lines only —
/// dots, sparklines, state tags — never area fills.
public enum Signal {
    /// Bay-scheme anchors, exposed so `BayScheme` derives its warm accents
    /// from here instead of owning private hexes. Light schemes print the
    /// burnished amber; carbon/dark bays run the hotter lit-phosphor step.
    public static let lightHex = "D49236"
    public static let hotHex   = "EA9233"

    public static let solid = Color.adaptive(key: "ember.solid", light: lightHex, dark: hotHex)
    /// Deepened step for small caps labels (ACTIVE, READY, REC) on the
    /// porcelain canvas — `solid` sits near 2.3:1 there, so it may only
    /// tint marks, never label them. Dark bays keep the phosphor step.
    public static let text  = Color.adaptive(key: "ember.text", light: "8F5D12", dark: hotHex)
    public static let glow  = solid.opacity(0.22)
    public static let dim   = solid.opacity(0.45)
    public static let faint = solid.opacity(0.10)
}

// MARK: - Danger (destructive / broken)

/// The one red on the Scope surfaces. Destructive actions and broken
/// state (a file reference whose target is gone) were two unrelated
/// system reds at two opacities, neither tokenized. `solid` labels,
/// `tint` washes, `edge` outlines — same dosage rule as the other
/// families: marks and lines, never area fills.
/// Healthy / ready state — status dots only, never fills or text.
public enum Positive {
    public static let solid = Color.adaptive(key: "ok.solid", light: "2E9E64", dark: "4CC38A")
}

public enum Danger {
    public static let solid = Color.adaptive(key: "danger.solid", light: "E2545B", dark: "FF6B72")
    /// Deepened step for small caps labels on the porcelain canvas,
    /// where `solid` sits too light to carry text.
    public static let text = Color.adaptive(key: "danger.text", light: "A32D34", dark: "FF6B72")
    public static let tint = solid.opacity(0.10)
    public static let edge = solid.opacity(0.28)
}

// MARK: - Kind tints

/// Per-object-kind stripes — graphite steps, deliberately dormant. Kind
/// coding was considered and rejected; these exist so call sites keep a
/// stable name without introducing a second hue.
public enum KindColor {
    public static let memo = Color.adaptive(key: "kind.memo", light: "4E535B", dark: "4E535B")
    public static let dict = Color.adaptive(key: "kind.dict", light: "5C6168", dark: "5C6168")
    public static let note = Color.adaptive(key: "kind.note", light: "787D84", dark: "787D84")
    public static let capture = Color.adaptive(key: "kind.capture", light: "6B7079", dark: "6B7079")
}

// MARK: - Panel (deep-navy instrument bay on porcelain chassis)

/// Dark navy panels embedded in the porcelain page, like an instrument bay
/// sunk into a brushed console. Cobalt carries the active signal.
public enum DarkPanel {
    public static let bg     = Color.adaptive(key: "panel.bg", light: "1C1C1C", dark: "1C1C1C")
    /// Panel background — deeper recess for stat tiles and nested controls.
    public static let bgAlt  = Color.adaptive(key: "panel.bgAlt", light: "171717", dark: "171717")
    /// Panel background — deepest recess (most-inset surfaces).
    public static let bgDeep = Color.adaptive(key: "panel.bgDeep", light: "0C0C0C", dark: "0C0C0C")

    /// Panel text — cool off-white against the dark.
    public static let ink       = Color.adaptive(key: "panel.ink", light: "F5F5F5", dark: "F5F5F5")
    public static let inkDim    = Color.adaptive(key: "panel.inkDim", light: "DADADA", dark: "DADADA")
    public static let inkMuted  = Color.adaptive(key: "panel.inkMuted", light: "B0B0B0", dark: "B0B0B0")
    public static let inkFaint  = Color.adaptive(key: "panel.inkFaint", light: "8C8C8C", dark: "8C8C8C")
    public static let inkSubtle = Color.adaptive(key: "panel.inkSubtle", light: "6E6E6E", dark: "6E6E6E")

    /// Amber signal trace inside dark panels.
    public static let trace      = Color.adaptive(key: "panel.trace", light: "F0A462", dark: "F0A462")
    public static let traceGlow  = trace.opacity(0.42)
    public static let traceDim   = trace.opacity(0.18)
    public static let traceFaint = trace.opacity(0.08)

    /// Cobalt-tinted edges give panels definition without introducing a
    /// separate chrome color.
    public enum Edge {
        public static let strong = DarkPanel.trace.opacity(0.28)
        public static let normal = DarkPanel.trace.opacity(0.18)
        public static let faint  = DarkPanel.trace.opacity(0.10)
        public static let subtle = DarkPanel.trace.opacity(0.07)
    }

    /// CRT scanline tint (very low alpha — overlay).
    public static let scanline = DarkPanel.trace.opacity(0.02)

    /// Opaque metallic-strip gradient for the panel's TOP control rail
    /// — lit-from-above brushed gunmetal cover. Stops are solid cool
    /// charcoal values (lighter at top, darker into the body) so the
    /// strip fully masks the graticule grid that runs through the rest
    /// of the panel.
    public static let stripTop = LinearGradient(
        stops: [
            .init(color: Color.hex("203653"), location: 0.0),
            .init(color: Color.hex("182A43"), location: 0.35),
            .init(color: Color.hex("101D30"), location: 1.0)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    /// Opaque metallic-strip gradient for the panel's BOTTOM rail —
    /// recessed cool feel: shadow at the top edge, gentle catch-light
    /// at the bottom. Asymmetric with `stripTop` on purpose so the two
    /// rails feel like different physical surfaces (top cover vs.
    /// bottom rail).
    public static let stripBottom = LinearGradient(
        stops: [
            .init(color: Color.hex("0C1726"), location: 0.0),
            .init(color: Color.hex("142238"), location: 0.55),
            .init(color: Color.hex("1B2E49"), location: 1.0)
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

// MARK: - Command Palette (PORCELAIN — light, sharp, instrument)

/// Light cool-gray tokens for the macOS command palette. PORCELAIN family
/// substrate — lifted enough to read as a panel above the (dimmed) app
/// behind it, with crisp dark hairlines and amber accents. Additive to
/// the broader Scope token ladder; stays
/// scoped to the palette so global app theming is untouched.
public enum CommandPaletteColors {
    // Substrate ladder — reconciled to the canonical cool-neutral Scope
    // canvas. The earlier PORCELAIN/PEARL/STEEL hexes carried a faint blue
    // cast that read as a separate surface next to the neutral lists and
    // chrome; these now map 1:1 onto `Surface` so the inspector /
    // command palette sit in the same paper as everything else.
    //   bg      → Surface.surface  (pane / base panel)
    //   bgRaised→ Surface.canvas   (search field, footer, raised lift)
    //   bgSunk  → Surface.canvasAlt (section-header sink)
    public static let bg = Surface.surface          // base panel
    public static let bgRaised = Surface.canvas      // search field, footer
    public static let bgSunk = Surface.canvasAlt     // section header strip

    // Ink ladder — neutral graphite base, matches the `Ink` family
    // (no warm undertone). Same opacity steps as before.
    public static let ink = Ink.primary
    public static let inkFaint = Ink.primary.opacity(0.62)
    public static let inkFainter = Ink.primary.opacity(0.40)
    public static let inkSubtle = Ink.primary.opacity(0.24)

    // Compatibility names; the palette's active signal is amber.
    public static let amber = Accent.solid
    public static let amberFaint = Accent.solid.opacity(0.10)
    public static let amberSoft = Accent.solid.opacity(0.28)
    public static let amberDeep = Ink.dim
    public static let glyphOnAmber = Color.white

    // Rules + edges — cool-neutral 0F1112 base (matches `Stroke`), so
    // hairlines read as the same crisp neutral lines used elsewhere.
    public static let edge = Ink.primary.opacity(0.10)
    public static let edgeStrong = Ink.primary.opacity(0.22)
    public static let rule = Ink.primary.opacity(0.10)
    public static let ruleStrong = Ink.primary.opacity(0.18)
}

// MARK: - Typography presets

/// Caption / instrument-label typography. Mirrors the homepage's
/// `text-[9–10px] uppercase tracking-[0.22–0.26em]` pattern.
///
/// SwiftUI tracking is in points (not em), so we use absolute values
/// at the typical 10pt size. Tracking scales with font size in
/// SwiftUI, which is fine — the visual ratio stays close.
public enum TypeScale {
    // MARK: Display (system UI)
    //
    // Two faces only: SF Pro for words, SF Mono for labels and readouts.
    // Cormorant and JetBrains are retired (2026-10-04) — the agent's
    // system-UI surfaces read sharper, and SF Mono already leaked in
    // wherever a raw `.monospaced` call sat next to JetBrains.
    //
    // `display(size:)` still takes the old Cormorant sizes so existing
    // call sites keep their hierarchy. Cormorant's x-height is ~20%
    // smaller than SF Pro's, so the size is mapped down to the SF size
    // that sets the same visual weight, always to a whole point.

    /// SF Pro at the optical equivalent of a legacy display size.
    public static func display(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: systemSize(forDisplay: size), weight: weight)
    }

    /// Italic display — SF Pro italic.
    public static func displayItalic(size: CGFloat) -> Font {
        .system(size: systemSize(forDisplay: size)).italic()
    }

    /// Legacy Cormorant size → SF Pro size. Small sizes drop one point,
    /// headings scale by 0.82. Whole points only.
    public static func systemSize(forDisplay size: CGFloat) -> CGFloat {
        size <= 14 ? max(size - 1, 9) : (size * 0.82).rounded()
    }

    // MARK: Mono (SF Mono)

    /// SF Mono — the one monospace on every surface.
    public static func mono(size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    // MARK: Ladder
    //
    // Folding into TextRole (TextRole.swift, 2026-11-14). Roles whose
    // value already matches the ladder are aliases now; title, eyebrow,
    // lead, figure, heroCompact, value and code keep their own sizes
    // until the ladder is picked, then fold in Phase 3.
    //
    // The complete type vocabulary for Scope surfaces — two faces,
    // thirteen roles. Views pick a role; nothing on a Scope surface should
    // call `display(size:)`, `mono(size:)` or `.system(size:)` directly.
    // Whole points only.
    //
    // Labels are SF Pro in sentence case (2026-10-05): the small-caps mono
    // eyebrow was the instrument look. Mono is for data only — times,
    // counts, durations, paths.
    //
    //   Display (SF Pro)  hero 28 · heroCompact 22 · title 13m · rowTitle 12 · note 11
    //   Labels (SF Pro)   eyebrow 12m · channel 11 · chrome 11
    //   Data (SF Mono)    value 10 · chromeValue 10 · code 11
    //
    // Fine by default (2026-11-01): medium is the heaviest cut below a
    // stat numeral; hierarchy comes from size and ink, not weight.
    //   Body (SF Pro)     body 12 · caption 11

    /// Bay stat numerals.
    public static var hero: Font { TextRole.display.font() }  // alias: TextRole.display
    public static var heroCompact: Font { .system(size: TextRole.title.spec.size, weight: .regular) }
    /// The lead line on a pane: today's count, a session header.
    public static var lead: Font { .system(size: 17, weight: .medium) }
    /// A standalone figure beside a lead line (streak, total).
    public static var figure: Font { .system(size: 17, weight: .regular).monospacedDigit() }
    /// Panel titles — Meetings, Voice, Content, Workflows, Console.
    public static var title: Font { .system(size: 13, weight: .medium) }
    /// Row titles inside a panel — a meeting, a workflow run, a memo.
    public static var rowTitle: Font { TextRole.rowTitle.font() }  // alias: TextRole.rowTitle
    /// Small copy — excerpts, decisions, readout captions.
    public static var note: Font { TextRole.caption.font() }  // alias: TextRole.caption

    /// Section labels: Agent, Recent, Routines. 12 medium.
    public static var eyebrow: Font { .system(size: 12, weight: .medium) }
    /// Sub-band labels and links: Memos, All memos. 11 regular.
    public static var channel: Font { TextRole.caption.font() }  // alias: TextRole.caption
    /// Metadata labels: words, actions, today. 11 regular.
    public static var chrome:  Font { TextRole.caption.font() }  // alias: TextRole.caption
    /// Readout values beside a label — times, counts. 10 regular mono.
    public static var value: Font { mono(size: 10, weight: .regular) }
    /// Readout values beside chrome — timestamps, durations. 10 regular mono.
    public static var chromeValue: Font { mono(size: 10, weight: .regular) }
    /// Terminal and path text — console lines, glyph markers. 11 regular.
    public static var code: Font { mono(size: 11, weight: .regular) }

    /// Body copy — transcript previews, descriptions, row labels.
    public static var body: Font { .system(size: 12) }
    /// Secondary copy — subtitles, hints.
    public static var caption: Font { .system(size: 11) }


    /// Locale-aware thousands grouping for instrument-bay stat counts.
    public static func statCount(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }
}

// MARK: - Motion

/// Restrained motion that matches the homepage's `transition-all` +
/// `hover:-translate-y-0.5` feel. Snappier than the default sidebar.
public enum Motion {
    /// Tiny lift on hover — 2pt translate.
    public static let hoverLift: CGFloat = 2

    /// Fast snap for hover state changes.
    public static let snap     = Animation.easeOut(duration: 0.18)
    /// Default cross-fade for content swaps.
    public static let crossfade = Animation.easeInOut(duration: 0.22)
    /// Spring for content lift / placement.
    public static let placement = Animation.spring(response: 0.28, dampingFraction: 0.86)
}
