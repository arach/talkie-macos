# Live Theme Control for Agents (macOS Talkie)

Talkie's macOS app hot-reloads its appearance from two files. Any agent that can
write a file can restyle the running app — no rebuild, no restart. Changes apply
within ~250ms of the write.

## The files

Both live in the app's settings directory. The directory depends on the build
variant:

| Build | Directory |
|---|---|
| Dev (`talkie-dev`) | `~/Library/Application Support/Talkie.dev/settings/` |
| Release | `~/Library/Application Support/Talkie/settings/` |
| Demo | Same as Dev. Demo bundles resolve to the `.dev` environment and share `Talkie.dev` storage. |

1. **`theme-overlay.json`** — token-level overrides layered on top of the active
   theme. This is the file to use for "make the background white, thin the
   borders, add a shadow"-style direction. Delete it to revert to stock.
2. **`config.json`** — the declarative settings file. Its `appearance` block
   picks the base theme, light/dark mode, fonts, and accent. External edits are
   also hot-applied.

Implementation: `apps/macos/Talkie/Services/ThemeOverlayStore.swift` (watcher +
model), consumed by `Theme.compute()` in `apps/macos/Talkie/Services/DesignSystem.swift`.
`SettingsManager.applyThemeConfig()` pushes overlay multipliers into the
TalkieKit `CornerRadius` / `BorderWidth` ladders. The watcher starts from
`StartupCoordinator` after the main window is up, not at process launch.

## theme-overlay.json schema

```json
{
  "version": 1,
  "colors": {
    "background": "#FFFFFF",
    "surface2": { "light": "#FFFFFF", "dark": "#1A1A1C" },
    "divider": "#E4E1DC",
    "accent": "#C2410C"
  },
  "borderWidthMultiplier": 0.5,
  "cornerRadiusMultiplier": 1.0,
  "shadow": { "color": "#000000", "opacity": 0.1, "radius": 10, "x": 0, "y": 2 }
}
```

Every field is optional. Omitted fields fall through to the active theme's own
value. Overlay multipliers **replace** the theme's multiplier; they do not
compose with it. Porcelain already uses `cornerRadiusMultiplier` 0.5, so an
overlay of `1.0` restores the full 4/8/12/16/24 pt ladder.

### colors

Each value is either one hex string (`"#RRGGBB"` or `"#RRGGBBAA"`, `#RGB`
accepted, leading `#` optional) used in both light and dark mode, or
`{"light": "...", "dark": "..."}`. If only one of `light`/`dark` is present, the
other side copies it. Unknown keys are ignored with a warning in the log.
Invalid hex does not fail the file: that slot falls through to the theme with
no warning.

`Theme.compute()` applies overlay colors on top of `SettingsManager`'s
`tactical*` / `surface*` tokens. Views that read `Theme.current.<slot>` (or a
semantic alias) pick the override up. Views that read `ScopeCanvas` /
`ScopeAmber` / `SchemeTokens` directly do not.

Settings tabs, action controls, and voice selection retain native macOS control
behavior. Category tabs use the native textured rounded style with the dynamic
system control-face color for the selected bezel, keeping navigation neutral
when the window is active. Routine buttons use the semantic primary tint.
These are control-role choices rather than changes to the app's accent palette.
Preserve the user's appearance and accent preferences.

| Key | Theme slot / aliases | Drives |
|---|---|---|
| `background` | `Theme.current.background` (`ThemedScopeCanvas.canvas`) | Page/window canvas on settings sheets, pending actions, Claude, keyboard help, recording inspector. Distinct from `surfaceBase`: most primary workspaces (Home, Recordings, Console) paint `surfaceBase` instead. |
| `backgroundSecondary` | `Theme.current.backgroundSecondary` | Alternate panes and grouped blocks: settings sections, dictionary cards, logs sidebar, drafts, console footer. Not a dedicated sidebar token. |
| `backgroundTertiary` | `Theme.current.backgroundTertiary` | Nested/inset panels and active-row fills (settings account tiles, console editor chrome, HUD active state). Not the card fill; cards use `surface2`. |
| `foreground` | `Theme.current.foreground`, `textPrimary` | Primary labels and body copy. |
| `foregroundSecondary` | `Theme.current.foregroundSecondary`, `textSecondary`. `textTertiary` is this color at 70% opacity. | Descriptions, secondary labels. |
| `foregroundMuted` | `Theme.current.foregroundMuted`, `textMuted` | Timestamps, metadata, placeholders, captions. |
| `divider` | `Theme.current.divider`; `border` is the same color; `borderSubtle` is divider at 50% opacity | Hairlines, separators, and `cardStyle()` fallback strokes. |
| `accent` | `Theme.current.accent` (`accentOverride`, else `Color.accentColor`) | `Theme.accent` consumers: console selected tabs, chrome pills. Does **not** retint system controls. Control tint follows `config.json` `accentColor` via `.tint(SettingsManager.shared.accentColor.color)`. |
| `surfaceBase` | `Theme.current.surfaceBase`, alias `surface` | Main workspace fill: Home grid, Recordings, Console (non-Porcelain), activity heatmap tooltips. This is the slot that actually paints most primary canvases. |
| `surface1` | `Theme.current.surface1`, alias `surfaceElevated` | Elevated chrome: sidebars, toolbars, console tab rail and buttons, Home search pill, nested inspector bands. Empty heatmap cells also use this. |
| `surface2` | `Theme.current.surface2`, aliases `surfaceCard` and `cardBackground` | Cards and panels. `cardStyle()` uses this as `fallbackFill` (Home widgets, device cards, calendar). |
| `surface3` | `Theme.current.surface3`, alias `cardBackgroundHover` | Highest elevation: tray selection, Home shortcuts hover, popover-like fills. Sparse compared with `surface2`. |
| `surfaceInput` | `Theme.current.surfaceInput` | Search fields and text-entry wells: workflow pickers, AI results search, activity log filter. |
| `surfaceHover` | `Theme.current.surfaceHover` | Pointer-hover fills: console buttons, Home row chrome, stats rows. |
| `surfaceSelected` | `Theme.current.surfaceSelected` | Selected list/step fills. Sparse: mainly workflow library/content selection. Porcelain's stock token is `ScopeAmber.tint`. |
| `surfaceAlternate` | `Theme.current.surfaceAlternate` | Alternating/zebra rows: pending actions, activity log, AI results, debug toolbar. |
| `surfaceWarning` | `Theme.current.surfaceWarning` | Token is wired into `Theme.current`. No view currently reads it, so an overlay here will not be visible until a consumer lands. |
| `surfaceInfo` | `Theme.current.surfaceInfo` | Info/highlight fills: activity drop-target, workflow/AI-results icon wells. |
| `activityHeatmap` | `Theme.current.activityHeatmapColor` | Home activity heatmap cell color (levels 1–4 at increasing opacity). Empty cells use `surface1`. Also exported to in-app HTML as `--activity-color`. |

### scope

The `colors` slots reach views that read `Theme.current`. Porcelain's own
chassis — the `ScopeCanvas` / `ScopeInk` / `ScopeEdge` / `ScopeAmber` /
`ScopeBrass` / `ScopeKind` / `ScopePanel` tokens in TalkieKit — is static and
does not go through `Theme`. The `scope` block retints those directly. Every
adaptive token consults the override table inside its dynamic color provider,
so the change lands on the same ~250ms repaint with no rebuild.

```json
{
  "scope": {
    "ink.primary": "#1B1F23",
    "edge.normal": "#14181C52",
    "signal.solid": { "light": "#2F63D8", "dark": "#78A6FF" }
  }
}
```

Values take the same shapes as `colors`. A 6-digit value keeps the token's
own alpha (so `edge.normal` stays a hairline at its stock opacity); an 8-digit
value replaces the alpha too. Unknown keys log a warning and are ignored.

| Key family | Keys | Drives |
|---|---|---|
| `canvas.*` | `canvas`, `canvasAlt`, `pane`, `paneHover`, `surface`, `canvasOverlay` | Page, sidebar bay, raised panels, cards, hover lift, floating pill chrome. |
| `ink.*` | `primary`, `dim`, `muted`, `faint`, `subtle` | The five-step text ladder. `ScopeInk.wash` / `washSubtle` (neutral selection washes) derive from `primary`. |
| `edge.*` | `strong`, `normal`, `faint`, `subtle` | Hairlines and card borders. Stock light alphas 0.44 / 0.32 / 0.22 / 0.13. |
| `trace.*` | `solid`, `glow`, `dim`, `faint` | Active signal line; `glow`/`dim`/`faint` carry their own alpha. |
| `signal.solid` | — | `ScopeAmber.solid`, the cobalt accent. `tint`, `tintSubtle`, `glow`, `glowStrong` derive from it, so one key retints every hover wash and cobalt mark. |
| `brass.*` | `solid`, `deep` | Secondary chrome: waveform bars, footer links, secondary glyphs. |
| `ember.*` | `solid`, `text` | The warm "system acting" signal (agent RUNNING, live console). `glow`/`dim`/`faint` derive from `solid`. |
| `kind.*` | `memo`, `dict`, `note`, `capture` | Per-kind tints, dormant by design. |
| `panel.*` | `bg`, `bgAlt`, `bgDeep`, `ink`, `inkDim`, `inkMuted`, `inkFaint`, `inkSubtle`, `trace` | The navy instrument bays. `panel.trace` also drives the bay edges and scanline tint. |

Not covered: the agent bay's `SchemeTokens` palettes, the CSS mirrors inside
web views (`markup.css`, `tape.css`, and the markdown preview).

### Sidebar

The optional `sidebar` object controls the app sidebar independently of the
content, labels, and global border ladder:

```json
"sidebar": {
  "opacity": 1.0,
  "translucency": 0.0,
  "blur": 1.0,
  "material": "sidebar",
  "tint": "#FFFFFF",
  "tintOpacity": 0.0,
  "borderOpacity": 0.12,
  "borderWidth": 0.5
}
```

These are the defaults (`tint` has no default; with `tintOpacity` 0 it is
inert). Every value except `borderWidth` is clamped to 0–1; border width is in
points, clamped to 0–2.

- `opacity` — the surface fill only. Labels and icons keep their contrast.
- `translucency` — how much the surface gives way to what is behind the
  window. At 1 the fill is gone.
- `blur` — how much of the see-through area is blurred: 1 is the native
  material only, 0 is clear glass. Clear glass shows the desktop only when the
  window itself is see-through (see `window` below); otherwise it shows the
  window's page plane.
- `material` — which behind-window material the blur samples through. One of
  `sidebar`, `underWindow`, `window`, `popover`, `hud`, `fullScreen`
  (`SurfaceMaterial` in TalkieKit).
- `tint` / `tintOpacity` — a `#RRGGBB` wash laid over the surface.

Reduce Transparency uses an opaque background. Controls: Settings → Appearance
→ Sidebar, or right-click the titlebar sidebar button and choose **Sidebar
appearance…**. Sliders preview while dragging and save on release, without
recreating the workspace. Reset removes only the sidebar override.

### Window

The optional `window` object makes the main window see-through:

```json
"window": {
  "opacity": 1.0,
  "blur": 1.0,
  "material": "underWindow",
  "tint": "#FFFFFF",
  "tintOpacity": 0.0
}
```

- `opacity` — clamped to 0.2–1. Below 1, the Theme's page planes
  (`background`, `backgroundSecondary`, `surfaceBase`, `surface1`) and the
  Scope canvases (`canvas.canvas`, `canvas.canvasAlt`) carry this alpha, and
  the NSWindow drops its own opaque background. Text, cards (`surface2` and
  up), controls, dividers, and raised Scope panes stay solid. A change here
  re-derives `Theme.current` and rebuilds the workspace, like any external
  theme edit.
- `blur`, `material`, `tint`, `tintOpacity` — same meaning as the sidebar's,
  painted behind the page planes. They repaint live and only cost anything
  while `opacity` is below 1.

Reduce Transparency forces a solid window (the file is left alone). Controls:
Settings → Appearance → Window. Opacity applies when the slider is released.
Reset removes only the window override.

### Multipliers

- `borderWidthMultiplier` — scales the TalkieKit `BorderWidth` ladder (thin
  0.5pt / normal 1pt / thick 2pt at 1.0). `0.5` halves every
  `BorderWidth.thin` / `.normal` / `.thick` call. Theme presets currently ship
  border width 1.0, so omitting this field leaves borders at stock.
- `cornerRadiusMultiplier` — scales the TalkieKit `CornerRadius` ladder
  (xs 4 / sm 8 / md 12 / lg 16 / xl 24 at 1.0; semantic aliases `card` = md,
  `cardSmall` = sm, `cardLarge` = lg). `0` squares everything off. Porcelain
  ships 0.5 and Light ships 0.75; the overlay value replaces those.

### shadow

Applies a drop shadow to card surfaces (anything using `cardStyle()` /
`.themeCardShadow()`). Today that is Home cards and widgets, not every rounded
rectangle in the app. No shadow is drawn unless the block is present.
Defaults inside the block: `color` `#000000`, `opacity` 0.15, `radius` 8,
`x`/`y` 0.

## config.json appearance block

Edit the `appearance` object inside `config.json` for base-theme-level changes.
`TalkieSettingsConfiguration.Appearance` is decoded strictly: if the
`appearance` object is present, **every field below is required**. A partial
object (`{ "currentTheme": "talkiePro" }` with nothing else) makes the whole
file invalid. After a successful reload the app rewrites the file with every
key filled in and sorted, so read-modify-write is the safe loop.

`consoleTerminalMode` (`light` / `dark` / `auto`) is **not** in this file. It
lives in UserDefaults only.

```json
{
  "appearance": {
    "accentColor": "system",
    "consoleTerminalFont": "menlo",
    "consoleTerminalFontSize": "regular",
    "consoleTerminalTheme": "graphite",
    "contentFontSize": "medium",
    "contentFontStyle": "system",
    "currentTheme": "scope",
    "detailLevel": "standard",
    "enableGlassEffects": false,
    "mode": "system",
    "settingsAudience": "simple",
    "uiAllCaps": false,
    "uiFontSize": "medium",
    "uiFontStyle": "system"
  }
}
```

### Field reference

Values are the Swift enum `rawValue`s. Display names in Settings are listed
where they differ.

| Field | Allowed values | Default | Effect |
|---|---|---|---|
| `currentTheme` | `scope` | `scope` | Scope is the only presentation. Previously saved theme strings decode to Scope; `mode` remains independent and is preserved when applying Scope. |
| `mode` | `system`, `light`, `dark` | `system` | `NSApp.appearance`. Porcelain's own preset wants light, but a file that sets `currentTheme: "scope"` and `mode: "dark"` will honor both: Scope fallback colors stay porcelain, overlay `dark` variants resolve against dark mode. |
| `accentColor` | `system`, `blue`, `purple`, `pink`, `red`, `orange`, `yellow`, `green`, `gray` | `system` | SwiftUI control tint (`.tint`). Independent of overlay `colors.accent`. `system` uses the macOS accent. |
| `enableGlassEffects` | `true`, `false` | `false` | Liquid Glass materials. Scope sets a runtime flat override (`GlassConfig.themeFlatOverride`) that skips glass regardless of this flag. |
| `uiFontStyle` | `system`, `monospace`, `rounded`, `serif`, `jetbrainsMono`, `geistMono` | `system` | UI chrome (labels, headers, buttons). Porcelain's preset is `monospace`. JetBrains/Geist fall back to system monospaced if the face is missing. |
| `contentFontStyle` | same as `uiFontStyle` | `system` | Transcripts, notes, markdown. |
| `uiFontSize` | `small`, `medium`, `large` | `medium` | Chrome size ladder (xs/sm/body/title). |
| `contentFontSize` | `small`, `medium`, `large` | `medium` | Content size ladder. |
| `uiAllCaps` | `true`, `false` | `false` | Uppercase UI labels. |
| `consoleTerminalTheme` | `graphite`, `tokyoNight`, `nord`, `catppuccin`, `solarizedLight` | `graphite` | Embedded terminal palette. |
| `consoleTerminalFont` | `monaspaceNeon`, `jetbrainsMono`, `geistMono`, `sfMono`, `menlo` | first installed of that list, else `menlo` | Embedded terminal family. An uninstalled face still stores; Ghostty loads the first installed fallback. |
| `consoleTerminalFontSize` | `dense` (10pt), `compact` (11pt), `regular` (12pt), `comfortable` (13pt) | `regular` | Embedded terminal point size. |
| `detailLevel` | `minimal`, `standard`, `detailed`, `max` (Settings label: Technical) | `standard` | How much technical detail the UI shows. `detailed` and `max` turn on `showDevInfo`; `max` also uses terminal/monospace styling. |
| `settingsAudience` | `simple`, `advanced`, `developer` (Settings label: Pro) | `simple` | How much diagnostic surface Settings exposes. The raw value for Pro is `developer`, not `pro`. Writing `"pro"` invalidates the whole file. |

Read-modify-write the file (it holds much more than appearance). Two caveats:

- **The app rewrites the file after each reload**, normalizing formatting and
  key order (`JSONEncoder` with `.prettyPrinted` + `.sortedKeys`, atomic
  write). Re-read before a second edit; don't hold a stale copy. Overlay-only
  writes do not rewrite `config.json`.
- **Invalid JSON is rejected** — the app keeps running on the last good config
  and logs `ThemeOverlay: config.json is not valid — keeping previous settings`.
  Write atomically (temp file + `mv`) if generating the file programmatically.
  A syntactically valid file that fails `TalkieSettingsConfiguration` decode
  (unknown `mode`, missing appearance field, `"settingsAudience": "pro"`) hits
  the same path.

`theme-overlay.json` is never rewritten by the app; it is yours. If it fails to
decode, the last good overlay stays active and the error is logged.

## Verifying a change landed

The watcher logs to Talkie's daily log file. Paths differ by environment
(`TalkieLogFileWriter`):

| Build | Log file |
|---|---|
| Dev | `~/Library/Application Support/Talkie.dev/Talkie/logs/talkie-YYYY-MM-DD.log` |
| Release | `~/Library/Application Support/Talkie/logs/talkie-YYYY-MM-DD.log` |

Lines are `timestamp|Talkie|SYSTEM|<message>|[ThemeOverlayStore:line]`. Info
lines are buffered (~0.5s) before they hit disk; wait a second before grepping.
Exact messages:

```
ThemeOverlay: watching <settings-dir> for live appearance edits
ThemeOverlay: loaded theme-overlay.json at startup
ThemeOverlay: applied theme-overlay.json
ThemeOverlay: reloaded config.json from external edit
ThemeOverlay: overlay file removed — reverted to stock theme
ThemeOverlay: unknown color keys ignored: <key, key>
ThemeOverlay: failed to decode theme-overlay.json: <error>
ThemeOverlay: config.json is not valid — keeping previous settings
```

Grep for `ThemeOverlay` after writing. Don't trust the write alone — decode
errors also land here. A successful overlay apply is `applied theme-overlay.json`
(the filename, not a generic "overlay" token). A successful config apply is
`reloaded config.json from external edit`.

## Troubleshooting

### Change didn't apply

1. Grep the log. No `ThemeOverlay:` line at all means the write was not seen
   or the watcher is not running (see below).
2. `failed to decode theme-overlay.json` — JSON or color-shape error. The
   previous overlay stays. A color must be a hex string or
   `{"light": "...", "dark": "..."}`; `{}` is invalid.
3. `unknown color keys ignored` — the rest of the overlay applied; the listed
   keys did nothing. Keys are camelCase and must match the table above
   (`backgroundSecondary`, not `background-secondary`).
4. `config.json is not valid` — last good config stays. Typical causes: a
   partial `appearance` object, `"settingsAudience": "pro"` instead of
   `"developer"`, or an unknown `mode` / font / accent raw value.
   `currentTheme` is the exception: unknown strings map to `scope` instead of
   failing the file.
5. Invalid hex (`#GGGGGG`, missing digits) is silent: that one slot falls
   through to the theme.
6. Same bytes as last apply are ignored (loop protection). Touching the file
   without changing contents will not re-log or rebuild the root view.
7. The surface you are looking at may not read `Theme.current`. Porcelain
   Console, Action Workbench, and several settings chrome paths still paint
   `ScopeCanvas` / `ScopeAmber` directly. Overlay `accent` does not retint
   system controls; change `appearance.accentColor` for that.
8. Reloads bump `ExternalThemeReloadHost`'s identity (`external-theme-<n>`),
   which rebuilds the root view. If the log says applied and the UI still
   looks stock, you are likely on a Scope-direct or `TalkieTheme.*` surface.

### File got rewritten / normalized

Expected for `config.json` after every successful external reload.
`TalkieSettingsConfigurationStore.reloadFromDisk()` decodes, then `save()`s
with pretty-printed sorted keys. Property `didSet` observers can write it
again. Re-read the file before the next edit.

`theme-overlay.json` is never rewritten. If that file's bytes change, another
process (or your own write) did it.

### Watcher not running

`ThemeOverlayStore.start()` runs from `StartupCoordinator` after the main
window is ready. On a successful start you must see:

```
ThemeOverlay: watching <settings-dir> for live appearance edits
```

and, if the overlay file already exists:

```
ThemeOverlay: loaded theme-overlay.json at startup
```

If those lines are missing, the app has not reached that startup step (or you
are grepping the other environment's log). Writes made before `start()` are
still loaded once at startup.

The watcher is a 250ms debounce on the settings directory (`.write`) plus
per-file sources (`.write`, `.extend`, `.delete`, `.rename`, `.attrib`). After
each sync it re-arms, because an atomic `mv` swaps the inode out from under a
file source. Prefer temp-file + `mv` into the settings directory.

If `open()` on a path fails (file does not exist yet), that per-file source is
skipped until the next directory event re-arms. Creating `theme-overlay.json`
for the first time is picked up via the directory watch.

Loop protection compares raw bytes (`lastOverlayData` / `lastConfigData`). The
config reload re-reads the normalized file so the app's own rewrite does not
fire another apply.

## Worked example — the "porcelain, but crisper" brief

"Take Porcelain, make the background pure white, thin the borders, add a subtle
shadow":

```json
{
  "version": 1,
  "colors": {
    "background": "#FFFFFF",
    "backgroundSecondary": "#FFFFFF",
    "surfaceBase": "#FFFFFF"
  },
  "borderWidthMultiplier": 0.5,
  "shadow": { "opacity": 0.1, "radius": 10, "y": 2 }
}
```

`surfaceBase` is included because Home / Recordings / Console paint that slot,
not `background`.

## Known limits (v1)

- Reloads rebuild the root view's identity: navigation position survives, but
  scroll positions and transient view state reset. Fine for design iteration;
  don't fire writes in a tight loop.
- Coverage is the `Theme.current` token system plus the TalkieKit
  `BorderWidth`/`CornerRadius` ladders. Surfaces that read the static Scope
  palettes directly (`ScopeCanvas`, `ScopeAmber`, home bay `SchemeTokens`) don't
  pick up color overrides yet.
- Fonts are driven from `config.json` (`uiFontStyle`, sizes), not the overlay.
