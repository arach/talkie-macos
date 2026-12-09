# macOS architecture

Talkie separates the main workspace, system capture, local services, and small
native helpers. All are part of the same macOS companion.

| Component | Responsibility |
|-----------|----------------|
| Talkie | Local library, recording review, context and dictionaries, settings, agent workspace, and workflow UI |
| TalkieAgent | Dictation, audio input, capture HUD, screenshots, screen recording, camera bubbles, and system integration |
| TalkieMeetingRecorder | Meeting capture helper using shared meeting capture code |
| TalkieServer | Bun bridge, pairing and authentication, API routing, agent and workflow execution |
| TalkieHeadless | Native extension operations requested through the server |
| TalkieKit | Shared models, identity, logging, transport, capture, and meeting contracts |
| TalkieEngineCore | Shared transcription engine integration |
| WFKit | Workflow types and native workflow support |
| Editor service/UI | Embedded editor and agent workspace |
| CLI / SDK | Command-line and programmatic access to local services |

## Core flows

Dictation and capture start in TalkieAgent. The main app provides the library and
configuration surfaces. Context and dictionary settings inform transcription and
agent work. Captured images, clips, and recordings can become context for an
agent conversation. Meeting capture uses a dedicated helper and shared meeting
code; it is retained with the recording pipeline.

The local bridge connects clients to native app and agent endpoints. Agent
execution also depends on separately installed and authenticated agent tools.
The embedded editor is a runtime dependency of that workspace.

Workflows and custom apps remain available. They reuse the same local services
and are secondary to the recording and agent feedback loop.

## Storage and compatibility

The main app uses a local GRDB database and file-backed resources. Configuration
uses shared settings and dedicated stores; credentials use existing Keychain
and local provider paths. Legacy migration identifiers and persisted fields are
retained for existing local libraries. The former CloudKit sync service and
mobile apps are absent from this snapshot.

See [security](../../SECURITY.md) for local bearer and paired-device boundaries,
[MCP](../mcp-server.md) for available agent tools and transports, and
[theme settings](../agents/theme-overlay.md) for appearance configuration.
Historical specs describe decisions and proposals and must be checked against
current code before reuse.
