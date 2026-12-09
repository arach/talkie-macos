import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "fs";
import { tmpdir } from "os";
import { join } from "path";

const CLI = join(import.meta.dir, "..", "index.ts");
const PKG = join(import.meta.dir, "..", "..");

interface RunResult {
  stdout: string;
  stderr: string;
  exitCode: number;
}

let root: string;
let home: string;
let prodDir: string;
let devDir: string;
let devDb: string;
let prodDb: string;
let externalClip: string;
let devVideoPath: string;
let devContextBundle: string;

function runCli(args: string[], extraEnv: Record<string, string> = {}): RunResult {
  const env: Record<string, string | undefined> = {
    ...process.env,
    HOME: home,
    ...extraEnv,
  };
  if (!("TALKIE_DB" in extraEnv)) delete env.TALKIE_DB;

  const proc = Bun.spawnSync(["bun", "run", CLI, ...args], {
    cwd: PKG,
    env,
    stdout: "pipe",
    stderr: "pipe",
  });
  return {
    stdout: proc.stdout.toString(),
    stderr: proc.stderr.toString(),
    exitCode: proc.exitCode,
  };
}

function createDb(path: string, rows: Array<[string, string, string, string, string]>): void {
  const db = new Database(path);
  db.exec("PRAGMA journal_mode = WAL");
  db.exec("CREATE TABLE recordings (id TEXT, type TEXT, title TEXT, createdAt TEXT, assetsJSON TEXT)");
  for (const row of rows) {
    db.run("INSERT INTO recordings (id,type,title,createdAt,assetsJSON) VALUES (?,?,?,?,?)", row);
  }
  db.close();
}

function touch(path: string, contents = "fixture"): void {
  mkdirSync(join(path, ".."), { recursive: true });
  writeFileSync(path, contents);
}

beforeAll(() => {
  root = mkdtempSync(join(tmpdir(), "talkie-captures-test-"));
  home = join(root, "home");
  prodDir = join(home, "Library", "Application Support", "Talkie");
  devDir = join(root, "Talkie.dev");
  prodDb = join(prodDir, "talkie.sqlite");
  devDb = join(devDir, "talkie.sqlite");
  externalClip = join(root, "external", "external.mp4");
  devVideoPath = join(devDir, "Videos", "new.mp4");
  devContextBundle = join(devDir, "VisualContexts", "recording-one", "context-one");

  mkdirSync(prodDir, { recursive: true });
  mkdirSync(devDir, { recursive: true });

  createDb(devDb, [[
    "recording-one",
    "memo",
    "Dev Recording",
    "2026-09-18T19:05:41Z",
    JSON.stringify({
      clips: [{ filename: "new.mp4", durationMs: 14000 }],
      screenshots: [{ filename: "new.png" }],
      visualContexts: [{
        id: "context-one",
        relativeDirectory: "recording-one/context-one",
        sourceClipFilename: "source.mp4",
      }],
    }),
  ]]);

  createDb(prodDb, [[
    "prod-rec",
    "memo",
    "Prod Recording",
    "2026-09-18T19:05:41Z",
    JSON.stringify({ clips: [{ filename: "old.mp4", durationMs: 5000 }] }),
  ]]);

  touch(join(prodDir, "Videos", "old.mp4"));
  touch(devVideoPath);
  touch(join(devDir, "Screenshots", "new.png"));
  touch(join(devContextBundle, "source.mp4"));
  touch(join(devContextBundle, "contact-sheet.jpg"));
  touch(join(devContextBundle, "visual-context.json"), JSON.stringify({
    id: "context-one",
    relativeDirectory: "recording-one/context-one",
    sourceClipFilename: "source.mp4",
  }));
  touch(externalClip);

  mkdirSync(join(devDir, "Tray", "clips"), { recursive: true });
  writeFileSync(join(devDir, "Tray", "clips", "manifest.json"), JSON.stringify([{
    id: "tray-ref",
    filename: "external.mp4",
    filePath: externalClip,
    capturedAt: "2026-09-18T19:05:41Z",
  }]));
});

afterAll(() => {
  rmSync(root, { recursive: true, force: true });
});

describe("capture media paths follow the selected database", () => {
  test("--db dev resolves recording media beside the dev database", () => {
    const res = runCli(["--db", devDb, "captures", "--kind", "clip", "--context"]);
    expect(res.exitCode).toBe(0);
    const items = JSON.parse(res.stdout) as Array<Record<string, any>>;
    const clip = items.find((item) => item.path === devVideoPath);
    expect(clip).toBeDefined();
    expect(clip!.exists).toBe(true);
    expect(clip!.visualContext?.bundlePath).toBe(devContextBundle);
    expect(items.every((item) => !String(item.path).startsWith(prodDir))).toBe(true);
  });

  test("TALKIE_DB selects the dev store the same way", () => {
    const res = runCli(["captures", "--kind", "clip"], { TALKIE_DB: devDb });
    const items = JSON.parse(res.stdout) as Array<Record<string, any>>;
    expect(items.some((item) => item.path === devVideoPath && item.exists === true)).toBe(true);
    expect(items.some((item) => String(item.path).startsWith(prodDir))).toBe(false);
  });

  test("explicit --db overrides TALKIE_DB", () => {
    const res = runCli(["--db", devDb, "clips", "5", "--paths"], { TALKIE_DB: prodDb });
    expect(res.stdout).toContain(devVideoPath);
    expect(res.stdout).not.toContain(prodDir);
  });

  test("default (production) store stays on production paths", () => {
    const res = runCli(["clips", "5", "--paths"]);
    expect(res.stdout).toContain(join(prodDir, "Videos", "old.mp4"));
    expect(res.stdout).not.toContain(devDir);
  });
});

describe("clips and screenshots search all sources by default", () => {
  test("clips returns recording-attached media, not just tray", () => {
    const res = runCli(["--db", devDb, "clips", "5"]);
    const items = JSON.parse(res.stdout) as Array<Record<string, any>>;
    expect(items.some((item) => item.source === "recording" && item.path === devVideoPath)).toBe(true);
  });

  test("--source tray restricts to tray entries, including manifest filePath", () => {
    const res = runCli(["--db", devDb, "clips", "5", "--source", "tray"]);
    const items = JSON.parse(res.stdout) as Array<Record<string, any>>;
    expect(items.length).toBe(1);
    expect(items[0].id).toBe("tray-ref");
    expect(items[0].path).toBe(externalClip);
    expect(items[0].exists).toBe(true);
  });

  test("aliases produce the same output", () => {
    const clips = runCli(["--db", devDb, "clips", "5"]);
    const videos = runCli(["--db", devDb, "videos", "5"]);
    expect(videos.stdout).toBe(clips.stdout);

    const shots = runCli(["--db", devDb, "screenshots", "5"]);
    const grabs = runCli(["--db", devDb, "screengrabs", "5"]);
    expect(grabs.stdout).toBe(shots.stdout);
  });
});

describe("argument and output semantics", () => {
  test("captures --limit 1 returns an array; captures <id> returns an object", () => {
    const list = runCli(["--db", devDb, "captures", "--limit", "1"]);
    expect(Array.isArray(JSON.parse(list.stdout))).toBe(true);

    const items = JSON.parse(runCli(["--db", devDb, "captures"]).stdout) as Array<Record<string, any>>;
    const id = String(items[0].id);
    const detail = runCli(["--db", devDb, "captures", id]);
    const one = JSON.parse(detail.stdout);
    expect(Array.isArray(one)).toBe(false);
    expect(one.id).toBe(id);
  });

  test("--paths prints only absolute paths", () => {
    const res = runCli(["--db", devDb, "clips", "5", "--paths"]);
    const lines = res.stdout.trim().split("\n");
    expect(lines.length).toBeGreaterThan(0);
    for (const line of lines) expect(line.startsWith("/")).toBe(true);
  });
});

describe("help text clarifies listing vs recording", () => {
  test("captures --help explains the argument is an ID, not a count", () => {
    const res = runCli(["captures", "--help"]);
    expect(res.stdout + res.stderr).toContain("NOT a count");
  });

  test("clips --help says it lists saved video and does not record", () => {
    const res = runCli(["clips", "--help"]);
    const text = res.stdout + res.stderr;
    expect(text).toContain("screen recordings");
    expect(text).toContain("Does not start recording");
  });

  test("screenshots --help says still images and does not capture", () => {
    const res = runCli(["screenshots", "--help"]);
    const text = res.stdout + res.stderr;
    expect(text).toContain("still images");
    expect(text).toContain("Does not take a screenshot");
  });
});
