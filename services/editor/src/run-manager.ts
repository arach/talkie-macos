import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { resolve } from "node:path";
import type { EditorConfig } from "./config.ts";
import { HttpError, errorMessage } from "./errors.ts";
import { EditorStore } from "./store.ts";
import { fetchRecording } from "./talkie-mcp.ts";
import { normalizeUuid } from "./store.ts";
import type { ExecutionRun, RunnerResult } from "./types.ts";

const RESULT_PREFIX = "__TALKIE_EDITOR_RESULT__";
const runnerPath = resolve(import.meta.dir, "runner.ts");

interface ActiveRun {
  process: ChildProcessWithoutNullStreams;
  cancellationRequested: boolean;
  shutdownRequested: boolean;
  timedOut: boolean;
  timeout: ReturnType<typeof setTimeout>;
  timeoutEscalation: ReturnType<typeof setTimeout> | null;
  completion: Promise<void>;
}

export class RunManager {
  private readonly active = new Map<string, ActiveRun>();
  private readonly startsInFlight = new Set<Promise<ExecutionRun>>();
  private readonly startsById = new Map<string, { requestHash: string; promise: Promise<ExecutionRun> }>();
  private stopping = false;

  constructor(readonly store: EditorStore, readonly config: EditorConfig) {}

  async initialize(): Promise<number> {
    await this.store.initialize();
    return this.store.recoverInterruptedRuns();
  }

  async start(workflowIdValue: string, recordingId: string, runIdValue: string, inputSnapshot?: unknown, parentRunIdValue?: string, definitionSnapshot?: unknown): Promise<ExecutionRun> {
    if (this.stopping) throw new HttpError("Editor service is stopping", 503);
    const workflowId = normalizeUuid(workflowIdValue, "workflowId");
    const runId = normalizeUuid(runIdValue, "runId");
    const parentRunId = parentRunIdValue ? normalizeUuid(parentRunIdValue, "parentRunId") : undefined;
    const requestHash = this.store.runRequestHash({ workflowId, recordingId: recordingId.trim(), runId, ...(inputSnapshot === undefined ? {} : { inputSnapshot }), ...(definitionSnapshot === undefined ? {} : { definitionSnapshot }), parentRunId: parentRunId ?? null });
    const pending = this.startsById.get(runId);
    if (pending) {
      if (pending.requestHash !== requestHash) throw new HttpError("RUN_ID_CONFLICT", 409);
      return pending.promise;
    }
    const operation = this.startRun(workflowId, recordingId, runId, inputSnapshot, parentRunId, definitionSnapshot, requestHash);
    this.startsById.set(runId, { requestHash, promise: operation });
    this.startsInFlight.add(operation);
    try { return await operation; }
    finally { this.startsInFlight.delete(operation); if (this.startsById.get(runId)?.promise === operation) this.startsById.delete(runId); }
  }

  private async startRun(workflowIdValue: string, recordingId: string, runIdValue: string, suppliedInput: unknown, parentRunIdValue?: string, definitionSnapshot?: unknown, knownRequestHash?: string): Promise<ExecutionRun> {
    const workflowId = normalizeUuid(workflowIdValue, "workflowId");
    const id = normalizeUuid(runIdValue, "runId");
    if (!recordingId.trim()) throw new HttpError("recordingId is required", 400);
    const parentRunId = parentRunIdValue ? normalizeUuid(parentRunIdValue, "parentRunId") : undefined;
    const normalizedRequest = { workflowId, recordingId: recordingId.trim(), runId: id, ...(suppliedInput === undefined ? {} : { inputSnapshot: suppliedInput }), ...(definitionSnapshot === undefined ? {} : { definitionSnapshot }), parentRunId: parentRunId ?? null };
    const requestHash = knownRequestHash ?? this.store.runRequestHash(normalizedRequest);
    const existing = await this.store.getRun(id).catch((error) => {
      if (error instanceof HttpError && error.status === 404) return null;
      throw error;
    });
    if (existing) {
      if (existing.requestHash !== requestHash) throw new HttpError("RUN_ID_CONFLICT", 409);
      return existing;
    }
    const { workspace, projectSnapshotPath } = await this.store.snapshotWorkspace(workflowId, id);
    const inputSnapshot = suppliedInput === undefined ? await fetchRecording(this.config.talkieCli, recordingId.trim()) : suppliedInput;
    const priorRuns = await this.store.listRuns(1, workflowId);
    const previousRunId = priorRuns[0]?.id ?? null;
    let parentRevision: string | null = null;
    if (parentRunId) {
      const parent = await this.store.getRun(parentRunId);
      if (parent.workflowId !== workflowId) throw new HttpError("parent run belongs to another workflow", 400);
      parentRevision = parent.workspaceRevision;
    }
    const now = new Date().toISOString();
    let run: ExecutionRun = {
      id,
      workflowId,
      workflowName: workspace.name,
      workspaceRevision: workspace.revision,
      projectSnapshotPath,
      entryPoint: workspace.entryPoint,
      sourceProvenance: "complete",
      recordingId: recordingId.trim(),
      inputSnapshot,
      ...(definitionSnapshot === undefined ? {} : { definitionSnapshot }),
      requestHash,
      parentRunId: parentRunId ?? null,
      parentRevision,
      previousRunId,
      status: "queued",
      createdAt: now,
      startedAt: null,
      finishedAt: null,
      durationMs: null,
      result: null,
      logs: [],
      toolCalls: [],
      error: null,
    };
    await this.store.writeRun(run);

    const projectPath = await this.store.absolutePath(projectSnapshotPath);
    const sourcePath = await this.store.absolutePath(`${projectSnapshotPath}/${workspace.entryPoint}`);
    let child: ChildProcessWithoutNullStreams;
    try {
      child = spawn(process.execPath, [runnerPath], {
        cwd: projectPath,
        detached: true,
        stdio: ["pipe", "pipe", "pipe"],
        env: { ...process.env, TALKIE_EDITOR_OWNER_PID: String(process.pid) },
      });
    } catch (error) {
      run = { ...run, status: "failed", finishedAt: new Date().toISOString(), error: errorMessage(error) };
      await this.store.writeRun(run);
      return run;
    }

    run = { ...run, status: "running", startedAt: new Date().toISOString() };
    await this.store.writeRun(run);
    child.stdin.end(JSON.stringify({ sourcePath, recordingId: run.recordingId, inputSnapshot, talkieCli: this.config.talkieCli }));

    const active = {} as ActiveRun;
    active.process = child;
    active.cancellationRequested = false;
    active.shutdownRequested = false;
    active.timedOut = false;
    active.timeoutEscalation = null;
    active.timeout = setTimeout(() => {
      active.timedOut = true;
      this.terminateTree(child, "SIGTERM");
      active.timeoutEscalation = setTimeout(() => this.terminateTree(child, "SIGKILL"), this.config.cancelGraceMs);
    }, this.config.runTimeoutMs);
    active.completion = this.finish(run, active);
    this.active.set(id, active);
    void active.completion.finally(() => this.active.delete(id));
    return run;
  }

  async cancel(id: string): Promise<ExecutionRun> {
    const existing = await this.store.getRun(id);
    const active = this.active.get(id);
    if (!active || (existing.status !== "queued" && existing.status !== "running")) return existing;
    active.cancellationRequested = true;
    this.terminateTree(active.process, "SIGTERM");
    await new Promise<void>((resolvePromise) => setTimeout(resolvePromise, this.config.cancelGraceMs));
    this.terminateTree(active.process, "SIGKILL");
    await active.completion;
    return this.store.getRun(id);
  }

  async stop(): Promise<void> {
    this.stopping = true;
    await Promise.allSettled([...this.startsInFlight]);
    const activeRuns = [...this.active.values()];
    if (activeRuns.length === 0) return;
    for (const active of activeRuns) {
      active.shutdownRequested = true;
      this.terminateTree(active.process, "SIGTERM");
    }
    await new Promise<void>((resolvePromise) => setTimeout(resolvePromise, this.config.cancelGraceMs));
    for (const active of activeRuns) this.terminateTree(active.process, "SIGKILL");
    await Promise.allSettled(activeRuns.map((active) => active.completion));
  }

  private async finish(initial: ExecutionRun, active: ActiveRun): Promise<void> {
    let stdout = "";
    let stderr = "";
    active.process.stdout.setEncoding("utf8");
    active.process.stderr.setEncoding("utf8");
    active.process.stdout.on("data", (chunk: string) => { stdout = (stdout + chunk).slice(-2_000_000); });
    active.process.stderr.on("data", (chunk: string) => { stderr = (stderr + chunk).slice(-100_000); });
    const exitCode = await new Promise<number | null>((resolvePromise) => {
      active.process.once("error", () => resolvePromise(null));
      active.process.once("exit", (code) => resolvePromise(code));
    });
    clearTimeout(active.timeout);
    if (active.timeoutEscalation && !active.timedOut) clearTimeout(active.timeoutEscalation);
    const current = await this.store.getRun(initial.id);
    const finishedAt = new Date().toISOString();
    const resultLine = stdout.split("\n").findLast((line) => line.startsWith(RESULT_PREFIX));
    let result: RunnerResult | null = null;
    if (resultLine) {
      try { result = JSON.parse(resultLine.slice(RESULT_PREFIX.length)) as RunnerResult; } catch { /* handled below */ }
    }
    const status = active.shutdownRequested ? "interrupted" : active.cancellationRequested ? "cancelled" : result?.ok && exitCode === 0 ? "succeeded" : "failed";
    const fallbackError = active.timedOut
      ? `Workflow exceeded ${this.config.runTimeoutMs} ms`
      : `Runner exited ${exitCode ?? "without a code"} without a valid result${stderr.trim() ? `: ${stderr.trim()}` : ""}`;
    await this.store.writeRun({
      ...current,
      status,
      finishedAt,
      durationMs: result?.durationMs ?? (current.startedAt ? Math.max(0, Date.parse(finishedAt) - Date.parse(current.startedAt)) : null),
      result: status === "succeeded" ? result?.result ?? null : null,
      logs: result?.logs ?? [],
      toolCalls: result?.toolCalls ?? [],
      error: status === "interrupted" ? "Editor service stopped during run" : status === "cancelled" ? "Cancelled by user" : result?.error ?? (status === "failed" ? fallbackError : null),
    });
  }

  private terminateTree(child: ChildProcessWithoutNullStreams, signal: NodeJS.Signals): void {
    if (child.pid === undefined) return;
    try { process.kill(-child.pid, signal); }
    catch { if (child.exitCode === null) try { child.kill(signal); } catch { /* already exited */ } }
  }
}
