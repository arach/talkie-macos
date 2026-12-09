/**
 * MCP paired-device tools.
 */
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { serviceErrorPayload, serviceRequest } from "../services";
import type { McpContext } from "./context";
import { text } from "./context";

interface DevicesResponse {
  total: number;
  active?: number;
  expired?: number;
  devices: {
    id: string;
    name: string;
    pairedAt: string;
    lastSeen?: string | null;
    isExpired?: boolean;
    daysUntilExpiry?: number | null;
  }[];
}

export function registerDevicesTools(server: McpServer, ctx: McpContext): void {
  server.tool(
    "talkie_devices",
    "List paired devices known to the Talkie gateway (Mac Bridge). Requires TalkieServer.",
    {},
    async () => {
      try {
        const data = await serviceRequest<DevicesResponse>("gateway", "/devices", {
          appSupportPath: ctx.appSupportPath,
        });
        return text(data);
      } catch (error) {
        return text(serviceErrorPayload(error));
      }
    },
  );
}
