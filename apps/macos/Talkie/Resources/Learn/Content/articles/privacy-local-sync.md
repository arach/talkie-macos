---
id: privacy-local-sync
title: Privacy and local storage
summary: Recordings and context start on your Mac. Configured AI providers, agents, and remote clients can receive the content you send them.
category: privacy
tags: [privacy, local, bridge, on-device, keychain]
updated: 2026-10-27
surfaces:
  - { label: "Provider keys",       url: "talkie://settings/providers" }
  - { label: "Settings",           url: "talkie://settings" }
shortcuts: []
related: [llm-providers, console-agents, capture-context]
agent_facts:
  - "Recordings, transcripts, and context are stored locally on your Mac."
  - "Cloud transcription and AI providers receive the content submitted to them."
  - "Agent tools may read or transmit context according to their own configuration and permissions."
  - "The Bridge API uses port 19825, app HTTP uses 19826, and agent HTTP uses 19827."
---

Recordings, transcripts, notes, and workflow history are stored locally. The
macOS companion does not include a CloudKit sync service.

## What can leave your Mac

- **Cloud transcription and AI providers** receive audio, text, or other context
  when you use those providers.
- **Agent sessions** receive the context you attach or send. External agent tools
  have their own network access, authentication, and permissions.
- **Workflow integrations** can send data through webhooks, email, or uploads
  when those steps run.
- **Paired clients** can access the bridge within the configured network and
  authentication boundaries.
- **Model and dependency downloads** contact their respective providers.

Review the selected provider and attached context before sending sensitive
content. Provider credentials use the application's credential storage; keep
keys, local settings, and logs out of shared captures and repositories.

## Local bridge

The bridge uses port **19825**; app HTTP uses **19826** and agent HTTP uses
**19827**. Local mode binds to loopback. Remote modes support paired clients over
Tailscale, or an explicitly enabled LAN connection. Sensitive local routes use a
bearer token, and paired clients use request authentication. Pairing and health
routes have limited exemptions needed to establish connections.

Local development logs can include request content. Use synthetic data when
testing and inspect logs before sharing them.
