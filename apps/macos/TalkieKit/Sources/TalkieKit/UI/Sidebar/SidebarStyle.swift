//
//  SidebarStyle.swift
//
//  Per-axis style selectors for the sidebar. Each axis is independent so
//  the user can mix-and-match treatments (e.g. Editorial surface +
//  Kinetic icons + default selection). Selectors persist via AppStorage
//  and propagate via the `\.sidebarStyle` environment.
//
//  All defaults keep the current look — so this file is additive and
//  shipping-safe.
//

import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

// MARK: - Axis enums

/// Behind-window material a translucent surface samples the desktop through.
/// The material decides the tint and vibrancy of the blur; the surface's own
/// `blur` amount decides how much of it shows.
public enum SurfaceMaterial: String, CaseIterable, Identifiable, Codable, Sendable {
    case sidebar
    case underWindow
    case window
    case popover
    case hud
    case fullScreen

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .sidebar:     return "Sidebar"
        case .underWindow: return "Under window"
        case .window:      return "Window"
        case .popover:     return "Popover"
        case .hud:         return "HUD"
        case .fullScreen:  return "Full screen"
        }
    }

    #if canImport(AppKit)
    public var nsMaterial: NSVisualEffectView.Material {
        switch self {
        case .sidebar:     return .sidebar
        case .underWindow: return .underWindowBackground
        case .window:      return .windowBackground
        case .popover:     return .popover
        case .hud:         return .hudWindow
        case .fullScreen:  return .fullScreenUI
        }
    }
    #endif
}

public enum SidebarSurfaceStyle: String, CaseIterable, Identifiable {
    case `default`
    case glass
    case editorial

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .default:   return "Base"
        case .glass:     return "Glass"
        case .editorial: return "Print"
        }
    }
}

public enum SidebarIndicatorStyle: String, CaseIterable, Identifiable {
    case `default`
    case glass
    case editorial
    case kinetic
    /// Scope: a full-bleed neutral wash that runs to both sidebar edges,
    /// marked by a flat 2pt accent bar on the leading edge. No radius,
    /// no inset, no border — the row is selected the way a line in a
    /// ledger is.
    case edge

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .default:   return "Base"
        case .glass:     return "Glass"
        case .editorial: return "Stripe"
        case .kinetic:   return "Spring"
        case .edge:      return "Edge"
        }
    }
}

public enum SidebarIconStyle: String, CaseIterable, Identifiable {
    case `default`
    case glass
    case editorial
    case kinetic

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .default:   return "Base"
        case .glass:     return "Bloom"
        case .editorial: return "Quiet"
        case .kinetic:   return "Live"
        }
    }
}

public enum SidebarMotionStyle: String, CaseIterable, Identifiable {
    case `default`
    case editorial
    case kinetic

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .default:   return "Base"
        case .editorial: return "Slow"
        case .kinetic:   return "Spring"
        }
    }

    /// Spring used for selection slide between rows. Tightened so the
    /// click→selection transition reads as snappy and matches the
    /// instant-tracking hover underlay; the old 0.32s default felt
    /// sluggish next to hover.
    public var selectionSlide: Animation {
        switch self {
        case .default:   return .spring(response: 0.20, dampingFraction: 0.85)
        case .editorial: return .spring(response: 0.30, dampingFraction: 0.92)
        case .kinetic:   return .spring(response: 0.22, dampingFraction: 0.72)
        }
    }
}

/// Depth / separation treatment for the sidebar's outer chrome. Sits
/// orthogonal to surface fill — any effect composes with any surface.
///
/// All shipped effects are GPU-cheap (no offscreen renders, no Gaussian
/// blurs). A `.floating` mode with `.shadow()`-based drop shadow was
/// prototyped and dropped because the blur recomputes per frame during
/// divider drag / resize — interacts poorly with the navigation
/// perceived-perf work and isn't worth the cost.
public enum SidebarEffectStyle: String, CaseIterable, Identifiable {
    /// Flush against window edges — no shadow, hairline only. Default.
    case flush
    /// Full-bleed sidebar + a soft gradient bleeds outward from the
    /// trailing edge into the content area. Subtle "lifted" feel.
    case shadowRail
    /// Full-bleed sidebar + an inner top-edge shadow and a soft bottom
    /// drop shadow. Reads as a recessed well.
    case recessed
    /// Codex-style shell: the sidebar sits on the window's chrome plane
    /// and the host insets its content as a rounded card, concentric
    /// with the window corner. The host owns the card (see
    /// `SidebarInsetCard`); the sidebar only drops its separator.
    case inset

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .flush:      return "Flush"
        case .shadowRail: return "Shadow"
        case .recessed:   return "Recessed"
        case .inset:      return "Inset"
        }
    }
}

// MARK: - Bundle

public struct SidebarStyle: Equatable {
    public var surface: SidebarSurfaceStyle
    public var indicator: SidebarIndicatorStyle
    public var icon: SidebarIconStyle
    public var motion: SidebarMotionStyle
    public var effect: SidebarEffectStyle
    /// Opacity of the surface fill itself. Labels and icons are unaffected.
    public var surfaceOpacity: Double
    /// How much the surface gives way to what is behind the window (0 = solid).
    public var translucency: Double
    /// How much of the see-through area is blurred (0 = raw see-through,
    /// 1 = fully blurred material). Only meaningful with translucency > 0.
    public var blur: Double
    /// Material the blur samples through.
    public var material: SurfaceMaterial
    /// Optional color wash laid over the surface, at `tintOpacity`.
    public var tint: Color?
    public var tintOpacity: Double
    public var borderOpacity: Double
    public var borderWidth: CGFloat
    public var labelWeight: Font.Weight

    public init(
        surface: SidebarSurfaceStyle = .default,
        indicator: SidebarIndicatorStyle = .default,
        icon: SidebarIconStyle = .default,
        motion: SidebarMotionStyle = .default,
        effect: SidebarEffectStyle = .flush,
        surfaceOpacity: Double = 1,
        translucency: Double = 0,
        blur: Double = 1,
        material: SurfaceMaterial = .sidebar,
        tint: Color? = nil,
        tintOpacity: Double = 0,
        borderOpacity: Double = 0.12,
        borderWidth: CGFloat = 0.5,
        labelWeight: Font.Weight = .medium
    ) {
        self.surface = surface
        self.indicator = indicator
        self.icon = icon
        self.motion = motion
        self.effect = effect
        self.surfaceOpacity = min(1, max(0, surfaceOpacity))
        self.translucency = min(1, max(0, translucency))
        self.blur = min(1, max(0, blur))
        self.material = material
        self.tint = tint
        self.tintOpacity = min(1, max(0, tintOpacity))
        self.borderOpacity = min(1, max(0, borderOpacity))
        self.borderWidth = min(2, max(0, borderWidth))
        self.labelWeight = labelWeight
    }

    public static let `default` = SidebarStyle()
}

// MARK: - Environment

private struct SidebarTitlebarExtensionKey: EnvironmentKey {
    static let defaultValue = false
}

private struct SidebarStyleKey: EnvironmentKey {
    static let defaultValue: SidebarStyle = .default
}

private struct SidebarTopContentInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

public extension EnvironmentValues {
    /// Chrome clearance supplied by a full-height window host. Only
    /// interactive column content consumes this; the surface keeps full height.
    var sidebarTopContentInset: CGFloat {
        get { self[SidebarTopContentInsetKey.self] }
        set { self[SidebarTopContentInsetKey.self] = newValue }
    }

    /// Extend surfaces behind a transparent native title bar without moving
    /// interactive content outside its safe area.
    var sidebarExtendsIntoTitlebar: Bool {
        get { self[SidebarTitlebarExtensionKey.self] }
        set { self[SidebarTitlebarExtensionKey.self] = newValue }
    }

    var sidebarStyle: SidebarStyle {
        get { self[SidebarStyleKey.self] }
        set { self[SidebarStyleKey.self] = newValue }
    }
}

// MARK: - AppStorage keys

public enum SidebarStyleStorage {
    public static let surfaceKey   = "sidebar.style.surface"
    public static let indicatorKey = "sidebar.style.indicator"
    public static let iconKey      = "sidebar.style.icon"
    public static let motionKey    = "sidebar.style.motion"
    public static let effectKey    = "sidebar.style.effect"
}
