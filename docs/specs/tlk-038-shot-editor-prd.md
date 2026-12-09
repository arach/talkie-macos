# TLK-038 — Shot Editor PRD

Status: **draft rev 2 · inventory complete · reviewed · one product decision open**
Date: 2026-08-21 (rev 2 same day, after adversarial fact-check + architecture review)
Design study: `design/studio/components/studies/TalkieShotEditor.tsx` (1564 lines)
Schema: shipped 2026-08-20 — `CaptureMarkupStage.swift`, document `version = 4`
Parent spec: [tlk-021-capture-markup.md](tlk-021-capture-markup.md) § "Shot Editor (amendment · 2026-08-21)"

---

## 0. The one thing to read

**The study is a comp, not a prototype.** No tool draws. Clicking the image
creates nothing. Shot rows have no click handler and selection is frozen at
index 0. "New capture", "Recent", "Backdrop presets", "Detach to floating
window" and the export "Change" link are styled `div`s with no handlers.
"Copy image" and "Export PNG" flash a transient ✓ and produce no output.

So this is not a port. The comp settles **appearance** and **parameter
space**; it settles almost nothing about **behaviour**.

But note carefully what that does *not* mean. **The comp has no interaction
model; the system does.** `markup.js` is a shipped WKWebView editor with
create / move / resize handling already in it. So the missing interactions
are the ones for the two new tools, not the whole product. (Rev 1 of this
document conflated the two and inflated the work.)

**The blocking decision is a product question, not a plumbing one** (§4a):
is the Shot Editor a second surface, or a mode of the existing bay? It
decides whether the shot rail exists at all. The export-architecture
question (§4b) is real but deferrable — and should be settled by a spike,
not by this memo.

---

## 1. What already exists

### Shipped and complete — the schema

`CaptureMarkupStage.swift` (2026-08-20) is a faithful transcription of the
comp's parameter space:

- `CaptureMarkupStage` — `ratio`, `backdrop`, `frame`; `aspect` resolution
  with unknown-ratio fallback to source.
- `CaptureMarkupBackdrop` — `preset`, resolved `css`, `isTransparent`.
- `CaptureMarkupFrame` — `inset`, `radius`, `tilt`, `shadow`, `border`,
  `chrome`; derived `tiltRotationX = abs(tilt) / 4`, `isFlat`.
- `CaptureMarkupBackdropPreset.all` — all 11 presets with full CSS.

`CaptureMarkupDocument.currentVersion = 4`, optional `stage`, `isComposed`,
`exportAspect`. Nothing gates on `version`.

The derivation matches the comp to the letter — comp
`rotateX(${(Math.abs(tilt)/4).toFixed(2)}deg)` vs Swift
`abs(tilt) / 4`. The schema is not speculative.

**Trap: the parameter space is faithful, the defaults are not.** A builder
initialising native controls from schema defaults gets a different first-run
state than the comp shows:

| | Schema default | Comp default |
|---|---|---|
| `backdrop.preset` | `none` | `aurora` |
| `stage.ratio` | `source` | `16x9` |
| `frame.chrome` | `none` | `Light` |

Also `CaptureMarkupBackdropPreset` gives the `none` preset an empty CSS
string, where the comp's Transparent swatch carries the 18px checkerboard.
Decide which set is canonical before wiring controls.

### Shipped and complete — migration tests

Six tests under `// MARK: - Shot Editor stage (schema v4)`:

| Test | Guarantees |
|---|---|
| Stage round-trips with the document | v4 encode/decode equality, `isComposed`, backdrop CSS resolved from key |
| A v3 sidecar decodes with no stage and stays uncomposed | on-disk migration; `stage == nil`, layers intact |
| A v4 document degrades to its layers when stage is dropped | older-reader case |
| Stage ratio resolves to an aspect, falls back to source when unknown | `21x9` → nil → source aspect, never throws |
| Backdrop presets resolve their CSS, unknown keys stay inert | unknown preset → `css == nil`, no throw |
| Frame tilt derives its X rotation consistently | `tiltRotationX`, `isFlat` truth table |

**Not tested: any rendering of a stage** — because nothing renders one.

### Not built — anything that draws a stage

Verified by search, zero hits for `stage` in all four candidates:

| Surface | Role | Stage-aware? |
|---|---|---|
| `CaptureMarkupRenderer.swift` | headless CoreGraphics compositor | **no** |
| `Talkie/Resources/CaptureMarkup/markup.js` | **the bay** — WKWebView editor, `markup.*` bridge | **no** |
| `Talkie/Resources/CaptureMarkup/overlay.js` | older overlay | **no** |
| `TalkieAgent/…/CaptureMarkup/overlay.js` | agent live-markup overlay, `liveMarkup.*` | **no** |

The parent spec's "single nil branch both renderers take" exists in the
model and nowhere else.

The bay does survive a v4 round-trip, by accident of design: it stores the
incoming document wholesale and re-exports it with only viewport, image
dimensions and version touched, flooring rather than capping the version, so
an unrecognized `stage` key rides along untouched.

---

## 2. Feature inventory

### 2.1 Layout

Window `minWidth: 1140`, draws its own chrome (traffic lights + file
breadcrumb in a 46px title bar) — **not** wrapped in `MacWindowFrame`.
Three columns: `238px | minmax(560px,1fr) | 336px`.

### 2.2 Backdrop — 11 presets, 4 groups

Groups render in order Gradient · Wallpaper · Desktop · None.

| key | name | group |
|---|---|---|
| `dusk` `sage` `ink` `clay` | Dusk · Sage · Ink · Clay | Gradient (linear) |
| `aurora` `ember` `meadow` `dune` | Aurora · Ember · Meadow · Dune | Wallpaper (layered radial over solid) |
| `deskLight` `deskDark` | Desktop · Day / Night | Desktop (fake 5% menubar strip) |
| `none` | Transparent | None (18px checkerboard) |

Default `aurora`. Exact CSS lives in `CaptureMarkupBackdropPreset.all` —
Swift owns the table because the swatch grid is native; the bay only ever
receives resolved CSS.

The backdrop key **is** the transparency signal: `transparent = bg === "none"`
gates export alpha.

### 2.3 Frame

| Property | Control | Range | Step | Default |
|---|---|---|---|---|
| Inset | slider | 0–14 | 0.5 | **6** (`%`) |
| Radius | slider | 0–24 | 1 | **8** (px) |
| Tilt | slider | −14–14 | 1 | **0** (°) |
| Shadow | segmented | None · Soft · Deep | — | **Soft** |
| Border | segmented | Off · Hairline · Light | — | **Hairline** |
| Chrome | segmented | None · Light · Dark | — | **Light** |
| Ratio | segmented | Auto · 16:9 · 1:1 · 9:16 | — | **16:9** |

Tilt transform: `none` at exactly 0, else
`perspective(1400px) rotateY({tilt}deg) rotateX({|tilt|/4}deg)`.

`frame.chrome` ("none"/"light"/"dark") has **no visual definition anywhere in
shipped code** — its look exists only in the comp: a 22px bar, Light =
`#e9e4da` with real traffic-light colours, Dark = `#1e232b` with three
uniform `#4a5361` dots.

### 2.4 Annotation

Six tools: Select · Box · Arrow · Callout · Redact · Step. **No keyboard
shortcuts exist anywhere in the file.** Five layer kinds:
`step | box | arrow | text | blur`.

Styling state — and this is the important part — is **global, not per-layer**:
ink, weight (1–8, default 3), opacity (0.3–1, default 1), and line style
(Solid/Dashed/Glow) are single values shared by all layers. The "selected
layer" card only controls the selection ring and which layer the Label field
renames.

They do not all apply to every kind, though: Dashed affects only boxes;
Glow affects boxes and unselected arrows but never callouts or steps; weight
feeds only boxes and arrows.

Redact ignores opacity, weight, and line style entirely; it is
`backdrop-filter: blur(7px)` over an `rgba(120,110,95,0.28)` scrim.

Step numbering has no engine: `num` is a stored field, there is no
auto-increment and no renumber-on-delete. The "drop the next number" hint is
aspirational.

### 2.5 Export

Format PNG · JPG · WebP (default PNG). Scale @1x · @2x · @3x (default @2x).
Quality Draft · Balanced · Best (default Balanced).

Constraint matrix — the design's strongest, most portable idea, because it
**disables rather than hides**:

| Format | Quality | Alpha |
|---|---|---|
| PNG | disabled (dim + `pointer-events: none`, state retained) | available iff backdrop is Transparent |
| JPG | active | **never** |
| WebP | active (estimate × 0.68) | available iff backdrop is Transparent |

Helper-label precedence, worth lifting verbatim:

1. backdrop is not Transparent → "Pick the Transparent backdrop first"
2. format is JPG → "Not available in JPG"
3. alpha resolves true → "Backdrop exports as alpha"
4. otherwise → "Backdrop flattened to white"

---

## 3. Defects in the comp — decide, don't port

### 3.1 Arrow length is 1.6× too long

The comp corrects `dx` by ×1.6 before `atan2`, which makes the **angle**
right. But the corrected `dx` also feeds `len`, and `len` is applied as CSS
`width: %`, resolving against container *width*. Length is computed in
height-relative units and spent in width-relative ones.

Seed arrow `(44,72) → (62,44)`:

```
code:  dx = 18 × 1.6 = 28.8, dy = −28  →  len = √(28.8² + 28²) ≈ 40.17%
true:  Δx = 0.288, Δy = 0.280 (W=1.6,H=1) →  0.4017 / 1.6 ≈ 25.10%
```

Angle agrees at −44.2° both ways; length is over by exactly 1.6×. **Every
arrow overshoots its endpoint by 60%.** The study header says the arithmetic
was carried over unchanged, so this originates in the Claude Design comp.

**Recommendation: fix.** Compute `len` in the rendered basis.

### 3.2 Geometry only holds for 16:10 sources

The shot frame's `aspect-ratio` is pinned to `1.6 / 1` regardless of the
selected ratio segment, and the image is `object-fit: cover` into it.
Annotations anchor to the displayed crop, not to source pixels, so an anchor
does not survive a recrop. The ×1.6 in the arrow math is that same hardcoded
source ratio.

### 3.3 The comp is a regression against shipped code

The shipped model is **richer** than the study on every axis except two:

| | Study | Shipped |
|---|---|---|
| Kinds | 5 | 8 (`rect ellipse arrow label guide highlight ink patch`) |
| Styling | global | per-layer `color`, `strokeWidth`, `lineStyle`, `lineDash`, fill/border/shadow |
| Arrows | straight, one head | `pointerStart/End/Style` (7), `arrowStyle` (5), `curveOffset` |
| Coordinates | % of displayed 1.6:1 crop | normalized to source or explicit viewport |
| Visibility | global toggle | per-layer `visible` |
| Text | reuses `name` | `text` + font/size/preset/padding/radius/blur |
| Identity | `number` | `String` UUID |
| Provenance | none | `author`, turn metadata |

Building the comp faithfully would **throw away working per-layer styling**.

Netted out, the comp needs **one genuinely new kind and one generalisation**:

- **`step`** — genuinely absent. Not in `CaptureMarkupLayerKind`. Net-new
  kind plus a numbering policy the comp does not have either.
- **`redact`** — *mostly already shipped.* A `.highlight` layer labelled
  `CaptureMarkupAutoBlur.layerLabel` ("BLUR") routes to `drawPrivacyBlur`,
  which crops the source, runs `CIGaussianBlur`, and composites the blurred
  pixels back — a **real baked bitmap blur in the headless renderer**, with a
  test covering it. What's missing is only a user-drawn rectangular redact
  mapping onto (or generalising) that convention, and optionally the comp's
  pixelate/scrim look. The export-baking problem rev 1 flagged as unsolved is
  solved.

### 3.4 Smaller items

- **Size estimate is a mock.** Base width is the constant `1600`, not the
  2048×1280 source. Backdrop, alpha, inset, and layer count feed it nothing.
- **`reset()` is partial** — restores frame properties and weight/opacity/
  style only. Leaves backdrop, ratio, ink, layers and every export setting
  untouched. Reads like an oversight.
- **Three different disable idioms.** Quality dims *and* blocks pointer
  events; the Annotation section dims to 0.42 but stays interactive; the
  Alpha switch neither dims nor blocks — it silently no-ops. Pick one.
- **WebP is offered and cannot be written.** `CaptureMarkupExportFormat` is
  `png | jpeg`.

---

## 4a. The blocking decision — second surface, or a mode of the bay?

The parent spec says the Shot Editor "is **not a second surface** … it is
this bay with a stage." The comp draws a whole separate window: its own
traffic lights, its own file breadcrumb, and a 238px shot-list rail.

These cannot both be built. And the rail is not cosmetic — it smuggles in an
entire capture-library UI that nothing else in the product supports. Where
does "Recent" come from? What backs "New capture"? Which store does the list
read?

**Recommendation: dressing as a mode of the existing bay.** Backdrop
presets, inset/radius/shadow, export. That is the Xnapper / CleanShot
backdrop use case, it reuses every existing annotation interaction
untouched, and it needs none of: the shot rail, custom window chrome, step,
redact, WebP, or tilt.

This decides item 6 entirely and must be settled first. Everything in §4b is
downstream of it.

## 4b. The deferrable decision — export architecture

The parent spec justifies composing in CSS on these grounds:

> `capture-markup-render` already flattens headlessly … Composing in CSS
> means the interactive editor, the agent path, and export share one
> implementation. A native stage would mean two renderers that must agree
> pixel-for-pixel forever.

**The premise is false as written.** `capture-markup-render` is not a script
in `Tools/` — it is a debug command on the Talkie binary
(`--debug=capture-markup-render <image> [out]`) that calls
`CaptureMarkupAgentService.renderPNG` → `CaptureMarkupRenderer`. The existing
headless flatten is **CoreGraphics**, which cannot execute CSS.

So a composed v4 sidecar run through it today exports the bare annotated
image with all dressing silently dropped — and the "one implementation"
outcome does not follow from the current architecture.

**First, dissolve the fear.** The spec dreads "two renderers that must agree
pixel-for-pixel forever." That is the shipped present, not a hypothetical
future. `CaptureMarkupRenderer` says so in its own comment — *"Mirrors the
web canvas: `strokeUnits * max(1, width/600)`"* — and hand-mirrors the
constants. Two renderers already agree by hand, today, for annotations. The
only open question is who renders the **stage**, and a stage is a backdrop
and a frame: smooth gradients, a soft shadow, a chrome bar. Nobody
pixel-diffs a gradient. The parity anxiety is aimed at the wrong layer.

Three options, not two:

**(a) Offscreen WKWebView snapshot for `stage != nil`,** CoreGraphics for
plain documents. *Rev 1 recommended this; it is now the least preferred.* It
is not one implementation — it is two engines with a user-visible mode
switch. Toggle a backdrop on and your arrows, label typography, stroke
antialiasing and colour handling change engine underneath you. It relocates
the seam to the annotation layer, where fidelity actually matters. Unstated
costs: `takeSnapshot` composites against an opaque background unless you
fight `drawsBackground` — and transparent-backdrop-exports-alpha is the
export matrix's headline feature; an @3x export needs an offscreen re-render
at export size, so "export is a snapshot of what you see" evaporates into a
*third* rendering; plus colour management (WebKit is P3-aware, the CG
renderer uses DeviceRGB), font drift across macOS versions, and a WebContent
XPC dependency in the agent path.

**(b′) Native stage in the existing CG renderer.** Preview in the bay via
CSS, export native, parity guarded by shared derivations like
`tiltRotationX` — the same discipline annotations already live under. The
vocabulary is less exotic than the spec claims: all 11 backdrops are linear
and elliptical-radial gradient stacks (`CGGradient` + a scale transform);
`perspective(1400px)` is exactly `CATransform3D` with `m34 = -1/1400`; and
the blur work already ships (`CIGaussianBlur`, `CIPixellate`). Keeps export
deterministic, alpha-correct, CI-testable and WebKit-free.

**(c) Always-web export, for everything.** The only option that genuinely is
one implementation. Pays (a)'s costs on every export, not just dressed ones.

**Recommendation: default to (b′), and decide by spike rather than by memo.**
The deciding facts are empirical — *can `takeSnapshot` produce deterministic
alpha at @3x?* and *does `CGGradient` visually match WebKit across the 11
presets?* An afternoon of rendering answers both. Rev 1's demand that this be
ratified before any rendering work starts had it backwards.

**Schema note:** persisted `backdrop.css` was justified by renderer
independence, but under a native exporter an unknown-preset-with-only-CSS
cannot be drawn. Decide whether the preset key or the CSS is canonical — the
schema currently hedges.

---

## 5. Build plan

**Thin slice first.** It is demoable, and it converts the §4b debate into
pixels instead of prose.

1. **Settle §4a** — mode of the bay, or second surface. Product decision, no
   code. Blocks everything about chrome.
2. **Minimal bay stage** — one backdrop, inset / radius / shadow. No tilt, no
   chrome, no ratio. `index.html` / `markup.css` / `markup.js` branch on
   `document.stage`; layer geometry stays normalized against the **source
   image** inside the frame plane. Ship the parity test *with* it, not later.
3. **Export spike, both ways** — CG gradient vs `takeSnapshot`, measured on
   alpha at @3x and gradient fidelity. Output is a decision on §4b.
4. **Minimal native swatch row** — reads `CaptureMarkupBackdropPreset.all`,
   mutates `document.stage`, pushes to the bay. First user-visible moment.

Then, once the slice holds:

5. **Full stage composition** — tilt (`perspective` + `rotateY` +
   `rotateX(tiltRotationX)`, mirroring `abs(tilt)/4` exactly), chrome
   variants, ratio canvas. Note `frame.chrome` has no visual definition
   anywhere in shipped code; its look exists only in the comp.
6. **Headless stage flatten** — per §4b. Into
   `CaptureMarkupAgentService.renderPNG` / `writeExport` behind `isComposed`,
   canvas sizing from `exportAspect`, transparent-backdrop alpha (JPEG must
   flatten).
7. **Export format/quality** — add `webp` to `CaptureMarkupExportFormat` or
   cut it from the UI. Pin Draft/Balanced/Best to JPEG quality constants
   somewhere shared; no such mapping exists today. Small, independent.
8. **Full native chrome** — the rest of the inspector rail, per §4a's answer.
9. **`step` layer kind** — plus a numbering policy (auto-increment,
   renumber-on-delete) that the comp does not supply.
10. **User-drawn `redact`** — generalise the existing
    `CaptureMarkupAutoBlur` / `drawPrivacyBlur` convention to a drawn
    rectangle. The export baking already works; this is a tool and a
    mapping, not a renderer.
11. **Tooling interactions** for the two new kinds only. The bay already has
    create / move / resize.
12. **Dead-payload hygiene** — TalkieAgent's `overlay.js` `exportDocument()`
    hardcodes `version: 3` and drops unknown fields. *Not* a data-loss bug:
    that surface has no document ingestion (`installAPI` exposes tool state
    and `setSourceImage` pixels only), and the payload is never consumed —
    `LiveCaptureMarkupOverlayController` reads `message.layers`, and Swift
    builds the sidecar via `CaptureMarkupDocument(...)`, which defaults to
    v4. Cosmetic. Low priority.

**Bridge — corrected, and largely already built.** Rev 1 claimed only a
native-pull pattern ships. In fact `markup.update` **autosaves the pushed
document to the sidecar on every debounced update**, and `markup.save` is an
explicit ⌘S web→Swift commit; `markup.stats`, `markup.selection`,
`markup.attach`, `markup.attachments`, `markup.autoBlurText` also exist. Only
`markup.accept` / `markup.cancel` / `markup.push` are absent. The parent
spec's claim that "only `markup.ready` and `markup.update` exist" is false
and rev 1 inherited it uncritically. Remaining work is naming, not
construction.

---

## 6. Open questions

### Decided — record, do not relitigate

- **Per-layer styling wins.** The shipped schema already decided it; the
  comp's global styling is the regression.
- **Annotation scale keys off the source image**, not the stage canvas —
  otherwise annotation weight changes when a capture is dressed. The parent
  spec's "coordinates stay source-normalized" already implies it. (The comp
  sizes marks in `cqw` calibrated to a ~400px stage; the bay is a
  pixel-measured canvas with no container queries, so the comp's basis does
  not transfer regardless.)
- **`author`** — whatever the bay's touch-up layers get today.

### Genuinely open

- **Undo/redo ownership.** Native chrome mutates `stage`; the web bay mutates
  layers. Who owns the undo stack — `NSUndoManager` or JS? This shapes the
  bridge and is currently unspecified anywhere.
- **Stage persistence during a session.** The bay is ephemeral and discards
  on Cancel, but `markup.update` autosaves to the sidecar on every debounced
  change. Does scrubbing 11 backdrops write 11 sidecar updates? Does Cancel
  revert a stage? Undefined today.
- **The agent path.** tlk-021's thesis is language-first. Can
  `capture-markup-plan` / `apply` set a stage — *"put it on Aurora, slight
  tilt"*? Does `describe` understand a composed document? Rev 1 treated the
  stage as manual-only without ever deciding to, which is the most off-thesis
  omission available in this project.
- **Preset key vs persisted CSS — which is canonical?** (§4b schema note.)
- **Comp defaults vs schema defaults** — which set is first-run? (§1.)
- **Performance** — live `backdrop-filter` plus perspective over a 5K
  capture; snapshot memory at @3x.
- **Accessibility** — the spec's "native chrome preserves accessibility"
  argument stops at the canvas edge. What is the web-composed stage to VO?
- **Export colour-space tagging**, and whether a shot rail (if §4a says
  second surface) implies batch export.
- **Is WebP in or out?**

---

## 7. Review record

Rev 2 folds in an adversarial fact-check and an architecture review (both
Fable). Corrections made to rev 1, largest first:

1. **Redact is not net-new.** `drawPrivacyBlur` + `CaptureMarkupAutoBlur`
   already bake a real blur in the headless renderer, with test coverage.
   Rev 1's "exactly two things Swift lacks" was half wrong.
2. **The `overlay.js` "data-loss bug" is unreachable.** That surface cannot
   ingest a document and its payload is never consumed. Rev 1 overstated it;
   the architecture review, working from rev 1's stipulated facts, then
   amplified it to "must be item 1." Demoted to hygiene at item 12.
3. **The bridge commit half largely exists** — autosave-on-update plus an
   explicit `markup.save`. Rev 1 inherited a false claim from the parent spec.
4. **Option (a) was the wrong recommendation.** It is two engines with a mode
   switch, and it is worst at the alpha export the design leads with.
   Replaced by three options defaulting to (b′), decided by spike.
5. **"Every interaction is net-new" was wrong** — the comp has none, the bay
   has them. Interaction work shrank to the two new tools.
6. **The blocker was mis-picked.** Second-surface-vs-bay-mode decides the
   shot rail and the window model; export architecture is deferrable.
7. Smaller: schema/comp default divergence; dash and weight do not apply to
   every kind; the bay also rewrites image dimensions on round-trip.

Confirmed under attack and unchanged: the ×1.6 arrow overshoot (re-derived
independently, exact), the export-architecture contradiction, "nothing
renders a stage" across all four renderers, the regression table apart from
redact, and every quoted number — 11 presets with byte-identical CSS, 6
stage tests, 5-vs-8 layer kinds, all frame ranges and defaults, the
size-estimate constants, and the layout figures.
