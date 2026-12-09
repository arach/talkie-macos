import { readFile, unlink } from "node:fs/promises";
import { join } from "node:path";

export async function removeOwnedEndpointManifest(dataRoot: string, ownerPid = process.pid): Promise<boolean> {
  const path = join(dataRoot, "endpoint.json");
  let manifest: unknown;
  try {
    manifest = JSON.parse(await readFile(path, "utf8"));
  } catch {
    return false;
  }
  if (!manifest || typeof manifest !== "object" || (manifest as { pid?: unknown }).pid !== ownerPid) return false;
  try {
    await unlink(path);
    return true;
  } catch {
    return false;
  }
}
