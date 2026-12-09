---
id: console-agents
title: Console and agents
summary: A tabbed terminal surface — each tab is a live shell or agent harness defined by a .talkierc tab definition.
category: console
tags: [console, terminal, tabs, agents, claude, shell]
updated: 2026-08-27
surfaces:
  - { label: "Open Console",       url: "talkie://console" }
  - { label: "Helpers settings",   url: "talkie://settings/helpers" }
shortcuts: []
related: [workflows, llm-providers, privacy-local-sync]
agent_facts:
  - "The Console is always available from the Tools group in the sidebar."
  - "Each Console tab is a live interactive PTY session described by a TabDefinition in .talkierc; starter templates are Claude, Pi, Talkie Shell, and Bridge Logs, plus a separate TerminalDrawer."
  - "A fresh install starts with zero Console tabs; add them from the starter picker."
  - "Console tabs are real shells and agent sessions with full write access; the per-tab readOnly flag (off by default) only locks the tab against editing and closing."
---

The Console is a tabbed terminal. It sits behind the **Console** entry
in the sidebar, under the Tools group.

## Tabs

Each tab is a live interactive PTY session described by a
`TabDefinition` in `.talkierc`: harness, model, system prompt, working directory, and
environment. A fresh install has no tabs; the starter picker offers
four templates:

- **Claude** — Claude Code with Talkie's system prompt, in the Talkie
  workspace
- **Pi** — the Pi agent harness
- **Talkie Shell** — zsh with the Talkie CLI environment loaded
- **Bridge Logs** — a shell tailing bridge log output

A separate **TerminalDrawer** slides up in the main window and runs
its own session, using the shell and directory from Terminal settings.

## Read vs write

Tabs are real shells and agent sessions with full write access —
nothing runs read-only. A per-tab `readOnly` flag (off by default)
locks the tab itself against editing and closing; it doesn't restrict
what runs inside the session.
