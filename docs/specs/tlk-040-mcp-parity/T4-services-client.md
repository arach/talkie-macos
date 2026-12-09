# T4 — `src/services.ts`: typed HTTP client for Talkie's local services  **(GATES WAVE 2)**

**Owns**: `packages/npm/cli/src/services.ts`, `packages/npm/cli/src/services.test.ts`.

## Why
Every live verb (dictate, speak, run-workflow, digest-generate, devices) talks to one of three local HTTP services. One shared, tested client — discovery, auth, timeouts, typed errors — so T5-T8/T10 never reimplement it.

## Discover first (read, do not guess)
- Ports/env: `apps/macos/TalkieServer/src/ports.ts`, `network.ts` (gateway 19825 / app 19826 / agent 19827 defaults, env overrides `TALKIE_GATEWAY_PORT`, `TALKIE_APP_HTTP_PORT`, `TALKIE_AGENT_HTTP_PORT`).
- Manifest: `apps/macos/TalkieServer/src/runtime-manifest.ts` + `paths.ts` (`BRIDGE_SERVICE_MANIFEST_FILE`) — a manifest file that records the live port; prefer manifest > env > default.
- Auth: `apps/macos/TalkieServer/src/auth/local.ts`, `auth/hmac.ts`, and how `BridgeServer.swift` authorizes local callers. Whatever a local same-machine caller must send, implement it. Document the whole story in the file header comment.
- Existing prior art: grep the repo for an existing bun/node client of these services (e.g. under `apps/macos/TalkieServer/src/bridge/` or `packages/`) and reuse/extract rather than duplicating.

## Build
```ts
export type TalkieService = "gateway" | "app" | "agent";
export function resolveServicePort(service: TalkieService): number;               // manifest > env > default
export async function serviceHealth(service: TalkieService, timeoutMs?: number): Promise<{up: boolean, detail?: unknown}>;
export async function serviceRequest<T>(service: TalkieService, path: string, init?: {method?, body?, timeoutMs?}): Promise<T>;  // throws TalkieServiceError with .service/.status/.hint
```
`TalkieServiceError.hint` must be actionable: which app to launch, which env var to set.

## Accept
- `services.test.ts` (bun test): port resolution precedence (manifest/env/default) with mocked fs+env; error shaping when nothing listens (use an ephemeral closed port, NOT a literal well-known one).
- Live check: with TalkieAgent running, a tiny script hits agent health (find the agent's health route in `BridgeServer.swift` / `TalkieRoutes.swift`) and prints `up: true`.
- Push IMMEDIATELY when green — four tasks are blocked on you.
