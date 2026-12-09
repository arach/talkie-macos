import { createEditorHandler } from "./app.ts";
import { loadConfig } from "./config.ts";
import { RunManager } from "./run-manager.ts";
import { EditorStore } from "./store.ts";
import { fetchRecording } from "./talkie-mcp.ts";
import { createAgentBridge } from "../agent-bridge.ts";
import { createOwnerWatch, type OwnerWatch } from "./owner-watch.ts";
import { removeOwnedEndpointManifest } from "./endpoint-manifest.ts";

const config = loadConfig();
const store = new EditorStore(config.dataRoot);
const runs = new RunManager(store, config);
const recovered = await runs.initialize();
const agentBridge = createAgentBridge({
  store,
  runtimePath: process.env.TALKIE_EDITOR_AGENT_RUNTIME,
  nodePath: process.env.TALKIE_EDITOR_NODE,
  recordingSnapshot: (id) => fetchRecording(config.talkieCli, id),
});
const fetch = createEditorHandler({ config, store, runs }, (request) => agentBridge.handle(request));

const server = Bun.serve({ hostname: "127.0.0.1", port: config.port, fetch });
console.info(`Talkie editor listening on http://127.0.0.1:${config.port}${recovered ? `; recovered ${recovered} interrupted run(s)` : ""}`);

let stopping: Promise<void> | null = null;
let ownerWatch: OwnerWatch | null = null;
function shutdown(): Promise<void> {
  if (stopping) return stopping;
  stopping = (async () => {
    ownerWatch?.stop();
    try {
      server.stop(false);
      await Promise.all([agentBridge.stop(), runs.stop()]);
    } finally {
      server.stop(true);
      await removeOwnedEndpointManifest(config.dataRoot);
      process.exit(0);
    }
  })();
  return stopping;
}

const ownerPidValue = process.env.TALKIE_EDITOR_OWNER_PID?.trim();
const ownerStartedAt = process.env.TALKIE_EDITOR_OWNER_STARTED_AT?.trim();
if (ownerPidValue || ownerStartedAt) {
  ownerWatch = createOwnerWatch({
    ownerPid: Number.parseInt(ownerPidValue ?? "", 10),
    ownerStartedAt: ownerStartedAt ?? "",
    onOwnerLost: shutdown,
  });
}

for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.once(signal, () => void shutdown());
}
