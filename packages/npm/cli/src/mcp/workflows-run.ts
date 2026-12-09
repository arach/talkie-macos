/**
 * MCP workflow run: `talkie_run_workflow`.
 *
 * Posts to TalkieServer `POST /workflows/run` via T4 `serviceRequest("gateway")`.
 * The handler requires a full workflow JSON definition plus memoId / workflowId /
 * runId — not ids alone. Definitions are loaded from the JSON files next to the DB.
 */
import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { runWorkflow } from "../commands/workflows";
import { serviceErrorPayload } from "../services";
import { text, type McpContext } from "./context";

export function registerWorkflowRunTools(server: McpServer, ctx: McpContext): void {
  server.tool(
    "talkie_run_workflow",
    "Run a Talkie workflow against a library object via the gateway. objectId accepts an id prefix. Poll talkie_workflow_runs with the returned runId.",
    {
      workflowId: z.string().min(1).describe("workflow slug, name, or id (e.g. transcribe, hey-talkie)"),
      objectId: z.string().min(4).describe("object id or unique prefix"),
      params: z.record(z.string(), z.unknown()).optional().describe("optional context outputs passed into the run"),
    },
    async ({ workflowId, objectId, params }) => {
      try {
        const result = await runWorkflow({
          workflowId,
          objectId,
          params,
          db: ctx.dbOverride,
          appSupportPath: ctx.appSupportPath,
        });
        return text(result);
      } catch (error) {
        return text(serviceErrorPayload(error));
      }
    },
  );
}
