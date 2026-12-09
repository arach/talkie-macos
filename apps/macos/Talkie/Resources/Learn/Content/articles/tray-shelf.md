---
id: tray-shelf
title: Captures and markup
summary: Capture a screenshot, mark it up, and deliver it to a pinned input without a tray.
category: capture
tags: [screenshot, capture, markup, pin, quick-paste]
updated: 2026-08-27
surfaces:
  - { label: "Screenshots",       url: "talkie://open/screenshots" }
  - { label: "Shortcut settings", url: "talkie://settings/agent" }
shortcuts:
  - { chord: "⌃⌥⇧⌘S", action: "Screenshot HUD",       default: false }
  - { chord: "⌃⌥⇧⌘M", action: "Screenshot to markup", default: false }
  - { chord: "⌃⌥⇧⌘P", action: "Pin capture target",   default: false }
  - { chord: "⌃⌥⇧⌘J", action: "Deliver and jump",     default: false }
  - { chord: "⌃⌥⇧⌘V", action: "Quick Paste",          default: false }
related: [hyper-keys, compose-diffs, privacy-local-sync]
agent_facts:
  - "The Tray Shelf and Tray Viewer are retired."
  - "Hyper+S opens the Screenshot HUD. Press A for region, S for fullscreen, or D for window."
  - "Hyper+M opens the Screenshot HUD with markup enabled."
  - "Hyper+P pins a capture target; Hyper+J delivers queued screenshots and returns to it."
  - "A screenshot captured during a main-app memo recording attaches to that recording."
---

Talkie now uses a capture flow instead of the Tray Shelf. Start in the
Screenshot HUD, send the image to markup when needed, then deliver captures to
a pinned input.

## Capture and mark up a screenshot

1. Press **Hyper+S** to open the Screenshot HUD.
2. Press **A** for a region, **S** for fullscreen, or **D** for a window.
3. Enable Markup in the HUD to open the result in the Library markup surface.

Press **Hyper+M** to open the Screenshot HUD with Markup already enabled.
Direct capture shortcuts remain available: **Hyper+3** captures fullscreen,
**Hyper+4** captures a region, and **Hyper+6** captures a window.

## Pin a delivery target

1. Focus the input that should receive your captures.
2. Press **Hyper+P**. Talkie remembers the frontmost app, window, and focused
   input.
3. Capture one or more screenshots.
4. Press **Hyper+J** to paste the queued screenshots and return to the pinned
   input.

## Use Quick Paste

Press **Hyper+V** to open Quick Paste. The HUD shows as many as five recent
captures. Select a capture to paste it, or use the pinned target flow to deliver
queued screenshots and return to your input.

## Capture during a memo recording

If the Talkie main app is recording a memo, a screenshot captured during that
recording attaches to the memo. This behavior is separate from the retired Tray
Shelf.
