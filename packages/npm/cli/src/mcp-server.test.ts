import { describe, expect, test } from "bun:test";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { MCP_TOOL_NAMES } from "./mcp/tools";

const DEV_DB = join(homedir(), "Library", "Application Support", "Talkie.dev", "talkie.sqlite");

async function listMcpTools(dbPath: string): Promise<string[]> {
  const proc = Bun.spawn(["bun", "src/index.ts", "mcp", "--db", dbPath], {
    cwd: import.meta.dir + "/..",
    stdin: "pipe",
    stdout: "pipe",
    stderr: "pipe",
    env: Object.fromEntries(
      Object.entries(process.env).filter(([key]) => key !== "TALKIE_ENV" && key !== "TALKIE_APP_SUPPORT_PATH"),
    ),
  });

  const messages = [
    {
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: {
        protocolVersion: "2024-11-05",
        capabilities: {},
        clientInfo: { name: "mcp-server.test", version: "0" },
      },
    },
    { jsonrpc: "2.0", method: "notifications/initialized" },
    { jsonrpc: "2.0", id: 2, method: "tools/list" },
  ];
  proc.stdin.write(messages.map((m) => JSON.stringify(m) + "\n").join(""));
  proc.stdin.end();

  const deadline = Date.now() + 10_000;
  let buf = "";
  const got = new Map<number, unknown>();
  const decoder = new TextDecoder();
  const reader = (proc.stdout as ReadableStream<Uint8Array>).getReader();

  try {
    while (Date.now() < deadline && !got.has(2)) {
      const chunk = await Promise.race([
        reader.read().then((result) => result.value ?? null),
        Bun.sleep(200).then(() => null),
      ]);
      if (chunk) buf += decoder.decode(chunk);
      while (buf.includes("\n")) {
        const nl = buf.indexOf("\n");
        const line = buf.slice(0, nl).trim();
        buf = buf.slice(nl + 1);
        if (!line) continue;
        try {
          const obj = JSON.parse(line) as { id?: number; result?: { tools?: Array<{ name: string }> } };
          if (typeof obj.id === "number") got.set(obj.id, obj);
        } catch {
          // ignore non-JSON
        }
      }
    }
  } finally {
    proc.kill();
    await proc.exited.catch(() => {});
  }

  const listed = got.get(2) as { result?: { tools?: Array<{ name: string }> } } | undefined;
  return (listed?.result?.tools ?? []).map((tool) => tool.name);
}

describe("talkie mcp registration seam", () => {
  test.skipIf(!existsSync(DEV_DB))("tools/list matches the MCP_TOOL_NAMES catalog", async () => {
    const names = await listMcpTools(DEV_DB);
    expect(names.slice().sort()).toEqual([...MCP_TOOL_NAMES].slice().sort());
  }, 15_000);
});
