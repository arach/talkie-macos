# TLK-021 — Agentic Capture Markup

**Status**: Draft
**Owner**: Talkie macOS
**Design study**: `design/studio/app/mac-capture-markup/` (Framing A — Receipt bay)

## Summary

Talkie-native screenshot markup where **natural language is primary** and **manual touch-up is secondary**. Overlays are non-destructive JSON sidecars; the source PNG is never re-encoded in place. Preview and touch-up run in an **ephemeral WKWebView bay** (spawn on demand, discard on Accept/Cancel).

External CleanShot X / ScreenshotX remain Settings fallbacks.

## Storage

Sidecar file next to the capture:

```
~/Library/Application Support/Talkie/Screenshots/<name>.png
~/Library/Application Support/Talkie/Screenshots/<name>.markup.json
```

`CaptureMarkupDocument` (TalkieKit) is the single schema shared by Swift export, the web bay, and agent tools.

## Tool vocabulary (Phase 1)

| Tool | Purpose |
|------|---------|
| `capture-markup-describe` | VLM + OCR scene description |
| `capture-markup-plan` | Instruction → layer ops JSON |
| `capture-markup-apply` | Merge ops into sidecar |
| `capture-markup-render` | Headless flatten to PNG |

Layer ops: `rect`, `arrow`, `label`, `guide` (horizontal/vertical grid). Phase 2: `blur`, OCR-anchored `region`.

## Bridge (WKWebView ↔ Swift)

| Message | Direction |
|---------|-----------|
| `markup.ready` | Web → Swift |
| `markup.update` | Web → Swift (debounced touch-up) |
| `markup.accept` | Web → Swift (final document) |
| `markup.cancel` | Web → Swift |
| `markup.push` | Swift → Web (agent iteration) |

## Entry points

1. Agent workspace tools (`Tools/capture-markup-*.sh`)
2. `talkie://capture/markup?path=…` (SystemRoutes)
3. Tray preview — "Mark up…"
4. Capture detail — "Annotate"
5. Walkie — `capture_markup` tool (opens Talkie via URL)

## Phase 1 UX

Ship **Framing A** (receipt bay): image-first web panel, agent prompt foot, layer rail, tool-call ticker. Gated launch from tray/detail — not auto-mount on every Hyper+S.

## Shot Editor (amendment · 2026-08-21)

The Shot Editor dresses a capture — backdrop, device frame, ratio — before
export. It is **not a second surface**. It is this bay with a stage, and it
reuses the sidecar, the bridge, and the headless renderer unchanged.

Design study: `design/studio/app/talkie-shot-editor/`, ported from the
Claude Design comp *Talkie Shot Editor.dc.html*.

### Why the stage stays in the bay

The dressing is `perspective()` + `rotateY/rotateX` for tilt,
`backdrop-filter: blur()` for redactions, and multi-stop `radial-gradient`
backdrops. Each is one CSS declaration and each is a Core Animation project.

More decisive than the drawing cost: `capture-markup-render` already
flattens headlessly, and the agent path needs that renderer regardless.
Composing in CSS means the interactive editor, the agent path, and export
share one implementation. A native stage would mean two renderers that must
agree pixel-for-pixel forever.

### The native / web line

The line already drawn by `CaptureMarkupPanelChrome.swift` holds — the
Shot Editor only widens the chrome around the same canvas.

| | Owner |
|---|---|
| Stage: backdrop, frame, tilt, annotation layers | **Web** (the bay) |
| Shot list, tool strip, inspector rails, sliders, segments, export panel, window chrome | **Native** |

Do not move the rails into the bay. The comp draws the whole window in
HTML because a comp has no other option; shipping that would forfeit native
scrolling, controls, and accessibility for chrome with no reason to be web.

### Schema — v4

`CaptureMarkupDocument.version` is **4**. The bump adds one optional field:

```
stage: { ratio, backdrop: { preset, css }, frame: { inset, radius, tilt, shadow, border, chrome } }
```

- `stage == nil` is a plain markup sidecar — the source image is the canvas,
  exactly as v3. **That nil check is the single branch both renderers take.**
  One nested field rather than several loose ones, so there is no
  half-dressed state to define behaviour for.
- **Layer coordinates are untouched.** Frames and points stay normalized
  against the source image (or `viewport`), never against the composed
  stage. Dressing a capture does not rewrite its annotations; undressing it
  leaves them where they were.
- `backdrop.css` persists the resolved CSS next to the preset key, the same
  way label colours already persist next to `textPreset` — so a sidecar
  exports identically after the preset table is re-tuned, and a renderer
  that has not heard of a preset can still draw it.
- Swift owns the preset table (`CaptureMarkupBackdropPreset.all`, 11
  entries) because the swatch grid is native chrome. The bay is handed
  resolved CSS and never carries its own copy.
- `frame.tilt` stores Y rotation only; X is derived as `abs(tilt) / 4`
  (`CaptureMarkupFrame.tiltRotationX`). One definition, or a tilted export
  stops matching its preview.
- `ratio`, `shadow`, `border`, and `chrome` are strings with documented
  value sets, matching the existing style-preset fields. An unknown value
  from a newer editor falls back in the renderer rather than failing the
  document's decode.

**Migration.** Nothing gates on `version`. v3 sidecars decode with
`stage == nil`; v4 documents reaching an older build lose the dressing and
still render their layers. `markup.js` floors the version at 2 and does not
cap it, so a v4 document survives a round-trip through the existing bay.
Covered by the v3/v4 tests in `CaptureMarkupTests.swift`.

### Open before implementation

The bridge is specified above as five messages; only `markup.ready` and
`markup.update` exist in the code. The Shot Editor needs the commit half —
it has an explicit Export and a Reset — so `markup.accept` / `markup.cancel`
/ `markup.push` are the blocking work, not the rendering decision.

Export settings (format · scale · quality · alpha) are deliberately **not**
in the sidecar. They are per-export choices, not properties of the document,
and `CaptureMarkupRenderer.encodedData(format:scale:quality:)` already takes
them as arguments.

Two gaps between that renderer and what the study offers, both real work:

- `CaptureMarkupExportFormat` is `png | jpeg`. The study offers **WebP** as
  a third option. Either add the case or drop it from the UI — the study
  should not advertise a format the exporter cannot write.
- The study's Draft / Balanced / Best map to a JPEG `quality` the renderer
  already accepts (0…1, PNG ignores it). Those three need concrete values
  pinned somewhere shared, not re-invented per caller.

## Related

- [TLK-017 — Media Capture Quality](./tlk-017-media-capture-quality.md) — Agent capture preset
- Design NOTES: `design/studio/app/mac-capture-markup/NOTES.md`
- Shot Editor study: `design/studio/components/studies/TalkieShotEditor.tsx`
