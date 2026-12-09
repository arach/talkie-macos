# Product

<!-- impeccable:product-schema 1 -->

## Platform

Talkie is a native macOS agent companion. The Mac app, TalkieAgent, recording
helper, local server, and CLI are separate parts of the system. The embedded
editor supports the agent workspace and advanced workflows.

## Users

People who capture thoughts while working in other apps and want to recover
those thoughts with useful context. Keyboard access, quick capture, and
predictable native behavior matter.

## Purpose

Make dictation, audio and meeting recordings, screenshots, screen video, and
camera bubbles easy to capture and send into an agent feedback loop. Context
and dictionary settings support this work. Workflows and custom apps remain
advanced capabilities; they are not the starting experience.

## Design principles

- Keep capture fast and avoid stealing focus from the user's current work.
- Use native platform controls and accessibility semantics.
- Make recording state and cancellation clear.
- Keep credentials and personal content out of examples, diagnostics shared
  publicly, and source control.
- Distinguish local processing from optional provider and agent services.
- Describe implemented behavior accurately. Historical proposals are not proof
  that a feature ships or works in a new environment.

## Handoff

The original author is stepping back from active development. Talkie-owned
source uses [PolyForm Noncommercial 1.0.0](LICENSE). Dependencies retain their
own licenses. Independent maintainers choose their own releases, services, and support policy.

For the scope of the current tree and its history, see [snapshot scope](docs/source-snapshot.md),
[contributor setup](docs/engineering/local-development.md), and
[third-party notices](THIRD_PARTY_NOTICES.md).
