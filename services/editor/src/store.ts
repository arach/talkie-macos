import { mkdir, readFile, readdir, rename, rm, rmdir, stat, writeFile } from "node:fs/promises";
import { dirname, posix, relative, sep } from "node:path";
import { HttpError } from "./errors.ts";
import { atomicJson, atomicWrite, containedPath } from "./safe-fs.ts";
import type { ExecutionRun, WorkflowChat, WorkflowWorkspace, WorkspaceFile } from "./types.ts";

const DEFAULT_SOURCE = `export default async function analyze(recording, api) {
  api.log(\`Analyzing \${recording.title ?? recording.id}\`);
  return api.analyze("Identify the decisions, open questions, and supporting quotes in this recording.");
}
`;
// Swift's UUID parser accepts the complete canonical 8-4-4-4-12 form; do not
// reject stable system IDs whose version or variant nibble is not RFC-generated.
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const LEGACY_ID_PATTERN = /^[a-z0-9][a-z0-9-]{0,79}$/;
const HASH_PATTERN = /^[a-f0-9]{64}$/;
const MAX_FILE_BYTES = 1024 * 1024;
const MAX_PROJECT_BYTES = 4 * 1024 * 1024;
const MAX_FILES = 128;
const MAX_PATH_BYTES = 512;
const MAX_CHAT_TITLE_LENGTH = 200;

export interface RegisterWorkspaceInput {
  workflowId: string;
  name: string;
  entryPoint: string;
  legacyBehaviorId?: string;
}

export function normalizeUuid(value: string, label: string): string {
  const normalized = value.trim().toLowerCase();
  if (!UUID_PATTERN.test(normalized)) throw new HttpError(`invalid ${label}`, 400);
  return normalized;
}

export function normalizeProjectPath(value: string, label = "path"): string {
  if (typeof value !== "string" || !value || value.includes("\0") || value.includes("\\") || Buffer.byteLength(value) > MAX_PATH_BYTES) {
    throw new HttpError(`invalid ${label}`, 400);
  }
  const normalized = posix.normalize(value);
  if (normalized !== value || normalized.startsWith("/") || normalized === "." || normalized === ".." || normalized.startsWith("../")) {
    throw new HttpError(`${label} must be a normalized relative path`, 400);
  }
  return normalized;
}

function hashBytes(value: Uint8Array | string): string {
  return new Bun.CryptoHasher("sha256").update(value).digest("hex");
}

function manifestRevision(entryPoint: string, files: WorkspaceFile[]): string {
  return hashBytes(JSON.stringify({ entryPoint, files: files.map(({ path, hash, size }) => ({ path, hash, size })) }));
}

function stableRequestHash(value: unknown): string {
  return hashBytes(JSON.stringify(value, (_key, item) => item && typeof item === "object" && !Array.isArray(item)
    ? Object.fromEntries(Object.entries(item).sort(([a], [b]) => a.localeCompare(b)))
    : item));
}

async function readJson<T>(root: string, rel: string): Promise<T> {
  const path = await containedPath(root, rel);
  try { return JSON.parse(await readFile(path, "utf8")) as T; }
  catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") throw new HttpError("not found", 404);
    throw error;
  }
}

export class EditorStore {
  private readonly locks = new Map<string, Promise<void>>();
  constructor(readonly root: string) {}

  async initialize(): Promise<void> {
    await mkdir(this.root, { recursive: true });
    await Promise.all([
      mkdir(await containedPath(this.root, "workspace-registry"), { recursive: true }),
      mkdir(await containedPath(this.root, "workspaces"), { recursive: true }),
      mkdir(await containedPath(this.root, "runs"), { recursive: true }),
    ]);
  }

  async registerWorkspace(input: RegisterWorkspaceInput): Promise<{ workspace: WorkflowWorkspace; created: boolean }> {
    const workflowId = normalizeUuid(input.workflowId, "workflowId");
    const name = input.name.trim();
    if (!name) throw new HttpError("name is required", 400);
    const entryPoint = normalizeProjectPath(input.entryPoint, "entryPoint");
    if (input.legacyBehaviorId && !LEGACY_ID_PATTERN.test(input.legacyBehaviorId)) throw new HttpError("invalid legacyBehaviorId", 400);
    return this.withLock(workflowId, async () => {
      let registered = true;
      let existing = await this.readRegistry(workflowId).catch((error) => {
        if (error instanceof HttpError && error.status === 404) return null;
        throw error;
      });
      if (!existing) {
        registered = false;
        existing = await this.readWorkspaceMetadata(workflowId).catch((error) => {
          if (error instanceof HttpError && error.status === 404) return null;
          throw error;
        });
      }
      if (existing) {
        if (input.legacyBehaviorId !== undefined && (existing.legacyBehaviorId ?? null) !== input.legacyBehaviorId) throw new HttpError("legacyBehaviorId cannot be changed", 409);
        const current = await this.reconcileUnlocked(existing);
        const updated = { ...current, name, entryPoint, updatedAt: current.name === name && current.entryPoint === entryPoint ? current.updatedAt : new Date().toISOString() };
        const reconciled = await this.reconcileUnlocked(updated);
        await this.adoptLegacyArtifacts(reconciled);
        await this.writeRegistry(reconciled);
        return { workspace: reconciled, created: !registered };
      }

      const now = new Date().toISOString();
      const conversationId = input.legacyBehaviorId ? `behavior-${input.legacyBehaviorId}` : `workflow-${workflowId}`;
      const workspaceRoot = this.workspaceRelative(workflowId);
      const projectRoot = await containedPath(this.root, `${workspaceRoot}/project`);
      await mkdir(projectRoot, { recursive: true });
      const existingFiles = await this.scanProject(projectRoot);
      if (existingFiles.length === 0) {
        if (input.legacyBehaviorId) await this.adoptLegacySource(input.legacyBehaviorId, `${workspaceRoot}/project/${entryPoint}`);
        else await atomicWrite(this.root, `${workspaceRoot}/project/${entryPoint}`, DEFAULT_SOURCE);
      }
      let workspace: WorkflowWorkspace = {
        workflowId, name, entryPoint, revision: "", files: [], conversationId,
        ...(input.legacyBehaviorId ? { legacyBehaviorId: input.legacyBehaviorId } : {}), createdAt: now, updatedAt: now,
      };
      workspace = await this.reconcileUnlocked(workspace);
      await this.adoptLegacyArtifacts(workspace);
      await this.writeRegistry(workspace);
      return { workspace, created: true };
    });
  }

  async listWorkspaces(): Promise<WorkflowWorkspace[]> {
    await this.initialize();
    const entries = await readdir(await containedPath(this.root, "workspace-registry"), { withFileTypes: true });
    const values: WorkflowWorkspace[] = [];
    for (const entry of entries) {
      if (!entry.isFile() || !entry.name.endsWith(".json")) continue;
      try { values.push(await this.getWorkspace(entry.name.slice(0, -5))); } catch { /* incomplete entry */ }
    }
    return values.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
  }

  async getWorkspace(id: string): Promise<WorkflowWorkspace> {
    const workflowId = normalizeUuid(id, "workflowId");
    return this.withLock(workflowId, async () => {
      const workspace = await this.readRegistry(workflowId);
      const reconciled = await this.reconcileUnlocked(workspace);
      if (reconciled.revision !== workspace.revision || reconciled.entryPoint !== workspace.entryPoint) await this.writeRegistry(reconciled);
      return reconciled;
    });
  }

  async unregisterWorkspace(id: string): Promise<void> {
    const workflowId = normalizeUuid(id, "workflowId");
    await this.withLock(workflowId, async () => {
      await this.readRegistry(workflowId);
      await rm(await containedPath(this.root, `workspace-registry/${workflowId}.json`));
    });
  }

  async listWorkflowChats(id: string): Promise<WorkflowChat[]> {
    const workflowId = normalizeUuid(id, "workflowId");
    return this.withLock(workflowId, async () => {
      const workspace = await this.readRegistry(workflowId);
      return this.readWorkflowChatsUnlocked(workspace);
    });
  }

  async createWorkflowChat(id: string, requestedTitle?: string): Promise<WorkflowChat> {
    const workflowId = normalizeUuid(id, "workflowId");
    const title = requestedTitle === undefined ? "New chat" : requestedTitle.trim();
    if (!title || title.length > MAX_CHAT_TITLE_LENGTH) throw new HttpError("chat title must be between 1 and 200 characters", 400);
    return this.withLock(workflowId, async () => {
      const workspace = await this.readRegistry(workflowId);
      const chats = await this.readWorkflowChatsUnlocked(workspace);
      const now = new Date().toISOString();
      const chat: WorkflowChat = {
        conversationId: `workflow-${workflowId}:${crypto.randomUUID()}`,
        title,
        createdAt: now,
        updatedAt: now,
        isDefault: false,
      };
      chats.push(chat);
      await this.writeWorkflowChats(workflowId, chats);
      return chat;
    });
  }

  async resolveWorkflowChat(id: string, requestedConversationId?: string | null): Promise<WorkflowChat> {
    const workflowId = normalizeUuid(id, "workflowId");
    return this.withLock(workflowId, async () => {
      const workspace = await this.readRegistry(workflowId);
      const chats = await this.readWorkflowChatsUnlocked(workspace);
      const conversationId = requestedConversationId?.trim() || workspace.conversationId;
      const chat = chats.find((item) => item.conversationId === conversationId);
      if (!chat) throw new HttpError("chat not found for workflow", 404);
      return chat;
    });
  }

  async touchWorkflowChat(id: string, conversationId: string, firstMessage?: string): Promise<WorkflowChat> {
    const workflowId = normalizeUuid(id, "workflowId");
    return this.withLock(workflowId, async () => {
      const workspace = await this.readRegistry(workflowId);
      const chats = await this.readWorkflowChatsUnlocked(workspace);
      const index = chats.findIndex((item) => item.conversationId === conversationId);
      if (index < 0) throw new HttpError("chat not found for workflow", 404);
      const titleCandidate = firstMessage?.replace(/\s+/g, " ").trim() ?? "";
      const titleCharacters = Array.from(titleCandidate);
      const derivedTitle = titleCharacters.length > 80
        ? `${titleCharacters.slice(0, 79).join("")}…`
        : titleCandidate;
      const updated = {
        ...chats[index],
        ...(chats[index].title === "New chat" && derivedTitle ? { title: derivedTitle } : {}),
        updatedAt: new Date().toISOString(),
      };
      chats[index] = updated;
      await this.writeWorkflowChats(workflowId, chats);
      return updated;
    });
  }

  async readWorkspaceFile(id: string, requestedPath: string): Promise<{ workspace: WorkflowWorkspace; path: string; source: string; hash: string }> {
    const workflowId = normalizeUuid(id, "workflowId");
    const path = normalizeProjectPath(requestedPath);
    return this.withLock(workflowId, async () => {
      const workspace = await this.reconcileUnlocked(await this.readRegistry(workflowId));
      const file = workspace.files.find((candidate) => candidate.path === path);
      if (!file) throw new HttpError("file not found", 404);
      const bytes = await readFile(await containedPath(this.root, `${this.workspaceRelative(workflowId)}/project/${path}`));
      let source: string;
      try { source = new TextDecoder("utf-8", { fatal: true }).decode(bytes); }
      catch { throw new HttpError("file is not UTF-8 text", 415); }
      await this.writeRegistry(workspace);
      return { workspace, path, source, hash: file.hash };
    });
  }

  async writeWorkspaceFile(id: string, requestedPath: string, source: string, expectedRevision: string): Promise<WorkflowWorkspace> {
    if (typeof source !== "string") throw new HttpError("source must be a string", 400);
    if (Buffer.byteLength(source) > MAX_FILE_BYTES) throw new HttpError("file exceeds 1 MiB", 413);
    return this.mutateFile(id, requestedPath, expectedRevision, async (workflowId, path) => {
      await atomicWrite(this.root, `${this.workspaceRelative(workflowId)}/project/${path}`, source);
    });
  }

  async deleteWorkspaceFile(id: string, requestedPath: string, expectedRevision: string): Promise<WorkflowWorkspace> {
    return this.mutateFile(id, requestedPath, expectedRevision, async (workflowId, path, workspace) => {
      if (path === workspace.entryPoint) throw new HttpError("entryPoint cannot be deleted", 409);
      const target = await containedPath(this.root, `${this.workspaceRelative(workflowId)}/project/${path}`);
      try { await rm(target); } catch (error) {
        if ((error as NodeJS.ErrnoException).code === "ENOENT") throw new HttpError("file not found", 404);
        throw error;
      }
      await this.removeEmptyParents(dirname(target), await containedPath(this.root, `${this.workspaceRelative(workflowId)}/project`));
    });
  }

  private async mutateFile(id: string, requestedPath: string, expectedRevision: string, mutate: (id: string, path: string, workspace: WorkflowWorkspace) => Promise<void>): Promise<WorkflowWorkspace> {
    const workflowId = normalizeUuid(id, "workflowId");
    const path = normalizeProjectPath(requestedPath);
    if (!HASH_PATTERN.test(expectedRevision)) throw new HttpError("expectedRevision is required", 400);
    return this.withLock(workflowId, async () => {
      const current = await this.reconcileUnlocked(await this.readRegistry(workflowId));
      if (current.revision !== expectedRevision) throw new HttpError("workspace revision conflict", 409);
      await mutate(workflowId, path, current);
      const updated = await this.reconcileUnlocked({ ...current, updatedAt: new Date().toISOString() });
      await this.writeRegistry(updated);
      return updated;
    });
  }

  async snapshotWorkspace(id: string, runIdValue: string): Promise<{ workspace: WorkflowWorkspace; projectSnapshotPath: string }> {
    const workflowId = normalizeUuid(id, "workflowId");
    const runId = normalizeUuid(runIdValue, "runId");
    return this.withLock(workflowId, async () => {
      const workspace = await this.reconcileUnlocked(await this.readRegistry(workflowId));
      if (!workspace.files.some((file) => file.path === workspace.entryPoint)) throw new HttpError("entryPoint does not exist", 409);
      await this.writeRegistry(workspace);
      const projectSnapshotPath = `runs/${runId}/project`;
      for (const file of workspace.files) {
        const source = await readFile(await containedPath(this.root, `${this.workspaceRelative(workflowId)}/revisions/${workspace.revision}/project/${file.path}`));
        const destination = await containedPath(this.root, `${projectSnapshotPath}/${file.path}`);
        await mkdir(dirname(destination), { recursive: true });
        await writeFile(destination, source, { flag: "wx", mode: 0o600 });
      }
      await atomicJson(this.root, `runs/${runId}/project-manifest.json`, { entryPoint: workspace.entryPoint, revision: workspace.revision, files: workspace.files });
      return { workspace, projectSnapshotPath };
    });
  }

  runRequestHash(value: unknown): string { return stableRequestHash(value); }
  async writeRun(run: ExecutionRun): Promise<void> { await atomicJson(this.root, `runs/${normalizeUuid(run.id, "runId")}/run.json`, run); }
  async getRun(id: string): Promise<ExecutionRun> { return readJson<ExecutionRun>(this.root, `runs/${normalizeUuid(id, "runId")}/run.json`); }
  async listRuns(limit = 50, workflowIdValue?: string): Promise<ExecutionRun[]> {
    const workflowId = workflowIdValue ? normalizeUuid(workflowIdValue, "workflowId") : undefined;
    const entries = await readdir(await containedPath(this.root, "runs"), { withFileTypes: true });
    const runs: ExecutionRun[] = [];
    for (const entry of entries) {
      if (!entry.isDirectory() || !UUID_PATTERN.test(entry.name)) continue;
      try { const run = await this.getRun(entry.name); if (!workflowId || run.workflowId === workflowId) runs.push(run); } catch { /* incomplete */ }
    }
    return runs.sort((a, b) => b.createdAt.localeCompare(a.createdAt)).slice(0, limit);
  }
  async recoverInterruptedRuns(): Promise<number> {
    const runs = (await this.listRuns(10_000)).filter((run) => run.status === "queued" || run.status === "running");
    const now = new Date().toISOString();
    await Promise.all(runs.map((run) => this.writeRun({ ...run, status: "interrupted", finishedAt: now, durationMs: run.startedAt ? Math.max(0, Date.parse(now) - Date.parse(run.startedAt)) : null, error: "Editor service stopped before the run completed" })));
    return runs.length;
  }
  async absolutePath(relativePath: string): Promise<string> { return containedPath(this.root, relativePath); }
  workspaceRoot(workflowIdValue: string): string { return `${this.root}/${this.workspaceRelative(normalizeUuid(workflowIdValue, "workflowId"))}`; }
  projectRoot(workflowIdValue: string): string { return `${this.workspaceRoot(workflowIdValue)}/project`; }

  private workspaceRelative(workflowId: string): string { return `workspaces/${workflowId}`; }
  private async readRegistry(id: string): Promise<WorkflowWorkspace> {
    await readJson<{ workflowId: string }>(this.root, `workspace-registry/${id}.json`);
    return this.readWorkspaceMetadata(id);
  }
  private async readWorkspaceMetadata(id: string): Promise<WorkflowWorkspace> { return readJson(this.root, `${this.workspaceRelative(id)}/workspace.json`); }
  private async writeRegistry(workspace: WorkflowWorkspace): Promise<void> {
    await atomicJson(this.root, `${this.workspaceRelative(workspace.workflowId)}/workspace.json`, workspace);
    await atomicJson(this.root, `workspace-registry/${workspace.workflowId}.json`, { workflowId: workspace.workflowId });
  }

  private async readWorkflowChatsUnlocked(workspace: WorkflowWorkspace): Promise<WorkflowChat[]> {
    const relativePath = `${this.workspaceRelative(workspace.workflowId)}/chats.json`;
    const stored = await readJson<{ schemaVersion: number; chats: WorkflowChat[] }>(this.root, relativePath).catch((error) => {
      if (error instanceof HttpError && error.status === 404) return null;
      throw error;
    });
    if (stored && stored.schemaVersion !== 1) throw new HttpError("unsupported workflow chat metadata", 409);
    const chats = stored?.chats ?? [];
    const conversationPrefix = `workflow-${workspace.workflowId}:`;
    if (chats.some((chat) => chat.conversationId !== workspace.conversationId && !chat.conversationId.startsWith(conversationPrefix))) {
      throw new HttpError("workflow chat metadata contains a conversation from another workflow", 409);
    }
    const defaultChat: WorkflowChat = {
      conversationId: workspace.conversationId,
      title: "Original chat",
      createdAt: workspace.createdAt,
      updatedAt: workspace.updatedAt,
      isDefault: true,
    };
    const defaultIndex = chats.findIndex((item) => item.conversationId === workspace.conversationId);
    if (defaultIndex < 0) chats.unshift(defaultChat);
    else chats[defaultIndex] = { ...chats[defaultIndex], isDefault: true };
    if (!stored || defaultIndex < 0) await this.writeWorkflowChats(workspace.workflowId, chats);
    return chats.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
  }

  private async writeWorkflowChats(workflowId: string, chats: WorkflowChat[]): Promise<void> {
    await atomicJson(this.root, `${this.workspaceRelative(workflowId)}/chats.json`, { schemaVersion: 1, chats });
  }

  private async reconcileUnlocked(workspace: WorkflowWorkspace): Promise<WorkflowWorkspace> {
    const project = await containedPath(this.root, `${this.workspaceRelative(workspace.workflowId)}/project`);
    for (let attempt = 0; attempt < 5; attempt += 1) {
      const files = await this.scanProject(project);
      const revision = manifestRevision(workspace.entryPoint, files);
      if (revision === workspace.revision) return { ...workspace, files };
      if (await this.persistRevision(workspace.workflowId, workspace.entryPoint, revision, files, project)) {
        return { ...workspace, revision, files, updatedAt: workspace.revision ? new Date().toISOString() : workspace.updatedAt };
      }
    }
    throw new HttpError("workspace changed continuously while creating a revision", 409);
  }

  private async persistRevision(workflowId: string, entryPoint: string, revision: string, files: WorkspaceFile[], project: string): Promise<boolean> {
    const revisionRel = `${this.workspaceRelative(workflowId)}/revisions/${revision}`;
    const revisionRoot = await containedPath(this.root, revisionRel);
    if (await stat(revisionRoot).catch(() => null)) return true;
    const stagingRel = `${this.workspaceRelative(workflowId)}/revision-staging/${crypto.randomUUID()}`;
    const stagingRoot = await containedPath(this.root, stagingRel);
    await mkdir(stagingRoot, { recursive: true });
    try {
      for (const file of files) {
        const bytes = await readFile(await containedPath(project, file.path));
        if (bytes.byteLength !== file.size || hashBytes(bytes) !== file.hash) return false;
        const target = await containedPath(this.root, `${stagingRel}/project/${file.path}`);
        await mkdir(dirname(target), { recursive: true });
        await writeFile(target, bytes, { flag: "wx", mode: 0o600 });
      }
      const after = await this.scanProject(project);
      if (manifestRevision(entryPoint, after) !== revision) return false;
      await atomicJson(this.root, `${stagingRel}/manifest.json`, { entryPoint, files });
      await mkdir(dirname(revisionRoot), { recursive: true });
      try { await rename(stagingRoot, revisionRoot); }
      catch (error) {
        if (!["EEXIST", "ENOTEMPTY"].includes((error as NodeJS.ErrnoException).code ?? "")) throw error;
      }
      return true;
    } finally {
      await rm(stagingRoot, { recursive: true, force: true });
    }
  }

  private async scanProject(root: string): Promise<WorkspaceFile[]> {
    const files: WorkspaceFile[] = [];
    let total = 0;
    const visit = async (directory: string): Promise<void> => {
      for (const entry of (await readdir(directory, { withFileTypes: true })).sort((a, b) => a.name.localeCompare(b.name))) {
        const absolute = await containedPath(root, relative(root, `${directory}/${entry.name}`).split(sep).join("/"));
        if (entry.isSymbolicLink()) throw new HttpError("symlinks are not allowed in workspaces", 403);
        if (entry.isDirectory()) { await visit(absolute); continue; }
        if (!entry.isFile()) throw new HttpError("workspace contains a non-regular file", 400);
        const path = normalizeProjectPath(relative(root, absolute).split(sep).join("/"));
        const bytes = await readFile(absolute);
        if (bytes.byteLength > MAX_FILE_BYTES) throw new HttpError(`file exceeds 1 MiB: ${path}`, 413);
        total += bytes.byteLength;
        if (total > MAX_PROJECT_BYTES) throw new HttpError("workspace exceeds 4 MiB", 413);
        files.push({ path, hash: hashBytes(bytes), size: bytes.byteLength });
        if (files.length > MAX_FILES) throw new HttpError(`workspace exceeds ${MAX_FILES} files`, 413);
      }
    };
    await visit(root);
    return files.sort((a, b) => a.path.localeCompare(b.path));
  }

  private async adoptLegacySource(legacyId: string, destinationRel: string): Promise<void> {
    const source = await readFile(await containedPath(this.root, `behaviors/${legacyId}/source.ts`)).catch((error: NodeJS.ErrnoException) => {
      if (error.code === "ENOENT") throw new HttpError("legacy behavior not found", 404);
      throw error;
    });
    await atomicWrite(this.root, destinationRel, source.toString("utf8"));
  }

  private async adoptLegacyArtifacts(workspace: WorkflowWorkspace): Promise<void> {
    if (!workspace.legacyBehaviorId) return;
    await this.adoptLegacyRevisions(workspace);
    await this.adoptLegacyRuns(workspace);
  }

  private async adoptLegacyRevisions(workspace: WorkflowWorkspace): Promise<void> {
    const legacyDirectory = await containedPath(this.root, `behaviors/${workspace.legacyBehaviorId}/revisions`);
    const entries = await readdir(legacyDirectory, { withFileTypes: true }).catch(() => []);
    for (const entry of entries) {
      if (!entry.isFile() || !entry.name.endsWith(".ts") || !HASH_PATTERN.test(entry.name.slice(0, -3))) continue;
      const source = await readFile(await containedPath(legacyDirectory, entry.name));
      const files = [{ path: workspace.entryPoint, hash: hashBytes(source), size: source.byteLength }];
      const revision = manifestRevision(workspace.entryPoint, files);
      const destination = `${this.workspaceRelative(workspace.workflowId)}/revisions/${revision}/project/${workspace.entryPoint}`;
      if (!(await stat(await containedPath(this.root, destination)).catch(() => null))) {
        const target = await containedPath(this.root, destination);
        await mkdir(dirname(target), { recursive: true });
        await writeFile(target, source, { flag: "wx", mode: 0o600 });
        await atomicJson(this.root, `${this.workspaceRelative(workspace.workflowId)}/revisions/${revision}/manifest.json`, { entryPoint: workspace.entryPoint, files });
      }
    }
  }

  private async adoptLegacyRuns(workspace: WorkflowWorkspace): Promise<void> {
    const entries = await readdir(await containedPath(this.root, "runs"), { withFileTypes: true });
    for (const entry of entries) {
      if (!entry.isDirectory() || !UUID_PATTERN.test(entry.name)) continue;
      const raw = await readJson<Record<string, unknown>>(this.root, `runs/${entry.name}/run.json`).catch(() => null);
      if (!raw || raw.behaviorId !== workspace.legacyBehaviorId) continue;
      const projectSnapshotPath = `runs/${entry.name}/project`;
      const oldSource = typeof raw.sourceSnapshotPath === "string"
        ? await readFile(await containedPath(this.root, raw.sourceSnapshotPath)).catch(() => null)
        : null;
      const oldFiles = oldSource ? [{ path: workspace.entryPoint, hash: hashBytes(oldSource), size: oldSource.byteLength }] : null;
      const migratedRevision = oldFiles ? manifestRevision(workspace.entryPoint, oldFiles) : null;
      if (oldSource) {
        const target = await containedPath(this.root, `${projectSnapshotPath}/${workspace.entryPoint}`);
        await mkdir(dirname(target), { recursive: true });
        if (!(await stat(target).catch(() => null))) await writeFile(target, oldSource, { flag: "wx", mode: 0o600 });
        await atomicJson(this.root, `runs/${entry.name}/project-manifest.json`, { entryPoint: workspace.entryPoint, revision: migratedRevision, files: oldFiles });
      }
      const run: ExecutionRun = {
        id: entry.name, workflowId: workspace.workflowId, workflowName: workspace.name,
        workspaceRevision: migratedRevision,
        projectSnapshotPath: oldSource ? projectSnapshotPath : null,
        entryPoint: oldSource ? workspace.entryPoint : null,
        sourceProvenance: oldSource ? "complete" : "unavailable",
        recordingId: String(raw.recordingId ?? ""), inputSnapshot: raw.inputSnapshot,
        requestHash: stableRequestHash({ workflowId: workspace.workflowId, recordingId: raw.recordingId, runId: entry.name, inputSnapshot: raw.inputSnapshot, parentRunId: raw.parentRunId ?? null }),
        parentRunId: typeof raw.parentRunId === "string" ? raw.parentRunId : null,
        parentRevision: typeof raw.parentRevision === "string" ? raw.parentRevision : null,
        previousRunId: typeof raw.previousRunId === "string" ? raw.previousRunId : null,
        status: raw.status as ExecutionRun["status"], createdAt: String(raw.createdAt), startedAt: raw.startedAt as string | null,
        finishedAt: raw.finishedAt as string | null, durationMs: raw.durationMs as number | null, result: raw.result,
        logs: Array.isArray(raw.logs) ? raw.logs as string[] : [], toolCalls: Array.isArray(raw.toolCalls) ? raw.toolCalls as ExecutionRun["toolCalls"] : [], error: raw.error as string | null,
      };
      await this.writeRun(run);
    }
  }

  private async removeEmptyParents(start: string, boundary: string): Promise<void> {
    let current = start;
    while (current !== boundary && current.startsWith(`${boundary}/`)) {
      const entries = await readdir(current).catch(() => ["occupied"]);
      if (entries.length) return;
      await rmdir(current);
      current = dirname(current);
    }
  }

  private async withLock<T>(id: string, operation: () => Promise<T>): Promise<T> {
    const previous = this.locks.get(id) ?? Promise.resolve();
    let release!: () => void;
    const current = new Promise<void>((resolvePromise) => { release = resolvePromise; });
    this.locks.set(id, current);
    await previous;
    try { return await operation(); }
    finally { release(); if (this.locks.get(id) === current) this.locks.delete(id); }
  }
}
