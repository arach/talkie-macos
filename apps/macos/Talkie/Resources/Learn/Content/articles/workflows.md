---
id: workflows
title: Workflows and triggers
summary: Multi-step pipelines that run from automations, manual surfaces, or external callers — each step pipes its output into the next.
category: workflows
tags: [workflow, automation, trigger, llm, shell, pipeline, mcp, cli]
updated: 2026-08-27
surfaces:
  - { label: "Open Workflows",     url: "talkie://workflows" }
  - { label: "Automation settings",url: "talkie://settings/helpers" }
  - { label: "Models settings",    url: "talkie://settings/models" }
shortcuts:
  - { chord: "⌥⌘T", action: "Toggle Recording", default: false }
related: [context-rules, console-agents, llm-providers]
agent_facts:
  - "A workflow is a JSON-defined chain of steps; each step's output is referenced by later steps via {{output_key}}."
  - "Workflows run from automations (on memoCreated or dictationEnded, or on a schedule), from manual surfaces (Workflows library, memo detail, capture context menu, Compose, voice), or externally via the Talkie gateway's /workflows/run endpoint, talkie_run_workflow MCP tool, and the `talkie workflows run` CLI."
  - "App profiles and context rules do not trigger workflows; per-workflow app scoping lives in the workflow's own preferences."
  - "Step types: llm, shell, webhook, email, notification, appleNotes, appleReminders, appleCalendar, clipboard, saveFile, createNote, conditional, transform, transcribe, speak, trigger, intentExtract, executeWorkflows, and cloudUpload."
  - "User workflows live in '<appSupport>/workflows/user/<slug>.json'; templates ship in Resources/WorkflowTemplates."
---

A workflow is an ordered chain of steps. Each step writes to an
`outputKey`; later steps reference earlier output with `{{key}}`. The
transcript of the current recording is always available as
`{{TRANSCRIPT}}`.

## Running a workflow

- **Automations** — fire on `memoCreated` or
  `dictationEnded`, or on a schedule.
- **Manual run** — from the Workflows library, a memo's detail view,
  the capture context menu, Compose, or by voice.
- **External** — the authenticated Talkie gateway endpoint
  `POST /workflows/run`, `talkie_run_workflow` MCP tool, and
  `talkie workflows run` CLI run workflows from external callers.

App profiles and context rules don't trigger workflows. Each workflow's
own preferences hold its per-app scoping.

## Step vocabulary

- **`llm`** — generate or transform text with a prompt
- **`transform`** / **`conditional`** — reshape output, gate later steps
- **`shell`** — run a local executable (timeouts, env, stdin supported)
- **`saveFile`** / **`clipboard`** / **`createNote`** — persist or expose the result
- **`speak`** / **`notification`** — surface output
- **`appleNotes`** / **`appleReminders`** / **`appleCalendar`** — write into Apple apps
- **`webhook`** / **`email`** / **`cloudUpload`** — outbound actions
- **`transcribe`** / **`trigger`** — re-run transcription, fire follow-ons
- **`intentExtract`** + **`executeWorkflows`** — fan out into other workflows by intent

## Authoring

The simplest workflow has one `llm` step against `{{TRANSCRIPT}}`. See
`Resources/WorkflowTemplates/quick-summary.json` for the smallest
shipped example. Author user workflows into
`<appSupport>/workflows/user/<slug>.json`.
