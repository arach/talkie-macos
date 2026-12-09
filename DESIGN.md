---
name: Talkie
description: Native instrument chassis for a multi-modal capture system.
colors:
  porcelain: "#FAFBFC"
  porcelain-alt: "#F3F4F6"
  porcelain-card: "#FFFFFF"
  porcelain-pane: "#FFFFFF"
  navy-bay: "#142238"
  navy-bay-alt: "#101D30"
  navy-bay-deep: "#08111F"
  ink: "#1B1F23"
  ink-dim: "#2F343A"
  ink-muted: "#5C6168"
  ink-faint: "#787D84"
  ink-subtle: "#9A9FA6"
  phosphor-cobalt: "#2F63D8"
  phosphor-cobalt-lit: "#78A6FF"
  panel-ink: "#F3F7FC"
  recording: "#FF3B30"
  failure: "#B4472A"
rounded:
  xs: "4px"
  sm: "8px"
  md: "12px"
  lg: "16px"
  xl: "24px"
spacing:
  xxs: "2px"
  xs: "6px"
  sm: "10px"
  md: "14px"
  lg: "20px"
  xl: "28px"
  xxl: "40px"
typography:
  display:
    fontFamily: "Cormorant Garamond, Palatino, Georgia, serif"
    fontSize: "32px"
    fontWeight: 400
    lineHeight: 1.1
    letterSpacing: "normal"
  headline:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "18px"
    fontWeight: 600
    lineHeight: 1.2
  title:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "15px"
    fontWeight: 600
    lineHeight: 1.25
  body:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.4
  label:
    fontFamily: "JetBrains Mono, SF Mono, ui-monospace, monospace"
    fontSize: "10px"
    fontWeight: 600
    lineHeight: 1.2
    letterSpacing: "0.2em"
components:
  button-primary:
    backgroundColor: "{colors.phosphor-cobalt}"
    textColor: "{colors.panel-ink}"
    rounded: "{rounded.sm}"
    padding: "8px 16px"
    height: "32px"
  button-primary-hover:
    backgroundColor: "{colors.navy-bay}"
    textColor: "{colors.panel-ink}"
    rounded: "{rounded.sm}"
    height: "32px"
  button-secondary:
    backgroundColor: "{colors.porcelain-card}"
    textColor: "{colors.ink}"
    rounded: "{rounded.sm}"
    padding: "8px 16px"
    height: "32px"
  card:
    backgroundColor: "{colors.porcelain-card}"
    textColor: "{colors.ink}"
    rounded: "{rounded.md}"
    padding: "20px"
  input:
    backgroundColor: "{colors.porcelain-alt}"
    textColor: "{colors.ink}"
    rounded: "{rounded.sm}"
    padding: "8px 12px"
    height: "32px"
  chip:
    backgroundColor: "{colors.porcelain-card}"
    textColor: "{colors.phosphor-cobalt}"
    rounded: "{rounded.xs}"
    padding: "2px 6px"
  nav-item-active:
    backgroundColor: "{colors.porcelain-alt}"
    textColor: "{colors.ink}"
    rounded: "{rounded.sm}"
    padding: "6px 10px"
---

# Design System: Talkie

## Overview

**Creative North Star: "The Instrument Chassis"**

Talkie is a porcelain instrument case with a navy bay set into it and one live phosphor. The native apps are not a chat surface, not a consumer memo toy, and not an ops console. They are a fabricated piece of personal infrastructure: cool paper, recessed instrument, cobalt only when something is actually live.

The chassis is themeable. Porcelain is the product default and the values in this file. Other themes (Scope brass, Carbon, Mineral, and the rest) are skins of the same structure — canvas, bay, card, one signal — not alternate products. macOS keeps its native design language (HIG structure, SF chrome, and system materials). Brand lives in the tokens, the eyebrows, the phosphor, and the rarity of color.

Density is instrument-dense: labels are small and tracked, hit targets are obvious, primary actions are filled and lifted. The product is unhyped. The interface should feel like a tool you already own.

**Key Characteristics:**
- Cool porcelain canvas, navy recessed bay, one phosphor cobalt signal
- San Francisco carries UI chrome; mono carries transcripts, timestamps, and instrument labels
- Cards lift with real shadow; Liquid Glass is garnish on macOS 26, never the depth language
- Tactile, confident controls — filled primary, obvious targets, more chrome rather than ghost
- Recording red is the only other hue, and only while recording

### Scope type ladder (macOS, 2026-09-06)

Three voices, twelve roles, whole-point sizes. Views on Scope surfaces pick a role from `ScopeType`; nothing calls `display(size:)`, `mono(size:)`, or `.system(size:)` directly. SF Symbol icon sizes are the one exception.

| Voice | Role | Size / weight | Wears on |
|---|---|---|---|
| Display (Cormorant Garamond) | `hero` / `heroCompact` | 34 / 26 regular | Bay stat numerals |
| | `title` | 14 medium | Panel titles: Meetings, Voice, Content, Workflows, Console |
| | `rowTitle` | 12 medium | A meeting, a workflow run, a memo |
| | `note` | 11 regular | Excerpts, decisions, readout captions |
| Mono (JetBrains Mono) | `eyebrow` | 10 semibold | Section eyebrows: AGENT · RECENT · ROUTINES |
| | `channel` | 9 semibold | Sub-band labels and links: MEMOS · ALL MEMOS → |
| | `chrome` | 8 semibold | Small-caps metadata labels |
| | `value` | 9 medium | Readout values beside a channel label |
| | `chromeValue` | 8 medium | Timestamps and durations beside chrome |
| | `code` | 11 regular | Console lines, paths, glyph markers |
| Body (SF Pro) | `body` | 12 regular | Transcript previews, descriptions, row labels |
| | `caption` | 11 regular | Subtitles, hints |

Labels are semibold, readouts are medium: the weight tells you whether you are reading a name or a number.

## Colors

Pale paper, graphite ink, one lit signal. Warm cream, navy-tinted gray, and a second brand hue are out. Cobalt is spent on marks and lines — selection bars, dots, traces, primary actions — never on area washes; selection and hover washes are neutral ink.

### Primary
- **Phosphor Cobalt** (`{colors.phosphor-cobalt}` light / `{colors.phosphor-cobalt-lit}` dark): the sole live/active/completion signal. Recording dots that are *live*, selected lanes, active traces, primary fills. Rarity is the point.

### Neutral
- **Porcelain** (`{colors.porcelain}`): page canvas. Near-white pale porcelain paper, never cream.
- **Porcelain Alt** (`{colors.porcelain-alt}`): sidebar / bay-in-light, search fields, inset wells.
- **Porcelain Card** (`{colors.porcelain-card}`): raised card face. Pure white.
- **Ink** (`{colors.ink}`): primary labels and body.
- **Ink Muted** (`{colors.ink-muted}`): secondary copy.
- **Ink Faint** (`{colors.ink-faint}`): timestamps, metadata, placeholders.

### Navy Bay
- **Navy Bay** (`{colors.navy-bay}`): the recessed instrument panel embedded in porcelain — live readouts, tape, consoles. Same plate in light and dark; it does not invert to paper.
- **Panel Ink** (`{colors.panel-ink}`): type and ticks on the navy plate.

### Semantic (not themed)
- **Recording** (`{colors.recording}`): capture-in-progress only. Apple red. Never a brand accent, never a theme signal.
- **Failure** (`{colors.failure}`): degraded / error / dropped. Terracotta, with a darker light-mode half so it survives on paper.

### Named Rules
**The One Signal Rule.** Phosphor cobalt is the only brand hue on a given screen. Completion, selection, and live state share it. A second accent is a bug unless it is Recording red during capture.

**The Porcelain Not Cream Rule.** The canvas is cool. Cream, parchment, tobacco, and warm brass belong only to the Scope *theme*, never to the default chassis.

## Typography

For macOS operating UI, the consolidated [presentation role contract](docs/agents/macos-presentation.md) takes precedence over the historical ladders below. Settings and model directories use three heading roles, two reading roles, and three technical roles from `Theme.current`.

**Display Font:** Cormorant Garamond (with Palatino / Georgia) — macOS Scope display moments only, never UI chrome
**Body Font:** SF Pro (system)
**Label/Mono Font:** JetBrains Mono on Scope surfaces; Monaspace Neon Var for macOS transcripts

**Character:** SF is the operating system speaking. Mono is the instrument speaking. The serif is a rare named moment, not a second UI face.

### Hierarchy
- **Display** (regular, 32pt, 1.1): Cormorant on macOS Scope named moments only.
- **Headline** (semibold, 18pt): screen and section titles. Always `fontHeadlineBold` / SF semibold.
- **Title** (semibold, 15pt): card titles, row primaries.
- **Body** (regular, 13–16pt): chrome copy on SF; transcripts on mono at 14pt.
- **Label** (semibold mono, 10pt, +2pt tracking, uppercase): eyebrows, channel codes, section names. A label is always this, not a smaller SF.

### Named Rules
**The Two Voices Rule.** SF Pro owns buttons, navigation, and settings. Mono owns transcripts, timestamps, eyebrows, and channel codes. Do not set body copy in mono or instrument labels in SF.

**The System Type Rule.** Use system text styles for chrome. Hard-coded point sizes are for instrument labels (10pt / 9pt / 8pt) that must stay instrument-sized.

## Layout

Shared portable scale is TalkieKit `Spacing`: 2 / 6 / 10 / 14 / 20 / 28 / 40. The macOS app additionally rounds to an 8pt grid (2 / 4 / 8 / 12 / 16 / 24 / 32 / 48) and a 20pt card inset. When in doubt, round to 8.

Page chrome: 24pt horizontal padding on macOS, 44pt header band, 16pt between major sections. Cards inset 20pt. Buttons are 32pt tall with 16pt horizontal padding.

macOS window classes: compact <700 (single column, sheets), medium 700–1000, wide 1000–1400, spacious >1400. Detail bodies left-align until the canvas is 1600pt, then re-center. Sidebar 160–280, list 220–400, inspector 280–400.


## Elevation & Depth

Cards lift. The primary depth cue is a real shadow under a lighter card face on a slightly darker porcelain page. Liquid Glass on macOS 26 is optional garnish on that card, never a substitute for the lift. Older macOS falls back to the same fill + hairline + shadow.

Navy bays do not lift; they recess. A bay is a dark plate set into porcelain, not a floating dark card.

Phosphor glow (4–6pt colored halo) is reserved for live signal — dots, eyebrows on a bay, traces. It is not a general-purpose drop shadow.

### Shadow Vocabulary
- **Card small** (`0 2px 4px rgba(0,0,0,0.05)`): compact rows, chips, tight chrome.
- **Card medium** (`0 4px 8px rgba(0,0,0,0.08)`): default cards and Home widgets.
- **Card large** (`0 8px 16px rgba(0,0,0,0.12)`): sheets, raised inspectors, hero cards.

### Named Rules
**The Lifted Card Rule.** A card is lighter than the page it sits on, then shadowed. Never darken a card to separate it from porcelain.

**The Glass-Is-Garnish Rule.** Use system materials where the OS expects them (bars, menus, macOS 26 cards). Do not invent extra blur, and do not rely on glass to create hierarchy.

## Shapes

Continuous rounded rectangles. Base ladder: 4 / 8 / 12 / 16 / 24. Cards use 12 (md) or 16 (lg). Channel labels use 2–3pt. Pills and avatars go full.

Hairlines are 0.5pt ink at 8–30% opacity, not 1pt gray strokes. Scope card borders are 0.5pt. Do not draw 1px CSS-style rings on native surfaces.

The macOS Scope theme halves the radius ladder (×0.5) for a sharper instrument. Porcelain / default uses the full ladder. Do not mix the two on one screen.

### Named Rules
**The Hairline Rule.** Dividers and card edges are 0.5pt. A 1pt border is a mistake unless it is a 3pt recording ring.

## Components

Controls are tactile and confident: filled primary, obvious targets, visible chrome. Color stays rare.

### Buttons
- **Shape:** continuous rounded rect, 8pt (sm), 32pt height
- **Primary:** Phosphor Cobalt fill, panel-ink label, 8×16 padding. Hover darkens to Navy Bay, not a brighter blue
- **Secondary:** porcelain card fill, ink label, 0.5pt hairline, same height
- **Destructive:** Failure terracotta, used only for discard / delete
- **Icon:** 24pt hit; hover lifts 1–2pt on macOS.

### Chips
- **Channel label:** 9pt mono caps, 2pt radius, hairline stroke, no fill at rest. Phosphor fill + stroke only when the channel is active
- **Filter chip:** porcelain card, ink, 8pt radius; cobalt only when selected

### Cards / Containers
- **Corner Style:** 12pt default, 16pt for large Home / sheet cards
- **Background:** Porcelain Card on Porcelain canvas
- **Shadow Strategy:** medium card shadow; glass optional on macOS 26
- **Border:** 0.5pt hairline as a fallback edge, not a frame
- **Internal Padding:** 20pt (`Spacing.cardInset`) on macOS

### Inputs / Fields
- **Style:** Porcelain Alt well, 8pt radius, 32pt height, SF body
- **Focus:** 0.5pt Phosphor Cobalt hairline, no glow ring
- **Search:** pill in the chrome band, muted placeholder

### Navigation
- **macOS:** sidebar on Porcelain Alt; active row is a filled 8pt pill, 3pt leading cobalt tick optional. Settings live at the bottom.
- **Eyebrow:** 10pt mono caps, +2pt tracking, optional leading dot. Cobalt on porcelain; panel-ink on a bay.

### Instrument parts (signature)
- **Phosphor dot:** 6pt circle, cobalt (or recording red while capturing), 4pt halo. Pulse only when live, and never under Reduce Motion.
- **Navy bay:** `#142238` plate, panel-ink type, cobalt trace. Used for live readouts, meeting tape, consoles — not as a page background.
- **Graticule:** 24–48pt grid at trace-faint opacity, decorative only, behind bay content.

## Do's and Don'ts

### Do:
- **Do** treat Porcelain + Navy Bay + Phosphor Cobalt as the default chassis, even when a theme is applied — themes recolor the same structure.
- **Do** lift cards with a lighter face + real shadow. Put live signal on the navy bay or as a rare cobalt fill.
- **Do** use SF for chrome and mono for transcripts, eyebrows, and timestamps.
- **Do** keep primary actions filled, 32pt (macOS), and obvious.
- **Do** honor Reduce Motion: crossfade, no pulse, no parallax.

### Don't:
- **Don't** introduce a second brand hue. Recording red is capture-only; failure terracotta is error-only.
- **Don't** use cream, parchment, or amber phosphor on the default chassis (those belong to the Scope theme).
- **Don't** set UI chrome in Cormorant, Geist, or mono.
- **Don't** replace card shadow with glass, glow, or a darker card fill.
- **Don't** auto-record, auto-upload, or decorate a capture moment with extra chrome. The dictation hotkey stays empty.
