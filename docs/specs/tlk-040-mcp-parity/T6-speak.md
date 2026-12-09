# T6 — Speak/TTS: CLI verb + MCP tool  **(needs T4 on branch)**

**Owns**: `packages/npm/cli/src/commands/speak.ts`, `packages/npm/cli/src/mcp/speak.ts` (+ registration lines).

## Why
Talkie has TTS (selection routines, provider voices). No agent surface can speak.

## Discover first
Grep the agent and server for an existing TTS/speak HTTP route: `grep -rn "speak\|tts\|synthes" apps/macos/TalkieAgent/TalkieAgent/Services/ apps/macos/TalkieServer/src/ --include="*.swift" --include="*.ts" -il`. Read what exists (routines? `/inference`? an agent route?).
- **If a route exists**: wire to it.
- **If NOT**: do NOT add Swift. Write `## Findings` in this file (exact gap, which file a route would go in, following which existing case pattern), commit that, and implement the CLI verb against the best existing path only if one exists end-to-end. A findings-only outcome is a valid completion for this task.

## Build (route-exists case)
- CLI: `talkie speak <text> [--voice <id>] [--json]`.
- MCP: `talkie_speak { text, voice? }`.
- Through T4's client. Structured errors as in T5.

## Accept
- Route-exists: with services running, `bun src/index.ts speak "parity check"` audibly speaks / returns success JSON; smoke test lists `talkie_speak`.
- No-route: Findings committed, task closed honestly.
