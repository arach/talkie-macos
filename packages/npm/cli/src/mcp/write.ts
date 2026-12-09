/**
 * TLK-040 T9: MCP write tools.
 *
 * Note creation goes through Talkie.app HTTP (POST /library/objects), the same
 * path as `talkie create note` — not direct SQLite inserts.
 */
import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { findByIdPrefix } from "../db";
import { wordCount } from "../format";
import { createNote } from "../commands/create";
import type { McpContext } from "./context";
import { text } from "./context";

function parseJSONColumn(value: unknown): Record<string, unknown> | null {
  if (typeof value !== "string" || value.length === 0) return null;
  try { return JSON.parse(value); } catch { return null; }
}

function rowSummary(r: Record<string, unknown>) {
  return {
    id: String(r.id ?? "").slice(0, 8),
    type: r.type,
    title: r.title || null,
    duration: r.duration,
    createdAt: r.createdAt,
    words: wordCount((r.text as string) ?? ""),
  };
}

function toGetShape(row: Record<string, unknown>) {
  const assets = parseJSONColumn(row.assetsJSON);
  const metadata = parseJSONColumn(row.metadataJSON);
  return {
    ...rowSummary(row),
    id: row.id,
    source: row.source,
    lastModified: row.lastModified,
    text: row.text,
    notes: row.notes || null,
    summary: row.summary || null,
    speakerTurns: assets?.speakerTurns ?? null,
    pauses: assets?.pauses ?? null,
    meetingNotesRuns: (metadata as { meetingNotesRuns?: unknown })?.meetingNotesRuns ?? null,
  };
}

async function waitForRow(id: string, attempts = 5, delayMs = 200): Promise<Record<string, unknown> | null> {
  for (let i = 0; i < attempts; i += 1) {
    const row = findByIdPrefix("recordings", id, "deletedAt IS NULL");
    if (row) return row;
    if (i < attempts - 1) await Bun.sleep(delayMs);
  }
  return null;
}

export function registerWriteTools(server: McpServer, ctx: McpContext): void {
  server.tool(
    "talkie_create_note",
    "Create exactly one validated Markdown note in the Talkie library. Creates a single note per call; no update or delete tools exist yet by design.",
    {
      title: z.string().trim().min(1).max(200).optional().describe("optional note title"),
      text: z.string().min(1).describe("Markdown body (required)"),
    },
    async ({ title, text: markdown }) => {
      try {
        const created = await createNote({
          title,
          text: markdown,
          open: false,
          db: ctx.dbOverride,
        });
        const row = await waitForRow(created.id);
        if (!row) {
          return text({
            error: "Note was created but is not yet visible in the library database",
            id: created.id,
          });
        }
        return text(toGetShape(row));
      } catch (err) {
        return text({ error: err instanceof Error ? err.message : String(err) });
      }
    },
  );
}
