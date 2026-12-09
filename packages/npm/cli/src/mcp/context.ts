/**
 * TLK-040: shared context handed to every per-domain MCP tool registrar.
 * One file per domain under src/mcp/, each exporting
 * `register<Domain>Tools(server, ctx)`. See docs/specs/tlk-040-mcp-parity/.
 */
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";

export interface McpContext {
  /** --db override passed to `talkie mcp`, if any. */
  dbOverride?: string;
  /**
   * App-support directory derived from the resolved DB path (parent of
   * talkie.sqlite). Used as the fallback when looking up the gateway bearer
   * token and bridge manifest. `TALKIE_APP_SUPPORT_PATH` and `TALKIE_ENV`
   * still win inside `resolveAppSupportPath`.
   */
  appSupportPath?: string;
}

export type ToolRegistrar = (server: McpServer, ctx: McpContext) => void;

/** Uniform text-content payload helper (JSON pretty-printed). */
export function text(payload: unknown) {
  return { content: [{ type: "text" as const, text: JSON.stringify(payload, null, 2) }] };
}
