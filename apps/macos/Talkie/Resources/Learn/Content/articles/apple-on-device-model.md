---
id: apple-on-device-model
title: Set up Apple's on-device model
summary: Turn on Apple Intelligence so Talkie can use the on-device Foundation Model — no key, no account, nothing leaves the Mac.
category: providers
tags: [apple-intelligence, foundation-models, on-device, local, fm, setup, troubleshooting, model-not-ready]
updated: 2026-09-22
surfaces:
  - { label: "AI providers",   url: "talkie://settings/providers" }
  - { label: "LLM models",     url: "talkie://settings/llm" }
shortcuts: []
related: [llm-providers, privacy-local-sync]
agent_facts:
  - "Apple's on-device model needs a Mac with Apple silicon, macOS 26 or later, and Apple Intelligence turned on."
  - "Apple Intelligence requires the Mac and Siri to use the same language. A mismatch such as English (Canada) vs English (United States) keeps the model unavailable."
  - "After Apple Intelligence or the Siri language changes, macOS downloads model assets in the background. The model reports not ready until the download finishes."
  - "Run `fm available` in Terminal (macOS 27) to check the on-device model. `fm respond 'hi'` is a quick smoke test."
  - "If Apple Intelligence is unavailable, Talkie falls back to the next configured provider; nothing fails silently in a way that loses text."
---

Apple Intelligence gives Talkie a private, on-device language model. It
costs nothing, needs no API key, and your text never leaves the Mac.

## Set it up

**1 · Turn it on.** Open System Settings → Apple Intelligence & Siri and
turn Apple Intelligence on.

**2 · Match the languages.** Your Mac's language (General → Language &
Region) and Siri → Language must be the same, including the region.
English (Canada) and English (United States) do not match.

**3 · Let it download.** Keep the Mac on Wi-Fi and power. Settings shows
"Adding support … is in progress" until the model is ready.

**4 · Choose it in Talkie.** Pick Apple Intelligence under LLM models.

## Check it

On macOS 27, run **fm available** in Terminal. It reports whether the
system model is ready. **fm respond 'hi'** is a quick smoke test.

The Apple Intelligence tile in Learn → Integrations shows the same status.

## If it isn't ready

**Model not ready.** Still downloading, or the languages don't match. Fix
step 2, then wait.

**Apple Intelligence not enabled.** Turn it on (step 1).

**Device not eligible.** This Mac can't run it. Pick a cloud provider
instead.

**License prompt from fm.** Run **fm license** once and review the terms.
