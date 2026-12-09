---
id: llm-providers
title: LLM providers
summary: Choose Apple Intelligence on-device, a configured cloud provider, or TalkieServer; Compose can keep its own provider and model selection.
category: providers
tags: [llm, provider, anthropic, openai, gemini, groq, talkieserver, apple-intelligence, api-key]
updated: 2026-08-27
surfaces:
  - { label: "Provider keys",     url: "talkie://settings/providers" }
  - { label: "Models settings",   url: "talkie://settings/models" }
  - { label: "Helpers settings",  url: "talkie://settings/helpers" }
shortcuts: []
related: [apple-on-device-model, compose-diffs, workflows, privacy-local-sync]
agent_facts:
  - "Configured providers ship today: Apple Intelligence (on-device, macOS 26+), Anthropic, OpenAI, Google Gemini, Groq, and TalkieServer (local HTTP via the gateway)."
  - "Talkie has one global LLM selection. Compose keeps its own provider and model picker, a workflow step can set provider and model in its JSON, and an app profile can override both for its scope."
  - "If the selected provider is unavailable, Talkie silently falls back through its preferred provider order to the first available provider."
  - "API keys are stored in an AES-GCM-encrypted local file and written through to the macOS Keychain; they are not stored in plain settings files."
---

Talkie does not bundle a single LLM. It assembles one from the providers
you've configured.

## Providers

| Provider             | Mode        | Notes                                    |
| -------------------- | ----------- | ---------------------------------------- |
| Apple Intelligence   | On-device   | Requires macOS 26+, no key needed        |
| Anthropic            | API key     | Defaults to `claude-sonnet-4-6`          |
| OpenAI               | API key     | Defaults to `gpt-5.5`                    |
| Google Gemini        | API key     | Defaults to `gemini-2.0-flash`           |
| Groq                 | API key     | Defaults to `llama-3.1-8b-instant`       |
| TalkieServer         | Local HTTP  | Routes requests through the local gateway |

## How selection works

Talkie keeps one global provider and model selection. Three places can
override it:

- **Compose** — its own provider and model picker, inside the Compose surface
- **Workflow steps** — an `llm` step can name a provider and model in its JSON
- **App profiles** — a profile can carry a provider and model override for its scope

Everything else uses the global selection. There is no separate slot for
memo polish or quick actions.

Manage API keys in **Providers** settings. Talkie keeps the canonical local
copy in an AES-GCM-encrypted `.apikeys` file and writes keys through to the
macOS Keychain. It does not store them in plain settings files.

## Failover

If the selected provider is unavailable because of a missing key, network
state, or OS support, Talkie silently uses the first available provider. It
does not show a fallback picker.
