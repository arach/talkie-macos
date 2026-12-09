---
id: context-rules
title: App profiles
summary: Per-app profiles that change how dictation is refined and delivered, matched against the foreground app at trigger time.
category: context
tags: [app-profile, context, rules, matcher, refine, interstitial]
updated: 2026-08-27
surfaces:
  - { label: "Open Context",          url: "talkie://context" }
  - { label: "Context settings",      url: "talkie://settings/context" }
  - { label: "Dictation settings",    url: "talkie://settings/agent" }
shortcuts: []
related: [workflows, compose-diffs, hyper-keys]
agent_facts:
  - "The UI calls these App Profiles; 'context rules' is the internal name. A profile targets one app or a list of app bundle IDs."
  - "The matcher reads the foreground app at trigger time; profiles are checked in insertion order and the first enabled match wins."
  - "A profile carries a behavior — auto-refine (LLM rewrite, then deliver), interstitial (open the scratchpad with the prompt applied), or protocol processor (deterministic processing, no LLM) — plus a prompt and an optional per-profile LLM provider/model override."
  - "Dictionaries and processing packs are global settings tabs (Dictionary, Cleanup), not per-profile."
  - "Each profile has its own enable toggle, and a master 'Enable App Profiles' switch turns the whole feature off."
---

App profiles — internally called **context rules** — bind behaviour to
the foreground app. When Talkie triggers, the matcher looks at which
app is in front and applies the first enabled profile that lists it.

## Scope

A profile targets **one app** or **a list of apps** by bundle ID —
e.g. only iTerm, or iTerm plus Ghostty plus Terminal. Profiles are
checked in insertion order; the first enabled match wins.

## What a profile carries

- a **behavior**:
  - **Auto-refine** — the LLM rewrites the transcript with the
    profile's prompt, then Talkie delivers the result
  - **Interstitial** — the scratchpad opens with the prompt
    pre-applied, so you review before anything is delivered
  - **Protocol processor** — deterministic processing (terminal
    vocabulary and symbols), no LLM call
- a **prompt** — the instruction the refine step uses
- an optional **LLM provider/model override** for this profile only

Dictionaries and processing packs are global — the **Dictionary** and
**Cleanup** tabs — not per-profile settings.

## Presets

The starter presets include app-focused writing profiles and **Bash
Dictation (Terminal)**. That terminal preset uses the deterministic
protocol processor to turn spoken shell vocabulary and symbols into
command text without an LLM call.

## Disabling

Each profile has its own enable toggle, and the master **Enable App
Profiles** switch turns the feature off entirely; when off, Talkie
falls back to global dictation behaviour.
