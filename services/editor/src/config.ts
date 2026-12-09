import { homedir } from "node:os";
import { join, resolve } from "node:path";

export interface EditorConfig {
  dataRoot: string;
  token: string;
  talkieCli: string;
  port: number;
  origins: ReadonlySet<string>;
  uiRoot: string;
  runTimeoutMs: number;
  cancelGraceMs: number;
}

function positiveInteger(value: string | undefined, fallback: number, name: string): number {
  if (value === undefined) return fallback;
  const parsed = Number(value);
  if (!Number.isSafeInteger(parsed) || parsed < 1) throw new Error(`${name} must be a positive integer`);
  return parsed;
}

export function loadConfig(env: Record<string, string | undefined> = process.env): EditorConfig {
  const token = env.TALKIE_EDITOR_TOKEN?.trim();
  if (!token) throw new Error("TALKIE_EDITOR_TOKEN is required");
  const port = positiveInteger(env.TALKIE_EDITOR_PORT, 43128, "TALKIE_EDITOR_PORT");
  if (port > 65_535) throw new Error("TALKIE_EDITOR_PORT must be at most 65535");
  const defaultOrigins = [`http://127.0.0.1:${port}`, `http://localhost:${port}`];
  const configuredOrigins = env.TALKIE_EDITOR_ORIGINS?.split(",").map((value) => value.trim()).filter(Boolean);
  return {
    dataRoot: resolve(env.TALKIE_EDITOR_DATA ?? join(homedir(), "Library", "Application Support", "Talkie", "Editor")),
    token,
    talkieCli: env.TALKIE_CLI?.trim() || "talkie",
    port,
    origins: new Set(configuredOrigins?.length ? configuredOrigins : defaultOrigins),
    uiRoot: resolve(import.meta.dir, "../ui/dist"),
    runTimeoutMs: positiveInteger(env.TALKIE_EDITOR_RUN_TIMEOUT_MS, 5 * 60_000, "TALKIE_EDITOR_RUN_TIMEOUT_MS"),
    cancelGraceMs: positiveInteger(env.TALKIE_EDITOR_CANCEL_GRACE_MS, 1_000, "TALKIE_EDITOR_CANCEL_GRACE_MS"),
  };
}
