---
id: dictation-delivery
title: Dictation in editors, terminals, and browsers
summary: Deliver Friday's headline in place: write Markdown in the Editor, shell commands in a terminal, or text with page context in a browser.
category: delivery
tags: [dictation, paste, clipboard, delivery, editor, terminal, bash, browser, accessibility]
updated: 2026-08-27
surfaces:
  - { label: "Dictation settings", url: "talkie://settings/agent" }
  - { label: "Context rules",      url: "talkie://context" }
shortcuts:
  - { chord: "⌥⌘V", action: "Paste queue picker",      default: false }
  - { chord: "⌥⌘Y", action: "Speak Selection",         default: false }
  - { chord: "⌥⌘E", action: "Compose with selection",  default: false }
related: [toggle-recording, context-rules, capture-context, hyper-keys]
agent_facts:
  - "Paste mode copies the transcript before delivery; Clipboard Only copies it without inserting it."
  - "Accessibility permission is required for automatic delivery into other apps."
  - "TextInserter uses terminal-specific delivery, then direct Accessibility insertion for other apps, and learns per app whether verified AX insertion works."
  - "Direct AX insertion replaces selected text and verifies the result by reading it back before remembering that app."
  - "Press Enter after paste can execute a dictated command in a terminal."
  - "The Bash Dictation (Terminal) App Profile preset converts protocol words — 'git space push space dash u' — into bash syntax like 'git push -u' without an LLM."
  - "Browser context can include the current page URL; selection processing defaults to a summary in browsers and an explanation in terminals and code editors."
  - "The Editor accepts in-place Markdown dictation and can compare saved revisions."
---

Friday's delivery story is concrete: dictate Markdown directly in the
**Editor**, speak shell syntax into a **terminal**, or write in a **browser**
while Talkie captures the page URL as context.

## Choose paste or Clipboard Only

In **Talkie Agent → Settings → Output**, choose one routing mode:

- **Paste** copies the transcript first, then delivers it to the target app.
- **Clipboard Only** copies the transcript and stops. Paste it yourself when
  automatic insertion would be risky.

Automatic delivery requires **Accessibility** permission. For non-terminal
apps, Talkie first tries direct Accessibility insertion. It reads the field
back to verify the result, remembers apps where that method works, and falls
back to clipboard paste when it does not. If text is selected, direct
insertion replaces that selection; otherwise it inserts at the cursor.

The Output page also controls whether selected text is replaced in place and
how much app context Talkie captures. Hold Shift while recording when you want
the selected-text flow to open Scratchpad instead.

## Terminal: dictate a command safely

Talkie chooses a delivery strategy for the terminal:

- **iTerm2** uses AppleScript `write text`.
- **Terminal.app** uses AppleScript `do script`.
- **Ghostty, Warp, Hyper, and WezTerm** use clipboard paste.

Add the **Bash Dictation (Terminal)** App Profile in Context rules when you
want deterministic shell vocabulary. For example, "git space push space dash
u" becomes `git push -u`. The profile uses the protocol processor, not an LLM.

Treat **Press Enter after paste** as a submit switch. In a terminal, Return
executes the delivered line. Leave it off when you want to inspect or edit a
command first, and prefer **Clipboard Only** for multi-line commands that you
need to review.

## Browser: use the current page

When context capture is enabled, Talkie can include the browser's current URL
with the dictation context. Browser apps include Safari, Chrome-family
browsers, Firefox, Arc, and ChatGPT. Selection processing is category-aware:
browser selections default to a **summary**, while terminal and code-editor
selections default to an **explanation**. Change these per-category choices in
the Selection settings.

## Editor: dictate Markdown in place

Open **Editor** from the sidebar and place the cursor in the Markdown document.
Dictation inserts into the editor in place. Select existing text first when
you want the delivery to replace it. The Editor stores document revisions and
can compare two saved revisions, so you can inspect how the document changed.

When you deliver queued screenshots into a Markdown-capable target, Talkie
places Markdown image references on the clipboard. The exact delivery depends
on the target: for example, VS Code receives a `![Talkie Capture](<path>)`
reference, while Xcode receives a plain Markdown link.
