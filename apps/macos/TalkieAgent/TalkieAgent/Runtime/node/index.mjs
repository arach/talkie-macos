#!/usr/bin/env node
import { spawn, execFileSync } from 'node:child_process';
import {
  accessSync,
  constants,
  closeSync,
  existsSync,
  mkdirSync,
  openSync,
  readFileSync,
  readdirSync,
  realpathSync,
  statSync,
  renameSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import { homedir } from 'node:os';
import { basename, delimiter, dirname, join, isAbsolute } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import runtimeCatalog from './runtime-catalog.json' with { type: 'json' };

const runtimeDir = dirname(fileURLToPath(import.meta.url));
// Set by EmbeddedTools/entry.mjs when this runs inside TalkieAgent's compiled
// talkie-tools binary instead of under Node.
const embedded = globalThis.__talkieEmbeddedTools ?? null;
const version = embedded?.version ?? readPackageVersion();
const defaultJobStorePath = join(
  homedir(),
  'Library',
  'Application Support',
  'Talkie',
  'AgentRuntime',
  'jobs.json'
);
const legacyJobStorePath = join(
  homedir(),
  'Library',
  'Application Support',
  'Talkie',
  'Walkie',
  'jobs.json'
);
const jobStorePath = process.env.TALKIE_AGENT_ACTIVITY_STORE
  ?? process.env.TALKIE_WALKIE_JOB_STORE
  ?? (existsSync(defaultJobStorePath) || !existsSync(legacyJobStorePath) ? defaultJobStorePath : legacyJobStorePath);
const agentRuntimeHome = process.env.TALKIE_AGENT_RUNTIME_HOME
  ?? join(homedir(), '.talkie', 'agent-runtime');
const defaultAgentEffort = normalizeEffort(
  process.env.TALKIE_AGENT_SESSION_EFFORT
  ?? process.env.TALKIE_AGENT_REASONING_EFFORT
  ?? 'medium'
);
const runtimeBase = {
  id: 'agent-node-dispatcher',
  name: 'Agent Runtime Dispatcher',
  version,
  capabilities: ['readOnlyData', 'longRunningJobs', 'codeExecution', 'externalNodeTools'],
};
const agentCatalog = [
  {
    id: 'codex',
    name: 'Codex',
    adapterType: 'codex',
    command: 'codex',
    envKeys: ['OPENSCOUT_CODEX_BIN', 'CODEX_BIN'],
    candidates: [
      // Codex now ships bundled inside ChatGPT.app; standalone Codex.app is legacy.
      '/Applications/ChatGPT.app/Contents/Resources/codex',
      join(homedir(), 'Applications', 'ChatGPT.app', 'Contents', 'Resources', 'codex'),
      '/Applications/Codex.app/Contents/Resources/codex',
      join(homedir(), 'Applications', 'Codex.app', 'Contents', 'Resources', 'codex'),
      join(homedir(), '.local', 'bin', 'codex'),
      join(homedir(), '.bun', 'bin', 'codex'),
      '/opt/homebrew/bin/codex',
      '/usr/local/bin/codex',
    ],
    capabilities: ['codeExecution', 'computerUse', 'longRunningJobs'],
  },
  {
    id: 'claude-code',
    name: 'Claude Code',
    adapterType: 'claude-code',
    command: 'claude',
    candidates: [
      join(homedir(), '.local', 'bin', 'claude'),
      join(homedir(), '.claude', 'local', 'claude'),
      '/opt/homebrew/bin/claude',
      '/usr/local/bin/claude',
    ],
    capabilities: ['codeExecution', 'computerUse', 'longRunningJobs'],
  },
  {
    id: 'opencode',
    name: 'OpenCode',
    adapterType: 'opencode',
    command: 'opencode',
    candidates: [
      join(homedir(), '.opencode', 'bin', 'opencode'),
      '/opt/homebrew/bin/opencode',
      '/usr/local/bin/opencode',
    ],
    capabilities: ['codeExecution', 'longRunningJobs'],
  },
  {
    id: 'pi',
    name: 'Pi',
    adapterType: 'pi',
    command: 'pi',
    candidates: [
      join(homedir(), '.local', 'bin', 'pi'),
      join(homedir(), '.bun', 'bin', 'pi'),
      '/opt/homebrew/bin/pi',
      '/usr/local/bin/pi',
    ],
    capabilities: ['codeExecution', 'longRunningJobs'],
  },
  {
    id: 'echo',
    name: 'Echo',
    adapterType: 'echo',
    command: null,
    candidates: [],
    builtIn: true,
    capabilities: ['readOnlyData', 'longRunningJobs'],
  },
];
const jobs = loadJobs();
let pending = '';
let queue = Promise.resolve();

if (process.argv[2] === '--run-invocation' || process.argv[2] === '--run-job') {
  runInvocationWorker(process.argv[3])
    .then(() => process.exit(0))
    .catch((error) => {
      console.error(`[TalkieAgentRuntime] worker failed: ${error?.message ?? error}`);
      process.exit(1);
    });
} else {
  process.stdin.setEncoding('utf8');

  process.stdin.on('data', (chunk) => {
    pending += chunk;
    drainLines();
  });

  process.stdin.on('end', () => {
    const line = pending.trim();
    pending = '';
    if (line.length > 0) {
      enqueueLine(line);
    }
  });

  process.stdin.on('error', (error) => {
    console.error(`[TalkieAgentRuntime] stdin error: ${error?.message ?? error}`);
  });
}

function drainLines() {
  let newlineIndex = pending.indexOf('\n');
  while (newlineIndex !== -1) {
    const line = pending.slice(0, newlineIndex).trim();
    pending = pending.slice(newlineIndex + 1);
    if (line.length > 0) {
      enqueueLine(line);
    }
    newlineIndex = pending.indexOf('\n');
  }
}

function enqueueLine(line) {
  queue = queue
    .then(() => handleLine(line))
    .catch((error) => {
      writeResponse({ ok: false, error: error?.message ?? String(error) });
    });
}

async function handleLine(line) {
  let request;
  try {
    request = JSON.parse(line);
  } catch (error) {
    writeResponse({ ok: false, error: `Invalid JSON: ${error.message}` });
    return;
  }

  try {
    for (const [id, record] of loadJobs()) jobs.set(id, record);
    switch (request?.op) {
      case 'ping':
        {
          const runtime = await runtimeInfo();
          writeResponse({ ok: true, pid: process.pid, version, runtime, agents: runtime.agents });
        }
        break;
      case 'status':
        {
          const runtime = await runtimeInfo();
          const activities = listActivities();
          writeResponse({
            ok: true,
            pid: process.pid,
            version,
            runtime,
            agents: runtime.agents,
            activities,
            jobs: activities,
          });
        }
        break;
      case 'runTask':
        writeResponse({ ok: true, ...(await runTask(request?.task)) });
        break;
      case 'runtimes':
        writeResponse({ ok: true, runtimes: runtimesResponse() });
        break;
      case 'steerInvocation': {
        const record = requireRecord(request.sessionId);
        if (record.state !== 'working' || record.executorAdapterType !== 'codex') throw new Error('Steering requires a running Codex turn.');
        if (!normalizeString(request.text)) throw new Error('Steering text is required.');
        const controlId = cryptoSafeId();
        enqueueControl(record, { action: 'steer', text: request.text, id: controlId });
        await waitForSteering(record.sessionId, controlId);
        writeResponse({ ok: true, activity: publicActivity(requireRecord(record.sessionId)) });
        break;
      }
      case 'invoke':
        {
          const runtime = await runtimeInfo();
          const activity = await invoke(request?.invocation ?? request?.job, runtime);
          writeResponse({ ok: true, runtime, activity, job: activity });
        }
        break;
      case 'startJob':
        {
          const runtime = await runtimeInfo();
          const activity = await invoke(request?.job ?? request?.invocation, runtime);
          writeResponse({ ok: true, runtime, activity, job: activity });
        }
        break;
      case 'retryInvocation':
      case 'retryJob':
        {
          const runtime = await runtimeInfo();
          const activity = await retryInvocation(request?.sessionId, runtime);
          writeResponse({ ok: true, runtime, activity, job: activity });
        }
        break;
      case 'runQueuedInvocations':
      case 'runQueuedJobs':
        {
          const runtime = await runtimeInfo();
          const activities = await runQueuedInvocations(runtime);
          writeResponse({ ok: true, runtime, activities, jobs: activities });
        }
        break;
      case 'listActivities':
      case 'listJobs':
        {
          const activities = listActivities();
          writeResponse({ ok: true, activities, jobs: activities });
        }
        break;
      case 'activityStatus':
      case 'jobStatus':
        {
          const activity = activityStatus(request?.sessionId);
          writeResponse({ ok: true, activity, job: activity });
        }
        break;
      case 'cancelInvocation':
      case 'cancelJob':
        {
          const activity = cancelInvocation(request?.sessionId);
          writeResponse({ ok: true, activity, job: activity });
        }
        break;
      default:
        writeResponse({ ok: false, error: `Unsupported op: ${String(request?.op ?? '')}` });
        break;
    }
  } catch (error) {
    writeResponse({ ok: false, error: error?.message ?? String(error) });
  }
}

async function runtimeInfo() {
  const agentRuntime = await agentRuntimeStatus();
  const agents = buildAgents(agentRuntime);
  return {
    ...runtimeBase,
    scoutBridge: agentRuntime.available ? 'configured' : 'pending',
    agentRuntimeHome,
    agentRuntimeModule: agentRuntime.modulePath,
    agents,
  };
}

async function agentSessionsAvailable() {
  return (await agentRuntimeStatus()).available;
}

async function agentRuntimeStatus() {
  try {
    const result = await resolveAgentRuntimePackage();
    return { available: true, modulePath: result.modulePath };
  } catch {
    return { available: false, modulePath: null };
  }
}

async function loadAgentSessionsPackage() {
  return (await resolveAgentRuntimePackage()).packageModule;
}

function buildAgents(agentRuntime) {
  const preferredAdapter = resolveAdapterType({});
  const now = new Date().toISOString();

  return agentCatalog.map((agent) => {
    const activeSessions = activeSessionCountForAdapter(agent.adapterType);
    const base = {
      id: agent.id,
      name: agent.name,
      adapterType: agent.adapterType,
      capabilities: agent.capabilities,
      activeSessions,
      isPreferred: agent.adapterType === preferredAdapter,
      lastSeenAt: now,
      executable: agent.command,
      executablePath: null,
      detail: null,
    };

    if (!agentRuntime.available) {
      return {
        ...base,
        status: 'unavailable',
        isAvailable: false,
        detail: 'Agent runtime package unavailable.',
      };
    }

    if (agent.builtIn) {
      return {
        ...base,
        status: 'available',
        isAvailable: true,
        detail: 'Built-in session adapter.',
      };
    }

    const executable = resolveAgentExecutable(agent);
    if (executable?.executable) {
      return {
        ...base,
        status: 'available',
        isAvailable: true,
        executablePath: executable.path,
        detail: executable.source.startsWith('env:')
          ? `Ready via ${executable.source}.`
          : `Ready at ${executable.path}.`,
      };
    }

    if (executable?.explicit) {
      return {
        ...base,
        status: 'misconfigured',
        isAvailable: false,
        executablePath: executable.path,
        detail: `${executable.source} is not executable.`,
      };
    }

    return {
      ...base,
      status: 'missing',
      isAvailable: false,
      detail: `Install ${agent.command} or add it to PATH.`,
    };
  });
}

function activeSessionCountForAdapter(adapterType) {
  return Array.from(jobs.values())
    .filter((record) => ['acked', 'working', 'running', 'started'].includes(String(record.state ?? '').toLowerCase()))
    .filter((record) => {
      const recordAdapter = normalizeAdapterType(record.executorAdapterType ?? record.providerId);
      return recordAdapter === adapterType;
    })
    .length;
}

function resolveAgentExecutable(agent, env = process.env) {
  for (const key of agent.envKeys ?? []) {
    const value = normalizeString(env[key]);
    if (value) {
      return {
        path: value,
        source: `env:${key}`,
        executable: isExecutable(value),
        explicit: true,
      };
    }
  }

  for (const candidate of uniqueStrings([
    ...(agent.candidates ?? []),
    ...pathExecutableCandidates(agent.command, env),
  ])) {
    if (isExecutable(candidate)) {
      return {
        path: candidate,
        source: 'path',
        executable: true,
        explicit: false,
      };
    }
  }

  return null;
}

function pathExecutableCandidates(command, env = process.env) {
  if (!command) {
    return [];
  }

  return (env.PATH ?? '')
    .split(delimiter)
    .filter(Boolean)
    .map((directory) => join(directory, command));
}

function isExecutable(filePath) {
  try {
    accessSync(filePath, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function uniqueStrings(values) {
  const seen = new Set();
  const unique = [];
  for (const value of values) {
    if (typeof value !== 'string' || value.length === 0 || seen.has(value)) {
      continue;
    }
    seen.add(value);
    unique.push(value);
  }
  return unique;
}

async function resolveAgentRuntimePackage() {
  if (embedded?.agentSessions) {
    return {
      packageModule: embedded.agentSessions,
      modulePath: `embedded:@openscout/agent-sessions@${embedded.agentSessionsVersion}`,
    };
  }
  const configuredRuntimeModule = process.env.TALKIE_AGENT_RUNTIME_MODULE;
  const configuredAgentSessionsModule = process.env.TALKIE_AGENT_SESSIONS_MODULE;
  const workspace = workspaceCwd();
  const workspaceParent = dirname(workspace);
  const talkieCandidates = [
    configuredRuntimeModule,
    join(agentRuntimeHome, 'node_modules', '@talkie', 'agent-runtime', 'index.mjs'),
    join(homedir(), '.talkie-shell', 'runtime', 'lib', 'node_modules', '@talkie', 'agent-runtime', 'index.mjs'),
    join(workspace, 'packages', 'npm', 'agent-runtime', 'index.mjs'),
  ].filter(Boolean);
  const compatibilityCandidates = [
    configuredAgentSessionsModule,
    join(agentRuntimeHome, 'node_modules', '@openscout', 'agent-sessions', 'dist', 'index.js'),
    join(homedir(), '.talkie-shell', 'runtime', 'lib', 'node_modules', '@openscout', 'agent-sessions', 'dist', 'index.js'),
    join(workspace, 'node_modules', '@openscout', 'agent-sessions', 'dist', 'index.js'),
    join(workspaceParent, 'openscout', 'packages', 'agent-sessions', 'dist', 'index.js'),
    join(workspaceParent, 'openscout', 'packages', 'agent-sessions', 'src', 'index.ts'),
  ].filter(Boolean);

  try {
    return {
      packageModule: await import('@talkie/agent-runtime'),
      modulePath: '@talkie/agent-runtime',
    };
  } catch {
    // Fall through to explicit local candidates.
  }

  for (const candidate of talkieCandidates) {
    if (typeof candidate === 'string' && existsSync(candidate)) {
      try {
        return {
          packageModule: await import(pathToFileURL(candidate).href),
          modulePath: candidate,
        };
      } catch {
        // Keep probing; a local wrapper checkout may exist before npm install.
      }
    }
  }

  try {
    return {
      packageModule: await import('@openscout/agent-sessions'),
      modulePath: '@openscout/agent-sessions',
    };
  } catch {
    // Compatibility only: local OpenScout checkouts can still satisfy the adapter.
  }

  for (const candidate of compatibilityCandidates) {
    if (typeof candidate === 'string' && existsSync(candidate)) {
      try {
        return {
          packageModule: await import(pathToFileURL(candidate).href),
          modulePath: candidate,
        };
      } catch {
        // Keep probing other compatibility paths.
      }
    }
  }

  throw new Error(`Could not load @openscout/agent-sessions. Run install-agent-runtime.sh to hydrate ${agentRuntimeHome}, or set TALKIE_AGENT_RUNTIME_MODULE to a checkout. Resolved workspace: ${workspace}`);
}

function writeResponse(response) {
  process.stdout.write(`${JSON.stringify(response)}\n`);
}

async function invoke(invocation, runtime) {
  validateInvocation(invocation);

  const sessionId = `agent-${invocation.id}`;
  const now = new Date().toISOString();
  const adapterType = resolveAdapterType(invocation);
  const executionWorkspace = invocation.workspaceCwd ? trustedWorkspace(invocation.workspaceCwd) : workspaceCwd();
  const bridgeReady = runtime.scoutBridge === 'configured';
  const conversationId = conversationIdFor(invocation);
  const parentRecord = continuationRecordFor(invocation, conversationId);
  const agentSessionId = parentRecord?.agentSessionId ?? `${sessionId}-agent`;
  const isContinuation = parentRecord != null;
  const isAgentHome = normalizeString(invocation.source) === 'agent-home';
  const record = {
    id: invocation.id,
    sessionId,
    conversationId,
    parentSessionId: normalizeString(invocation.parentSessionId),
    continuedFromSessionId: parentRecord?.sessionId ?? null,
    source: normalizeString(invocation.source) ?? 'voice',
    workspaceCwd: executionWorkspace,
    editorOwner: invocation.source === 'workflow-editor' ? validatedEditorOwner(invocation.editorOwner) : null,
    systemInstructions: normalizeString(invocation.systemInstructions),
    agentSessionThreadId: parentRecord?.executorAdapterType === adapterType ? parentRecord.agentSessionThreadId : null,
    agentSessionProviderMeta: parentRecord?.executorAdapterType === adapterType ? parentRecord.agentSessionProviderMeta : null,
    state: bridgeReady ? 'working' : 'failed',
    ack: bridgeReady
      ? isAgentHome
        ? isContinuation
          ? 'Continuing from the earlier reply.'
          : 'Working on the answer now.'
        : isContinuation
          ? 'Continuing with the same agent. I will report back here.'
          : 'On it. I am asking an agent and will report back here.'
      : 'I captured that agent request, but the Talkie Agent Runtime CLI package is not installed yet.',
    providerId: invocation.channel?.executorProviderId ?? adapterType,
    modelId: invocation.channel?.executorModelId ?? null,
    effort: normalizeString(invocation.channel?.executorEffort)
      ? normalizeEffort(invocation.channel.executorEffort)
      : null,
    channelCode: invocation.channel?.code ?? null,
    instruction: invocation.instruction,
    transcript: invocation.transcript,
    attachments: normalizedAttachments(invocation.attachments),
    topLevelModel: invocation.topLevelModel ?? null,
    runtimeId: runtime.id,
    runtimeName: runtime.name,
    executorAdapterType: adapterType,
    agentSessionId,
    output: null,
    spokenSummary: null,
    bridgeStatus: runtime.scoutBridge,
    createdAt: now,
    updatedAt: now,
    error: bridgeReady ? null : 'Talkie Agent Runtime CLI package is not installed.',
  };

  let shouldStart = bridgeReady;
  withStoreLock(() => {
    const latest = loadJobs();
    const related = [...latest.values()].filter(item => item.conversationId === conversationId);
    if (related.some(item => item.workspaceCwd && item.workspaceCwd !== executionWorkspace)) throw new Error('Conversation belongs to another workspace.');
    const active = related.find(item => item.state === 'working');
    if (active && bridgeReady) { record.state = 'acked'; record.ack = 'Queued after the current turn.'; shouldStart = false; }
    latest.set(sessionId, record);
    writeJobs(latest);
  });
  jobs.set(sessionId, record);
  if (shouldStart) spawnWorker(sessionId);

  return publicActivity(record);
}

async function retryInvocation(sessionId, runtime) {
  const record = requireRecord(sessionId);
  if (record.editorOwner && !editorOwnerAlive(record.editorOwner)) {
    record.state = 'failed'; record.error = 'Editor service stopped before this turn could run.'; persistRecord(record); return publicActivity(record);
  }
  const bridgeReady = runtime.scoutBridge === 'configured';
  record.executorAdapterType = record.executorAdapterType ?? resolveAdapterType(record);
  record.providerId = record.providerId ?? record.executorAdapterType;
  record.runtimeId = runtime.id;
  record.runtimeName = runtime.name;
  record.bridgeStatus = runtime.scoutBridge;
  record.updatedAt = new Date().toISOString();
  record.error = bridgeReady ? null : 'Talkie Agent Runtime CLI package is not installed.';
  record.output = null;
  record.state = bridgeReady ? 'working' : 'failed';
  record.ack = bridgeReady
    ? 'On it. I restarted this with the agent.'
    : 'I could not restart this because the Talkie Agent Runtime CLI package is not installed yet.';
  persistRecord(record);

  if (bridgeReady) {
    spawnWorker(sessionId);
  }

  return publicActivity(record);
}

async function runQueuedInvocations(runtime) {
  const queued = Array.from(jobs.values())
    .filter((job) => job.state === 'acked')
    .map((job) => job.sessionId);
  const restarted = [];

  for (const sessionId of queued) {
    restarted.push(await retryInvocation(sessionId, runtime));
  }

  return restarted;
}

function spawnWorker(sessionId) {
  const [command, ...args] = embedded
    ? [process.execPath, 'agent-runtime', '--run-invocation', sessionId]
    : [process.argv[0], fileURLToPath(import.meta.url), '--run-invocation', sessionId];
  const child = spawn(command, args, {
    cwd: requireRecord(sessionId).workspaceCwd ?? workspaceCwd(),
    env: process.env,
    detached: true,
    stdio: 'ignore',
  });
  child.unref();
}

async function runInvocationWorker(sessionId) {
  const record = requireRecord(sessionId);
  const adapterType = record.executorAdapterType ?? resolveAdapterType(record);
  const sessionPackage = await loadAgentSessionsPackage();
  const registry = new sessionPackage.SessionRegistry({
    adapters: adapterFactories(sessionPackage),
  });
  const workspace = record.workspaceCwd ? trustedWorkspace(record.workspaceCwd) : workspaceCwd();
  const agentSessionId = record.agentSessionId ?? `${record.sessionId}-agent`;
  const outputChunks = [];
  let terminalStatus = null;

  record.state = 'working';
  record.executorAdapterType = adapterType;
  record.providerId = record.providerId ?? adapterType;
  record.agentSessionId = agentSessionId;
  record.bridgeStatus = 'configured';
  record.updatedAt = new Date().toISOString();
  record.error = null;
  persistRecord(record);

  let sessionReady = false;
  let stopping = false;
  function stopOwnedWorker(reason) {
    if (stopping) return;
    stopping = true;
    terminalStatus = 'interrupted';
    record.state = 'failed'; record.error = reason; record.updatedAt = new Date().toISOString();
    persistRecord(record);
    failAbandonedEditorQueue(record.conversationId, record.editorOwner, reason);
    // The detached worker is the process-group leader. Kill its entire group,
    // including tool descendants that ignored adapter interruption.
    setTimeout(() => { try { process.kill(-process.pid, 'SIGKILL'); } catch { process.kill(process.pid, 'SIGKILL'); } }, 250);
    if (sessionReady) { try { registry.interrupt(agentSessionId); } catch { /* forced group cleanup is already scheduled */ } }
  }
  const ownerTimer = record.editorOwner ? setInterval(() => {
    if (!editorOwnerAlive(record.editorOwner)) stopOwnedWorker('Editor service stopped during this turn.');
  }, 500) : null;
  const controlTimer = setInterval(() => {
    if (!sessionReady) return;
    for (const command of drainControls(record)) {
      if (command.action === 'stop') {
        if (record.editorOwner) stopOwnedWorker('Stopped by user.');
        else registry.interrupt(agentSessionId);
      }
      if (command.action === 'steer' && record.executorAdapterType === 'codex' && !terminalStatus) {
        record.steeringMessages = [...(record.steeringMessages ?? []), { id: command.id, text: command.text, createdAt: new Date().toISOString() }];
        registry.send({ sessionId: agentSessionId, text: command.text });
        persistRecord(record);
      }
    }
  }, 150);
  const unsubscribe = registry.onEvent(({ event }) => {
    const latest = jobs.get(sessionId);
    if (!latest) {
      return;
    }

    latest.updatedAt = new Date().toISOString();

    if (event.event === 'session:update') {
      latest.agentSessionStatus = event.session.status;
      latest.agentSessionName = event.session.name;
      latest.agentSessionThreadId = normalizeString(event.session.providerMeta?.threadId);
      latest.agentSessionProviderMeta = event.session.providerMeta ?? null;
      latest.modelId = latest.modelId ?? event.session.model ?? null;
    } else if (event.event === 'block:delta' && typeof event.text === 'string') {
      outputChunks.push(event.text);
      latest.output = outputChunks.join('');
    } else if (event.event === 'turn:end') {
      terminalStatus = event.status;
      latest.state = stateForTerminalTurnStatus(event.status);
      latest.output = finalOutput(registry, agentSessionId, outputChunks);
      latest.spokenSummary = spokenSummaryForOutput(latest.output);
      latest.error = latest.state === 'done' ? null : `Agent session ended with status: ${event.status}`;
    } else if (event.event === 'turn:error') {
      terminalStatus = 'failed';
      latest.state = 'failed';
      latest.error = event.message;
    }

    persistRecord(latest);
  });

  try {
    if (record.editorOwner && !editorOwnerAlive(record.editorOwner)) { stopOwnedWorker('Editor service stopped before this turn started.'); return; }
    await registry.createSession(adapterType, {
      sessionId: agentSessionId,
      name: `Talkie agent ${record.channelCode ?? 'work'} ${record.id}`,
      cwd: workspace,
      env: process.env,
      options: adapterOptions(record, workspace),
    });

    sessionReady = true;
    registry.send({
      sessionId: agentSessionId,
      text: promptForRecord(record, workspace),
    });

    await waitForTerminalTurn(() => terminalStatus);
  } catch (error) {
    const latest = jobs.get(sessionId) ?? record;
    latest.state = 'failed';
    latest.updatedAt = new Date().toISOString();
    latest.error = error?.message ?? String(error);
    latest.output = (latest.output ?? outputChunks.join('')) || null;
    persistRecord(latest);
  } finally {
    clearInterval(controlTimer);
    if (ownerTimer) clearInterval(ownerTimer);
    unsubscribe();
    await registry.shutdown().catch(() => undefined);
    if (!stopping) startNextConversationTurn(record);
  }
}

function adapterFactories(sessionPackage) {
  return {
    codex: sessionPackage.createCodexAdapter,
    'claude-code': sessionPackage.createClaudeCodeAdapter,
    opencode: sessionPackage.createOpencodeAdapter,
    pi: sessionPackage.createPiAdapter,
    echo: sessionPackage.createEchoAdapter,
  };
}

function adapterOptions(record, workspace) {
  const model = process.env.TALKIE_AGENT_SESSION_MODEL ?? record.modelId ?? undefined;
  const effort = record.effort ?? defaultAgentEffort;
  const systemPrompt = [
    'You are the Talkie agent running inside the OpenScout agent runtime.',
    'You receive one user request that was routed to background work.',
    `Default effort level: ${effort}. Start at ${effort} effort unless the task explicitly needs deeper investigation.`,
    'Be direct, report what you did, and do not modify files unless the request explicitly asks for changes.',
    `Workspace: ${workspace}`,
  ].join('\n');
  const options = {
    systemPrompt: record.systemInstructions ? `${systemPrompt}\n\n${record.systemInstructions}` : systemPrompt,
    effort,
    reasoningEffort: effort,
    reasoning_effort: effort,
  };

  if (model) {
    options.model = model;
  }
  if (record.executorAdapterType === 'codex' && record.agentSessionThreadId) options.threadId = record.agentSessionThreadId;

  return options;
}

function stateForTerminalTurnStatus(value) {
  switch (normalizeStatusToken(value)) {
    case 'completed':
    case 'complete':
    case 'done':
    case 'succeeded':
    case 'success':
    case 'finished':
    case 'resolved':
      return 'done';
    case 'failed':
    case 'cancelled':
    case 'canceled':
    case 'error':
    case 'errored':
    case 'interrupted':
    case 'timeout':
    case 'timed-out':
    case 'timedout':
      return 'failed';
    default:
      return 'failed';
  }
}

function normalizeEffort(value) {
  const normalized = normalizeString(value)?.toLowerCase();
  if (['minimal', 'low', 'medium', 'high', 'xhigh'].includes(normalized)) {
    return normalized;
  }
  return 'medium';
}

function normalizeStatusToken(value) {
  if (typeof value !== 'string') {
    return '';
  }

  return value
    .trim()
    .toLowerCase()
    .replace(/[_\s]+/g, '-');
}

function promptForRecord(record, workspace) {
  const context = conversationContextFor(record);
  const attachments = attachmentContextFor(record);
  return [
    'Talkie agent request',
    '',
    `Workspace: ${workspace}`,
    `Channel: ${record.channelCode ?? 'CH-01'}`,
    `Conversation: ${conversationIdFor(record)}`,
    record.parentSessionId ? `Parent session: ${record.parentSessionId}` : null,
    attachments.length > 0 ? 'Attachments:' : null,
    ...attachments,
    '',
    context.length > 0 ? 'Recent conversation context:' : null,
    ...context,
    '',
    'User transcript:',
    record.transcript ?? '',
    '',
    'Agent instruction:',
    record.instruction,
    '',
    'Return a concise result that Talkie can show in Agent Home.',
  ].filter((line) => line != null).join('\n');
}

function conversationContextFor(record) {
  const conversationId = conversationIdFor(record);
  const priorRecords = Array.from(loadJobs().values())
    .filter((candidate) => candidate.sessionId !== record.sessionId)
    .filter((candidate) => conversationIdFor(candidate) === conversationId)
    .sort((a, b) => String(a.createdAt ?? '').localeCompare(String(b.createdAt ?? '')))
    .slice(-6);

  return priorRecords.flatMap((candidate, index) => {
    const request = normalizeString(candidate.transcript) ?? normalizeString(candidate.instruction) ?? '';
    const result = normalizeString(candidate.spokenSummary)
      ?? normalizeString(candidate.output)
      ?? normalizeString(candidate.error)
      ?? normalizeString(candidate.ack)
      ?? '';
    return [
      `Turn ${index + 1} - ${candidate.state ?? 'unknown'} - ${candidate.sessionId}`,
      `User: ${truncateText(request, 900)}`,
      `Result: ${truncateText(result, 1_400)}`,
      '',
    ];
  });
}

function continuationRecordFor(invocation, conversationId) {
  const parentSessionId = normalizeString(invocation.parentSessionId);
  if (!parentSessionId) {
    return null;
  }

  const record = jobs.get(parentSessionId);
  if (!record) {
    return null;
  }

  if (conversationIdFor(record) !== conversationId) throw new Error('Parent session belongs to another conversation.');
  if (invocation.workspaceCwd && record.workspaceCwd && trustedWorkspace(invocation.workspaceCwd) !== trustedWorkspace(record.workspaceCwd)) throw new Error('Parent session belongs to another workspace.');
  return record;
}

function finalOutput(registry, agentSessionId, fallbackChunks) {
  const snapshot = registry.getSessionSnapshot(agentSessionId);
  const lastTurn = snapshot?.turns?.at(-1);
  const parts = [];

  for (const blockState of lastTurn?.blocks ?? []) {
    const block = blockState.block;
    if ((block.type === 'text' || block.type === 'reasoning') && block.text?.trim()) {
      parts.push(block.text.trim());
    } else if (block.type === 'error' && block.message?.trim()) {
      parts.push(block.message.trim());
    }
  }

  return parts.join('\n\n').trim() || fallbackChunks.join('').trim() || null;
}

function spokenSummaryForOutput(output) {
  const text = normalizeString(output);
  if (!text) {
    return null;
  }

  const lines = text
    .split(/\r?\n/g)
    .map((line) => line.trim())
    .filter((line) => line.length > 0 && !line.startsWith('```'));
  const usefulLines = lines.filter((line, index) => {
    if (index > 0) {
      return true;
    }
    return !isBoilerplateSummaryLine(line) || lines.length === 1;
  });
  const selected = usefulLines
    .slice(0, 5)
    .map((line) => line
      .replace(/^[-*]\s+/, '')
      .replace(/\*\*/g, '')
      .replace(/`/g, ''))
    .join(' ');

  return truncateText(selected.replace(/\s+/g, ' '), 360);
}

function isBoilerplateSummaryLine(line) {
  return /^inspected\b.*\bno files modified\.?$/i.test(line)
    || /^read-only inspection done\.?\s+no files modified\.?$/i.test(line)
    || /^no files (were )?modified\.?$/i.test(line);
}

async function waitForTerminalTurn(getStatus) {
  const timeoutMs = Number(process.env.TALKIE_AGENT_SESSION_TIMEOUT_MS ?? 10 * 60 * 1000);
  const startedAt = Date.now();

  while (!getStatus()) {
    if (Date.now() - startedAt > timeoutMs) {
      throw new Error(`Agent session timed out after ${timeoutMs}ms.`);
    }
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
}

function resolveAdapterType(source) {
  const configured = process.env.TALKIE_AGENT_SESSION_ADAPTER
    ?? source?.executorAdapterType
    ?? source?.channel?.executorRuntimeId
    ?? source?.providerId
    ?? source?.channel?.executorProviderId;
  const normalized = normalizeAdapterType(configured);
  return normalized ?? 'codex';
}

function normalizeAdapterType(value) {
  if (typeof value !== 'string' || value.trim().length === 0) {
    return null;
  }

  const raw = value.trim().toLowerCase();
  if (['codex', 'openai', 'gpt'].includes(raw)) {
    return 'codex';
  }
  if (['claude', 'claude-code', 'anthropic'].includes(raw)) {
    return 'claude-code';
  }
  if (['opencode', 'open-code'].includes(raw)) {
    return 'opencode';
  }
  if (['pi', 'pisdk'].includes(raw)) {
    return 'pi';
  }
  if (raw === 'echo') {
    return 'echo';
  }
  return null;
}

function activityStatus(sessionId) {
  const record = requireRecord(sessionId);
  return publicActivity(record);
}

function listActivities() {
  return Array.from(jobs.values())
    .sort((a, b) => String(b.updatedAt ?? '').localeCompare(String(a.updatedAt ?? '')))
    .map(publicActivity);
}

function cancelInvocation(sessionId) {
  const record = requireRecord(sessionId);
  if (record.state !== 'working' && record.state !== 'acked') return publicActivity(record);
  if (record.state === 'working') {
    enqueueControl(record, { action: 'stop' });
    return publicActivity(record);
  }
  record.state = 'failed';
  record.updatedAt = new Date().toISOString();
  record.error = 'Cancelled before executor completion.';
  persistRecord(record);
  return publicActivity(record);
}

function publicActivity(record) {
  return {
    id: record.id,
    sessionId: record.sessionId,
    conversationId: conversationIdFor(record),
    parentSessionId: record.parentSessionId ?? null,
    continuedFromSessionId: record.continuedFromSessionId ?? null,
    source: record.source ?? null,
    workspaceCwd: record.workspaceCwd ?? null,
    steeringMessages: record.steeringMessages ?? [],
    state: record.state,
    ack: record.ack,
    providerId: record.providerId,
    modelId: record.modelId,
    effort: record.effort ?? null,
    topLevelProviderId: record.topLevelModel?.providerId ?? null,
    topLevelProviderName: record.topLevelModel?.providerName ?? null,
    topLevelModelId: record.topLevelModel?.modelId ?? null,
    runtimeId: record.runtimeId ?? runtimeBase.id,
    runtimeName: record.runtimeName ?? runtimeBase.name,
    channelCode: record.channelCode,
    instruction: record.instruction,
    transcript: record.transcript,
    attachments: normalizedAttachments(record.attachments),
    output: record.output ?? null,
    spokenSummary: record.spokenSummary ?? spokenSummaryForOutput(record.output),
    bridgeStatus: record.bridgeStatus,
    executorAdapterType: record.executorAdapterType ?? null,
    agentSessionId: record.agentSessionId ?? null,
    agentSessionThreadId: record.agentSessionThreadId ?? null,
    agentSessionStatus: record.agentSessionStatus ?? null,
    agentSessionName: record.agentSessionName ?? null,
    createdAt: record.createdAt,
    updatedAt: record.updatedAt,
    error: record.error ?? null,
  };
}

function conversationIdFor(source) {
  const explicit = normalizeString(source?.conversationId);
  if (explicit) {
    return explicit;
  }

  const channelCode = normalizeString(source?.channelCode ?? source?.channel?.code);
  if (channelCode) {
    return `channel-${slugify(channelCode)}`;
  }

  const channelId = normalizeString(source?.channel?.id);
  if (channelId) {
    return `channel-${channelId.toLowerCase()}`;
  }

  const id = normalizeString(source?.id ?? source?.sessionId);
  return id ? `activity-${slugify(id)}` : 'agent-home-main';
}

function normalizeString(value) {
  if (typeof value !== 'string') {
    return null;
  }

  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed : null;
}

function normalizedAttachments(value) {
  if (!Array.isArray(value)) {
    return [];
  }

  return value.flatMap((attachment) => {
    if (!attachment || typeof attachment !== 'object') {
      return [];
    }

    const id = normalizeString(attachment.id) ?? cryptoSafeId();
    const name = normalizeString(attachment.name)
      ?? normalizeString(attachment.fileName)
      ?? inferredAttachmentName(attachment)
      ?? 'Attachment';
    const mediaType = normalizeString(attachment.mediaType) ?? normalizeString(attachment.mimeType) ?? 'application/octet-stream';
    const path = normalizeString(attachment.path);
    const url = normalizeString(attachment.url);
    const systemImage = normalizeString(attachment.systemImage) ?? systemImageForAttachment(mediaType, name);

    return [{
      id,
      name,
      mediaType,
      path,
      url,
      systemImage,
    }];
  });
}

function attachmentContextFor(record) {
  return normalizedAttachments(record.attachments).map((attachment, index) => {
    const locator = attachment.url ?? attachment.path ?? 'metadata only';
    return `${index + 1}. ${attachment.name} (${attachment.mediaType}) - ${locator}`;
  });
}

function inferredAttachmentName(attachment) {
  const locator = normalizeString(attachment.path) ?? normalizeString(attachment.url);
  if (!locator) {
    return null;
  }

  try {
    if (/^[a-z][a-z0-9+.-]*:/i.test(locator)) {
      const url = new URL(locator);
      return basename(decodeURIComponent(url.pathname)) || null;
    }
  } catch {
    // Fall back to path-style inference below.
  }

  return basename(locator) || null;
}

function systemImageForAttachment(mediaType, name) {
  const lowerType = mediaType.toLowerCase();
  const lowerName = name.toLowerCase();
  if (lowerType.startsWith('image/')) {
    return 'photo';
  }
  if (lowerType.startsWith('audio/')) {
    return 'waveform';
  }
  if (lowerType.startsWith('video/')) {
    return 'film';
  }
  if (lowerType === 'application/pdf' || lowerName.endsWith('.pdf')) {
    return 'doc.richtext';
  }
  if (lowerType.startsWith('text/') || lowerName.endsWith('.txt') || lowerName.endsWith('.md')) {
    return 'doc.text';
  }
  return 'paperclip';
}

function cryptoSafeId() {
  return `attachment-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 9)}`;
}

function slugify(value) {
  return value
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '') || 'unknown';
}

function truncateText(value, maxLength) {
  if (value.length <= maxLength) {
    return value;
  }

  return `${value.slice(0, Math.max(0, maxLength - 3)).trimEnd()}...`;
}

function validateInvocation(invocation) {
  if (!invocation || typeof invocation !== 'object') {
    throw new Error('invoke requires an invocation object.');
  }
  if (!invocation.id || typeof invocation.id !== 'string') {
    throw new Error('invocation.id is required.');
  }
  if (!invocation.instruction || typeof invocation.instruction !== 'string') {
    throw new Error('invocation.instruction is required.');
  }
}

function requireRecord(sessionId) {
  if (!sessionId || typeof sessionId !== 'string') {
    throw new Error('sessionId is required.');
  }
  const record = jobs.get(sessionId);
  if (!record) {
    throw new Error(`Unknown sessionId: ${sessionId}`);
  }
  return record;
}

function loadJobs() {
  try {
    if (!existsSync(jobStorePath)) {
      return new Map();
    }
    const raw = JSON.parse(readFileSync(jobStorePath, 'utf8'));
    if (!raw || typeof raw !== 'object') {
      return new Map();
    }
    return new Map(Object.entries(raw));
  } catch (error) {
    console.error(`[TalkieAgentRuntime] could not read job store: ${error?.message ?? error}`);
    return new Map();
  }
}

function persistRecord(record) {
  jobs.set(record.sessionId, record);
  withStoreLock(() => {
    const latest = loadJobs();
    latest.set(record.sessionId, record);
    writeJobs(latest);
  });
}

function writeJobs(jobMap) {
  const dir = dirname(jobStorePath);
  mkdirSync(dir, { recursive: true });
  const raw = Object.fromEntries(jobMap.entries());
  const tempPath = `${jobStorePath}.${process.pid}.${Date.now()}.tmp`;
  writeFileSync(tempPath, `${JSON.stringify(raw, null, 2)}\n`, 'utf8');
  renameSync(tempPath, jobStorePath);
}

function withStoreLock(work) {
  const lockPath = `${jobStorePath}.lock`;
  const startedAt = Date.now();
  let fd = null;

  while (fd == null) {
    try {
      mkdirSync(dirname(jobStorePath), { recursive: true });
      fd = openSync(lockPath, 'wx');
    } catch (error) {
      if (error?.code !== 'EEXIST') {
        throw error;
      }
      if (Date.now() - startedAt > 5_000) {
        throw new Error(`Timed out waiting for activity store lock: ${lockPath}`);
      }
      sleepSync(25);
    }
  }

  try {
    return work();
  } finally {
    closeSync(fd);
    try {
      unlinkSync(lockPath);
    } catch {
      // If the lock was already cleared, the next writer can continue.
    }
  }
}

function sleepSync(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

function workspaceCwd() {
  const configured = process.env.TALKIE_AGENT_EXECUTOR_CWD
    ?? process.env.TALKIE_WALKIE_EXECUTOR_CWD;
  if (configured && existsSync(configured)) {
    return configured;
  }

  let cursor = runtimeDir;
  for (let index = 0; index < 10; index += 1) {
    if (existsSync(join(cursor, 'AGENTS.md')) && existsSync(join(cursor, 'apps', 'macos'))) {
      return cursor;
    }
    const next = dirname(cursor);
    if (next === cursor) {
      break;
    }
    cursor = next;
  }

  return process.cwd();
}

function readPackageVersion() {
  try {
    const packageJsonPath = join(runtimeDir, 'package.json');
    const packageJson = JSON.parse(readFileSync(packageJsonPath, 'utf8'));
    return packageJson.version ?? '0.0.0';
  } catch {
    return '0.0.0';
  }
}

function trustedWorkspace(value) {
  if (typeof value !== 'string' || !isAbsolute(value)) throw new Error('workspaceCwd must be an absolute directory.');
  const path = realpathSync(value);
  if (!statSync(path).isDirectory()) throw new Error('workspaceCwd must be a directory.');
  return path;
}

function controlDirectory(record) {
  return join(`${jobStorePath}.controls`, encodeURIComponent(record.sessionId));
}
function enqueueControl(record, command) {
  const directory = controlDirectory(record);
  mkdirSync(directory, { recursive: true });
  const path = join(directory, `${Date.now()}-${cryptoSafeId()}.json`);
  writeFileSync(`${path}.tmp`, JSON.stringify(command));
  renameSync(`${path}.tmp`, path);
}
function drainControls(record) {
  const directory = controlDirectory(record);
  if (!existsSync(directory)) return [];
  return readdirSync(directory).filter(name => name.endsWith('.json')).sort().map(name => {
    const path = join(directory, name);
    const command = JSON.parse(readFileSync(path, 'utf8'));
    unlinkSync(path);
    return command;
  });
}
function startNextConversationTurn(previous) {
  let next;
  withStoreLock(() => {
    const latest = loadJobs();
    if ([...latest.values()].some(item => item.conversationId === previous.conversationId && item.state === 'working')) return;
    next = [...latest.values()].filter(item => item.conversationId === previous.conversationId && item.state === 'acked').sort((a,b) => a.createdAt.localeCompare(b.createdAt))[0];
    if (!next) return;
    if (next.editorOwner && !editorOwnerAlive(next.editorOwner)) {
      for (const item of latest.values()) {
        if (item.conversationId === previous.conversationId && item.state === 'acked') { item.state = 'failed'; item.error = 'Editor service stopped before this turn started.'; item.updatedAt = new Date().toISOString(); }
      }
      writeJobs(latest); next = null; return;
    }
    next.state = 'working';
    next.parentSessionId = previous.sessionId;
    next.continuedFromSessionId = previous.sessionId;
    if (next.executorAdapterType === previous.executorAdapterType) {
      next.agentSessionId = previous.agentSessionId;
      next.agentSessionThreadId = previous.agentSessionThreadId;
      next.agentSessionProviderMeta = previous.agentSessionProviderMeta;
    }
    latest.set(next.sessionId, next);
    writeJobs(latest);
  });
  if (next) { jobs.set(next.sessionId, next); spawnWorker(next.sessionId); }
}

async function waitForSteering(sessionId, controlId) {
  const deadline = Date.now() + 10_000;
  while (Date.now() < deadline) {
    const current = loadJobs().get(sessionId);
    if (current?.steeringMessages?.some(message => message.id === controlId)) { jobs.set(sessionId, current); return; }
    if (!current || current.state !== 'working') throw new Error('The turn finished before the steering message was applied. Send a follow-up instead.');
    await new Promise(resolve => setTimeout(resolve, 50));
  }
  throw new Error('The worker did not acknowledge the steering message.');
}

function validatedEditorOwner(owner) {
  if (!owner || !Number.isSafeInteger(owner.pid) || owner.pid <= 1 || typeof owner.startedAt !== 'string' || !owner.startedAt.trim()) throw new Error('Editor invocation requires a live owner identity.');
  const identity = { pid: owner.pid, startedAt: owner.startedAt.trim() };
  if (!editorOwnerAlive(identity)) throw new Error('Editor owner is no longer running.');
  return identity;
}
function editorOwnerAlive(owner) {
  try { return execFileSync('/bin/ps', ['-p', String(owner.pid), '-o', 'lstart='], { encoding: 'utf8', timeout: 1000 }).trim() === owner.startedAt; }
  catch { return false; }
}
function failAbandonedEditorQueue(conversationId, owner, reason) {
  withStoreLock(() => {
    const latest = loadJobs();
    for (const item of latest.values()) {
      if (item.conversationId === conversationId && item.state === 'acked' && item.editorOwner?.pid === owner?.pid && item.editorOwner?.startedAt === owner?.startedAt) {
        item.state = 'failed'; item.error = reason; item.updatedAt = new Date().toISOString();
      }
    }
    writeJobs(latest);
  });
}

// MARK: - Tasks
//
// Short request/response work for the Talkie agent (Compose revisions, the
// command menu's ask, workflows, polish). The app sends a task and gets text
// back; which runtime answers is decided here by the user's routing rules and
// the task's own pick (`harness`, `model`, `effort`).
//
//   ~/Library/Application Support/Talkie/Agent/routing.json
//   { "rules": [ { "kind": "compose", "maxChars": 6000, "route": "session", "harness": "codex" },
//                { "route": "auto" } ] }
//
// First matching rule wins. A rule matches on `kind` and `minChars`/`maxChars`
// (task text length). Routes:
//   auto       An agent session on a harness found on this Mac, else hand
//              back to TalkieAgent (a saved key, then on-device). The default.
//   session    The same; `harness`, `model` and `effort` pick the runtime.
//              `scout`, the old name, means this too.
//   on-device  Apple's on-device model. TalkieAgent runs it; this process
//              only hands the task back.
//   pi         Answer with pi (its own keys); `model`, `thinking` pass through.
// Sessions run through @openscout/agent-sessions, which drives the harness
// directly; Scout's broker is never in the path. A failed session falls back
// the same way a missing harness does. Every decision is appended to
// routing-log.jsonl.

const agentHome = process.env.TALKIE_AGENT_HOME
  ?? join(homedir(), 'Library', 'Application Support', 'Talkie', 'Agent');
const routingPath = join(agentHome, 'routing.json');
const routingLogPath = join(agentHome, 'routing-log.jsonl');
const defaultRouting = { rules: [{ route: 'auto' }] };
// What earlier builds wrote on first run. It was a default, not a choice, so
// it moves to the new default.
const legacyDefaultRouting = JSON.stringify({ rules: [{ route: 'pi' }] });
const taskRoutes = new Set(['auto', 'session', 'scout', 'on-device', 'pi']);
const taskTimeoutMs = 170_000;

async function runTask(task) {
  const kind = normalizeString(task?.kind);
  const prompt = normalizeString(task?.prompt);
  if (!kind || !prompt) throw new Error('A task needs a kind and a prompt.');
  const system = normalizeString(task?.system);
  const chars = prompt.length;
  const rules = loadRoutingRules();
  const index = rules.findIndex((rule) => ruleMatches(rule, kind, chars));
  const rule = index >= 0 ? rules[index] : defaultRouting.rules[0];
  const requested = taskRoutes.has(rule.route) ? (rule.route === 'scout' ? 'session' : rule.route) : 'auto';
  const started = Date.now();
  const decision = {
    at: new Date().toISOString(),
    kind,
    chars,
    rule: index,
    route: requested,
    model: normalizeString(task?.model) ?? normalizeString(rule.model),
    harness: normalizeString(task?.harness) ?? normalizeString(rule.harness),
    effort: normalizeString(task?.effort) ?? normalizeString(rule.effort),
  };
  // TalkieAgent answers from here: a saved key, then on-device. `failed`
  // names the harness that could not, for the note beside the result.
  const handBack = (reason, failed = null) => {
    const routed = { ...decision, route: 'on-device', answeredBy: null, ms: Date.now() - started, ok: true, handoff: 'swift', reason, failed };
    appendRoutingLog(routed);
    return { text: null, onDevice: true, routing: routed };
  };

  if (requested === 'on-device') return handBack('rule');
  if (process.env.TALKIE_DEBUG_NO_HARNESS_NO_KEY === '1') {
    return handBack('debug override: no harness, no key');
  }

  if (requested === 'pi') {
    try {
      const result = await runPi({ prompt, system, model: decision.model, thinking: normalizeString(rule.thinking), delegate: null });
      const routed = { ...decision, answeredBy: result.answeredBy, ms: Date.now() - started, ok: true };
      appendRoutingLog(routed);
      return { text: result.text, routing: routed };
    } catch (error) {
      appendRoutingLog({ ...decision, ms: Date.now() - started, ok: false, error: error?.message ?? String(error) });
      throw error;
    }
  }

  const harness = pickHarness(decision.harness);
  if (!harness) return handBack('No harness is installed');
  if (decision.harness && harness.id !== normalizeHarnessId(decision.harness)) {
    return handBack(`${decision.harness} is not installed`, decision.harness);
  }
  decision.route = 'session';
  decision.harness = harness.id;
  try {
    const result = await runSession({ harness, prompt, system, model: decision.model, effort: decision.effort });
    const routed = { ...decision, model: result.model, effort: result.effort, answeredBy: result.answeredBy, ms: Date.now() - started, ok: true };
    appendRoutingLog(routed);
    return { text: result.text, routing: routed };
  } catch (error) {
    const message = error?.message ?? String(error);
    appendRoutingLog({ ...decision, ms: Date.now() - started, ok: false, error: message });
    return handBack(`${harness.label} failed: ${message}`, harness.label);
  }
}

function loadRoutingRules() {
  if (!existsSync(routingPath)) {
    writeDefaultRouting();
    return defaultRouting.rules;
  }
  try {
    const parsed = JSON.parse(readFileSync(routingPath, 'utf8'));
    if (JSON.stringify(parsed) === legacyDefaultRouting) {
      writeDefaultRouting();
      return defaultRouting.rules;
    }
    return Array.isArray(parsed?.rules) && parsed.rules.length > 0 ? parsed.rules : defaultRouting.rules;
  } catch (error) {
    throw new Error(`routing.json is not valid JSON: ${error.message}`);
  }
}

function writeDefaultRouting() {
  try {
    mkdirSync(agentHome, { recursive: true });
    writeFileSync(routingPath, `${JSON.stringify(defaultRouting, null, 2)}\n`);
  } catch {}
}

function ruleMatches(rule, kind, chars) {
  if (rule == null || typeof rule !== 'object') return false;
  if (rule.kind != null && rule.kind !== kind) return false;
  if (Number.isFinite(rule.minChars) && chars < rule.minChars) return false;
  if (Number.isFinite(rule.maxChars) && chars > rule.maxChars) return false;
  return true;
}

function appendRoutingLog(entry) {
  try {
    mkdirSync(agentHome, { recursive: true });
    writeFileSync(routingLogPath, `${JSON.stringify(entry)}\n`, { flag: 'a' });
  } catch {}
}

// MARK: - Agent sessions
//
// runtime-catalog.json lists the harnesses, models and efforts, generated
// from the pinned Scout package (EmbeddedTools/sync-runtime-catalog.mjs). A
// harness is ready when its binary resolves on the PATH TalkieAgent passes
// (the login shell's, plus the usual bin directories); whether its adapter
// starts is learned by starting it. Pi answers only when picked by name.

const automaticHarnesses = ['claude', 'codex', 'opencode'];

function normalizeHarnessId(value) {
  const adapter = normalizeAdapterType(value);
  return runtimeCatalog.harnesses.find((harness) => harness.adapterType === adapter)?.id
    ?? normalizeString(value)?.toLowerCase()
    ?? null;
}

function harnessReadiness() {
  return runtimeCatalog.harnesses.map((harness) => {
    const agent = agentCatalog.find((entry) => entry.adapterType === harness.adapterType);
    const executable = agent ? resolveAgentExecutable(agent) : null;
    return {
      ...harness,
      ready: executable?.executable === true,
      state: executable?.executable ? 'ready' : 'missing',
      executablePath: executable?.executable ? executable.path : null,
      detail: executable?.executable
        ? `Ready at ${executable.path}`
        : `Install ${agent?.command ?? harness.id} or add it to PATH`,
    };
  });
}

// The picked harness when it is ready; with no pick, the catalog default,
// then the others in order. Pi only by name.
function pickHarness(requested) {
  const ready = harnessReadiness().filter((harness) => harness.ready);
  if (requested) {
    const id = normalizeHarnessId(requested);
    return ready.find((harness) => harness.id === id) ?? ready.find((harness) => automaticHarnesses.includes(harness.id)) ?? null;
  }
  const order = uniqueStrings([runtimeCatalog.defaults?.harness, ...automaticHarnesses])
    .filter((id) => automaticHarnesses.includes(id));
  for (const id of order) {
    const match = ready.find((harness) => harness.id === id);
    if (match) return match;
  }
  return null;
}

// What `scout runtimes` used to answer, with readiness from this Mac.
function runtimesResponse() {
  return {
    ...runtimeCatalog,
    harnesses: harnessReadiness().map(({ executablePath, ...harness }) => harness),
  };
}

function modelLabel(modelId) {
  return runtimeCatalog.models.find((model) => model.id === modelId)?.label ?? modelId;
}

async function runSession({ harness, prompt, system, model, effort }) {
  const sessionPackage = await loadAgentSessionsPackage();
  let harnessError = null;
  const factories = adapterFactories(sessionPackage);
  // Claude Code reports a rejected key, quota or model as an ordinary reply
  // with is_error set on its result; the adapter drops the flag. Keep it.
  const claudeFactory = factories['claude-code'];
  factories['claude-code'] = (config) => {
    const adapter = claudeFactory(config);
    const handleEvent = adapter.handleEvent.bind(adapter);
    adapter.handleEvent = (event) => {
      if (event?.type === 'result' && event.is_error) {
        harnessError = normalizeString(event.result) ?? normalizeString(event.terminal_reason) ?? 'Claude Code reported an error';
      }
      return handleEvent(event);
    };
    return adapter;
  };
  const registry = new sessionPackage.SessionRegistry({ adapters: factories });
  const defaults = runtimeCatalog.defaultsByHarness?.[harness.id] ?? {};
  const modelId = model ?? defaults.model ?? null;
  const effortId = normalizeString(effort) ?? normalizeString(defaults.reasoningEffort) ?? null;
  const cwd = process.env.TALKIE_AGENT_WORKSPACE || join(process.env.TMPDIR ?? '/tmp', 'talkie-agent-workspace');
  mkdirSync(cwd, { recursive: true });
  const sessionId = `talkie-task-${cryptoSafeId()}`;
  const chunks = [];
  let terminal = null;
  let failure = null;
  let reportedModel = null;

  const unsubscribe = registry.onEvent(({ event }) => {
    if (event.event === 'session:update') {
      reportedModel = normalizeString(event.session?.model) ?? reportedModel;
    } else if (event.event === 'block:delta' && typeof event.text === 'string') {
      chunks.push(event.text);
    } else if (event.event === 'turn:end') {
      terminal = event.status ?? 'completed';
    } else if (event.event === 'turn:error') {
      failure = normalizeString(event.message) ?? 'The agent session failed.';
      terminal = 'failed';
    }
  });

  const options = { systemPrompt: system ?? undefined };
  const takesSystemPrompt = harness.adapterType === 'claude-code';
  if (takesSystemPrompt) {
    // Talkie tasks are single text turns: no tools, no MCP servers, no user or
    // project settings (plugins, hooks, CLAUDE.md), nothing saved to history.
    // Auth still comes from the person's Claude login.
    options.tools = '';
    options.strictMcpConfig = true;
    options.settingSources = '';
    options.persistSession = false;
  }
  if (modelId) options.model = modelId;
  if (effortId) {
    options.effort = effortId;
    options.reasoningEffort = effortId;
  }

  try {
    await registry.createSession(harness.adapterType, {
      sessionId,
      name: `Talkie task ${sessionId}`,
      cwd,
      env: process.env,
      options,
    });
    // Adapters that ignore systemPrompt get it at the head of the text instead.
    const turnText = takesSystemPrompt ? prompt : [system, prompt].filter(Boolean).join('\n\n');
    registry.send({ sessionId, text: turnText });
    const deadline = Date.now() + taskTimeoutMs;
    while (!terminal) {
      if (Date.now() > deadline) {
        try { registry.interrupt(sessionId); } catch {}
        throw new Error(`${harness.label} took longer than ${Math.round(taskTimeoutMs / 1000)}s`);
      }
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    failure ??= harnessError ?? lastTurnError(registry, sessionId);
    if (failure) throw new Error(failure);
    if (stateForTerminalTurnStatus(terminal) !== 'done') throw new Error(`the turn ended ${terminal}`);
    const text = finalTextOutput(registry, sessionId, chunks);
    if (!text) throw new Error(`${harness.label} returned no text`);
    const answeredModel = modelId ?? reportedModel;
    const label = answeredModel ? modelLabel(answeredModel) : null;
    return { text, model: answeredModel, effort: effortId, answeredBy: label ? `${harness.label} · ${label}` : harness.label };
  } finally {
    unsubscribe();
    await registry.shutdown().catch(() => undefined);
  }
}

// Adapters that report failures as error blocks rather than turn:error.
function lastTurnError(registry, sessionId) {
  const lastTurn = registry.getSessionSnapshot(sessionId)?.turns?.at(-1);
  const messages = (lastTurn?.blocks ?? [])
    .map((state) => state.block)
    .filter((block) => block?.type === 'error')
    .map((block) => normalizeString(block.message))
    .filter(Boolean);
  return messages.length ? messages.join('; ') : null;
}

// The last turn's answer text; reasoning and tool output stay out.
function finalTextOutput(registry, sessionId, fallbackChunks) {
  const lastTurn = registry.getSessionSnapshot(sessionId)?.turns?.at(-1);
  const parts = (lastTurn?.blocks ?? [])
    .map((state) => state.block)
    .filter((block) => block?.type === 'text' && block.text?.trim())
    .map((block) => block.text.trim());
  return parts.join('\n\n').trim() || fallbackChunks.join('').trim() || null;
}

function runPi({ prompt, system, model, thinking, delegate }) {
  const pi = resolveAgentExecutable(agentCatalog.find((agent) => agent.id === 'pi'));
  if (!pi?.executable) throw new Error('The Talkie agent needs pi; it was not found on this Mac.');

  const args = ['-p', '--mode', 'json', '--no-session', '--no-context-files', '--no-skills', '--no-prompt-templates'];
  if (model) args.push('--model', model);
  if (thinking) args.push('--thinking', thinking);
  if (system) args.push('--system-prompt', system);
  if (delegate) {
    if (delegate.extension) {
      args.push('--no-extensions', '-e', delegate.extension.replace(/^~(?=\/)/, homedir()));
    }
    args.push('--tools', 'scout_ask');
    args.push('--append-system-prompt', [
      'Do not answer this yourself. Call scout_ask once with replyMode "inline"',
      delegate.harness ? `and harness "${delegate.harness}",` : '',
      'passing the full request and the system instructions above as the body.',
      'Then reply with exactly the text the agent returned, nothing else.',
    ].filter(Boolean).join(' '));
  } else {
    args.push('--no-tools', '--no-extensions');
  }

  const cwd = join(process.env.TMPDIR ?? '/tmp', 'talkie-agent-workspace');
  mkdirSync(cwd, { recursive: true });

  return new Promise((resolve, reject) => {
    const child = spawn(pi.path, args, { cwd, env: process.env, stdio: ['pipe', 'pipe', 'pipe'] });
    let stdout = '';
    let stderr = '';
    const timer = setTimeout(() => {
      child.kill('SIGTERM');
      reject(new Error(`The Talkie agent took longer than ${Math.round(taskTimeoutMs / 1000)}s.`));
    }, taskTimeoutMs);
    child.stdout.on('data', (chunk) => { stdout += chunk; });
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    child.on('error', (error) => { clearTimeout(timer); reject(error); });
    child.on('close', (code) => {
      clearTimeout(timer);
      const messages = agentEndMessages(stdout);
      const final = [...messages].reverse().find((message) => message.role === 'assistant');
      if (delegate) {
        // The answer is what Scout's agent returned, never pi's own fallback.
        const results = messages.filter((message) => message.role === 'toolResult' && message.toolName === 'scout_ask');
        const answer = results.find((message) => !message.isError);
        if (!answer) {
          const failure = messageText(results.at(-1)) || final?.errorMessage || 'pi did not call scout_ask.';
          reject(new Error(`Scout could not take this: ${failure}`));
          return;
        }
        const text = messageText(answer);
        if (!text) {
          reject(new Error('Scout returned no text.'));
          return;
        }
        const flight = answer.details ?? {};
        resolve({ text, answeredBy: normalizeString(flight.targetAgentId ?? flight.agentId) ?? 'scout' });
        return;
      }
      if (final?.stopReason === 'error' || (!final && code !== 0)) {
        reject(new Error(final?.errorMessage ?? (stderr.trim().split('\n').pop() || `pi exited with ${code}`)));
        return;
      }
      const text = messageText(final);
      if (!text) {
        reject(new Error('The Talkie agent returned no text.'));
        return;
      }
      resolve({ text, answeredBy: final.provider && final.model ? `${final.provider}/${final.model}` : null });
    });
    child.stdin.end(prompt);
  });
}

function agentEndMessages(stdout) {
  let messages = [];
  for (const line of stdout.split('\n')) {
    if (!line.trim()) continue;
    try {
      const event = JSON.parse(line);
      if (event.type === 'agent_end' && Array.isArray(event.messages)) messages = event.messages;
    } catch {}
  }
  return messages;
}

function messageText(message) {
  return (Array.isArray(message?.content) ? message.content : [])
    .filter((block) => block.type === 'text')
    .map((block) => block.text)
    .join('')
    .trim();
}
