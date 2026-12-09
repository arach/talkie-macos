<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/talkie-wordmark-dark.svg">
    <img src="docs/media/talkie-wordmark-light.svg" width="220" alt="talkie">
  </picture>
</p>

<p align="center">
  Dictation, recording, and capture for macOS, wired into your agents.<br>
  <sub>Source available · macOS 26 · Swift and Bun</sub>
</p>

Talkie is a macOS companion for dictation, audio and meeting recordings, and
working with agents. Capture screenshots, screen video, and camera bubbles;
manage context and dictionaries; and pass that context into agent
conversations. Transcription runs on device.

## Source and scope

This checkout contains the macOS companion, its recording helpers, and the
local tools that connect Talkie to agents. The iOS and Watch apps and CloudKit
sync are outside the current tree. This public history begins with the macOS 2.6.9 snapshot. See the [snapshot scope](docs/source-snapshot.md).

The original author is stepping back from active maintenance. Independent
maintainers choose their own releases, services, and support policy.

## Getting started

### Server, CLI, and SDK

Install Bun 1.4 or newer. From the repository root, run:

```sh
bun run setup
bun run check
bun run test
```

Setup installs the three components with lifecycle scripts disabled. To start
the bridge on loopback, run `bun run start:local` in `apps/macos/TalkieServer`.

### macOS apps

Use an Apple Silicon Mac with macOS 26 and Xcode 26 or newer. To verify the
package pins and compile the four native targets without signing or launching:

```sh
scripts/pin-deps.sh --check
scripts/ci/build-apple-smoke.sh macos
```

To run Talkie with microphone, Accessibility, and screen capture permissions,
configure [development signing](Config/README.md), then run `bun run dev`.
The launcher installs Talkie and TalkieAgent under `~/Applications/dev/Talkie/`.
The [contributor guide](docs/engineering/local-development.md) covers individual
builds, permissions, speech models, and external agent tools.

## How it fits together

| Component | Role |
| --- | --- |
| [TalkieAgent](apps/macos/TalkieAgent/) | Owns the menu bar controls, dictation overlay, transcription, and insertion into the focused app. |
| [Talkie](apps/macos/Talkie/) | Shows the recording library, context, dictionaries, settings, and agent workspace. |
| [TalkieMeetingRecorder](apps/macos/TalkieMeetingRecorder/) | Records meeting audio in a separate process. |
| [TalkieServer](apps/macos/TalkieServer/) | Routes local API requests, pairing, workflows, and agent sessions. |
| [CLI and SDK](packages/npm/) | Give scripts and agents access to Talkie. See the [MCP reference](docs/mcp-server.md). |

The [architecture guide](docs/engineering/ARCHITECTURE.md) describes storage,
shared Swift packages, and communication between processes.

## Contributing and security

Read [CONTRIBUTING.md](CONTRIBUTING.md), [AGENTS.md](AGENTS.md), and
[SECURITY.md](SECURITY.md). Use synthetic examples. Keep personal recordings,
transcripts, screenshots, credentials, and app databases out of contributions.

## License

Talkie-owned source uses the [PolyForm Noncommercial License 1.0.0](LICENSE).
Dependencies, fonts, and other third-party material keep their own terms.
See [third-party notices](THIRD_PARTY_NOTICES.md).
