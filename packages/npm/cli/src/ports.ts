import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

/// Stable defaults for Talkie's local service family. Prefer discoverBridgePort()
/// over BRIDGE_PORTS.gateway — the running gateway advertises its live port
/// through a service manifest.
export const BRIDGE_PORTS = {
  engine: 19_821,
  inference: 19_822,
  agent: 19_823,
  microphone: 19_824,
  gateway: 19_825,
  appHTTP: 19_826,
  agentHTTP: 19_827,
  headless: 19_828,
  gatewayDevelopment: 19_829,
} as const;

export const TALKIE_APP_HTTP_PORT = BRIDGE_PORTS.appHTTP;
export const TALKIE_APP_HTTP_ORIGIN = process.env.TALKIE_APP_HTTP_ORIGIN
  ?? `http://127.0.0.1:${TALKIE_APP_HTTP_PORT}`;

export const TALKIE_APP_PATHS = {
  localClientAccess: "/local-clients/request-access",
  libraryObjects: "/library/objects",
} as const;

const BRIDGE_SERVICE_MANIFEST = join(
  homedir(),
  "Library",
  "Application Support",
  "Talkie",
  "Bridge",
  ".config",
  "bridge-service.json"
);

export function discoverBridgePort(): number {
  const configured = Number.parseInt(process.env.TALKIE_GATEWAY_PORT ?? "", 10);
  if (isValidPort(configured)) return configured;

  if (existsSync(BRIDGE_SERVICE_MANIFEST)) {
    try {
      const manifest = JSON.parse(readFileSync(BRIDGE_SERVICE_MANIFEST, "utf8")) as {
        service?: string;
        port?: number;
      };
      if (manifest.service === "talkie-bridge" && isValidPort(manifest.port)) {
        return manifest.port;
      }
    } catch {
      // Fall through to the stable Talkie default.
    }
  }

  return BRIDGE_PORTS.gateway;
}

function isValidPort(value: unknown): value is number {
  return typeof value === "number"
    && Number.isInteger(value)
    && value > 0
    && value <= 65_535;
}
