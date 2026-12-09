#!/usr/bin/env bun

if (process.argv[2] !== "mcp") process.exit(2);

let buffer = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buffer += chunk;
  const lines = buffer.split("\n");
  buffer = lines.pop() ?? "";
  for (const line of lines) {
    if (!line.trim()) continue;
    const message = JSON.parse(line);
    if (message.id === undefined) continue;
    let result: unknown = {};
    if (message.method === "tools/list") {
      result = { tools: [{ name: "talkie_get" }, { name: "talkie_list" }] };
    } else if (message.method === "tools/call") {
      const name = message.params?.name;
      const input = message.params?.arguments ?? {};
      const value = name === "talkie_list"
        ? [
            { id: "memo-1234", type: "memo", title: "Planning", createdAt: "2026-09-05T12:00:00Z" },
            { id: "capture-1234", type: "capture", title: "Screenshot", createdAt: "2026-09-05T11:30:00Z" },
            { id: "note-1234", type: "note", title: "Not audio", createdAt: "2026-09-05T11:00:00Z" },
          ]
        : { id: input.id, type: "memo", title: "Planning", text: "one two three", duration: 4, createdAt: "2026-09-05T12:00:00Z" };
      result = { content: [{ type: "text", text: JSON.stringify(value) }] };
    }
    process.stdout.write(`${JSON.stringify({ jsonrpc: "2.0", id: message.id, result })}\n`);
  }
});
