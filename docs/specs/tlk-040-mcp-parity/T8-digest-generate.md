# T8 — Meeting digest generate mode  **(needs T4 on branch)**

**Owns**: ONLY the `talkie_meeting_digest` handler block in `commands/mcp.ts`.

## Why
The tool reads the cached digest from `assetsJSON.meetingDigestJSON` but cannot trigger generation — an agent finding a meeting without a digest is stuck.

## Discover first
Read the gateway digest route: grep `"/v1/meeting/digest"` under `apps/macos/TalkieServer/src/` and read the handler: payload (meeting id? audio path?), sync-vs-async, response. Read how the Mac app calls it (grep `meeting/digest` in `apps/macos/Talkie*` Swift) to mirror a known-good request.

## Build
Add `generate?: boolean` (default false) to `talkie_meeting_digest`:
- `false`: current behavior (cached read).
- `true`: if cache exists and `force` !== true, return cached with `source: "cache"`; else POST via T4 `serviceRequest("gateway", ...)`, then return the fresh digest (or run handle if async, with polling guidance). Include `source: "generated"`.
- Optional `force?: boolean` to regenerate.

## Accept
- Cached meeting → `generate:true` returns cache without hitting the gateway (prove via log line to stderr).
- `force:true` on a real meeting regenerates end-to-end with TalkieServer up (pick a short meeting).
- Gateway-down → structured hint error. `bun test` passes.
