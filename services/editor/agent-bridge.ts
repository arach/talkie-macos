import { spawn, execFileSync } from 'node:child_process';
import { basename, dirname, join } from 'node:path';
import { mkdir, writeFile } from 'node:fs/promises';
import type { EditorStore } from './src/store.ts';
import { containedPath } from './src/safe-fs.ts';
import { HttpError } from './src/errors.ts';

interface Activity { sessionId: string; conversationId: string; state: string; executorAdapterType?: string; createdAt: string; [key: string]: unknown }
interface RuntimeResponse { ok: boolean; error?: string; activities?: Activity[]; activity?: Activity; agents?: unknown[]; [key: string]: unknown }
interface BridgeOptions {
  store: EditorStore;
  runtimePath?: string;
  nodePath?: string;
  recordingSnapshot?: (id: string) => Promise<unknown>;
}

/** Transport to TalkieAgent's existing durable dispatcher. No editor-owned chat database. */
export function createAgentBridge(options: BridgeOptions) {
  const runtimePath = options.runtimePath ?? process.env.TALKIE_EDITOR_AGENT_RUNTIME;
  const owned = new Set<string>();
  const editorOwner = { pid: process.pid, startedAt: execFileSync('/bin/ps', ['-p', String(process.pid), '-o', 'lstart='], { encoding: 'utf8' }).trim() };
  async function request(payload: Record<string, unknown>): Promise<RuntimeResponse> {
    if (!runtimePath) throw new Error('Talkie agent runtime is not configured.');
    return new Promise((resolveReply, reject) => {
      const child = spawn(options.nodePath ?? process.env.TALKIE_EDITOR_NODE ?? 'node', [runtimePath], { stdio: ['pipe', 'pipe', 'pipe'] });
      let output = '';
      let settled = false;
      const timer = setTimeout(() => { child.kill(); finish(new Error('Talkie agent runtime timed out.')); }, 20_000);
      function finish(error?: Error, value?: RuntimeResponse) {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        child.kill();
        if (error) reject(error); else resolveReply(value!);
      }
      child.once('error', error => finish(error));
      child.stdout.setEncoding('utf8');
      child.stdout.on('data', chunk => {
        output += chunk;
        const newline = output.indexOf('\n');
        if (newline < 0) return;
        try {
          const response = JSON.parse(output.slice(0, newline)) as RuntimeResponse;
          finish(response.ok ? undefined : new Error(response.error ?? 'Agent request failed.'), response);
        } catch (error) { finish(error as Error); }
      });
      child.once('exit', () => { if (!settled) finish(new Error('Agent runtime exited without a response.')); });
      child.stderr.resume();
      child.stdin.end(`${JSON.stringify(payload)}\n`);
    });
  }
  async function context(id: string, conversationId?: string | null) {
    const workspace = await options.store.getWorkspace(id);
    const cwd = options.store.projectRoot(workspace.workflowId);
    const chat = await options.store.resolveWorkflowChat(workspace.workflowId, conversationId);
    return { workspace, cwd, conversationId: chat.conversationId, chat };
  }
  async function handle(requestInput: Request): Promise<Response | null> {
    const url = new URL(requestInput.url);
    if (!url.pathname.startsWith('/api/agent/')) return null;
    try {
      if (url.pathname === '/api/agent/status' && requestInput.method === 'GET') {
        const workflowId = url.searchParams.get('workflowId');
        const scope = workflowId ? await context(workflowId, url.searchParams.get('conversationId')) : null;
        const status = await request({ op: 'status' });
        return Response.json({ ok: true, agents: status.agents ?? [], runtime: status.runtime, conversationId: scope?.conversationId ?? null, chat: scope?.chat ?? null, activities: (status.activities ?? []).filter(item => scope !== null && item.conversationId === scope.conversationId).sort((a,b) => a.createdAt.localeCompare(b.createdAt)), capabilities: { queue: true, steer: ['codex'], providerResume: ['codex'], stop: true, chats: true }, models: [], efforts: ['low', 'medium', 'high', 'xhigh'] });
      }
      if (url.pathname === '/api/agent/chats' && requestInput.method === 'GET') {
        const workflowId = url.searchParams.get('workflowId') ?? '';
        const workspace = await options.store.getWorkspace(workflowId);
        return Response.json({ ok: true, defaultConversationId: workspace.conversationId, chats: await options.store.listWorkflowChats(workspace.workflowId) });
      }
      if (requestInput.method !== 'POST') return Response.json({ error: 'Method not allowed' }, { status: 405 });
      const body = await requestInput.json() as Record<string, unknown>;
      if (url.pathname === '/api/agent/chats') {
        if (body.title !== undefined && typeof body.title !== 'string') throw new HttpError('chat title must be a string', 400);
        const chat = await options.store.createWorkflowChat(String(body.workflowId ?? ''), body.title as string | undefined);
        return Response.json({ ok: true, chat }, { status: 201 });
      }
      if (body.conversationId !== undefined && typeof body.conversationId !== 'string') throw new HttpError('conversationId must be a string', 400);
      const scope = await context(String(body.workflowId ?? ''), body.conversationId as string | undefined);
      const status = await request({ op: 'status' });
      const activities = (status.activities ?? []).filter(item => item.conversationId === scope.conversationId).sort((a,b) => a.createdAt.localeCompare(b.createdAt));
      const active = activities.find(item => item.state === 'working');
      if (url.pathname === '/api/agent/stop') {
        // Stop includes pending sends so they do not start after interruption.
        for (const item of activities.filter(item => item.state === 'acked')) await request({ op: 'cancelInvocation', sessionId: item.sessionId });
        if (active) await request({ op: 'cancelInvocation', sessionId: active.sessionId });
        return Response.json({ ok: true });
      }
      if (url.pathname !== '/api/agent/invoke') return Response.json({ error: 'Not found' }, { status: 404 });
      const text = String(body.text ?? '').trim();
      if (!text || text.length > 100_000) return Response.json({ error: 'A message of at most 100000 characters is required.' }, { status: 400 });
      if (body.action === 'steer') {
        if (Array.isArray(body.attachments) && body.attachments.length) return Response.json({ error: 'Send attachments as a queued message.' }, { status: 400 });
        if (!active) return Response.json({ error: 'No running turn to steer.' }, { status: 409 });
        const response = await request({ op: 'steerInvocation', sessionId: active.sessionId, text });
        await options.store.touchWorkflowChat(scope.workspace.workflowId, scope.conversationId);
        return Response.json(response);
      }
      const attachments: Array<Record<string, string>> = [];
      const uploads = Array.isArray(body.attachments) ? body.attachments : [];
      if (uploads.length > 8) throw new Error('At most eight attachments are supported.');
      for (const raw of uploads) {
        if (!raw || typeof raw !== 'object' || typeof raw.dataBase64 !== 'string') throw new Error('Attachments must contain uploaded data.');
        if (raw.dataBase64.length > 1_400_000) throw new Error('Attachments must be at most 1 MiB.');
        const data = Buffer.from(raw.dataBase64, 'base64');
        if (data.byteLength > 1024 * 1024) throw new Error('Attachments must be at most 1 MiB.');
        const name = basename(String(raw.name ?? 'attachment')).replace(/[^a-zA-Z0-9._-]/g, '_') || 'attachment';
        const id = crypto.randomUUID();
        const relative = `workspaces/${scope.workspace.workflowId}/agent/attachments/${id}-${name}`;
        const path = await containedPath(options.store.root, relative);
        await mkdir(dirname(path), { recursive: true });
        await writeFile(path, data, { flag: 'wx' });
        attachments.push({ id, name, path, mediaType: String(raw.mediaType ?? 'application/octet-stream'), systemImage: 'paperclip' });
      }
      const recordingId = typeof body.recordingId === 'string' ? body.recordingId : null;
      const snapshot = recordingId && options.recordingSnapshot ? await options.recordingSnapshot(recordingId) : null;
      const recentRuns = await options.store.listRuns(3, scope.workspace.workflowId);
      const invocationId = crypto.randomUUID();
      const contextName = `agent-context-${invocationId}.json`;
      const contextPath = await containedPath(options.store.root, `workspaces/${scope.workspace.workflowId}/agent/${contextName}`);
      const applicationSupportRoot = dirname(options.store.root);
      const workflowDefinitionsRoot = join(applicationSupportRoot, 'workflows');
      const authoringDiscovery = {
        canonicalWorkflowDomain: {
          workflowId: scope.workspace.workflowId,
          definitionDirectories: {
            system: join(workflowDefinitionsRoot, 'system'),
            user: join(workflowDefinitionsRoot, 'user'),
            imported: join(workflowDefinitionsRoot, 'imported'),
          },
          configurationPath: join(workflowDefinitionsRoot, 'config.json'),
          routes: {
            discovery: '/api/workflows/domain',
            collection: '/api/workflows',
            workflow: `/api/workflows/${scope.workspace.workflowId}`,
            preferences: `/api/workflows/${scope.workspace.workflowId}/preferences`,
          },
          authentication: "These routes are on Talkie's native local API and require its approved signed-client or native local authentication. The editor bearer token does not authorize them. Discover the running native API through Talkie's supported client transport; do not guess a port or copy credentials into source or logs.",
          definitionResolution: "GET the workflow route to read its source and slug. The canonical definition file is <definitionDirectories[source]>/<slug>.json.",
          externalEditSemantics: [
            'Workflow definition files contain the complete canonical WorkflowDefinition. Read-modify-write the full existing JSON document and preserve fields outside the requested change.',
            'Workflow preferences live in workflows/config.json. Read-modify-write that file and preserve unrelated workflow and control-plane keys.',
            'Talkie watches the definition directories and reloads valid external file changes automatically while running. Native domain API reads, mutations, and runs also reload canonical files before acting.',
          ],
        },
      };
      await mkdir(dirname(contextPath), { recursive: true });
      await writeFile(contextPath, JSON.stringify({ recording: snapshot, recordingId, recentRuns, authoringDiscovery }, null, 2));
      const parent = activities.at(-1);
      const response = await request({ op: 'invoke', invocation: {
        id: invocationId, conversationId: scope.conversationId, parentSessionId: parent?.sessionId,
        workspaceCwd: scope.cwd, source: 'workflow-editor', editorOwner, transcript: text, instruction: text, attachments,
        channel: { code: scope.workspace.name, executorRuntimeId: body.runtimeId ?? 'codex', executorModelId: body.modelId || null, executorEffort: body.effort ?? 'low' },
        systemInstructions: `You are editing the code workspace for Talkie workflow ${scope.workspace.name} (${scope.workspace.workflowId}). The project root is your current directory and its entry point is ${scope.workspace.entryPoint}. You may inspect, create, edit, move, and delete project source and test files as needed; keep the entry point present and default-export an async function analyze(recording, api). Read ${contextPath} for the frozen selected recording, prior execution provenance/results, and the authoringDiscovery object with canonical workflow files, native routes, authentication boundary, and reload semantics. Use await api.analyze(instruction) for semantic analysis such as decisions, unanswered questions, themes, and quotes; it invokes Talkie's configured inference provider with the frozen recording and returns {content,providerId,providerName,modelId}. Return that result or parse content when requesting structured JSON. api.log(...values) records diagnostics. api.talkie.getRecording() reads the frozen recording. Use Talkie's authenticated native workflow domain transport or the canonical files named in authoringDiscovery for definition, metadata, input, and preference changes; the native WorkflowDefinition remains authoritative. Do not edit the editor adapter registry, immutable revisions, or run snapshots directly. Do not execute the workflow or invoke the editor Run API; the user starts each embedded editor run explicitly. Preserve this conversation.`,
      } });
      await options.store.touchWorkflowChat(scope.workspace.workflowId, scope.conversationId, text);
      if (response.activity) owned.add(response.activity.sessionId);
      return Response.json(response);
    } catch (error) { return Response.json({ error: error instanceof Error ? error.message : String(error) }, { status: error instanceof HttpError ? error.status : 400 }); }
  }
  return { handle, async stop() {
    try {
      const status = await request({ op: 'status' });
      for (const item of status.activities ?? []) {
        if (item.source === 'workflow-editor' && ['acked', 'working'].includes(item.state) && typeof item.workspaceCwd === 'string' && item.workspaceCwd.startsWith(`${options.store.root}/workspaces/`)) owned.add(item.sessionId);
      }
    } catch { /* dispatcher unavailable; owner watchdog still terminates workers */ }
    for (const sessionId of owned) { try { await request({ op: 'cancelInvocation', sessionId }); } catch { /* dispatcher unavailable at shutdown */ } } } };
}
