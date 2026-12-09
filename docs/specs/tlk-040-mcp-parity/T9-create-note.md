# T9 — Create note: first MCP write path

**Owns**: `packages/npm/cli/src/mcp/write.ts`; refactor of `commands/create.ts` (extraction only, CLI behavior unchanged).

## Why
Agents can read the library but not add to it. `talkie create note` already exists and works — reuse its implementation, do not reimplement.

## Build
1. In `commands/create.ts`, extract the note-creation core into an exported function `createNote(opts: {title?: string, text: string, open?: boolean, db?: string}): Promise<{id: string, ...}>` — the CLI action becomes a thin wrapper. **CLI behavior must be byte-identical** (verify: create a note before and after refactor, compare JSON output shape).
2. `src/mcp/write.ts` → `registerWriteTools`: tool `talkie_create_note { title?, text }` calling `createNote` (never `open: true` from MCP — no window stealing). Return the created id + summary in `talkie_get` shape.
3. Guardrails in the tool description: creates exactly one note; no update/delete tools exist yet by design.

## Careful
Read how create.ts writes (direct SQLite insert? app HTTP? file drop?). Whatever it does, `createNote` does the same — this task changes plumbing location, not behavior. If it inserts via SQLite, keep that (it's the blessed CLI path), and note in the file header that the write bypasses app-side events until a future app-HTTP path exists.

## Accept
- `bun test` passes; CLI `talkie create note` unchanged.
- Smoke: `talkie_create_note {text:"# MCP parity test\nwritten via MCP"}` returns an id, and `talkie_get` on that id shows the note. Then clean up: note the test id in your commit body so the operator can delete it (do NOT delete rows yourself).
