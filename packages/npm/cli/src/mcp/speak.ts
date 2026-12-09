/**
 * TLK-040 T6: MCP speak/TTS tool via TalkieServer POST /tts.
 */
import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { speakText } from "../commands/speak";
import { serviceErrorPayload } from "../services";
import type { McpContext } from "./context";
import { text } from "./context";

export function registerSpeakTools(server: McpServer, ctx: McpContext): void {
  server.tool(
    "talkie_speak",
    "Speak text aloud via Talkie gateway TTS (OpenAI). Returns synthesis metadata after playback.",
    {
      text: z.string().min(1).describe("text to speak"),
      voice: z.string().optional().describe("OpenAI voice (alloy, echo, fable, onyx, nova, shimmer)"),
    },
    async ({ text: spokenText, voice }) => {
      try {
        const result = await speakText({
          text: spokenText,
          voice,
          play: true,
          appSupportPath: ctx.appSupportPath,
        });
        return text(result);
      } catch (error) {
        return text(serviceErrorPayload(error));
      }
    },
  );
}
