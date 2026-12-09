---
id: hyper-keys
title: Hyper keys
summary: Talkie's shortcut layer for capture, markup, pinned delivery, and agent voice.
category: shortcuts
tags: [hyper, hotkey, chord, shortcuts, keybindings]
updated: 2026-09-18
surfaces:
  - { label: "Shortcut settings",        url: "talkie://settings/agent" }
  - { label: "Open Screenshots",         url: "talkie://open/screenshots" }
shortcuts:
  - { chord: "⌃⌥⇧⌘S",   action: "Screenshot HUD",       default: false }
  - { chord: "⌃⌥⇧⌘M",   action: "Screenshot to markup", default: false }
  - { chord: "⌃⌥⇧⌘R",   action: "Screen Recording HUD", default: false }
  - { chord: "⌃⌥⇧⌘V",   action: "Quick Paste",          default: false }
  - { chord: "⌃⌥⇧⌘T",   action: "Talk to Agents",       default: false }
  - { chord: "⌃⌥⇧⌘3",   action: "Fullscreen capture",   default: true }
  - { chord: "⌃⌥⇧⌘4",   action: "Region capture",       default: true }
  - { chord: "⌃⌥⇧⌘6",   action: "Window capture",       default: true }
  - { chord: "⌃⌥⇧⌘Z",   action: "Desktop magnifier",    default: false }
  - { chord: "⌃⌥⇧⌘P",   action: "Pin capture target",   default: false }
  - { chord: "⌃⌥⇧⌘J",   action: "Deliver and jump",     default: false }
  - { chord: "⌃⌥⇧⌘Esc", action: "Markup Safety",        default: false }
  - { chord: "⌥⌘T",     action: "Toggle Recording",     default: false }
  - { chord: "Right ⌥", action: "Push-to-Talk",         default: false }
  - { chord: "⌥⌘V",     action: "Queue Picker",         default: false }
  - { chord: "⌥⌘E",     action: "Compose",              default: false }
  - { chord: "⌥⌘Y",     action: "Speak Selection",      default: false }
related: [tray-shelf, compose-diffs, context-rules, toggle-recording]
agent_facts:
  - "Hyper means Control + Option + Shift + Command held together (⌃⌥⇧⌘)."
  - "Talkie Agent owns the shipped shortcuts. Rebind them in Talkie Agent → Settings → Shortcuts."
  - "Hyper+T opens Talk to Agents. The Tray Shelf and Tray Viewer are retired."
  - "Capture shortcuts register only while the capture feature is enabled."
---

The Hyper key is **⌃⌥⇧⌘**: Control, Option, Shift, and Command held
together. Talkie uses this combination as a layer for capture and agent actions.

## Default bindings

| Chord | Action |
| --- | --- |
| `Hyper+S` | Open the Screenshot HUD. Press A for region, S for fullscreen, or D for window. |
| `Hyper+M` | Open the Screenshot HUD with markup enabled. |
| `Hyper+R` | Open the Screen Recording HUD. |
| `Hyper+V` | Show as many as five recent captures in Quick Paste. Deliver queued screenshots and return to the pinned input. |
| `Hyper+T` | Open Talk to Agents. |
| `Hyper+3` | Capture the full screen immediately. |
| `Hyper+4` | Capture a region immediately. |
| `Hyper+6` | Capture a window immediately. |
| `Hyper+Z` | Freeze a region and place a magnified copy on the desktop. |
| `Hyper+P` | Pin the frontmost app, window, and focused input as the capture target. |
| `Hyper+J` | Deliver queued screenshots and return to the pinned input. |
| `Hyper+Esc` | Dismiss markup and all capture surfaces. |
| `⌥⌘T` | Toggle the active recording. |
| `Right ⌥` | Record while you hold the key. Double-tap it to latch. |
| `⌥⌘V` | Show the picker for queued transcriptions. |
| `⌥⌘E` | Capture the current selection and open Compose. |
| `⌥⌘Y` | Speak the selected text. |

The Tray Shelf and Tray Viewer are retired. `Hyper+T` and `Hyper+P` now perform
the actions shown in the table. Talkie no longer ships a `Hyper+5` action.

## Rebind a shortcut

Open **Talkie Agent → Settings → Shortcuts**. Select a shortcut button, then
press the new combination. Talkie Agent owns shortcut registration and applies
the new binding immediately.

Capture shortcuts register only while the capture feature is enabled.

## When a shortcut does not fire

Open **Talkie Agent → Settings → Shortcuts** and check the registration dot.
Another app or macOS can already own the combination. If registration failed,
select a different combination.
