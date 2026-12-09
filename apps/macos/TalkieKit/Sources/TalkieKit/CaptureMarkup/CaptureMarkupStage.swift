//
//  CaptureMarkupStage.swift
//  TalkieKit
//
//  Shot Editor presentation: the backdrop and device frame a capture is
//  dressed in before export. See docs/specs/tlk-021-capture-markup.md
//  § Shot Editor.
//

import Foundation

/// How a capture is *presented* — as distinct from how it is *annotated*.
///
/// A document without a stage is a plain markup sidecar: the source image
/// is the canvas and layers draw straight onto it, exactly as before this
/// type existed. A document *with* a stage composes instead — the image is
/// inset into a device frame which sits on a backdrop, and the whole
/// composition is what gets exported.
///
/// That distinction is the reason this is one optional field rather than
/// several: `stage == nil` is the single branch both the web bay and the
/// headless renderer take to decide which of the two jobs they are doing.
/// Separate optional `backdrop` / `frame` fields would admit a
/// half-dressed state that neither renderer has a sensible answer for.
///
/// **Layer coordinates are unaffected.** Layer frames and points stay
/// normalized against the source image (or `viewport` when present), not
/// against the composed stage. Dressing a capture never rewrites its
/// annotations, and removing the stage leaves them where they were.
public struct CaptureMarkupStage: Codable, Sendable, Equatable {
    /// Aspect of the composed canvas: `"source"` | `"16x9"` | `"1x1"` | `"9x16"`.
    /// `"source"` means the canvas follows the capture's own aspect.
    ///
    /// A plain `String` rather than an enum, matching the style-preset
    /// fields on `CaptureMarkupLayer`: an unknown value from a newer
    /// editor should fall back to `"source"` in the renderer, not fail the
    /// whole document's decode.
    public var ratio: String

    public var backdrop: CaptureMarkupBackdrop

    public var frame: CaptureMarkupFrame

    /// Polished export default — macOS daylight desktop, soft shadow, hairline.
    public static var polishedDefault: CaptureMarkupStage {
        CaptureMarkupStage(
            ratio: "source",
            backdrop: CaptureMarkupBackdrop(preset: "deskLight"),
            frame: CaptureMarkupFrame()
        )
    }

    public init(
        ratio: String = "source",
        backdrop: CaptureMarkupBackdrop = .init(),
        frame: CaptureMarkupFrame = .init()
    ) {
        self.ratio = ratio
        self.backdrop = backdrop
        self.frame = frame
    }

    /// Numeric aspect for `ratio`, or nil for `"source"` / an unknown value —
    /// in both cases the caller falls back to the capture's own aspect.
    public var aspect: Double? {
        switch ratio {
        case "16x9": return 16.0 / 9.0
        case "1x1": return 1.0
        case "9x16": return 9.0 / 16.0
        default: return nil
        }
    }
}

/// The surface the framed capture sits on.
public struct CaptureMarkupBackdrop: Codable, Sendable, Equatable {
    /// Preset key from `CaptureMarkupBackdropPreset.all`, or `"custom"`.
    public var preset: String

    /// The preset's resolved CSS background, persisted with the document.
    ///
    /// This follows the precedent set by the label colour fields on
    /// `CaptureMarkupLayer`: write the resolved value so every renderer
    /// stays in lockstep without needing to carry the preset table. A
    /// sidecar written today still exports identically after the table is
    /// re-tuned, and a renderer that has never heard of a new preset can
    /// still draw it.
    ///
    /// Nil means no backdrop — the composition exports with a transparent
    /// (or flattened, per export settings) surface.
    public var css: String?

    /// Solid fill for the `"custom"` preset, as `#rrggbb`. The user-defined
    /// canvas background: renderers paint this instead of the preset table,
    /// so the key alone ("custom") is deliberately not drawable.
    public var color: String?

    public init(preset: String = "none", css: String? = nil, color: String? = nil) {
        self.preset = preset
        self.css = css
        self.color = color
    }

    /// Backdrop for a known preset key, resolving its CSS from the table.
    public init(preset key: String) {
        if let known = CaptureMarkupBackdropPreset.preset(for: key) {
            self.init(preset: known.key, css: known.css)
        } else {
            self.init(preset: key, css: nil)
        }
    }

    /// A user-defined solid canvas background.
    public static func custom(_ hex: String) -> CaptureMarkupBackdrop {
        CaptureMarkupBackdrop(preset: "custom", css: hex, color: hex)
    }

    /// True when this backdrop is deliberately empty — the transparent
    /// preset. Export honours the alpha channel here (except in JPG).
    public var isTransparent: Bool {
        guard preset != "none" else { return true }
        if preset == "custom" { return color == nil }
        return css == nil
    }
}

/// The device frame drawn around the capture on the backdrop.
///
/// Ranges are the ones the Shot Editor's controls expose; renderers should
/// clamp rather than reject, so a hand-edited sidecar cannot produce an
/// undrawable frame.
public struct CaptureMarkupFrame: Codable, Sendable, Equatable {
    /// Gap between the backdrop edge and the frame, as a percentage of the
    /// stage's width. Editor range 0…14.
    public var inset: Double

    /// Frame corner radius, in stage points. Editor range 0…24.
    public var radius: Double

    /// Y-axis rotation in degrees. Editor range -14…14.
    ///
    /// X-axis rotation is *derived*, not stored: `abs(tilt) / 4`. Both
    /// renderers must apply the same derivation or a tilted export will not
    /// match its preview — see `tiltRotationX`.
    public var tilt: Double

    /// `"none"` | `"soft"` | `"deep"`.
    public var shadow: String

    /// `"off"` | `"hairline"` | `"light"`.
    public var border: String

    /// Window chrome drawn above the capture: `"none"` | `"light"` | `"dark"`.
    /// Light/Dark paint a 22px title bar with traffic lights (see `stage.js`).
    public var chrome: String

    public init(
        inset: Double = 6,
        radius: Double = 8,
        tilt: Double = 0,
        shadow: String = "soft",
        border: String = "hairline",
        chrome: String = "none"
    ) {
        self.inset = inset
        self.radius = radius
        self.tilt = tilt
        self.shadow = shadow
        self.border = border
        self.chrome = chrome
    }

    /// Derived X-axis rotation that accompanies `tilt`. Single definition so
    /// the web bay and the headless exporter cannot drift.
    public var tiltRotationX: Double { abs(tilt) / 4 }

    /// True when the frame is doing nothing visible and can be skipped.
    public var isFlat: Bool {
        inset == 0 && radius == 0 && tilt == 0
            && shadow == "none" && border == "off" && chrome == "none"
    }
}

/// The canonical backdrop table.
///
/// Swift owns this list because the Shot Editor's swatch grid is native
/// chrome. The web bay never reads it — it is handed resolved CSS on the
/// document — which is what keeps one table from becoming two.
public struct CaptureMarkupBackdropPreset: Sendable, Equatable, Identifiable {
    /// Swatch grouping in the inspector.
    public enum Group: String, Sendable, CaseIterable {
        case gradient = "Gradient"
        case wallpaper = "Wallpaper"
        case desktop = "Desktop"
        case none = "None"
    }

    public let key: String
    public let name: String
    public let group: Group
    /// CSS background value. Empty for the transparent preset.
    public let css: String

    public var id: String { key }

    public static func preset(for key: String) -> CaptureMarkupBackdropPreset? {
        all.first { $0.key == key }
    }

    public static func presets(in group: Group) -> [CaptureMarkupBackdropPreset] {
        all.filter { $0.group == group }
    }

    public static let all: [CaptureMarkupBackdropPreset] = [
        .init(key: "dusk", name: "Dusk", group: .gradient,
              css: "linear-gradient(135deg,#2b1b3d 0%,#7a3b5c 55%,#c9743f 100%)"),
        .init(key: "sage", name: "Sage", group: .gradient,
              css: "linear-gradient(160deg,#e8e3d2 0%,#9db39a 58%,#4f6d58 100%)"),
        .init(key: "ink", name: "Ink", group: .gradient,
              css: "linear-gradient(180deg,#0e1118 0%,#25313f 100%)"),
        .init(key: "clay", name: "Clay", group: .gradient,
              css: "linear-gradient(140deg,#f4e6d3 0%,#d99a6c 58%,#a35b3b 100%)"),
        .init(key: "aurora", name: "Aurora", group: .wallpaper,
              css: "radial-gradient(60% 80% at 18% 22%, #3ad6c0 0%, rgba(58,214,192,0) 62%), radial-gradient(70% 70% at 82% 28%, #7b5cff 0%, rgba(123,92,255,0) 60%), radial-gradient(90% 60% at 50% 110%, #1b2a6b 0%, rgba(27,42,107,0) 70%), #0b0e1c"),
        .init(key: "ember", name: "Ember", group: .wallpaper,
              css: "radial-gradient(55% 70% at 78% 18%, #ff8a4c 0%, rgba(255,138,76,0) 60%), radial-gradient(70% 80% at 22% 70%, #b5421c 0%, rgba(181,66,28,0) 62%), #1a0f0c"),
        .init(key: "meadow", name: "Meadow", group: .wallpaper,
              css: "radial-gradient(60% 70% at 25% 25%, #7fd08a 0%, rgba(127,208,138,0) 60%), radial-gradient(65% 75% at 80% 75%, #1f7a4c 0%, rgba(31,122,76,0) 62%), #0a1a14"),
        .init(key: "dune", name: "Dune", group: .wallpaper,
              css: "radial-gradient(70% 70% at 30% 20%, #f6dfae 0%, rgba(246,223,174,0) 62%), radial-gradient(70% 70% at 75% 80%, #c47d1c 0%, rgba(196,125,28,0) 60%), #4a3315"),
        // CSS is a swatch/DOM hint. The web compositor paints a real macOS
        // menu bar + dock on top of this wallpaper (`stage.js` `{ desktop }`).
        .init(key: "deskLight", name: "macOS · Day", group: .desktop,
              css: "linear-gradient(rgba(246,248,252,0.92) 0 18%, rgba(246,248,252,0) 18%), radial-gradient(55% 50% at 78% 8%, #ffe9b8 0%, rgba(255,233,184,0) 62%), radial-gradient(50% 40% at 18% 70%, rgba(196,214,150,0.8) 0%, rgba(196,214,150,0) 70%), linear-gradient(180deg,#7fb7e8 0%,#d4e5f0 42%,#e4d0aa 100%)"),
        .init(key: "deskDark", name: "macOS · Night", group: .desktop,
              css: "linear-gradient(rgba(18,20,28,0.92) 0 18%, rgba(18,20,28,0) 18%), radial-gradient(55% 50% at 78% 12%, #3a4e8c 0%, rgba(58,78,140,0) 62%), radial-gradient(50% 45% at 20% 78%, #4a2a6a 0%, rgba(74,42,106,0) 65%), linear-gradient(180deg,#0b1020 0%,#151b2e 55%,#1a1428 100%)"),
        .init(key: "none", name: "Transparent", group: .none, css: ""),
    ]
}
