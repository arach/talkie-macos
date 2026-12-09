import type { Command } from "../gunshi-command";
import { getDb, queryAll, queryOne } from "../db";
import { getFormatOptions, output, wordCount } from "../format";

/** Cached app_stats row (id = 1). Shared with MCP `talkie_stats`. */
export function queryAppStats(): Record<string, unknown> | null {
  return queryOne(`SELECT * FROM app_stats WHERE id = 1`);
}

/**
 * Live recording counts used by `talkie stats`.
 * Keep this query byte-stable — the CLI pretty/JSON output depends on it.
 */
export function queryRecordingCounts(): Record<string, unknown> {
  return queryOne(`
        SELECT
          COUNT(*) FILTER (WHERE type = 'memo' AND deletedAt IS NULL) AS memoCount,
          COUNT(*) FILTER (WHERE type = 'dictation') AS dictationCount,
          COUNT(*) AS totalRecordings
        FROM recordings
      `)!;
}

export type LibraryTypeStat = {
  type: string;
  count: number;
  durationSeconds: number;
  words: number;
};

export type LibraryStats = {
  since: string | null;
  byType: LibraryTypeStat[];
  totals: { objects: number; durationSeconds: number; words: number };
  recent: Array<{ id: unknown; type: unknown; title: unknown; createdAt: unknown }>;
  activity: { last24h: number; last7d: number };
  appStats: Record<string, unknown> | null;
  recordingCounts: Record<string, unknown>;
};

function asNumber(value: unknown): number {
  return typeof value === "number" ? value : Number(value ?? 0) || 0;
}

function parseTopApps(stats: Record<string, unknown> | null): unknown {
  if (!stats?.top_apps_json) return null;
  try {
    return JSON.parse(stats.top_apps_json as string);
  } catch {
    return null;
  }
}

/** Live library aggregates for MCP. Optional ISO `since` scopes type/totals/recent. */
export function collectLibraryStats(since?: string): LibraryStats {
  const params: unknown[] = [];
  let scoped = `deletedAt IS NULL`;
  if (since) {
    scoped += ` AND createdAt >= ?`;
    params.push(since);
  }

  const rows = queryAll(
    `SELECT type, duration, text FROM recordings WHERE ${scoped}`,
    ...params
  );

  const byTypeMap = new Map<string, LibraryTypeStat>();
  for (const row of rows) {
    const type = String(row.type ?? "unknown");
    const current = byTypeMap.get(type) ?? { type, count: 0, durationSeconds: 0, words: 0 };
    current.count += 1;
    current.durationSeconds += asNumber(row.duration);
    current.words += wordCount(row.text as string);
    byTypeMap.set(type, current);
  }
  const byType = [...byTypeMap.values()].sort((a, b) => a.type.localeCompare(b.type));

  const totals = byType.reduce(
    (acc, row) => {
      acc.objects += row.count;
      acc.durationSeconds += row.durationSeconds;
      acc.words += row.words;
      return acc;
    },
    { objects: 0, durationSeconds: 0, words: 0 }
  );

  const recent = queryAll(
    `SELECT id, type, title, createdAt FROM recordings WHERE ${scoped} ORDER BY createdAt DESC LIMIT 10`,
    ...params
  ).map((row) => ({
    id: row.id,
    type: row.type,
    title: row.title || null,
    createdAt: row.createdAt,
  }));

  const activity = queryOne(`
    SELECT
      COUNT(*) FILTER (WHERE createdAt >= datetime('now', '-1 day')) AS last24h,
      COUNT(*) FILTER (WHERE createdAt >= datetime('now', '-7 day')) AS last7d
    FROM recordings
    WHERE deletedAt IS NULL
  `);

  const appStats = queryAppStats();
  const recordingCounts = queryRecordingCounts();

  return {
    since: since ?? null,
    byType,
    totals,
    recent,
    activity: {
      last24h: asNumber(activity?.last24h),
      last7d: asNumber(activity?.last7d),
    },
    appStats: appStats
      ? {
          dictations_today: appStats.dictations_today,
          dictations_week: appStats.dictations_week,
          dictations_total: appStats.dictations_total,
          words_total: appStats.words_total,
          streak_days: appStats.streak_days,
          last_updated: appStats.last_updated,
          topApps: parseTopApps(appStats),
        }
      : null,
    recordingCounts,
  };
}

export function registerStatsCommand(program: Command): void {
  program
    .command("stats")
    .description("Show app statistics (dictation counts, streaks, word counts)")
    .action(() => {
      const globalOpts = program.opts();
      const db = getDb(globalOpts.db);
      const fmt = getFormatOptions(globalOpts);
      void db;

      const stats = queryAppStats();

      if (!stats) {
        console.error("No stats found. Use Talkie to generate some data first.");
        process.exit(1);
      }

      // Live counts from recordings table
      const counts = queryRecordingCounts();

      if (fmt.pretty) {
        console.log("# Talkie Stats\n");
        console.log(`Memos:              ${counts.memoCount}`);
        console.log(`Dictations:         ${counts.dictationCount}`);
        console.log(`Total recordings:   ${counts.totalRecordings}`);
        console.log(`Dictations today:   ${stats.dictations_today}`);
        console.log(`Dictations (week):  ${stats.dictations_week}`);
        console.log(`Dictations (total): ${stats.dictations_total}`);
        console.log(`Total words:        ${(stats.words_total as number).toLocaleString()}`);
        console.log(`Streak:             ${stats.streak_days} day${(stats.streak_days as number) !== 1 ? "s" : ""}`);

        if (stats.top_apps_json) {
          try {
            const topApps = JSON.parse(stats.top_apps_json as string) as {
              name: string;
              count: number;
            }[];
            if (topApps.length > 0) {
              console.log("\nTop apps:");
              for (const app of topApps.slice(0, 10)) {
                console.log(`  ${app.name}: ${app.count}`);
              }
            }
          } catch {}
        }
      } else {
        const result: Record<string, unknown> = {
          ...stats,
          memoCount: counts.memoCount,
          dictationCount: counts.dictationCount,
          totalRecordings: counts.totalRecordings,
        };
        if (result.top_apps_json) {
          try { result.topApps = JSON.parse(result.top_apps_json as string); } catch { result.topApps = null; }
          delete result.top_apps_json;
        }
        output(result, fmt);
      }
    });
}
