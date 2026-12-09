import { existsSync, mkdirSync, readFileSync, writeFileSync } from "fs";
import { homedir } from "os";
import { dirname, join } from "path";

// Cached npm "latest" probe. The check itself runs in a detached child
// process so a slow network never delays a command; the warning is printed
// from the previous run's cache.

const CACHE_FILE = join(
  homedir(),
  "Library",
  "Caches",
  "to.talkie.cli-update.json"
);
const CHECK_INTERVAL_MS = 24 * 60 * 60 * 1000;
const REGISTRY_URL = "https://registry.npmjs.org/@talkie%2fcli/latest";

interface UpdateCache {
  checkedAt: number;
  latest?: string;
}

const CHECK_SCRIPT = `
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
try {
  const res = await fetch(${JSON.stringify(REGISTRY_URL)}, {
    signal: AbortSignal.timeout(5000),
  });
  if (res.ok) {
    const data = await res.json();
    mkdirSync(dirname(${JSON.stringify(CACHE_FILE)}), { recursive: true });
    writeFileSync(
      ${JSON.stringify(CACHE_FILE)},
      JSON.stringify({ checkedAt: Date.now(), latest: data.version })
    );
  }
} catch {}
`;

function readCache(): UpdateCache | null {
  try {
    if (!existsSync(CACHE_FILE)) return null;
    const parsed = JSON.parse(readFileSync(CACHE_FILE, "utf8"));
    return typeof parsed?.checkedAt === "number" ? parsed : null;
  } catch {
    return null;
  }
}

function isNewerVersion(latest: string, current: string): boolean {
  const latestParts = latest.split(".").map((part) => Number.parseInt(part, 10));
  const currentParts = current.split(".").map((part) => Number.parseInt(part, 10));
  const count = Math.max(latestParts.length, currentParts.length);
  for (let i = 0; i < count; i += 1) {
    const diff = (latestParts[i] ?? 0) - (currentParts[i] ?? 0);
    if (diff !== 0) return diff > 0;
  }
  return false;
}

function spawnCheck(): void {
  try {
    const proc = Bun.spawn([process.execPath, "-e", CHECK_SCRIPT], {
      stdin: "ignore",
      stdout: "ignore",
      stderr: "ignore",
    });
    proc.unref();
  } catch {}
}

export function checkForUpdate(currentVersion: string): void {
  try {
    if (process.env.TALKIE_NO_UPDATE_CHECK || process.env.CI) return;

    const cache = readCache();
    if (!cache || Date.now() - cache.checkedAt > CHECK_INTERVAL_MS) {
      spawnCheck();
    }

    if (cache?.latest && isNewerVersion(cache.latest, currentVersion)) {
      console.error(
        `\n  \x1b[33m!\x1b[0m talkie update available: ${currentVersion} → ${cache.latest}` +
          `  \x1b[90m(npm i -g @talkie/cli)\x1b[0m`
      );
    }
  } catch {}
}
