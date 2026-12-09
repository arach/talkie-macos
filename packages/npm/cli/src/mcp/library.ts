/**
 * MCP library reads: list / get / search / meeting_digest.
 */
import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { findByIdPrefix, queryAll } from "../db";
import { wordCount } from "../format";
import { serviceErrorPayload, serviceRequest } from "../services";
import { assetsFromRecordingRow } from "./assets";
import { text, type McpContext } from "./context";

const OBJECT_TYPES = ["memo", "meeting", "note", "dictation", "capture", "selection", "segment"] as const;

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

function parseJSONColumn(value: unknown): Record<string, unknown> | null {
  if (typeof value !== "string" || value.length === 0) return null;
  try { return JSON.parse(value); } catch { return null; }
}

type AppInfo = { name?: string; bundleId?: string; windowTitle?: string };
type CaptureContext = {
  app: AppInfo | null;
  endApp: AppInfo | null;
  browserURL?: string;
  documentURL?: string;
  terminalWorkingDir?: string;
};

/**
 * Where the user was when this object was captured, from metadataJSON:
 * the app and window it started in, the app it ended in (when different),
 * and any browser URL / document / terminal working directory. Null when
 * nothing was recorded (context capture off, or an imported object).
 */
export function captureContextFromMetadata(metadata: Record<string, unknown> | null): CaptureContext | null {
  if (!metadata) return null;
  const pick = (value: unknown): AppInfo | null => {
    if (!value || typeof value !== "object") return null;
    const { name, bundleId, windowTitle } = value as AppInfo;
    const out = Object.fromEntries(
      Object.entries({ name, bundleId, windowTitle }).filter(([, v]) => typeof v === "string" && v.length > 0),
    ) as AppInfo;
    return Object.keys(out).length > 0 ? out : null;
  };
  const app = pick(metadata.app);
  let endApp = pick(metadata.endApp);
  if (app && endApp && app.bundleId === endApp.bundleId && app.windowTitle === endApp.windowTitle) endApp = null;
  const raw = (metadata.context && typeof metadata.context === "object") ? metadata.context as Record<string, unknown> : {};
  const str = (v: unknown) => (typeof v === "string" && v.length > 0 ? v : undefined);
  const context = Object.fromEntries(
    Object.entries({
      browserURL: str(raw.browserURL),
      documentURL: str(raw.documentURL),
      terminalWorkingDir: str(raw.terminalWorkingDir),
    }).filter(([, v]) => v !== undefined),
  );
  if (!app && !endApp && Object.keys(context).length === 0) return null;
  return { app, endApp, ...context };
}

export function registerLibraryTools(server: McpServer, ctx: McpContext): void {
  server.tool(
    "talkie_list",
    "List objects in the Talkie library (memos, meetings, notes, dictations, captures), newest first.",
    {
      type: z.enum([...OBJECT_TYPES, "all"]).default("all").describe("object type filter"),
      limit: z.number().int().min(1).max(200).default(25),
      since: z.string().optional().describe("ISO date lower bound, e.g. 2026-08-01"),
    },
    async ({ type, limit, since }) => {
      let query = `SELECT id, type, title, text, duration, createdAt FROM recordings WHERE deletedAt IS NULL`;
      const params: unknown[] = [];
      if (type !== "all") { query += ` AND type = ?`; params.push(type); }
      if (since) { query += ` AND createdAt >= ?`; params.push(since); }
      query += ` ORDER BY createdAt DESC LIMIT ?`;
      params.push(limit);
      return text(queryAll(query, ...params).map(rowSummary));
    },
  );

  server.tool(
    "talkie_get",
    "Get one object by id (prefix match): title, full text, notes, capture context (app, window, URL/document, terminal cwd it was captured in), assets (screenshots/clips/attachments), and for meetings the speaker turns and notes runs.",
    { id: z.string().min(4).describe("object id or unique prefix") },
    async ({ id }) => {
      const row = findByIdPrefix("recordings", id, "deletedAt IS NULL");
      if (!row) return text({ error: `not found: ${id}` });
      const assetsJSON = parseJSONColumn(row.assetsJSON);
      const metadata = parseJSONColumn(row.metadataJSON);
      return text({
        ...rowSummary(row),
        id: row.id,
        source: row.source,
        lastModified: row.lastModified,
        text: row.text,
        notes: row.notes || null,
        summary: row.summary || null,
        captureContext: captureContextFromMetadata(metadata),
        speakerTurns: assetsJSON?.speakerTurns ?? null,
        pauses: assetsJSON?.pauses ?? null,
        meetingNotesRuns: (metadata as { meetingNotesRuns?: unknown } | null)?.meetingNotesRuns ?? null,
        assets: assetsFromRecordingRow(row, ctx.dbOverride),
      });
    },
  );

  server.tool(
    "talkie_search",
    "Full-text search over titles and transcripts. Returns matches with a snippet around the first hit.",
    {
      query: z.string().min(2),
      type: z.enum([...OBJECT_TYPES, "all"]).default("all"),
      limit: z.number().int().min(1).max(100).default(20),
    },
    async ({ query, type, limit }) => {
      let sql = `SELECT id, type, title, text, duration, createdAt FROM recordings
                 WHERE deletedAt IS NULL AND (title LIKE ? OR text LIKE ?)`;
      const like = `%${query}%`;
      const params: unknown[] = [like, like];
      if (type !== "all") { sql += ` AND type = ?`; params.push(type); }
      sql += ` ORDER BY createdAt DESC LIMIT ?`;
      params.push(limit);
      const rows = queryAll(sql, ...params);
      return text(rows.map((r) => {
        const body = (r.text as string) ?? "";
        const at = body.toLowerCase().indexOf(query.toLowerCase());
        const snippet = at >= 0
          ? body.slice(Math.max(0, at - 60), at + query.length + 60)
          : body.slice(0, 120);
        return { ...rowSummary(r), snippet };
      }));
    },
  );

  server.tool(
    "talkie_meeting_digest",
    "Get a meeting's talkie.meeting.digest document (passages, voices, energy, pauses) — the same one the tape renders from.",
    {
      id: z.string().min(4),
      generate: z.boolean().optional().describe("If no digest is cached, derive one via the gateway (POST /v1/meeting/digest). Cached digests are returned as-is unless force is set."),
      force: z.boolean().optional().describe("With generate, re-derive even when a cached digest exists."),
    },
    async ({ id, generate, force }) => {
      const row = findByIdPrefix("recordings", id, "type = 'meeting' AND deletedAt IS NULL");
      if (!row) return text({ error: `meeting not found: ${id}` });
      const assets = parseJSONColumn(row.assetsJSON);
      const cached = typeof assets?.meetingDigestJSON === "string"
        ? parseJSONColumn(assets.meetingDigestJSON)
        : null;
      if (cached && !(generate && force)) {
        if (generate) console.error(`talkie_meeting_digest: cache hit for ${String(row.id)}, skipping gateway`);
        return text({ source: "cache", digest: cached });
      }
      if (!generate) return text({ error: "no digest cached on this meeting; pass generate:true to derive one" });
      const turns = assets?.speakerTurns;
      if (!Array.isArray(turns) || turns.length === 0) {
        return text({ error: "meeting has no speaker turns to derive a digest from" });
      }
      try {
        const digest = await serviceRequest("gateway", "/v1/meeting/digest", {
          method: "POST",
          appSupportPath: ctx.appSupportPath,
          body: {
            meetingId: String(row.id),
            title: row.title ?? undefined,
            createdAt: row.createdAt ?? undefined,
            duration: row.duration ?? undefined,
            turns,
            pauses: Array.isArray(assets?.pauses) ? assets.pauses : [],
          },
        });
        // The gateway derives but does not persist - the app owns the
        // assetsJSON cache, so a generated digest is ephemeral here.
        return text({ source: "generated", cached: false, digest });
      } catch (error) {
        return text(serviceErrorPayload(error));
      }
    },
  );
}
