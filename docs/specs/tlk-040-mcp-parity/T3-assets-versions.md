# T3 — Assets + transcript versions

**Owns**: `packages/npm/cli/src/mcp/assets.ts`; the `talkie_get` handler block inside `commands/mcp.ts`.

## Why
`talkie_get` returns text/turns but hides `assetsJSON` — an agent can read a capture's OCR text but cannot see that screenshots/clips/attachments exist. Transcript versions (`transcript_versions` table) are also unreachable.

## Build
1. **Extend `talkie_get`** (in `commands/mcp.ts`): parse the row's `assetsJSON` (legacy fallbacks: `screenshotsJSON`, `clipsJSON`, `attachmentsJSON` columns if present — check `.schema recordings`) and include an `assets` object: `{ screenshots: [{index, path?, width?, height?, capturedAt?}], clips: [...], attachments: [...] }` — summarize per-asset fields that actually exist in the JSON; inspect a real capture row first (`talkie captures --json` or sqlite3). Never dump base64/binary into the response; paths + metadata only.
2. **New `talkie_transcript_versions`** in `src/mcp/assets.ts`: args `{ id: string }` (prefix ok) → all rows from `transcript_versions` for that object: version label/provider, createdAt, word count, and full text of each version. Check `.schema transcript_versions` first.
3. **New `talkie_assets`**: args `{ kind: "screenshots" | "clips", limit?: number }` → flat newest-first list across capture rows (object id/title/createdAt + per-asset metadata). Mirror what `talkie screenshots` / `talkie clips` CLI verbs print (read `commands/captures.ts`).

## Accept
- Smoke: `talkie_get` on a capture id shows its assets; `talkie_assets {kind:"screenshots"}` returns rows; `talkie_transcript_versions` on an object that has versions (there are 6 rows total in the dev table) returns them.
- `bun test` passes.
