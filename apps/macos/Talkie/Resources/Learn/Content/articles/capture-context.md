---
id: capture-context
title: Capture context
summary: What Talkie notes about where you were when you dictate, take a screenshot, or record the screen, and how agents read it.
category: context
tags: [context, accessibility, metadata, screenshots, recordings, mcp, agents, privacy]
updated: 2026-09-28
surfaces:
  - { label: "Dictation settings", url: "talkie://settings/agent" }
  - { label: "App profiles",       url: "talkie://context" }
shortcuts: []
related: [dictation-delivery, context-rules, tray-shelf, privacy-local-sync]
agent_facts:
  - "Dictations record the start app (name, bundle ID, window title), the end app when it differs, and the browser URL, document path, or terminal working directory when available."
  - "With Detail level set to Full context, Talkie also reads the focused field's role and value and any selected text through macOS Accessibility; these are used at dictation time and are not saved with the record."
  - "Screenshots store the app, bundle ID, window title, display, and capture mode, plus OCR text and an optional vision description in a hidden sidecar next to the image."
  - "Screen recordings sample the front window every second and save a visual-context bundle: visual-context.json, a visual-context.md timeline, a contact sheet, and frames."
  - "The talkie_get MCP tool returns a captureContext object (app, endApp, browserURL, documentURL, terminalWorkingDir); talkie_get and talkie_assets return screenshot and clip metadata."
  - "Talkie Agent → Settings → Output → Context capture sets the Detail level: Off, Apps & titles only, or Full context. 'Capture context this session' resets when Talkie Agent quits."
  - "Talkie does not save full accessibility-tree dumps."
---

Talkie keeps a small record of where you were when you captured something:
the app, the window, and the page or folder you were in. It shows this next
to the capture, and it passes it to agents so they don't have to ask.

## Dictation

At the moment you press the hotkey, Talkie notes the front app and its window
title. After the text is delivered, it fills in the rest in the background:

- **Browser URL** for Safari, Chrome-family browsers, Firefox, Arc, and ChatGPT.
- **Document** path, when the app exposes one.
- **Terminal working directory**, read from the terminal's window title.
- **End app**, if you finished somewhere other than where you started.

With **Full context** on, Talkie also reads the field you're typing in and
any text you've selected, through macOS Accessibility. Talkie uses them while
it handles the dictation, for example to refine selected text. It doesn't save
them with the record.

Open a dictation in History to see the **Source**, **Window**, **URL** or
**Document**, and **Directory** pills.

## Screenshots

Each screenshot keeps the app, bundle ID, window title, display, and capture
mode it came from. Talkie also reads the text in the image (OCR) and can add
a short vision description. Both are stored in a hidden sidecar next to the
image and appear in the screenshot inspector.

AppShot also remembers the input field you pinned with Hyper P, so it can
deliver screenshots back to that field with Hyper J.

## Screen recordings

While a recording runs, Talkie notes which window is in front once a second.
When it finishes, Talkie saves a visual-context bundle with a timeline
summary, a contact sheet, and sampled frames. When you deliver the recording,
a "Visual context captured:" block with links to the bundle goes with it.

## How agents read it

- The **talkie_get** MCP tool returns a `captureContext` object with the app,
  end app, browser URL, document, and terminal working directory.
- **talkie_get** and **talkie_assets** return screenshot and clip metadata
  (app, window, capture mode), with file paths rather than image data.
- The CLI's `talkie dictations --json` includes the full metadata.

## Choosing how much is captured

In **Talkie Agent → Settings → Output → Context capture**, set **Detail level**:

- **Off**: no app context.
- **Apps & titles only**: the app and window title.
- **Full context**: the above, plus URLs, documents, working directories, and
  the focused field and selection.

**Capture context this session** turns it off until Talkie Agent quits. Talkie
doesn't save full accessibility trees.
