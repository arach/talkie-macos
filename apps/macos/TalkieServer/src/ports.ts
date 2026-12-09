import { DEFAULT_GATEWAY_PORT } from "./network";

/**
 * Stable defaults for Talkie's local service family. The gateway's own port is
 * resolved in network.ts (CLI override, then TALKIE_GATEWAY_PORT, then the
 * default); everything here is the rest of the family.
 */
export const TALKIE_PORTS = {
  engine: 19_821,
  inference: 19_822,
  agentService: 19_823,
  microphone: 19_824,
  gateway: DEFAULT_GATEWAY_PORT,
  appHTTP: 19_826,
  agentHTTP: 19_827,
  headless: 19_828,
  gatewayDevelopment: 19_829,
} as const;

export function configuredPort(environmentKey: string, fallback: number): number {
  const raw = process.env[environmentKey]?.trim();
  if (!raw) return fallback;

  const value = Number.parseInt(raw, 10);
  return Number.isInteger(value) && value > 0 && value <= 65_535
    ? value
    : fallback;
}

export const appHTTPPort = configuredPort("TALKIE_APP_HTTP_PORT", TALKIE_PORTS.appHTTP);
export const agentHTTPPort = configuredPort("TALKIE_AGENT_HTTP_PORT", TALKIE_PORTS.agentHTTP);
export const headlessPort = configuredPort("TALKIE_HEADLESS_PORT", TALKIE_PORTS.headless);
