/**
 * MCP observability tools: `talkie_stats` and `talkie_status`.
 * Live library reads only — process health probes arrive with T4.
 */
import { z } from "zod";
import { existsSync, statSync } from "node:fs";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { queryAll, queryOne, resolveDbPath } from "../db";
import { collectLibraryStats } from "../commands/stats";
import { text, type McpContext } from "./context";

function asNumber(value: unknown): number {
  return typeof value === "number" ? value : Number(value ?? 0) || 0;
}

function collectLibraryStatus(dbOverride?: string) {
  const dbPath = resolveDbPath(dbOverride);
  const total = queryOne(
    `SELECT COUNT(*) AS count FROM recordings WHERE deletedAt IS NULL`
  );
  const byStatusRows = queryAll(`
    SELECT COALESCE(transcriptionStatus, 'unknown') AS status, COUNT(*) AS count
    FROM recordings
    WHERE deletedAt IS NULL
    GROUP BY transcriptionStatus
  `);
  const transcriptionStatus: Record<string, number> = {};
  for (const row of byStatusRows) {
    transcriptionStatus[String(row.status)] = asNumber(row.count);
  }

  const pendingFailed = queryOne(`
    SELECT
      COUNT(*) FILTER (WHERE transcriptionStatus IN ('pending', 'queued', 'processing')) AS pending,
      COUNT(*) FILTER (WHERE transcriptionStatus IN ('failed', 'error')) AS failed
    FROM recordings
    WHERE deletedAt IS NULL
  `);

  const latest = queryOne(`
    SELECT id, type, createdAt
    FROM recordings
    WHERE deletedAt IS NULL
    ORDER BY createdAt DESC
    LIMIT 1
  `);

  const userVersion = queryOne(`PRAGMA user_version`);
  const schemaVersion = queryOne(`PRAGMA schema_version`);
  const latestMigration = queryOne(
    `SELECT identifier FROM grdb_migrations ORDER BY identifier DESC LIMIT 1`
  );

  let sizeBytes: number | null = null;
  if (existsSync(dbPath)) {
    sizeBytes = statSync(dbPath).size;
  }

  return {
    dbPath,
    sizeBytes,
    totalObjects: asNumber(total?.count),
    transcriptionStatus,
    pendingTranscription: asNumber(pendingFailed?.pending),
    failedTranscription: asNumber(pendingFailed?.failed),
    latestObject: latest
      ? { id: latest.id, type: latest.type, createdAt: latest.createdAt }
      : null,
    schema: {
      userVersion: asNumber(userVersion?.user_version),
      schemaVersion: asNumber(schemaVersion?.schema_version),
      latestMigration: latestMigration?.identifier ?? null,
    },
    // TLK-040 TODO(T4): slot in gateway/app/agent live health probes via src/services.ts
    healthProbe: null,
  };
}

export function registerObservabilityTools(server: McpServer, ctx: McpContext): void {
  server.tool(
    "talkie_stats",
    "Library statistics: counts by type, durations, words, and recent activity. Optional since (ISO date) scopes live aggregates.",
    {
      since: z.string().optional().describe("ISO date lower bound, e.g. 2026-08-01"),
    },
    async ({ since }) => {
      if (since && Number.isNaN(Date.parse(since))) {
        return text({ error: `invalid since: ${since}` });
      }
      return text(collectLibraryStats(since));
    }
  );

  server.tool(
    "talkie_status",
    "Library health from SQLite: db path, object counts, transcription backlog, latest object, schema version. Live process probes arrive with T4.",
    async () => text(collectLibraryStatus(ctx.dbOverride))
  );
}
