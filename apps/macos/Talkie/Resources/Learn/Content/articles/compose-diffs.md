---
id: compose-diffs
title: Compose edits and diffs
summary: Voice instructions revise existing text in Compose; the change shows as an inline diff before you accept.
category: compose
tags: [compose, drafts, diff, voice-edit, dictation]
updated: 2026-09-18
surfaces:
  - { label: "Open Compose",        url: "talkie://compose" }
  - { label: "Dictation settings",  url: "talkie://settings/agent" }
shortcuts:
  - { chord: "⌥⌘T",    action: "Toggle Recording", default: false }
  - { chord: "Right ⌥", action: "Push to Talk",     default: false }
  - { chord: "⌥⌘Y", action: "Speak Selection",    default: false }
related: [workflows, context-rules, llm-providers]
agent_facts:
  - "Compose is the surface where dictated and AI-polished text lives — the sidebar item is 'Compose'; the Scope theme titles the page 'Drafts'."
  - "A voice instruction in Compose revises the existing text and returns an inline diff."
  - "Diffs are accepted or rejected as a whole — there is no span-by-span accept."
  - "Select text before a rewrite to limit its scope; without a selection, Compose rewrites the full draft."
  - "The rewrite model comes from Compose's own picker, then the global selection, then the first available provider; Apple Intelligence requires macOS 26."
---

Compose holds dictated text and AI-polished drafts. The sidebar item is
**Compose**; the Scope theme titles the same surface **Drafts**.

## Editing by voice

Start a recording inside an existing draft and Talkie treats your speech
as **instructions about the text**, not new dictation. For example, say
"Make the second paragraph more direct" or "drop the third bullet".

Select text before you start the rewrite to limit the change to that
selection. With no selection, Talkie sends the full draft.

When the rewrite returns, Compose shows:

- the original text and the revision side by side
- inline span markers for each change (insertions, deletions, replacements)

You can:

- **Accept** — apply the entire diff
- **Reject** — discard the rewrite, keep the original

The diff resolves as a whole; there is no span-by-span accept.

## What handles the rewrite

The rewrite model comes from Compose's own provider/model picker inside
the Compose surface. If that choice is unavailable, Talkie tries the
global provider and model, then the first available provider. Apple
Intelligence can handle the rewrite on-device on macOS 26 or later.

The **Editor** has a separate revision-comparison view for Markdown
documents. Its revision history is independent of Compose drafts.
