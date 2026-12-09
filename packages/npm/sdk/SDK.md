# `@talkie/client` SDK

TypeScript client for Talkie's local macOS WebSocket services. It provides service discovery, persistent connections, request multiplexing, reconnects, and dictation events. The package targets Bun and has no runtime dependencies.

## Build

```bash
cd packages/npm/sdk
bun install
bun run typecheck
bun run build
```

## Connect

```typescript
import { TalkieClient } from "@talkie/client";

const client = new TalkieClient({
  service: "agent",
  clientId: "my-app",
  capabilities: ["status", "dictation"],
});

await client.connect();
const pong = await client.ping();
const status = await client.call("status");
await client.disconnect();
```

Discovery reads `~/.talkie/services.json`. An explicit `port` option takes precedence; service defaults are used when discovery is unavailable.

| Service | Default port | Purpose |
| --- | --- | --- |
| `engine` | 19821 | Embedded transcription engine |
| `inference` | 19822 | Inference bridge, when enabled |
| `agent` | 19823 | Background dictation and agent I/O |

Availability and supported methods depend on the running native app. `call` forwards a method and optional parameters. `callStreaming` also accepts a callback for progress events; `onServiceEvent` subscribes to unsolicited events. `disconnect` stops reconnects and releases the discovery watcher.

## Dictation

```typescript
const client = new TalkieClient({
  service: "agent",
  clientId: "my-app",
  capabilities: ["dictation"],
});
await client.connect();

const session = client.createDictationSession();
session.on("stateChange", ({ state }) => console.log(state));
session.on("partialTranscript", ({ text }) => process.stdout.write(text));
session.on("finalTranscript", ({ text }) => console.log(text));
session.on("error", ({ error }) => console.error(error.message));
const transcriptPromise = session.start({ persist: false });

// Call from the user's stop action, after recording has started:
await session.stop();
const transcript = await transcriptPromise;
await client.disconnect();
```

`persist: false` requests ephemeral dictation. `cancel()` stops without finalizing. `MicBusyError` identifies another microphone owner when the native service reports one. The native service owns microphone cleanup on disconnect; this client cannot guarantee cleanup after a native failure.

## Protocol and client identification

Requests use `{ id, method, params }`; responses contain the same `id` and either `result` or `error`. Progress events include the request `id`; unsolicited service events omit it.

The WebSocket SDK's registration handshake is client identification, not an authorization boundary. When discovery supplies a service key, it attempts `register` and attaches a returned session token to later requests. Missing keys, unsupported registration, and registration errors fall back to legacy mode. Use this client only with the local services it targets. The HTTP gateway's bearer/HMAC authentication is separate and is not implemented by this package.

The source entry point is `src/index.ts`; transport, discovery, identification, and dictation implementations are separate modules. Type declarations are generated with the build.
