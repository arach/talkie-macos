import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { chmod, mkdtemp, mkdir, readFile, readdir, realpath, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createEditorHandler } from "../src/app.ts";
import type { EditorConfig } from "../src/config.ts";
import { RunManager } from "../src/run-manager.ts";
import { atomicWrite, containedPath } from "../src/safe-fs.ts";
import { EditorStore } from "../src/store.ts";
import { fetchRecording, listRecordings } from "../src/talkie-mcp.ts";
import { analyzeRecording } from "../src/configured-inference.ts";
import { createOwnerWatch } from "../src/owner-watch.ts";
import { removeOwnedEndpointManifest } from "../src/endpoint-manifest.ts";

let temporaryRoot = "";
let store: EditorStore;
let manager: RunManager;
let config: EditorConfig;
const fakeTalkie = resolve(import.meta.dir, "fixtures/fake-talkie.ts");
const legacyTalkie = resolve(import.meta.dir, "fixtures/legacy-talkie.ts");
const workflowId = "11111111-1111-4111-8111-111111111111";
const otherWorkflowId = "22222222-2222-4222-8222-222222222222";

beforeEach(async () => {
  temporaryRoot = await mkdtemp(join(tmpdir(), "talkie-editor-test-"));
  await chmod(fakeTalkie, 0o755);
  await chmod(legacyTalkie, 0o755);
  config = { dataRoot: temporaryRoot, token: "test-secret", talkieCli: fakeTalkie, port: 43128,
    origins: new Set(["http://127.0.0.1:43128"]), uiRoot: join(temporaryRoot, "ui"), runTimeoutMs: 5_000, cancelGraceMs: 100 };
  store = new EditorStore(temporaryRoot);
  manager = new RunManager(store, config);
  await manager.initialize();
});

afterEach(async () => { await manager.stop(); await rm(temporaryRoot, { recursive: true, force: true }); });

async function register(id = workflowId, name = "Analysis") {
  return (await store.registerWorkspace({ workflowId: id, name, entryPoint: "source.ts" })).workspace;
}

describe("installed CLI compatibility", () => {
  test("keeps captures and notes available as workflow inputs", async () => {
    const recordings = await listRecordings(fakeTalkie, 10);
    expect(recordings).toContainEqual(expect.objectContaining({ id: "capture-1234", type: "capture" }));
    expect(recordings).toContainEqual(expect.objectContaining({ id: "note-1234", type: "note" }));
  });
  test("falls back to supported JSON recording commands and sanitizes errors", async () => {
    expect(await listRecordings(legacyTalkie, 10)).toContainEqual(expect.objectContaining({ id: "dictation-legacy", title: "dictation transcript · Sep 5, 2026" }));
    expect(await fetchRecording(legacyTalkie, "dictation-legacy")).toMatchObject({ id: "dictation-legacy", text: "dictation transcript" });
    await expect(fetchRecording(legacyTalkie, "missing-recording")).rejects.toThrow("Recording was not found");
  });
});

describe("configured inference discovery", () => {
  test("matches the loopback instance before selecting its token", async () => {
    let auth = "";
    const gateway = Bun.serve({ hostname: "127.0.0.1", port: 0, async fetch(request) {
      if (new URL(request.url).pathname === "/health") return Response.json({ instanceId: "live-dev" });
      auth = request.headers.get("authorization") ?? "";
      return Response.json({ ok: true, result: { content: "ok", providerId: "openai", providerName: "OpenAI", modelId: "gpt-test" } });
    } });
    const home = join(temporaryRoot, "home");
    for (const [directory, instanceId, token] of [["Talkie", "stale", "wrong"], ["Talkie.dev", "live-dev", "live-token"]]) {
      const directoryPath = join(home, "Library", "Application Support", directory, "Bridge", ".config");
      await mkdir(directoryPath, { recursive: true });
      await writeFile(join(directoryPath, ".local-auth-token"), token, { mode: 0o600 });
      await writeFile(join(directoryPath, "bridge-service.json"), JSON.stringify({ service: "talkie-bridge", port: gateway.port, instanceId }));
    }
    try { expect(await analyzeRecording("Find it", {}, { HOME: home })).toMatchObject({ content: "ok" }); expect(auth).toBe("Bearer live-token"); }
    finally { gateway.stop(true); }
  });
});

describe("lifecycle and containment", () => {
  test("removes only its endpoint manifest and detects changed owner identity", async () => {
    const endpoint = join(temporaryRoot, "endpoint.json");
    await writeFile(endpoint, JSON.stringify({ pid: process.pid + 1 }));
    expect(await removeOwnedEndpointManifest(temporaryRoot)).toBe(false);
    await writeFile(endpoint, JSON.stringify({ pid: process.pid }));
    expect(await removeOwnedEndpointManifest(temporaryRoot)).toBe(true);
    let ownerLost = false;
    const watch = createOwnerWatch({ ownerPid: process.ppid, ownerStartedAt: "start", intervalMs: 5, readStartedAt: async () => null, onOwnerLost: () => { ownerLost = true; } });
    const deadline = Date.now() + 500;
    while (!ownerLost && Date.now() < deadline) await Bun.sleep(5);
    watch.stop();
    expect(ownerLost).toBe(true);
  });

  test("rejects lexical and symlink traversal", async () => {
    await expect(containedPath(temporaryRoot, "../escape")).rejects.toThrow("escapes");
    const outside = await mkdtemp(join(tmpdir(), "talkie-editor-outside-"));
    try { await symlink(outside, join(temporaryRoot, "linked")); await expect(containedPath(temporaryRoot, "linked/source.ts")).rejects.toThrow("symlinks"); }
    finally { await rm(outside, { recursive: true, force: true }); }
  });

  test("removes its temporary file when publication fails", async () => {
    await mkdir(join(temporaryRoot, "occupied"));
    await writeFile(join(temporaryRoot, "occupied", "sentinel"), "preserved");

    await expect(atomicWrite(temporaryRoot, "occupied", "replacement")).rejects.toThrow();

    expect(await readFile(join(temporaryRoot, "occupied", "sentinel"), "utf8")).toBe("preserved");
    expect((await readdir(temporaryRoot)).filter((name) => name.startsWith("occupied.") && name.endsWith(".tmp"))).toEqual([]);
  });
});

describe("workflow workspace", () => {
  test("uses explicit normalized registration and retains artifacts after unregister", async () => {
    const created = await store.registerWorkspace({ workflowId: workflowId.toUpperCase(), name: "One", entryPoint: "source.ts" });
    expect(created.workspace.workflowId).toBe(workflowId);
    let workspace = await store.writeWorkspaceFile(workflowId, "source.ts", "export default () => 'preserved';\n", created.workspace.revision);
    workspace = await store.writeWorkspaceFile(workflowId, "lib/helper.ts", "export const helper = true;\n", workspace.revision);
    expect((await store.listWorkspaces()).map((item) => item.workflowId)).toEqual([workflowId]);
    await store.unregisterWorkspace(workflowId);
    expect(await store.listWorkspaces()).toEqual([]);
    const restored = await store.registerWorkspace({ workflowId, name: "One restored", entryPoint: "source.ts" });
    expect(restored.created).toBe(true);
    expect(restored.workspace.createdAt).toBe(created.workspace.createdAt);
    expect(restored.workspace.files.map((file) => file.path)).toEqual(["lib/helper.ts", "source.ts"]);
    expect(await readFile(join(store.workspaceRoot(workflowId), "project/source.ts"), "utf8")).toContain("preserved");
  });

  test("adopts legacy artifacts and conversation only through explicit registration", async () => {
    const legacyId = "old-analysis";
    const legacySource = "export default () => 'legacy';\n";
    const legacyRevision = new Bun.CryptoHasher("sha256").update(legacySource).digest("hex");
    const legacyRunId = crypto.randomUUID();
    const missingSourceRunId = crypto.randomUUID();
    await mkdir(join(temporaryRoot, "behaviors", legacyId, "revisions"), { recursive: true });
    await mkdir(join(temporaryRoot, "runs", legacyRunId), { recursive: true });
    await mkdir(join(temporaryRoot, "runs", missingSourceRunId), { recursive: true });
    await writeFile(join(temporaryRoot, "behaviors", legacyId, "source.ts"), legacySource);
    await writeFile(join(temporaryRoot, "behaviors", legacyId, "revisions", `${legacyRevision}.ts`), legacySource);
    await writeFile(join(temporaryRoot, "runs", legacyRunId, "source.ts"), legacySource);
    await writeFile(join(temporaryRoot, "runs", legacyRunId, "run.json"), JSON.stringify({ id: legacyRunId, behaviorId: legacyId, sourceRevision: legacyRevision,
      sourceSnapshotPath: `runs/${legacyRunId}/source.ts`, recordingId: "memo", inputSnapshot: {}, parentRunId: null, parentRevision: null, previousRunId: null,
      status: "succeeded", createdAt: new Date().toISOString(), startedAt: null, finishedAt: null, durationMs: 1, result: "legacy", logs: [], toolCalls: [], error: null }));
    await writeFile(join(temporaryRoot, "runs", missingSourceRunId, "run.json"), JSON.stringify({ id: missingSourceRunId, behaviorId: legacyId, sourceRevision: "missing-source-revision",
      sourceSnapshotPath: `runs/${missingSourceRunId}/source.ts`, recordingId: "memo", inputSnapshot: {}, parentRunId: null, parentRevision: null, previousRunId: legacyRunId,
      status: "succeeded", createdAt: new Date().toISOString(), startedAt: null, finishedAt: null, durationMs: 1, result: "unavailable", logs: [], toolCalls: [], error: null }));
    expect(await store.listWorkspaces()).toEqual([]);
    const adopted = (await store.registerWorkspace({ workflowId, name: "Migrated", entryPoint: "source.ts", legacyBehaviorId: legacyId })).workspace;
    expect(adopted.conversationId).toBe(`behavior-${legacyId}`);
    expect(await readFile(join(store.projectRoot(workflowId), "source.ts"), "utf8")).toBe(legacySource);
    expect(await store.getRun(legacyRunId)).toMatchObject({ workflowId, result: "legacy", entryPoint: "source.ts", sourceProvenance: "complete" });
    expect(await store.getRun(missingSourceRunId)).toMatchObject({
      workflowId,
      result: "unavailable",
      workspaceRevision: null,
      projectSnapshotPath: null,
      entryPoint: null,
      sourceProvenance: "unavailable",
    });
  });

  test("resumes legacy adoption when a registry entry was published before migration finished", async () => {
    const legacyId = "interrupted-analysis";
    const currentSource = "export default () => 'current';\n";
    const historicalSource = "export default () => 'historical';\n";
    const historicalHash = new Bun.CryptoHasher("sha256").update(historicalSource).digest("hex");
    const legacyRunId = crypto.randomUUID();
    const now = new Date().toISOString();
    const workspaceRoot = store.workspaceRoot(workflowId);

    await mkdir(join(temporaryRoot, "behaviors", legacyId, "revisions"), { recursive: true });
    await writeFile(join(temporaryRoot, "behaviors", legacyId, "source.ts"), currentSource);
    await writeFile(join(temporaryRoot, "behaviors", legacyId, "revisions", `${historicalHash}.ts`), historicalSource);
    await mkdir(join(temporaryRoot, "runs", legacyRunId), { recursive: true });
    await writeFile(join(temporaryRoot, "runs", legacyRunId, "source.ts"), historicalSource);
    await writeFile(join(temporaryRoot, "runs", legacyRunId, "run.json"), JSON.stringify({
      id: legacyRunId, behaviorId: legacyId, sourceRevision: historicalHash,
      sourceSnapshotPath: `runs/${legacyRunId}/source.ts`, recordingId: "memo", inputSnapshot: {},
      parentRunId: null, parentRevision: null, previousRunId: null, status: "succeeded",
      createdAt: now, startedAt: null, finishedAt: null, durationMs: 1,
      result: "legacy", logs: [], toolCalls: [], error: null,
    }));

    // This is the durable state left if the old implementation stopped after
    // publishing the workspace and registry but before importing history.
    await mkdir(join(workspaceRoot, "project"), { recursive: true });
    await writeFile(join(workspaceRoot, "project", "source.ts"), currentSource);
    await writeFile(join(workspaceRoot, "workspace.json"), JSON.stringify({
      workflowId, name: "Interrupted", entryPoint: "source.ts", revision: "", files: [],
      conversationId: `behavior-${legacyId}`, legacyBehaviorId: legacyId,
      createdAt: now, updatedAt: now,
    }));
    await writeFile(join(temporaryRoot, "workspace-registry", `${workflowId}.json`), JSON.stringify({ workflowId }));

    const recovered = await store.registerWorkspace({ workflowId, name: "Recovered", entryPoint: "source.ts", legacyBehaviorId: legacyId });
    expect(recovered.created).toBe(false);
    expect(await store.getRun(legacyRunId)).toMatchObject({
      workflowId,
      result: "legacy",
      entryPoint: "source.ts",
      sourceProvenance: "complete",
    });
    const revisions = await readdir(join(workspaceRoot, "revisions"));
    const sources = await Promise.all(revisions.map((revision) =>
      readFile(join(workspaceRoot, "revisions", revision, "project", "source.ts"), "utf8"),
    ));
    expect(sources).toContain(currentSource);
    expect(sources).toContain(historicalSource);
  });

  test("versions the deterministic whole manifest and adopts direct edits and deletes", async () => {
    let workspace = await register();
    workspace = await store.writeWorkspaceFile(workflowId, "lib/format.ts", "export const format = (v) => `value:${v}`;\n", workspace.revision);
    const beforeImport = workspace.revision;
    workspace = await store.writeWorkspaceFile(workflowId, "source.ts", "import { format } from './lib/format.ts';\nexport default (recording) => format(recording.text);\n", workspace.revision);
    await expect(store.writeWorkspaceFile(workflowId, "stale.ts", "x", beforeImport)).rejects.toMatchObject({ status: 409 });
    const helper = join(store.projectRoot(workflowId), "lib/format.ts");
    await writeFile(helper, "export const format = (v) => `changed:${v}`;\n");
    const adopted = await store.getWorkspace(workflowId);
    expect(adopted.revision).not.toBe(workspace.revision);
    await rm(helper);
    const deleted = await store.getWorkspace(workflowId);
    expect(deleted.files.map((file) => file.path)).toEqual(["source.ts"]);
  });

  test("rejects project path escape and direct symlinks", async () => {
    const workspace = await register();
    await expect(store.writeWorkspaceFile(workflowId, "../escape.ts", "x", workspace.revision)).rejects.toMatchObject({ status: 400 });
    const outside = await mkdtemp(join(tmpdir(), "talkie-project-outside-"));
    try { await symlink(outside, join(store.projectRoot(workflowId), "linked")); await expect(store.getWorkspace(workflowId)).rejects.toThrow("symlinks"); }
    finally { await rm(outside, { recursive: true, force: true }); }
  });

  test("exposes authenticated workspace and file APIs", async () => {
    const handler = createEditorHandler({ config, store, runs: manager });
    const headers = { authorization: "Bearer test-secret", "content-type": "application/json" };
    expect((await handler(new Request("http://127.0.0.1:43128/api/health"))).status).toBe(401);
    const response = await handler(new Request(`http://127.0.0.1:43128/api/workspaces/${workflowId}`, { method: "PUT", headers, body: JSON.stringify({ workflowId, name: "API", entryPoint: "source.ts" }) }));
    expect(response.status).toBe(201);
    const body = await response.json();
    const file = await handler(new Request(`http://127.0.0.1:43128/api/workspaces/${workflowId}/files?path=source.ts`, { headers }));
    expect(await file.json()).toMatchObject({ path: "source.ts", revision: body.workspace.revision });
    const created = await handler(new Request(`http://127.0.0.1:43128/api/workspaces/${workflowId}/files?path=lib%2Fhelper.ts`, { method: "PUT", headers,
      body: JSON.stringify({ source: "export const helper = true;\n", expectedRevision: body.workspace.revision }) }));
    const createdBody = await created.json();
    expect(createdBody.workspace.files).toContainEqual(expect.objectContaining({ path: "lib/helper.ts" }));
    const staleDelete = await handler(new Request(`http://127.0.0.1:43128/api/workspaces/${workflowId}/files?path=lib%2Fhelper.ts`, { method: "DELETE", headers,
      body: JSON.stringify({ expectedRevision: body.workspace.revision }) }));
    expect(staleDelete.status).toBe(409);
    const removed = await handler(new Request(`http://127.0.0.1:43128/api/workspaces/${workflowId}/files?path=lib%2Fhelper.ts`, { method: "DELETE", headers,
      body: JSON.stringify({ expectedRevision: createdBody.workspace.revision }) }));
    expect((await removed.json()).workspace.files.map((item: { path: string }) => item.path)).toEqual(["source.ts"]);
  });
});

describe("run ledger", () => {
  test("executes imports from an immutable complete snapshot with parent provenance", async () => {
    let workspace = await register(workflowId, "Count");
    workspace = await store.writeWorkspaceFile(workflowId, "lib/result.ts", "export const result = (recording) => ({text: recording.text, version: 1});\n", workspace.revision);
    workspace = await store.writeWorkspaceFile(workflowId, "fixture.txt", "snapshot fixture\n", workspace.revision);
    workspace = await store.writeWorkspaceFile(workflowId, "source.ts", "import { result } from './lib/result.ts';\nexport default async (recording, api) => { api.log('counting'); return {...result(recording), fixture: (await Bun.file('./fixture.txt').text()).trim(), cwd: process.cwd()}; };\n", workspace.revision);
    const frozen = { id: "memo-1234", text: "one two three" };
    const definition = { id: workflowId.toUpperCase(), name: "Count", steps: [], codeWorkspace: { workspaceID: workflowId, entryPoint: "source.ts" } };
    const completed = await waitForTerminal((await manager.start(workflowId, "memo-1234", crypto.randomUUID(), frozen, undefined, definition)).id);
    expect(completed).toMatchObject({ status: "succeeded", workspaceRevision: workspace.revision, definitionSnapshot: definition, result: { text: "one two three", version: 1, fixture: "snapshot fixture" }, logs: ["counting"] });
    expect(await realpath((completed.result as { cwd: string }).cwd)).toBe(await realpath(await store.absolutePath(`${completed.projectSnapshotPath}`)));
    const frozenHelper = await store.absolutePath(`${completed.projectSnapshotPath}/lib/result.ts`);
    const frozenFixture = await store.absolutePath(`${completed.projectSnapshotPath}/fixture.txt`);
    workspace = await store.writeWorkspaceFile(workflowId, "lib/result.ts", "export const result = () => ({version: 2});\n", workspace.revision);
    workspace = await store.writeWorkspaceFile(workflowId, "fixture.txt", "mutable fixture\n", workspace.revision);
    expect(await readFile(frozenHelper, "utf8")).toContain("version: 1");
    expect(await readFile(frozenFixture, "utf8")).toBe("snapshot fixture\n");
    const child = await waitForTerminal((await manager.start(workflowId, "memo-1234", crypto.randomUUID(), frozen, completed.id)).id);
    expect(child.parentRevision).toBe(completed.workspaceRevision);
    expect(child.previousRunId).toBe(completed.id);
  });

  test("replays identical run IDs and rejects mismatched reuse", async () => {
    let workspace = await register();
    workspace = await store.writeWorkspaceFile(workflowId, "source.ts", "export default (recording) => recording.text;\n", workspace.revision);
    const runId = crypto.randomUUID();
    const definition = { id: workflowId, name: "Analysis", steps: [] };
    const first = await manager.start(workflowId, "memo-1234", runId, undefined, undefined, definition);
    expect(first.inputSnapshot).toMatchObject({ id: "memo-1234", text: "one two three" });
    expect((await manager.start(workflowId, "memo-1234", runId, undefined, undefined, definition)).id).toBe(first.id);
    await expect(manager.start(workflowId, "memo-1234", runId, undefined, undefined, { ...definition, name: "Changed" })).rejects.toMatchObject({ status: 409, message: "RUN_ID_CONFLICT" });
  });

  test("records failure and cancels the owned process tree", async () => {
    let failed = await register(otherWorkflowId, "Failure");
    failed = await store.writeWorkspaceFile(otherWorkflowId, "source.ts", "export default () => { throw new Error('expected failure') };\n", failed.revision);
    expect((await waitForTerminal((await manager.start(otherWorkflowId, "memo-1234", crypto.randomUUID(), {})).id)).error).toContain("expected failure");

    let waiting = await register(workflowId, "Wait");
    const pidPath = join(temporaryRoot, "descendant.pid");
    waiting = await store.writeWorkspaceFile(workflowId, "source.ts", `export default async () => { const child = Bun.spawn(["sh", "-c", "trap '' TERM; exec sleep 60"]); await Bun.write(${JSON.stringify(pidPath)}, String(child.pid)); return new Promise(() => {}); };\n`, waiting.revision);
    const run = await manager.start(workflowId, "memo-1234", crypto.randomUUID(), {});
    const descendant = Number(await waitForFile(pidPath));
    expect((await manager.cancel(run.id)).status).toBe("cancelled");
    expect(await waitForProcessExit(descendant)).toBe(true);
  });

  test("marks unfinished execution artifacts interrupted on restart", async () => {
    const workspace = await register();
    const id = crypto.randomUUID();
    await store.writeRun({ id, workflowId, workflowName: workspace.name, workspaceRevision: workspace.revision, projectSnapshotPath: `runs/${id}/project`, entryPoint: workspace.entryPoint,
      recordingId: "memo", inputSnapshot: {}, requestHash: "hash", parentRunId: null, parentRevision: null, previousRunId: null, status: "running",
      createdAt: new Date().toISOString(), startedAt: new Date().toISOString(), finishedAt: null, durationMs: null, result: null, logs: [], toolCalls: [], error: null });
    expect(await store.recoverInterruptedRuns()).toBe(1);
    expect((await store.getRun(id)).status).toBe("interrupted");
  });
});

async function waitForTerminal(id: string) {
  const deadline = Date.now() + 5_000;
  while (Date.now() < deadline) { const run = await store.getRun(id); if (!["queued", "running"].includes(run.status)) return run; await Bun.sleep(20); }
  throw new Error(`run ${id} did not finish`);
}

async function waitForFile(path: string): Promise<string> {
  const deadline = Date.now() + 2_000;
  while (Date.now() < deadline) { const value = await readFile(path, "utf8").catch(() => ""); if (value) return value; await Bun.sleep(20); }
  throw new Error(`file ${path} was not written`);
}

async function waitForProcessExit(pid: number): Promise<boolean> {
  const deadline = Date.now() + 2_000;
  while (Date.now() < deadline) { try { process.kill(pid, 0); } catch { return true; } await Bun.sleep(20); }
  return false;
}
