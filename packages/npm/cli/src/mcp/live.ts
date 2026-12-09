/**
 * TLK-040 T5: MCP live tools. `talkie_dictate` mirrors `talkie dictate` 1:1.
 * `talkie_mic` mirrors `talkie mic`.
 */
import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { runDictate } from "../commands/dictate";
import { runMic } from "../commands/mic";
import { serviceErrorPayload } from "../services";
import type { McpContext } from "./context";
import { text } from "./context";

export function registerLiveTools(server: McpServer, ctx: McpContext): void {
  server.tool(
    "talkie_dictate",
    "Toggle TalkieAgent dictation on this Mac, inspect runtime state, or insert finished text into the frontmost app. Same params as `talkie dictate`. Pass status=true to avoid starting the mic.",
    {
      status: z.boolean().optional().describe("GET companion runtime-state; does not toggle dictation"),
      text: z.string().optional().describe("insert text via companion paste-text (no mic)"),
      bundleID: z.string().optional().describe("target app bundle ID for text (default: frontmost)"),
      submit: z.boolean().optional().describe("press return after inserting text"),
    },
    async ({ status, text: insertText, bundleID, submit }) => {
      try {
        const result = await runDictate({
          status,
          text: insertText,
          bundleID,
          submit,
          appSupportPath: ctx.appSupportPath,
        });
        return text(result);
      } catch (error) {
        return text(serviceErrorPayload(error));
      }
    },
  );

  server.tool(
    "talkie_mic",
    "Show or change the TalkieAgent dictation microphone. Mirrors `talkie mic`. Omit params for status and the device list; pass device to pin a mic, or default=true to follow the system default.",
    {
      device: z.string().optional().describe("name or uid to select"),
      default: z.boolean().optional().describe("follow system default"),
    },
    async ({ device, default: useDefault }) => {
      try {
        const result = await runMic({
          device,
          default: useDefault,
          appSupportPath: ctx.appSupportPath,
        });
        return text(result);
      } catch (error) {
        return text(serviceErrorPayload(error));
      }
    },
  );
}
