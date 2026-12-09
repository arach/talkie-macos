/**
 * TLK-040 T3: MCP tools for recording assets and transcript versions.
 *
 * Screenshots/clips/attachments live in recordings.assetsJSON (legacy column
 * fallbacks if present). Transcript versions are the `transcript_versions`
 * table, keyed by memoId → recordings.id.
 */
import { dirname, join } from "path";
import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import {
  findByIdPrefix,
  getDb,
  queryAll,
  queryOne,
  resolveDbPath,
} from "../db";
import { recordingAssetsFromRow } from "../commands/captures";
import { wordCount } from "../format";
import type { McpContext } from "./context";
import { text } from "./context";

const BINARY_KEYS = new Set([
  "data",
  "imageData",
  "base64",
  "bytes",
  "thumbnail",
  "png",
  "jpeg",
  "content",
  "audioData",
  "image",
  "blob",
]);

type AssetKind = "screenshot" | "clip" | "attachment";

export function registerAssetsTools(server: McpServer, ctx: McpContext): void {
  server.tool(
    "talkie_assets",
    "List screenshots or video clips attached to Talkie library objects, newest first. Paths and metadata only — never binary.",
    {
      kind: z.enum(["screenshots", "clips"]).default("screenshots")
        .describe("screenshots or clips"),
      limit: z.number().int().min(1).max(200).default(25),
    },
    async ({ kind, limit }) => {
      getDb(ctx.dbOverride);
      const items = listAssets(kind === "clips" ? "clip" : "screenshot", ctx.dbOverride);
      return text({
        kind,
        count: Math.min(items.length, limit),
        total: items.length,
        items: items.slice(0, limit),
      });
    },
  );

  server.tool(
    "talkie_transcript_versions",
    "List every transcript version for a library object (id prefix ok): label/provider, createdAt, word count, and full text.",
    { id: z.string().min(4).describe("object id or unique prefix") },
    async ({ id }) => {
      getDb(ctx.dbOverride);
      const row = findByIdPrefix("recordings", id, "deletedAt IS NULL");
      if (!row) return text({ error: `not found: ${id}` });

      const table = queryOne(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'transcript_versions'",
      );
      if (!table) {
        return text({
          error: "transcript_versions table is not in this database",
          id: row.id,
        });
      }

      const objectId = String(row.id);
      const upper = objectId.toUpperCase();
      const noDashes = upper.replace(/-/g, "");
      const versions = queryAll(
        `SELECT * FROM transcript_versions
         WHERE (
           (typeof(memoId) = 'text' AND upper(memoId) = ?)
           OR (typeof(memoId) = 'blob' AND upper(hex(memoId)) = ?)
         )
         ORDER BY version ASC, createdAt ASC`,
        upper,
        noDashes,
      );

      return text({
        id: objectId,
        type: row.type,
        title: row.title || null,
        versions: versions.map((version) => {
          const content = String(version.content ?? "");
          return {
            id: version.id,
            version: version.version,
            label: versionLabel(version),
            provider: version.engine ?? version.sourceType ?? null,
            sourceType: version.sourceType ?? null,
            engine: version.engine ?? null,
            createdAt: version.createdAt,
            words: wordCount(content),
            text: content,
            transcriptionDurationMs: version.transcriptionDurationMs ?? 0,
          };
        }),
      });
    },
  );
}

/** Screenshots/clips/attachments on a recordings row — paths + metadata only. */
export function assetsFromRecordingRow(
  row: Record<string, unknown>,
  dbOverride?: string,
): {
  screenshots: Record<string, unknown>[];
  clips: Record<string, unknown>[];
  attachments: Record<string, unknown>[];
} {
  const appSupport = dirname(resolveDbPath(dbOverride));
  const packed = collectRowAssets(row);
  return {
    screenshots: packed.screenshots.map((asset, index) =>
      summarizeAsset(asset, index, "screenshot", row, appSupport)
    ),
    clips: packed.clips.map((asset, index) =>
      summarizeAsset(asset, index, "clip", row, appSupport)
    ),
    attachments: packed.attachments.map((asset, index) =>
      summarizeAsset(asset, index, "attachment", row, appSupport)
    ),
  };
}

function listAssets(
  kind: "screenshot" | "clip",
  dbOverride?: string,
): Record<string, unknown>[] {
  const columns = recordingColumns();
  const hasAssets = columns.has("assetsJSON");
  const legacyColumn = kind === "screenshot" ? "screenshotsJSON" : "clipsJSON";
  const hasLegacy = columns.has(legacyColumn);
  if (!hasAssets && !hasLegacy) return [];

  const jsonKey = kind === "screenshot" ? "screenshots" : "clips";
  const select = [
    "id",
    columns.has("type") ? "type" : null,
    columns.has("title") ? "title" : null,
    columns.has("createdAt") ? "createdAt" : null,
    hasAssets ? "assetsJSON" : null,
    hasLegacy ? legacyColumn : null,
  ].filter((column): column is string => Boolean(column));

  const mediaClauses: string[] = [];
  if (hasAssets) {
    mediaClauses.push(`assetsJSON LIKE '%"${jsonKey}"%'`);
  }
  if (hasLegacy) mediaClauses.push(`${legacyColumn} IS NOT NULL`);

  const where = [
    columns.has("deletedAt") ? "deletedAt IS NULL" : null,
    `(${mediaClauses.join(" OR ")})`,
  ].filter(Boolean).join(" AND ");

  const rows = queryAll(`
    SELECT ${select.join(", ")}
    FROM recordings
    WHERE ${where}
    ORDER BY ${columns.has("createdAt") ? "createdAt DESC" : "id DESC"}
  `);

  const appSupport = dirname(resolveDbPath(dbOverride));
  const items: Record<string, unknown>[] = [];
  for (const row of rows) {
    const packed = collectRowAssets(row);
    const assets = kind === "screenshot" ? packed.screenshots : packed.clips;
    for (const [index, asset] of assets.entries()) {
      const summary = summarizeAsset(asset, index, kind, row, appSupport);
      items.push({
        objectId: row.id,
        title: row.title || null,
        objectCreatedAt: row.createdAt ?? null,
        objectType: row.type ?? null,
        kind: jsonKey,
        ...summary,
      });
    }
  }

  items.sort((a, b) => timeMs(b.capturedAt ?? b.objectCreatedAt) - timeMs(a.capturedAt ?? a.objectCreatedAt));
  return items;
}

function collectRowAssets(row: Record<string, unknown>): {
  screenshots: Record<string, unknown>[];
  clips: Record<string, unknown>[];
  attachments: Record<string, unknown>[];
} {
  const packed = recordingAssetsFromRow(row);
  return {
    screenshots: packed.screenshots,
    clips: packed.clips,
    attachments: packed.attachments,
  };
}

function summarizeAsset(
  asset: Record<string, unknown>,
  index: number,
  kind: AssetKind,
  recording: Record<string, unknown>,
  appSupport: string,
): Record<string, unknown> {
  const filename = stringOf(asset.filename) ?? stringOf(asset.path);
  const folder = kind === "clip"
    ? "Videos"
    : kind === "attachment"
      ? "Attachments"
      : "Screenshots";
  const path = filename
    ? (filename.startsWith("/") ? filename : join(appSupport, folder, filename))
    : undefined;

  const timestampMs = numberOf(asset.timestampMs);
  const capturedAt = stringOf(asset.capturedAt)
    ?? stringOf(asset.addedAt)
    ?? datePlusMs(
      stringOf(recording.createdAt),
      timestampMs,
    )
    ?? stringOf(recording.createdAt);

  const out: Record<string, unknown> = { index };
  if (path) out.path = path;
  const width = numberOf(asset.width);
  const height = numberOf(asset.height);
  if (width !== undefined) out.width = width;
  if (height !== undefined) out.height = height;
  if (capturedAt) out.capturedAt = capturedAt;

  for (const [key, value] of Object.entries(asset)) {
    if (key in out) continue;
    if (BINARY_KEYS.has(key)) continue;
    if (value === undefined || value === null) continue;
    if (typeof value === "string" || typeof value === "number" || typeof value === "boolean") {
      out[key] = value;
    }
  }
  return out;
}

function recordingColumns(): Set<string> {
  return new Set(queryAll("PRAGMA table_info(recordings)").map((row) => String(row.name)));
}

function versionLabel(version: Record<string, unknown>): string {
  const source = stringOf(version.sourceType);
  const engine = stringOf(version.engine);
  if (source && engine) return `${source} · ${engine}`;
  if (source) return source;
  if (engine) return engine;
  return version.version != null ? `v${version.version}` : "unknown";
}

function stringOf(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

function numberOf(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

function datePlusMs(date: string | undefined, ms: number | undefined): string | undefined {
  if (!date) return undefined;
  const normalized = date.includes("T") ? date : date.replace(" ", "T");
  const parsed = Date.parse(normalized);
  if (!Number.isFinite(parsed)) return date;
  return new Date(parsed + (ms ?? 0)).toISOString();
}

function timeMs(value: unknown): number {
  if (typeof value !== "string") return 0;
  const normalized = value.includes("T") ? value : value.replace(" ", "T");
  const parsed = Date.parse(normalized);
  return Number.isFinite(parsed) ? parsed : 0;
}
