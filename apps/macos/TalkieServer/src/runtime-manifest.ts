import { chmod, unlink } from "node:fs/promises";

import { BRIDGE_SERVICE_MANIFEST_FILE } from "./paths";

export interface BridgeServiceManifest {
  schemaVersion: 1;
  service: "talkie-bridge";
  pid: number;
  instanceId: string;
  mode: "pairing" | "nearby" | "local_dev";
  hostname: string;
  alternateHosts: string[];
  bindAddress: string;
  port: number;
  startedAt: string;
}

export async function writeBridgeServiceManifest(
  manifest: BridgeServiceManifest
): Promise<void> {
  await Bun.write(BRIDGE_SERVICE_MANIFEST_FILE, `${JSON.stringify(manifest, null, 2)}\n`);
  await chmod(BRIDGE_SERVICE_MANIFEST_FILE, 0o600);
}

export async function removeBridgeServiceManifest(pid: number): Promise<void> {
  try {
    const current = await Bun.file(BRIDGE_SERVICE_MANIFEST_FILE).json() as Partial<BridgeServiceManifest>;
    if (current.pid !== pid) return;
    await unlink(BRIDGE_SERVICE_MANIFEST_FILE);
  } catch {
    // Missing or malformed state should not block service shutdown.
  }
}
