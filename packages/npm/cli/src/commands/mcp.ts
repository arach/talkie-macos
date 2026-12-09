/**
 * `talkie mcp` — a stdio MCP server over the Talkie library.
 *
 * Read-only, same altitude as the rest of the CLI: it reads the app's
 * SQLite the way `talkie memos` does (never through raw ad-hoc access
 * from agents). Register it in an agent client as:
 *
 *   { "command": "talkie", "args": ["mcp"] }            // installed app
 *   { "command": "talkie", "args": ["mcp", "--db", "…Talkie.dev/talkie.sqlite"] }
 *
 * stdout is the protocol channel — nothing else may print there.
 *
 * App-support directory (gateway bearer token + bridge manifest) is derived
 * from the resolved DB path (parent of talkie.sqlite) and handed to every
 * registrar as `ctx.appSupportPath`. Explicit env still wins:
 *   1. TALKIE_APP_SUPPORT_PATH
 *   2. TALKIE_ENV=dev|staging|production
 *   3. parent of --db / TALKIE_DB / default talkie.sqlite
 */

import { dirname } from "node:path";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import type { Command } from "../gunshi-command";
import { closeDb, getDb, resolveDbPath } from "../db";
import packageJson from "../../package.json";
import { registerAssetsTools } from "../mcp/assets";
import { registerDevicesTools } from "../mcp/devices";
import { registerLibraryTools } from "../mcp/library";
import { registerLiveTools } from "../mcp/live";
import { registerObservabilityTools } from "../mcp/observability";
import { registerSpeakTools } from "../mcp/speak";
import { registerWorkflowReadTools } from "../mcp/workflows-read";
import { registerWorkflowRunTools } from "../mcp/workflows-run";
import { registerWriteTools } from "../mcp/write";

export function registerMcpCommand(program: Command): void {
  program
    .command("mcp")
    .description("Run a stdio MCP server exposing the Talkie library (read-only)")
    .action(async () => {
      const globalOpts = program.opts();
      getDb(globalOpts.db);
      const ctx = {
        dbOverride: globalOpts.db,
        appSupportPath: dirname(resolveDbPath(globalOpts.db)),
      };

      const server = new McpServer({ name: "talkie", version: packageJson.version });

      // TLK-040 registration seam - one import above, one call below per
      // domain module in src/mcp/. Keep this block alphabetized.
      registerAssetsTools(server, ctx);
      registerDevicesTools(server, ctx);
      registerLibraryTools(server, ctx);
      registerLiveTools(server, ctx);
      registerObservabilityTools(server, ctx);
      registerSpeakTools(server, ctx);
      registerWorkflowReadTools(server, ctx);
      registerWorkflowRunTools(server, ctx);
      registerWriteTools(server, ctx);
      // TLK-040 end seam

      const transport = new StdioServerTransport();
      let finish!: () => void;
      const disconnected = new Promise<void>((resolve) => { finish = resolve; });
      const onError = (error: NodeJS.ErrnoException) => {
        console.error(`[talkie mcp] transport error: ${error.code ?? error.message}`);
        process.exitCode = 1;
        finish();
      };
      // The SDK transport does not turn stdin EOF into onclose. In particular,
      // an orphaned Bun process can keep polling its disconnected pipe forever.
      process.stdin.once("end", finish);
      process.stdin.once("close", finish);
      process.stdin.once("error", onError);
      process.stdout.once("error", onError);
      process.stdout.once("close", finish);
      process.once("SIGTERM", finish);
      process.once("SIGINT", finish);
      server.server.onclose = finish;
      try {
        await server.connect(transport);
        if (process.stdin.readableEnded || process.stdin.destroyed) finish();
        await disconnected;
      } finally {
        try {
          await server.close();
        } finally {
          process.stdin.destroy();
          closeDb();
          process.stdin.off("end", finish);
          process.stdin.off("close", finish);
          process.stdin.off("error", onError);
          process.stdout.off("error", onError);
          process.stdout.off("close", finish);
          process.off("SIGTERM", finish);
          process.off("SIGINT", finish);
        }
      }
    });
}
