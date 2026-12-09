"use strict";
/**
 * Talkie capture-markup — stage composition (schema v4 · TLK-038).
 *
 * The dressing around a capture: a backdrop behind it, a frame around it.
 * Split out of markup.js on purpose — this table is the CANONICAL
 * description of the eleven backdrops, and the native CoreGraphics exporter
 * is expected to read the same declarative form rather than parse CSS.
 *
 * Why not `stage.backdrop.css`? A 2D canvas context cannot consume a CSS
 * gradient string, and neither can CoreGraphics. The persisted CSS stays a
 * hint for DOM consumers (the design studio); the preset KEY is canonical.
 *
 * Loaded as a plain script before markup.js; exports on window.TalkieStage.
 */
(function () {
  // ─── Stage (schema v4 · TLK-038) ──────────────────────────────────────
  //
  // A composed document dresses the capture: a backdrop behind it, a frame
  // around it. `stage == nil` is the single branch — an undressed document
  // takes exactly the path it always took, so nothing here can regress a
  // plain sidecar.
  //
  // The stage is drawn INTO the canvas, behind the capture, in viewport
  // space. Two consequences worth knowing:
  //
  //   · It pans and zooms with the capture for free.
  //   · **Layer coordinates never move.** The viewport basis stays the
  //     source image; the stage is painted around it. Dressing a capture
  //     does not rewrite its annotations, and undressing leaves them put.
  //
  // Backdrops are a declarative table, not the CSS on `stage.backdrop.css`.
  // A 2D context cannot consume a CSS gradient string, and neither can
  // CoreGraphics — so the preset KEY is canonical and this table is the
  // shared source both renderers read. `backdrop.css` stays a hint for DOM
  // contexts (the design studio). Keys and colour stops mirror
  // `CaptureMarkupBackdropPreset.all`; they must agree.
  //
  // `l` = linear (angle in CSS degrees, 0 = to-top, 135 = to-bottom-right).
  // `r` = radial (cx/cy/rx/ry as fractions of the backdrop box).
  const STAGE_BACKDROPS = {
    dusk: [{ l: 135, stops: [[0, "#2b1b3d"], [0.55, "#7a3b5c"], [1, "#c9743f"]] }],
    sage: [{ l: 160, stops: [[0, "#e8e3d2"], [0.58, "#9db39a"], [1, "#4f6d58"]] }],
    ink: [{ l: 180, stops: [[0, "#0e1118"], [1, "#25313f"]] }],
    clay: [{ l: 140, stops: [[0, "#f4e6d3"], [0.58, "#d99a6c"], [1, "#a35b3b"]] }],
    aurora: [
      { fill: "#0b0e1c" },
      { r: 1, cx: 0.5, cy: 1.1, rx: 0.9, ry: 0.6, stops: [[0, "#1b2a6b"], [0.7, "rgba(27,42,107,0)"]] },
      { r: 1, cx: 0.82, cy: 0.28, rx: 0.7, ry: 0.7, stops: [[0, "#7b5cff"], [0.6, "rgba(123,92,255,0)"]] },
      { r: 1, cx: 0.18, cy: 0.22, rx: 0.6, ry: 0.8, stops: [[0, "#3ad6c0"], [0.62, "rgba(58,214,192,0)"]] },
    ],
    ember: [
      { fill: "#1a0f0c" },
      { r: 1, cx: 0.22, cy: 0.7, rx: 0.7, ry: 0.8, stops: [[0, "#b5421c"], [0.62, "rgba(181,66,28,0)"]] },
      { r: 1, cx: 0.78, cy: 0.18, rx: 0.55, ry: 0.7, stops: [[0, "#ff8a4c"], [0.6, "rgba(255,138,76,0)"]] },
    ],
    meadow: [
      { fill: "#0a1a14" },
      { r: 1, cx: 0.8, cy: 0.75, rx: 0.65, ry: 0.75, stops: [[0, "#1f7a4c"], [0.62, "rgba(31,122,76,0)"]] },
      { r: 1, cx: 0.25, cy: 0.25, rx: 0.6, ry: 0.7, stops: [[0, "#7fd08a"], [0.6, "rgba(127,208,138,0)"]] },
    ],
    dune: [
      { fill: "#4a3315" },
      { r: 1, cx: 0.75, cy: 0.8, rx: 0.7, ry: 0.7, stops: [[0, "#c47d1c"], [0.6, "rgba(196,125,28,0)"]] },
      { r: 1, cx: 0.3, cy: 0.2, rx: 0.7, ry: 0.7, stops: [[0, "#f6dfae"], [0.62, "rgba(246,223,174,0)"]] },
    ],
    // macOS · Day — Sonoma-style daylight sky, then a real menu bar + dock.
    deskLight: [
      { l: 180, stops: [[0, "#7fb7e8"], [0.38, "#d4e5f0"], [0.7, "#eee4cc"], [1, "#e4d0aa"]] },
      { r: 1, cx: 0.78, cy: 0.08, rx: 0.45, ry: 0.38, stops: [[0, "#ffe9b8"], [0.62, "rgba(255,233,184,0)"]] },
      { r: 1, cx: 0.16, cy: 0.28, rx: 0.42, ry: 0.36, stops: [[0, "rgba(190,220,245,0.9)"], [0.7, "rgba(190,220,245,0)"]] },
      { r: 1, cx: 0.62, cy: 0.94, rx: 0.55, ry: 0.4, stops: [[0, "rgba(196,214,150,0.72)"], [0.65, "rgba(196,214,150,0)"]] },
      { desktop: "light" },
    ],
    // macOS · Night — Sequoia-night navy with teal/violet blooms, dark chrome.
    deskDark: [
      { l: 180, stops: [[0, "#0b1020"], [0.45, "#151b2e"], [1, "#1a1428"]] },
      { r: 1, cx: 0.76, cy: 0.12, rx: 0.5, ry: 0.45, stops: [[0, "#3a4e8c"], [0.62, "rgba(58,78,140,0)"]] },
      { r: 1, cx: 0.18, cy: 0.34, rx: 0.45, ry: 0.4, stops: [[0, "#1a6b7a"], [0.65, "rgba(26,107,122,0)"]] },
      { r: 1, cx: 0.58, cy: 0.88, rx: 0.5, ry: 0.42, stops: [[0, "#4a2a6a"], [0.65, "rgba(74,42,106,0)"]] },
      { desktop: "dark" },
    ],
    // Transparent renders as the editor's own checkerboard so "no backdrop"
    // reads as absence rather than as a white card.
    none: [{ checker: ["#d8d0bf", "#f3eee2"] }],
  };

  const FRAME_SHADOWS = {
    none: null,
    soft: { blur: 50, dy: 22, color: "rgba(0,0,0,0.55)" },
    deep: { blur: 90, dy: 44, color: "rgba(0,0,0,0.8)" },
  };

  const FRAME_BORDERS = {
    off: null,
    hairline: { width: 1, color: "rgba(255,255,255,0.16)" },
    light: { width: 1.5, color: "rgba(255,255,255,0.42)" },
  };

  function roundRectPath(c, x, y, w, h, r) {
    const rr = Math.max(0, Math.min(r, Math.min(w, h) / 2));
    c.beginPath();
    c.moveTo(x + rr, y);
    c.arcTo(x + w, y, x + w, y + h, rr);
    c.arcTo(x + w, y + h, x, y + h, rr);
    c.arcTo(x, y + h, x, y, rr);
    c.arcTo(x, y, x + w, y, rr);
    c.closePath();
  }

  // The comp expresses inset as CSS `padding: {pad}%` on the backdrop box.
  // CSS resolves percentage padding against the box's own WIDTH on all four
  // sides, so the backdrop is wider than the capture by 2·pad% of itself:
  //
  //     bw = w / (1 − 2·pad/100),   vertical pad = horizontal pad in px.
  //
  // Reproduced exactly so a stage authored in the studio lands identically.
  function stageMetrics(stage, w, h) {
    const frame = stage.frame || {};
    const pad = Math.max(0, Math.min(49, Number(frame.inset) || 0));
    const bw = pad > 0 ? w / (1 - (2 * pad) / 100) : w;
    const padPx = (pad / 100) * bw;
    const bh = h + 2 * padPx;
    return { bx: -padPx, by: -padPx, bw: bw, bh: bh, radius: Math.max(0, Number(frame.radius) || 0) };
  }

  const DESKTOP_THEMES = {
    light: {
      bar: "rgba(246,248,252,0.78)",
      barRule: "rgba(15,18,24,0.12)",
      ink: "rgba(22,26,32,0.92)",
      inkFaint: "rgba(22,26,32,0.55)",
      dock: "rgba(255,255,255,0.46)",
      dockEdge: "rgba(255,255,255,0.72)",
      dockShadow: "rgba(20,24,32,0.22)",
    },
    dark: {
      bar: "rgba(18,20,28,0.72)",
      barRule: "rgba(255,255,255,0.08)",
      ink: "rgba(245,247,250,0.92)",
      inkFaint: "rgba(245,247,250,0.55)",
      dock: "rgba(22,24,32,0.58)",
      dockEdge: "rgba(255,255,255,0.14)",
      dockShadow: "rgba(0,0,0,0.5)",
    },
  };

  const DOCK_APPS = [
    { fill: "#0A84FF" },
    { fill: "#32ADE6" },
    { fill: "#30D158" },
    { fill: "#FF453A" },
    { fill: "#BF5AF2" },
    { fill: "#2F63D8", talkie: true },
    { fill: "#636366" },
  ];

  function desktopPad(m) {
    return Math.max(0, -m.bx);
  }

  function paintMenuBar(c, m, theme) {
    const pad = desktopPad(m);
    const barH = Math.max(22, Math.min(28, m.bw * 0.014));
    if (pad < barH + 4) return;

    c.fillStyle = theme.bar;
    c.fillRect(m.bx, m.by, m.bw, barH);
    c.fillStyle = theme.barRule;
    c.fillRect(m.bx, m.by + barH - 0.5, m.bw, 0.5);

    const fontSize = Math.max(11, Math.min(13, barH * 0.48));
    const y = m.by + barH / 2;
    const font = `${fontSize}px -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif`;
    c.textBaseline = "middle";
    c.textAlign = "left";
    c.fillStyle = theme.ink;

    let x = m.bx + Math.max(10, barH * 0.45);
    c.font = `${fontSize + 1}px -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif`;
    c.fillText("\uF8FF", x, y);
    x += c.measureText("\uF8FF").width + 12;

    c.font = `600 ${font}`;
    c.fillText("Talkie", x, y);
    x += c.measureText("Talkie").width + 16;

    c.font = `400 ${font}`;
    c.fillStyle = theme.ink;
    const clock = "Fri 9:41 AM";
    const clockW = c.measureText(clock).width;
    const glyph = Math.max(10, fontSize);
    const rightReserve = clockW + glyph * 3.6 + 28;
    const menus = ["File", "Edit", "View", "Window", "Help"];
    for (let i = 0; i < menus.length; i++) {
      const tw = c.measureText(menus[i]).width;
      if (x + tw + 12 > m.bx + m.bw - rightReserve) break;
      c.fillText(menus[i], x, y);
      x += tw + 14;
    }

    c.textAlign = "right";
    c.fillStyle = theme.ink;
    let rx = m.bx + m.bw - Math.max(10, barH * 0.45);
    c.fillText(clock, rx, y);
    rx -= clockW + 12;
    drawControlCenterGlyph(c, rx - glyph * 0.5, y, glyph, theme.ink);
    rx -= glyph + 10;
    drawWifiGlyph(c, rx - glyph * 0.45, y, glyph, theme.ink);
  }

  function drawWifiGlyph(c, cx, cy, size, color) {
    c.save();
    c.strokeStyle = color;
    c.fillStyle = color;
    c.lineCap = "round";
    c.lineWidth = Math.max(1.1, size * 0.11);
    for (let i = 1; i <= 3; i++) {
      c.beginPath();
      c.arc(cx, cy + size * 0.28, size * 0.2 * i, Math.PI * 1.22, Math.PI * 1.78);
      c.stroke();
    }
    c.beginPath();
    c.arc(cx, cy + size * 0.32, Math.max(1.2, size * 0.07), 0, Math.PI * 2);
    c.fill();
    c.restore();
  }

  function drawControlCenterGlyph(c, cx, cy, size, color) {
    c.save();
    c.fillStyle = color;
    const w = size * 0.72;
    const h = size * 0.18;
    const r = h / 2;
    roundRectPath(c, cx - w / 2, cy - h - 1.5, w * 0.7, h, r);
    c.fill();
    roundRectPath(c, cx - w / 2, cy + 1.5, w, h, r);
    c.fill();
    c.restore();
  }

  function paintDock(c, m, theme) {
    const pad = desktopPad(m);
    const icon = Math.max(28, Math.min(42, m.bw * 0.026));
    const gap = icon * 0.2;
    const inset = icon * 0.28;
    const apps = DOCK_APPS;
    const dockW = apps.length * icon + (apps.length - 1) * gap + inset * 2;
    const dockH = icon + inset * 2;
    if (pad < dockH + 10 || dockW + 24 > m.bw) return;

    const x = m.bx + (m.bw - dockW) / 2;
    const y = m.by + m.bh - dockH - Math.max(10, pad * 0.12);

    c.save();
    c.shadowColor = theme.dockShadow;
    c.shadowBlur = 18;
    c.shadowOffsetY = 6;
    roundRectPath(c, x, y, dockW, dockH, dockH / 2.15);
    c.fillStyle = theme.dock;
    c.fill();
    c.restore();

    c.save();
    roundRectPath(c, x, y, dockW, dockH, dockH / 2.15);
    c.strokeStyle = theme.dockEdge;
    c.lineWidth = 0.75;
    c.stroke();
    c.restore();

    apps.forEach((app, i) => {
      const ix = x + inset + i * (icon + gap);
      const iy = y + inset;
      const rr = icon * 0.22;
      roundRectPath(c, ix, iy, icon, icon, rr);
      c.fillStyle = app.fill;
      c.fill();
      const gloss = c.createLinearGradient(ix, iy, ix, iy + icon * 0.55);
      gloss.addColorStop(0, "rgba(255,255,255,0.32)");
      gloss.addColorStop(1, "rgba(255,255,255,0)");
      c.fillStyle = gloss;
      c.fill();
      if (app.talkie) {
        c.fillStyle = "rgba(255,255,255,0.92)";
        const barW = icon * 0.1;
        const midX = ix + icon / 2;
        const baseY = iy + icon * 0.72;
        [[-1.4, 0.42], [0, 0.58], [1.4, 0.34]].forEach((pair) => {
          const h = icon * pair[1];
          roundRectPath(c, midX + icon * 0.12 * pair[0] - barW / 2, baseY - h, barW, h, barW / 2);
          c.fill();
        });
      }
    });
  }

  function paintDesktop(c, m, appearance) {
    const theme = DESKTOP_THEMES[appearance] || DESKTOP_THEMES.light;
    paintMenuBar(c, m, theme);
    paintDock(c, m, theme);
  }

  function paintStageBackdrop(c, key, m) {
    const spec = STAGE_BACKDROPS[key] || STAGE_BACKDROPS.none;
    spec.forEach((band) => {
      if (band.fill) {
        c.fillStyle = band.fill;
        c.fillRect(m.bx, m.by, m.bw, m.bh);
        return;
      }
      if (band.checker) {
        const size = 18;
        c.fillStyle = band.checker[1];
        c.fillRect(m.bx, m.by, m.bw, m.bh);
        c.fillStyle = band.checker[0];
        for (let yy = 0; yy < m.bh; yy += size) {
          for (let xx = 0; xx < m.bw; xx += size) {
            if (((xx / size) | 0) % 2 === ((yy / size) | 0) % 2) {
              c.fillRect(m.bx + xx, m.by + yy, Math.min(size, m.bw - xx), Math.min(size, m.bh - yy));
            }
          }
        }
        return;
      }
      if (band.desktop) {
        paintDesktop(c, m, band.desktop);
        return;
      }
      if (band.menubar) {
        // Legacy strip — kept so a hand-authored table still draws.
        c.fillStyle = band.menubar;
        c.fillRect(m.bx, m.by, m.bw, Math.max(22, Math.min(28, m.bw * 0.014)));
        return;
      }
      let grad;
      if (band.r) {
        // Canvas radial gradients are circular; the CSS presets are
        // elliptical. Scale the space, draw a circle, restore.
        const cx = m.bx + m.bw * band.cx;
        const cy = m.by + m.bh * band.cy;
        const rx = m.bw * band.rx;
        const ry = m.bh * band.ry;
        const rad = Math.max(rx, ry);
        c.save();
        c.translate(cx, cy);
        c.scale(rx / rad, ry / rad);
        grad = c.createRadialGradient(0, 0, 0, 0, 0, rad);
        band.stops.forEach((s) => grad.addColorStop(s[0], s[1]));
        c.fillStyle = grad;
        // Oversized so the scaled fill still covers the box.
        c.fillRect(-rad * 2, -rad * 2, rad * 4, rad * 4);
        c.restore();
        return;
      }
      // CSS gradient angles run clockwise from "to top"; canvas wants a
      // vector. Convert, then span the box diagonal.
      const rads = ((band.l - 90) * Math.PI) / 180;
      const halfW = m.bw / 2;
      const halfH = m.bh / 2;
      const cx = m.bx + halfW;
      const cy = m.by + halfH;
      const len = Math.abs(m.bw * Math.cos(rads)) + Math.abs(m.bh * Math.sin(rads));
      grad = c.createLinearGradient(
        cx - (Math.cos(rads) * len) / 2,
        cy - (Math.sin(rads) * len) / 2,
        cx + (Math.cos(rads) * len) / 2,
        cy + (Math.sin(rads) * len) / 2,
      );
      band.stops.forEach((s) => grad.addColorStop(s[0], s[1]));
      c.fillStyle = grad;
      c.fillRect(m.bx, m.by, m.bw, m.bh);
    });
  }

  // Backdrop + drop shadow, drawn before the capture. The shadow is cast by
  // an opaque rounded rect standing in for the capture; the capture itself
  // is then clipped to the same path by render().
  function drawStageBehindCapture(ctx, stage, w, h, opts) {
    const m = stageMetrics(stage, w, h);
    const backdrop = (stage.backdrop && stage.backdrop.preset) || "none";

    ctx.save();
    ctx.beginPath();
    ctx.rect(m.bx, m.by, m.bw, m.bh);
    ctx.clip();
    const customColor = stage.backdrop && stage.backdrop.color;
    if (customColor) {
      // User-defined canvas background — a solid fill, not a preset key.
      ctx.fillStyle = customColor;
      ctx.fillRect(m.bx, m.by, m.bw, m.bh);
    } else if (!(opts && opts.forExport && backdrop === "none")) {
      // The checkerboard marks transparency for the editor only. An export of
      // the Transparent backdrop must carry alpha, not baked checker pixels.
      paintStageBackdrop(ctx, backdrop, m);
    }
    ctx.restore();

    const shadow = FRAME_SHADOWS[String((stage.frame && stage.frame.shadow) || "none").toLowerCase()];
    if (shadow) {
      ctx.save();
      ctx.shadowColor = shadow.color;
      ctx.shadowBlur = shadow.blur;
      ctx.shadowOffsetY = shadow.dy;
      ctx.fillStyle = "#000";
      roundRectPath(ctx, 0, 0, w, h, m.radius);
      ctx.fill();
      ctx.restore();
    }
    return m;
  }

  function drawStageFrameBorder(ctx, stage, m, w, h) {
    const border = FRAME_BORDERS[String((stage.frame && stage.frame.border) || "off").toLowerCase()];
    if (!border) return;
    ctx.save();
    ctx.strokeStyle = border.color;
    ctx.lineWidth = border.width;
    roundRectPath(ctx, 0, 0, w, h, m.radius);
    ctx.stroke();
    ctx.restore();
  }

  // Window chrome sits on top of the capture, clipped to the same rounded
  // frame. Light uses real traffic-light colours; Dark keeps them too —
  // macOS still shows coloured buttons on dark title bars.
  function drawStageChrome(ctx, stage, m, w, h) {
    const kind = String((stage.frame && stage.frame.chrome) || "none").toLowerCase();
    if (kind !== "light" && kind !== "dark") return;
    const barH = Math.max(18, Math.min(28, w * 0.014));
    const light = kind === "light";
    ctx.save();
    roundRectPath(ctx, 0, 0, w, h, m.radius);
    ctx.clip();
    ctx.fillStyle = light ? "#e9e4da" : "#1e232b";
    ctx.fillRect(0, 0, w, barH);
    ctx.fillStyle = light ? "rgba(20,22,28,0.12)" : "rgba(255,255,255,0.08)";
    ctx.fillRect(0, barH - 0.5, w, 0.5);

    const d = Math.max(10, Math.min(13, barH * 0.46));
    const gap = d * 0.66;
    const cy = barH / 2;
    let cx = Math.max(10, m.radius * 0.55 + d);
    const lights = ["#FF5F57", "#FEBC2E", "#28C840"];
    lights.forEach((color) => {
      ctx.beginPath();
      ctx.arc(cx, cy, d / 2, 0, Math.PI * 2);
      ctx.fillStyle = color;
      ctx.fill();
      const shine = ctx.createRadialGradient(cx - d * 0.18, cy - d * 0.18, 0, cx, cy, d / 2);
      shine.addColorStop(0, "rgba(255,255,255,0.45)");
      shine.addColorStop(1, "rgba(255,255,255,0)");
      ctx.fillStyle = shine;
      ctx.fill();
      cx += d + gap;
    });
    ctx.restore();
  }

  window.TalkieStage = {
    BACKDROPS: STAGE_BACKDROPS,
    SHADOWS: FRAME_SHADOWS,
    BORDERS: FRAME_BORDERS,
    roundRectPath: roundRectPath,
    metrics: stageMetrics,
    paintBackdrop: paintStageBackdrop,
    drawBehindCapture: drawStageBehindCapture,
    drawFrameBorder: drawStageFrameBorder,
    drawChrome: drawStageChrome,
  };
})();
