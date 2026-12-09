import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

let directory: string;
let database: string;
let fixture: Database;
beforeAll(() => {
  directory = mkdtempSync(join(tmpdir(), "talkie-mcp-lifecycle-"));
  database = join(directory, "fixture.sqlite");
  fixture = new Database(database, { create: true });
  fixture.exec("PRAGMA journal_mode=WAL; CREATE TABLE fixture (id INTEGER)");
});
afterAll(() => { fixture.close(); rmSync(directory, { recursive: true, force: true }); });

function launch() {
  return Bun.spawn([process.execPath, process.env.TALKIE_MCP_TEST_ENTRY ?? "src/index.ts", "mcp", "--db", database], {
    cwd: fileURLToPath(new URL("../", import.meta.url)),
    env: { ...process.env, TALKIE_NO_UPDATE_CHECK: "1" },
    stdin: "pipe", stdout: "pipe", stderr: "inherit",
  });
}
async function boundedExit(child: ReturnType<typeof launch>) {
  let timeout: ReturnType<typeof setTimeout>;
  try {
    return await Promise.race([
      child.exited,
      new Promise<never>((_, reject) => { timeout = setTimeout(() => reject(new Error("MCP did not exit after disconnect")), 3000); }),
    ]);
  } finally {
    clearTimeout(timeout!);
    if (child.exitCode === null) child.kill("SIGKILL");
    await child.exited;
  }
}
async function initialize(child: ReturnType<typeof launch>) {
  child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: {
    protocolVersion: "2024-11-05", capabilities: {}, clientInfo: { name: "lifecycle-fixture", version: "1" },
  } }) + "\n");
  await child.stdin.flush();
  const reader = child.stdout.getReader();
  let timer: ReturnType<typeof setTimeout>;
  try {
    const chunk = await Promise.race([reader.read(), new Promise<never>((_, reject) => {
      timer = setTimeout(() => reject(new Error("initialize timed out")), 3000);
    })]);
    expect(new TextDecoder().decode(chunk.value)).toContain('"id":1');
  } finally { clearTimeout(timer!); reader.releaseLock(); }
}

describe("MCP process lifecycle with disposable database", () => {
  test("immediate stdin EOF exits cleanly", async () => {
    const child = launch();
    child.stdin.end();
    expect(await boundedExit(child)).toBe(0);
  });
  test("initialized server stays alive while connected and exits on EOF", async () => {
    const child = launch();
    try {
      await initialize(child);
      await Bun.sleep(150);
      expect(child.exitCode).toBeNull();
      child.stdin.end();
      expect(await boundedExit(child)).toBe(0);
    } finally { if (child.exitCode === null) child.kill(); await child.exited; }
  });
  test("closed output pipe terminates the server", async () => {
    const child = launch();
    try {
      await initialize(child);
      await child.stdout.cancel();
      child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 2, method: "ping" }) + "\n");
      await child.stdin.flush();
      expect(await boundedExit(child)).toBe(1);
    } finally { if (child.exitCode === null) child.kill(); await child.exited; }
  });
  for (const signal of ["SIGTERM", "SIGINT"] as const) {
    test(`${signal} closes an initialized server`, async () => {
      const child = launch();
      try {
        await initialize(child);
        child.kill(signal);
        expect(await boundedExit(child)).toBe(0);
      } finally { if (child.exitCode === null) child.kill(); await child.exited; }
    });
  }
});
