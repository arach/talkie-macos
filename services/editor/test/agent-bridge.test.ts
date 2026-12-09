import { test, expect } from 'bun:test';
import { mkdtemp, readFile, readdir, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { EditorStore } from '../src/store.ts';
import { createAgentBridge } from '../agent-bridge.ts';

test('empty composer can load runtime choices without exposing other conversations', async () => {
  const root = await mkdtemp(join(tmpdir(), 'talkie-agent-bridge-'));
  try {
    const runtimePath = join(root, 'runtime.mjs');
    const store = new EditorStore(root);
    await store.initialize();
    const workflowId = '11111111-1111-4111-8111-111111111111';
    const workspace = (await store.registerWorkspace({ workflowId, name: 'Scoped workflow', entryPoint: 'source.ts' })).workspace;
    const own = { sessionId:'own',conversationId:workspace.conversationId,createdAt:'2026-01-01',state:'done' };
    const other = { sessionId:'private-other',conversationId:'private',createdAt:'2026-01-01',state:'done',transcript:'private message' };
    await writeFile(runtimePath, `process.stdin.resume(); process.stdin.on('end',()=>console.log(${JSON.stringify(JSON.stringify({ok:true,agents:[{id:'codex',isAvailable:true}],activities:[own,other],jobs:[own,other]}))}));`);
    const bridge = createAgentBridge({store,runtimePath});
    const empty = await (await bridge.handle(new Request('http://localhost/api/agent/status')))!.json();
    expect(empty.agents[0].id).toBe('codex');
    expect(empty.activities).toEqual([]);
    expect(empty.conversationId).toBeNull();
    expect(empty.jobs).toBeUndefined();
    const scoped = await (await bridge.handle(new Request(`http://localhost/api/agent/status?workflowId=${workflowId}`)))!.json();
    expect(scoped.activities.map((item:any)=>item.sessionId)).toEqual(['own']);
    expect(scoped.jobs).toBeUndefined();
    const invoked = await bridge.handle(new Request('http://localhost/api/agent/invoke', {
      method: 'POST',
      headers: {'content-type':'application/json'},
      body: JSON.stringify({workflowId,text:'Update the workflow metadata.',action:'submit'}),
    }));
    expect(invoked?.status).toBe(200);
    const agentDirectory = join(root, 'workspaces', workflowId, 'agent');
    const contextName = (await readdir(agentDirectory)).find(name => name.startsWith('agent-context-'))!;
    const context = JSON.parse(await readFile(join(agentDirectory, contextName), 'utf8'));
    expect(context.authoringDiscovery.canonicalWorkflowDomain).toMatchObject({
      workflowId,
      definitionDirectories: {
        system: join(tmpdir(), 'workflows', 'system'),
        user: join(tmpdir(), 'workflows', 'user'),
        imported: join(tmpdir(), 'workflows', 'imported'),
      },
      configurationPath: join(tmpdir(), 'workflows', 'config.json'),
      routes: {
        discovery: '/api/workflows/domain',
        collection: '/api/workflows',
        workflow: `/api/workflows/${workflowId}`,
        preferences: `/api/workflows/${workflowId}/preferences`,
      },
    });
    const serializedContext = JSON.stringify(context);
    expect(serializedContext).not.toContain('Bearer');
    expect(serializedContext).not.toContain('43128');
  } finally { await rm(root,{recursive:true,force:true}); }
});

test('persists workflow chats and scopes status, resume, and stop to the selected chat', async () => {
  const root = await mkdtemp(join(tmpdir(), 'talkie-agent-chats-'));
  try {
    const runtimePath = join(root, 'runtime.mjs');
    const runtimeLog = join(root, 'runtime.log');
    const firstWorkflowId = '11111111-1111-4111-8111-111111111111';
    const secondWorkflowId = '22222222-2222-4222-8222-222222222222';
    const store = new EditorStore(root);
    await store.initialize();
    const firstWorkspace = (await store.registerWorkspace({ workflowId: firstWorkflowId, name: 'First', entryPoint: 'source.ts' })).workspace;
    const secondWorkspace = (await store.registerWorkspace({ workflowId: secondWorkflowId, name: 'Second', entryPoint: 'source.ts' })).workspace;
    const createResponse = await createAgentBridge({ store }).handle(new Request('http://localhost/api/agent/chats', {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ workflowId: firstWorkflowId }),
    }));
    expect(createResponse?.status).toBe(201);
    const created = (await createResponse!.json()).chat;
    expect(created.title).toBe('New chat');
    const otherChat = await store.createWorkflowChat(secondWorkflowId, 'Private other workflow');
    expect((await store.touchWorkflowChat(secondWorkflowId, otherChat.conversationId, 'Do not replace this title')).title).toBe('Private other workflow');
    const activities = [
      { sessionId: 'default-done', conversationId: firstWorkspace.conversationId, createdAt: '2026-01-01', state: 'done' },
      { sessionId: 'selected-done', conversationId: created.conversationId, createdAt: '2026-01-02', state: 'done' },
      { sessionId: 'selected-acked', conversationId: created.conversationId, createdAt: '2026-01-03', state: 'acked' },
      { sessionId: 'selected-working', conversationId: created.conversationId, createdAt: '2026-01-04', state: 'working' },
      { sessionId: 'other-private', conversationId: otherChat.conversationId, createdAt: '2026-01-05', state: 'done', transcript: 'secret' },
    ];
    await writeFile(runtimePath, `
      import { appendFileSync } from 'node:fs';
      let input = '';
      process.stdin.setEncoding('utf8');
      process.stdin.on('data', chunk => input += chunk);
      process.stdin.on('end', () => {
        const payload = JSON.parse(input);
        appendFileSync(${JSON.stringify(runtimeLog)}, JSON.stringify(payload) + '\\n');
        const activities = ${JSON.stringify(activities)};
        if (payload.op === 'status') console.log(JSON.stringify({ok:true,activities,agents:[]}));
        else if (payload.op === 'invoke') console.log(JSON.stringify({ok:true,activity:{sessionId:'new',conversationId:payload.invocation.conversationId,state:'acked',createdAt:'2026-01-06'}}));
        else console.log(JSON.stringify({ok:true}));
      });
    `);

    // Recreate the store to prove chat metadata is durable across service restarts.
    const restartedStore = new EditorStore(root);
    await restartedStore.initialize();
    const bridge = createAgentBridge({ store: restartedStore, runtimePath });
    const listed = await (await bridge.handle(new Request(`http://localhost/api/agent/chats?workflowId=${firstWorkflowId}`)))!.json();
    expect(listed.defaultConversationId).toBe(firstWorkspace.conversationId);
    expect(listed.chats.map((chat: { conversationId: string }) => chat.conversationId).sort()).toEqual([
      firstWorkspace.conversationId,
      created.conversationId,
    ].sort());

    const status = await (await bridge.handle(new Request(`http://localhost/api/agent/status?workflowId=${firstWorkflowId}&conversationId=${encodeURIComponent(created.conversationId)}`)))!.json();
    expect(status.conversationId).toBe(created.conversationId);
    expect(status.activities.map((item: { sessionId: string }) => item.sessionId)).toEqual(['selected-done', 'selected-acked', 'selected-working']);
    expect(JSON.stringify(status)).not.toContain('secret');

    const invoke = await bridge.handle(new Request('http://localhost/api/agent/invoke', {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ workflowId: firstWorkflowId, conversationId: created.conversationId, text: 'Continue this chat.' }),
    }));
    expect(invoke?.status).toBe(200);
    const operations = (await readFile(runtimeLog, 'utf8')).trim().split('\n').map(line => JSON.parse(line));
    const invocation = operations.find(item => item.op === 'invoke').invocation;
    expect(invocation.conversationId).toBe(created.conversationId);
    expect(invocation.parentSessionId).toBe('selected-working');
    const chatsAfterSend = await restartedStore.listWorkflowChats(firstWorkflowId);
    expect(chatsAfterSend.find(chat => chat.conversationId === created.conversationId)?.title).toBe('Continue this chat.');

    const stopped = await bridge.handle(new Request('http://localhost/api/agent/stop', {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ workflowId: firstWorkflowId, conversationId: created.conversationId }),
    }));
    expect(stopped?.status).toBe(200);
    const afterStop = (await readFile(runtimeLog, 'utf8')).trim().split('\n').map(line => JSON.parse(line));
    expect(afterStop.filter(item => item.op === 'cancelInvocation').map(item => item.sessionId).sort()).toEqual([
      'selected-acked', 'selected-working',
    ]);

    const crossWorkflow = await bridge.handle(new Request(`http://localhost/api/agent/status?workflowId=${firstWorkflowId}&conversationId=${encodeURIComponent(otherChat.conversationId)}`));
    expect(crossWorkflow?.status).toBe(404);
    expect(await crossWorkflow?.json()).toEqual({ error: 'chat not found for workflow' });
    await bridge.stop();
  } finally { await rm(root, { recursive: true, force: true }); }
});
