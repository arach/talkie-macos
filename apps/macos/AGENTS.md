# macOS agent instructions

Follow the [root instructions](../../AGENTS.md) and
[contributor setup guide](../../docs/engineering/local-development.md).
This snapshot supports the macOS companion. Keep dictation, meeting recordings,
capture, camera bubbles, context, dictionaries, and agent actions working.
Workflows remain available as an advanced capability.

## Components

| Component | Responsibility |
| --- | --- |
| `Talkie/` | Library, settings, context, agent workspace, and workflows. |
| `TalkieAgent/` | Menu bar capture, dictation, native actions, and embedded transcription. Runs independently of the main UI. |
| `TalkieEngineCore/` | Local transcription implementation hosted inside TalkieAgent. There is no separate engine app to launch. |
| `TalkieMeetingRecorder/` | Detached meeting recorder. The Agent starts it when a recording needs it. |
| `TalkieHeadless/` | Native operations used by extensions, including transcription and clipboard access. |
| `TalkieKit/` | Shared models, settings, database paths, protocols, and native components. |
| `TalkieServer/` | Bun bridge and agent/workflow API. Its service setup is an explicit operation. |

Main app communication uses local APIs and XPC. Remote bridge and companion
connections are separate from local persistence. Keep their pairing and access
controls intact. Mobile apps and CloudKit sync are outside this snapshot.

## Build and run

From the repository root, use the consolidated runner for signed development:

```bash
./apps/macos/run.sh --list
./apps/macos/run.sh TalkieAgent Talkie --no-launch
```

`--no-launch` builds without replacing installed apps or stopping running
instances. For a requested relaunch, omit that option. The runner installs dev
apps under `~/Applications/dev/Talkie/` by default and verifies their identity.
Use `TALKIE_DEV_APPS_DIR` for an explicit override. Never use `open -a Talkie`
for a dev relaunch because LaunchServices can select a release installation.
Preserve active recordings and drafts before restarting apps.

For unsigned compilation without installing or launching:

```bash
./scripts/ci/build-apple-smoke.sh macos
```

This checks Talkie, TalkieAgent, TalkieMeetingRecorder, and TalkieHeadless.
The setup guide explains signing overrides and stable DerivedData caches.
Serialize builds that share a cache. A successful build does not verify native
permissions, capture quality, focus behavior, or interaction with external apps.

Use `scripts/sync-xcode-files.py macos --check` or `live --check` to inspect
missing Swift file references before changing a project. Review any generated
project diff. See [script reference](../../scripts/README.md) for focused tests
and optional performance tools.

## Source map

Paths below are relative to `apps/macos/`.

| Area | Starting point |
| --- | --- |
| Agent startup and capture shortcuts | `TalkieAgent/TalkieAgent/App/AppDelegate.swift` |
| Agent dictation lifecycle | `TalkieAgent/TalkieAgent/App/AgentController.swift` |
| Engine host | `TalkieAgent/TalkieAgent/Services/EmbeddedEngineCoordinator.swift` |
| Transcription implementation | `TalkieEngineCore/Sources/TalkieEngineCore/EngineService.swift` |
| Meeting sessions | `TalkieAgent/TalkieAgent/Services/Meeting/MeetingSessionController.swift` |
| Screenshots and capture feedback | `TalkieAgent/TalkieAgent/Services/Capture/` |
| Screen video | `TalkieAgent/TalkieAgent/Services/ScreenRecording/` |
| Camera bubbles | `TalkieAgent/TalkieAgent/Services/Camera/` |
| Readout lifecycle | `TalkieAgent/TalkieAgent/Services/Readout/` |
| Context capture | `TalkieAgent/TalkieAgent/Services/ContextCaptureService.swift` |
| Dictionary | `Talkie/Services/DictionaryManager.swift` |
| Settings and search destinations | `Talkie/Views/Settings/` |
| Main app startup | `Talkie/App/StartupCoordinator.swift` |
| Workflows | `Talkie/Workflow/` |
| Database location | `TalkieKit/Sources/TalkieKit/DatabasePaths.swift` |
| Environment identity | `TalkieKit/Sources/TalkieKit/TalkieEnvironment.swift` |

## Persistence and runtime boundaries

Use `TalkieDatabase` and `TalkieEnvironment` for database and app support paths.
The GRDB filename is `talkie.sqlite`; do not copy historical `live.sqlite`
paths into new code. Preserve local migrations and existing library data when
removing obsolete features.

Prefer the [MCP tools](../../docs/mcp-server.md) for agent access to user data.
Do not write directly to SQLite. Route writes through the supported local APIs.
Keep credentials in the existing credential stores and private user content
outside Git. Use synthetic recordings and transcripts for tests.

Keep real-time recording work responsive. Use the existing task priorities,
actor boundaries, and cancellation paths. Preserve cleanup when a readout,
recording, or agent session ends. Test cancellation as well as successful output.

## Native presentation and logging

For styling changes, read [theme overrides](../../docs/agents/theme-overlay.md)
and [presentation conventions](../../docs/agents/macos-presentation.md) first.
Use existing theme tokens and shared typography roles. Use SF Symbols for app
controls; keep emoji available in user content.

Use `TalkieLogger` through `Log(.category)` for native diagnostics. Do not add
direct `os.log`, `Logger`, `NSLog`, or permanent `print` calls. Keep user content
out of routine logs. Report separately what source checks, compilation, tests,
and live runtime observation establish.
