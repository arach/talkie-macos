import { afterEach, describe, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import {
  chmodSync,
  existsSync,
  mkdtempSync,
  mkdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { createRequire } from "node:module";
import { createServer } from "node:net";

const require = createRequire(import.meta.url);
const {
  codexTurnInput,
  desktopFileAttachments,
  desktopImageAttachments,
  desktopSteerFailureCode,
  appendQueuedFollowUp,
  makeQueuedFollowUp,
  readQueuedFollowUps,
  readTurnAttachments,
  readTurnActivity,
  remoteApprovalResponse,
  resolveDesktopTurnState,
  taskSummary,
  taskRolloutPath,
  withQueuedFollowUpMutationLock,
  waitForQueuedTurn,
} = require("./codex-desktop-bridge.cjs") as {
  codexTurnInput: (
    text: string,
    attachments?: Array<{ path: string; mediaType: string }>,
  ) => Array<Record<string, unknown>>;
  desktopFileAttachments: (
    attachments?: Array<{ path: string; mediaType: string }>,
  ) => Array<Record<string, unknown>>;
  desktopImageAttachments: (
    attachments?: Array<{ path: string; mediaType: string }>,
  ) => Array<Record<string, unknown>>;
  desktopSteerFailureCode: (error: unknown) => string;
  appendQueuedFollowUp: (
    queued: Record<string, Array<Record<string, unknown>>>,
    taskId: string,
    message: Record<string, unknown>,
  ) => Record<string, Array<Record<string, unknown>>>;
  makeQueuedFollowUp: (
    text: string,
    state: Record<string, unknown>,
    clientUserMessageId?: string,
    attachments?: Array<{ path: string; mediaType: string }>,
  ) => Record<string, any>;
  readQueuedFollowUps: () => Record<string, Array<Record<string, unknown>>>;
  readTurnAttachments: () => Array<{ path: string; mediaType: string }>;
  readTurnActivity: (rolloutPath: string) => Record<string, unknown>;
  remoteApprovalResponse: (
    method: string,
    params: Record<string, any>,
    decision: "approve" | "decline",
  ) => Record<string, unknown>;
  resolveDesktopTurnState: (
    rolloutPath: string,
    snapshotRuntimeStatus?: string,
  ) => {
    activeTurnId: string | null;
    decision: { snapshotRuntimeStatus: string; rolloutActiveTurnId: string | null };
  };
  taskSummary: (thread: Record<string, any>, fallbackCwd?: string) => Record<string, unknown>;
  taskRolloutPath: (taskId: string) => string;
  withQueuedFollowUpMutationLock: <T>(taskId: string, action: () => Promise<T>) => Promise<T>;
  waitForQueuedTurn: (
    rolloutPath: string,
    offset: number,
    text: string,
    matchingPredecessors?: number,
    clientUserMessageId?: string,
  ) => Promise<{ turnId: string; response: string }>;
};

test("task summaries preserve Desktop snapshot titles", () => {
  expect(taskSummary({
    id: "019fae56-598a-70b0-83dd-539cda1c7701",
    title: "Add Mac-controlled iOS theming",
    cwd: "/Users/example/dev/talkie",
    updatedAt: 456,
  })).toMatchObject({
    title: "Add Mac-controlled iOS theming",
    cwd: "/Users/example/dev/talkie",
    project: "talkie",
    updatedAt: 456,
  });
});

test("Codex turn input presents staged images as localImage items", () => {
  expect(codexTurnInput("Inspect this", [{ path: "/private/image.png", mediaType: "image/png" }]))
    .toEqual([
      { type: "text", text: "Inspect this", text_elements: [] },
      { type: "localImage", path: "/private/image.png" },
    ]);
  expect(codexTurnInput("No image")).toEqual([
    { type: "text", text: "No image", text_elements: [] },
  ]);
  expect(codexTurnInput("", [{ path: "/private/image.png", mediaType: "image/png" }]))
    .toEqual([{ type: "localImage", path: "/private/image.png" }]);
});

test("Desktop owner payloads preserve staged images for direct and queued turns", () => {
  const attachments = [{ path: "/private/image.png", mediaType: "image/png" }];

  expect(desktopFileAttachments(attachments)).toEqual([{
    label: "image.png",
    path: "/private/image.png",
    fsPath: "/private/image.png",
  }]);

  const images = desktopImageAttachments(attachments);
  expect(images).toHaveLength(1);
  expect(images[0]).toMatchObject({
    filename: "image.png",
    src: "/private/image.png",
    localPath: "/private/image.png",
    previewSrc: "file:///private/image.png",
    uploadStatus: "idle",
  });
  expect(images[0]?.id).toMatch(/^[0-9a-f-]{36}$/i);

  const queued = makeQueuedFollowUp(
    "Inspect this next",
    { cwd: "/Users/example/dev/talkie", latestCollaborationMode: null },
    "019fae56-598a-70b0-83dd-539cda1c7720",
    attachments,
  );
  expect(queued.context.imageAttachments).toHaveLength(1);
  expect(queued.context.imageAttachments[0]).toMatchObject({
    filename: "image.png",
    src: "/private/image.png",
    localPath: "/private/image.png",
  });
});

test("a missing staged image reports an actionable attachment error", () => {
  const previous = process.env.TALKIE_CODEX_ATTACHMENTS_JSON;
  process.env.TALKIE_CODEX_ATTACHMENTS_JSON = JSON.stringify([{
    path: "/definitely/missing/talkie-image.png",
    mediaType: "image/png",
  }]);
  try {
    expect(readTurnAttachments).toThrow("Reattach the image and send a new instruction");
    try {
      readTurnAttachments();
    } catch (error) {
      expect((error as { code?: string }).code).toBe("attachment-missing");
    }
  } finally {
    if (previous === undefined) delete process.env.TALKIE_CODEX_ATTACHMENTS_JSON;
    else process.env.TALKIE_CODEX_ATTACHMENTS_JSON = previous;
  }
});

test("an ended Desktop steer is a recoverable inactive-turn race", () => {
  expect(desktopSteerFailureCode(
    "Cannot steer conversation because its active turn already ended",
  )).toBe("turn-not-active");
  expect(desktopSteerFailureCode("socket disconnected")).toBe("turn-steer-failed");
});

test.each(["idle", "active", "metadata-failure"])("Desktop owner routing without snapshots: %s", async (mode) => {
  fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-desktop-owner-"));
  const threadId = "019fae56-598a-70b0-83dd-539cda1c7721";
  const submissionId = "019fae56-598a-70b0-83dd-539cda1c7722";
  const sessions = path.join(fixtureHome, "sessions", "2026", "08", "27");
  const ipcDirectory = path.join(fixtureHome, "ipc");
  const socketPath = path.join(ipcDirectory, "ipc.sock");
  const rollout = path.join(sessions, `rollout-${threadId}.jsonl`);
  const imagePath = path.join(fixtureHome, "phone-image.png");
  const appServerMarker = path.join(fixtureHome, "app-server-started");
  mkdirSync(sessions, { recursive: true, mode: 0o700 });
  mkdirSync(ipcDirectory, { recursive: true, mode: 0o700 });
  writeFileSync(rollout, mode === "active" ? `${JSON.stringify({type:"event_msg",payload:{type:"task_started",turn_id:"existing-turn"}})}\n` : "", { mode: 0o600 });
  writeFileSync(imagePath, Buffer.from("phone image"), { mode: 0o600 });

  const fakeCodex = path.join(fixtureHome, "fake-codex.cjs");
  writeFileSync(fakeCodex, `#!/usr/bin/env node
const readline = require('node:readline');
readline.createInterface({ input: process.stdin }).on('line', line => {
 const request = JSON.parse(line);
 if (!request.id) return;
 if (request.method === 'initialize') process.stdout.write(JSON.stringify({id:request.id,result:{}})+'\\n');
 else if (request.method === 'thread/read') process.stdout.write(JSON.stringify(${JSON.stringify(mode)} === 'metadata-failure' ? {id:request.id,error:{message:'metadata unavailable'}} : {id:request.id,result:{thread:{id:${JSON.stringify(threadId)},path:${JSON.stringify(rollout)},cwd:${JSON.stringify(fixtureHome)}}}})+'\\n');
 else { require('node:fs').writeFileSync(process.env.FAKE_CODEX_MARKER, request.method); process.exit(99); }
});
`);
  chmodSync(fakeCodex, 0o755);

  let ownerRequest: Record<string, any> | null = null;
  const encodeFrame = (message: Record<string, unknown>) => {
    const body = Buffer.from(JSON.stringify(message));
    const framed = Buffer.alloc(body.length + 4);
    framed.writeUInt32LE(body.length, 0);
    body.copy(framed, 4);
    return framed;
  };
  const server = createServer((socket) => {
    let buffer = Buffer.alloc(0);
    socket.on("data", (chunk) => {
      buffer = Buffer.concat([buffer, chunk]);
      while (buffer.length >= 4) {
        const length = buffer.readUInt32LE(0);
        if (buffer.length < length + 4) return;
        const message = JSON.parse(buffer.subarray(4, length + 4).toString("utf8"));
        buffer = buffer.subarray(length + 4);

        if (message.type === "request" && message.method === "initialize") {
          socket.write(encodeFrame({
            type: "response",
            requestId: message.requestId,
            resultType: "success",
            result: { clientId: "talkie-test-client" },
          }));
          continue;
        }
        if (message.type === "request" && message.method === "thread-owner-discovery") {
          socket.write(encodeFrame({
            type: "response", requestId: message.requestId, resultType: "success",
            handledByClientId: "desktop-owner", result: { supportsUntrustedAppInput: true },
          }));
          continue;
        }
        if (message.type === "request" && ["thread-follower-start-turn", "thread-follower-steer-turn"].includes(message.method)) {
          ownerRequest = message;
          socket.write(encodeFrame({
            type: "response",
            requestId: message.requestId,
            resultType: "success",
            result: { result: { turn: { id: "desktop-owner-turn" } } },
          }));
          writeFileSync(
            rollout,
            `${JSON.stringify({ type: "event_msg", payload: { type: "task_started", turn_id: mode === "active" ? "existing-turn" : "desktop-owner-turn" } })}\n`
              + `${JSON.stringify({ type: "event_msg", payload: { type: "user_message", message: "", client_id: submissionId } })}\n`
              + `${JSON.stringify({ type: "event_msg", payload: { type: "task_complete", turn_id: mode === "active" ? "existing-turn" : "desktop-owner-turn", last_agent_message: "Desktop owner received the image" } })}\n`,
            { flag: "a" },
          );
        }
      }
    });
  });
  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(socketPath, resolve);
  });

  try {
    const bridge = Bun.spawn(
      [process.execPath, path.join(import.meta.dir, "codex-desktop-bridge.cjs"), "submit", threadId, submissionId],
      {
        stdin: new TextEncoder().encode(""),
        stdout: "pipe",
        stderr: "pipe",
        env: {
          ...process.env,
          CODEX_HOME: fixtureHome,
          TALKIE_CODEX_EXECUTABLE: fakeCodex,
          TALKIE_CODEX_ATTACHMENTS_JSON: JSON.stringify([{
            path: imagePath,
            mediaType: "image/png",
          }]),
          FAKE_CODEX_MARKER: appServerMarker,
        },
      },
    );
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(bridge.stdout).text(),
      new Response(bridge.stderr).text(),
      bridge.exited,
    ]);

    expect(stderr).toBe("");
    expect(existsSync(appServerMarker)).toBe(false);
    if (mode === "metadata-failure") {
      expect(exitCode).toBe(1);
      expect(JSON.parse(stdout.trim())).toMatchObject({ok:false,code:"desktop-owner-metadata-failed"});
      expect(ownerRequest).toBeNull();
      return;
    }
    expect(exitCode).toBe(0);
    if (mode === "active") {
      expect(ownerRequest?.method).toBe("thread-follower-steer-turn");
      expect(ownerRequest?.targetClientId).toBe("desktop-owner");
      expect(ownerRequest?.params.restoreMessage.cwd).toBe(fixtureHome);
      expect(ownerRequest?.params.clientUserMessageId).toBe(submissionId);
      expect(JSON.parse(stdout.trim().split("\n").at(-1)!)).toMatchObject({ok:true,delivery:"steered-active-turn"});
      return;
    }
    expect(stdout.trim().split("\n").map((line) => JSON.parse(line)).at(-1)).toMatchObject({
      ok: true,
      delivery: "started-turn",
      response: "Desktop owner received the image",
    });
    expect(ownerRequest?.version).toBe(2);
    expect(ownerRequest?.targetClientId).toBe("desktop-owner");
    expect(ownerRequest?.params.turnStart.request).toMatchObject({
      threadId,
      clientUserMessageId: submissionId,
      input: [
        { type: "localImage", path: imagePath },
      ],
    });
    expect(ownerRequest?.params.turnStart.context).toMatchObject({
      inheritThreadSettings: true,
      attachments: [{ label: "phone-image.png", path: imagePath, fsPath: imagePath }],
    });
  } finally {
    await new Promise<void>((resolve) => server.close(() => resolve()));
  }
});

test("remote approval responses preserve Codex decision contracts", () => {
  expect(remoteApprovalResponse(
    "item/commandExecution/requestApproval",
    {},
    "approve",
  )).toEqual({ result: { decision: "accept" } });
  expect(remoteApprovalResponse(
    "item/fileChange/requestApproval",
    {},
    "decline",
  )).toEqual({ result: { decision: "decline" } });
  expect(remoteApprovalResponse(
    "item/permissions/requestApproval",
    { permissions: { network: { enabled: true }, fileSystem: null } },
    "approve",
  )).toEqual({
    result: {
      permissions: { network: { enabled: true } },
      scope: "turn",
    },
  });
  expect(remoteApprovalResponse(
    "execCommandApproval",
    {},
    "decline",
  )).toEqual({ result: { decision: "denied" } });
});

const originalCodexHome = process.env.CODEX_HOME;
const originalCodexExecutable = process.env.TALKIE_CODEX_EXECUTABLE;
let fixtureHome: string | undefined;

afterEach(() => {
  if (originalCodexHome === undefined) delete process.env.CODEX_HOME;
  else process.env.CODEX_HOME = originalCodexHome;
  if (originalCodexExecutable === undefined) delete process.env.TALKIE_CODEX_EXECUTABLE;
  else process.env.TALKIE_CODEX_EXECUTABLE = originalCodexExecutable;
  if (fixtureHome) rmSync(fixtureHome, { recursive: true, force: true });
  fixtureHome = undefined;
});

describe.serial("Codex app-server fallback", () => {
  test.each([false, true])("validates with a metadata-only read, stalled Desktop: %s", async (stalledDesktop) => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-app-server-validate-"));
    const threadId = "019fae56-598a-70b0-83dd-539cda1c7702";
    const sessions = path.join(fixtureHome, "sessions", "2026", "07", "29");
    mkdirSync(sessions, { recursive: true });
    const rollout = path.join(sessions, `rollout-${threadId}.jsonl`);
    writeFileSync(rollout, "");

    const executable = path.join(fixtureHome, "fake-codex.cjs");
    writeFileSync(executable, `#!/usr/bin/env node
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
const send = (value) => process.stdout.write(JSON.stringify(value) + '\\n');
rl.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === undefined) return;
  if (message.method === 'initialize') return send({ id: message.id, result: {} });
  if (message.method === 'thread/resume') return send({ id: message.id, error: { message: 'already has an active writer' } });
  if (message.method === 'thread/read' && message.params.includeTurns === false) return send({
    id: message.id,
    result: { thread: {
      id: message.params.threadId,
      path: process.env.FAKE_CODEX_ROLLOUT,
      cwd: process.env.CODEX_HOME,
      name: 'Fix Talkie Server',
      preview: 'Make the status document readable again',
      updatedAt: 456,
      gitInfo: { branch: 'main', originUrl: 'https://github.com/arach/talkie.git' },
      status: { type: 'idle' },
      turns: [],
    } },
  });
});
`);
    chmodSync(executable, 0o755);

    // An installed Desktop can accept IPC initialization yet never answer
    // owner discovery. Read-only validation must not contact it at all.
    let desktopConnections = 0;
    const sockets = new Set<import("node:net").Socket>();
    const server = createServer((socket) => {
      desktopConnections += 1;
      sockets.add(socket);
      socket.on("close", () => sockets.delete(socket));
      socket.on("data", (chunk) => {
        if (chunk.length < 4) return;
        const message = JSON.parse(chunk.subarray(4).toString("utf8"));
        if (message.method !== "initialize") return;
        const body = Buffer.from(JSON.stringify({
          type: "response", requestId: message.requestId,
          resultType: "success", result: { clientId: "stalled-desktop" },
        }));
        const frame = Buffer.alloc(body.length + 4);
        frame.writeUInt32LE(body.length, 0);
        body.copy(frame, 4);
        socket.write(frame);
      });
    });
    if (stalledDesktop) {
      const ipc = path.join(fixtureHome, "ipc");
      mkdirSync(ipc, { mode: 0o700 });
      await new Promise<void>((resolve) => server.listen(path.join(ipc, "ipc.sock"), resolve));
      chmodSync(path.join(ipc, "ipc.sock"), 0o600);
    }

    try {
      const bridge = Bun.spawn(
        [process.execPath, path.join(import.meta.dir, "codex-desktop-bridge.cjs"), "validate", threadId],
        {
          stdout: "pipe",
          stderr: "pipe",
          env: {
            ...process.env,
            CODEX_HOME: fixtureHome,
            TALKIE_CODEX_EXECUTABLE: executable,
            FAKE_CODEX_ROLLOUT: rollout,
          },
        },
      );
      const [stdout, stderr, exitCode] = await Promise.all([
        new Response(bridge.stdout).text(),
        new Response(bridge.stderr).text(),
        bridge.exited,
      ]);

      expect(stderr).toBe("");
      expect(exitCode).toBe(0);
      expect(desktopConnections).toBe(0);
      expect(JSON.parse(stdout.trim())).toEqual({
        ok: true,
        task: {
          id: threadId,
          title: "Fix Talkie Server",
          preview: "Make the status document readable again",
          cwd: fixtureHome,
          project: "talkie",
          gitBranch: "main",
          gitOriginURL: "https://github.com/arach/talkie.git",
          updatedAt: 456,
        },
      });
    } finally {
      for (const socket of sockets) socket.destroy();
      if (stalledDesktop) await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  });

  test("reports a missing exact thread as stale instead of an owner failure", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-app-server-stale-"));
    const threadId = "019fae56-598a-70b0-83dd-539cda1c7703";
    const submissionId = "019fae56-598a-70b0-83dd-539cda1c7704";
    const executable = path.join(fixtureHome, "fake-codex.cjs");
    writeFileSync(executable, `#!/usr/bin/env node
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
const send = (value) => process.stdout.write(JSON.stringify(value) + '\\n');
rl.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === undefined) return;
  if (message.method === 'initialize') return send({ id: message.id, result: {} });
  if (message.method === 'thread/resume') return send({
    id: message.id,
    error: { code: 'thread_not_found', message: 'Thread not found' },
  });
});
`);
    chmodSync(executable, 0o755);

    const bridge = Bun.spawn(
      [process.execPath, path.join(import.meta.dir, "codex-desktop-bridge.cjs"), "submit", threadId, submissionId],
      {
        stdin: new TextEncoder().encode("This lane is stale"),
        stdout: "pipe",
        stderr: "pipe",
        env: {
          ...process.env,
          CODEX_HOME: fixtureHome,
          TALKIE_CODEX_EXECUTABLE: executable,
        },
      },
    );
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(bridge.stdout).text(),
      new Response(bridge.stderr).text(),
      bridge.exited,
    ]);

    expect(stderr).toBe("");
    expect(exitCode).toBe(1);
    expect(JSON.parse(stdout.trim())).toMatchObject({
      ok: false,
      code: "stale-thread",
      error: "Thread not found",
    });
  });

  test("starts an idle turn in the exact task with the caller submission id", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-app-server-"));
    const threadId = "019fae56-598a-70b0-83dd-539cda1c7704";
    const submissionId = "019fae56-598a-70b0-83dd-539cda1c7705";
    const sessions = path.join(fixtureHome, "sessions", "2026", "07", "29");
    mkdirSync(sessions, { recursive: true });
    const rollout = path.join(sessions, `rollout-${threadId}.jsonl`);
    const requestLog = path.join(fixtureHome, "request.json");
    writeFileSync(rollout, "");

    const executable = path.join(fixtureHome, "fake-codex.cjs");
    writeFileSync(executable, `#!/usr/bin/env node
const fs = require('node:fs');
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
const send = (value) => process.stdout.write(JSON.stringify(value) + '\\n');
rl.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === undefined) return;
  if (message.method === 'initialize') return send({ id: message.id, result: {} });
  if (message.method === 'thread/resume') return send({
    id: message.id,
    result: { thread: { id: message.params.threadId, path: process.env.FAKE_CODEX_ROLLOUT, status: { type: 'idle' }, turns: [] } },
  });
  if (message.method === 'turn/start') {
    fs.writeFileSync(process.env.FAKE_CODEX_REQUEST_LOG, JSON.stringify(message.params));
    send({ id: message.id, result: { turn: { id: 'turn-from-talkie' } } });
    fs.appendFileSync(process.env.FAKE_CODEX_ROLLOUT,
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_started', turn_id: 'turn-from-talkie' } }) + '\\n' +
      JSON.stringify({ type: 'event_msg', payload: { type: 'user_message', message: message.params.input[0].text, client_id: message.params.clientUserMessageId } }) + '\\n' +
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_complete', turn_id: 'turn-from-talkie', last_agent_message: 'Exact task completed' } }) + '\\n');
  }
});
`);
    chmodSync(executable, 0o755);

    const bridge = Bun.spawn(
      [process.execPath, path.join(import.meta.dir, "codex-desktop-bridge.cjs"), "submit", threadId, submissionId],
      {
        stdin: new TextEncoder().encode("Run this exact task"),
        stdout: "pipe",
        stderr: "pipe",
        env: {
          ...process.env,
          CODEX_HOME: fixtureHome,
          TALKIE_CODEX_EXECUTABLE: executable,
          FAKE_CODEX_ROLLOUT: rollout,
          FAKE_CODEX_REQUEST_LOG: requestLog,
        },
      },
    );
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(bridge.stdout).text(),
      new Response(bridge.stderr).text(),
      bridge.exited,
    ]);

    expect(stderr).toBe("");
    expect(exitCode).toBe(0);
    const envelopes = stdout.trim().split("\n").map((line) => JSON.parse(line));
    expect(envelopes[0]).toMatchObject({ ok: true, phase: "accepted", delivery: "started-turn" });
    expect(envelopes.at(-1)).toMatchObject({
      ok: true,
      threadId,
      turnId: "turn-from-talkie",
      delivery: "started-turn",
      response: "Exact task completed",
    });
    expect(JSON.parse(readFileSync(requestLog, "utf8"))).toMatchObject({
      threadId,
      clientUserMessageId: submissionId,
    });
  });

  test("ends a fresh submission when app-server reports an interrupted turn", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-app-server-interrupted-"));
    const threadId = "019fae56-598a-70b0-83dd-539cda1c7712";
    const submissionId = "019fae56-598a-70b0-83dd-539cda1c7713";
    const sessions = path.join(fixtureHome, "sessions", "2026", "07", "29");
    mkdirSync(sessions, { recursive: true });
    const rollout = path.join(sessions, `rollout-${threadId}.jsonl`);
    writeFileSync(rollout, "");
    const database = new Database(path.join(fixtureHome, "state_5.sqlite"));
    database.exec("CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT NOT NULL)");
    database.query("INSERT INTO threads (id, rollout_path) VALUES (?, ?)").run(threadId, rollout);
    database.close();

    const executable = path.join(fixtureHome, "fake-codex.cjs");
    writeFileSync(executable, `#!/usr/bin/env node
const fs = require('node:fs');
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
const send = (value) => process.stdout.write(JSON.stringify(value) + '\\n');
rl.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === undefined) return;
  if (message.method === 'initialize') return send({ id: message.id, result: {} });
  if (message.method === 'thread/start') return send({ id: message.id, result: { thread: {
    id: process.env.FAKE_CODEX_THREAD_ID,
    cwd: message.params.cwd,
    preview: '',
    createdAt: 123,
  } } });
  if (message.method === 'turn/start') {
    send({ id: message.id, result: { turn: { id: 'interrupted-turn' } } });
    fs.appendFileSync(process.env.FAKE_CODEX_ROLLOUT,
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_started', turn_id: 'interrupted-turn' } }) + '\\n' +
      JSON.stringify({ type: 'event_msg', payload: { type: 'user_message', message: message.params.input[0].text, client_id: message.params.clientUserMessageId } }) + '\\n');
    setTimeout(() => send({
      method: 'turn/completed',
      params: {
        threadId: process.env.FAKE_CODEX_THREAD_ID,
        turn: { id: 'interrupted-turn', status: 'interrupted', error: null },
      },
    }), 20);
  }
});
`);
    chmodSync(executable, 0o755);

    const bridge = Bun.spawn(
      [
        process.execPath,
        path.join(import.meta.dir, "codex-desktop-bridge.cjs"),
        "create-submit",
        fixtureHome,
        submissionId,
      ],
      {
        stdin: new TextEncoder().encode("Start, then interrupt this task"),
        stdout: "pipe",
        stderr: "pipe",
        env: {
          ...process.env,
          CODEX_HOME: fixtureHome,
          TALKIE_CODEX_EXECUTABLE: executable,
          TALKIE_CODEX_DISABLE_DESKTOP_REVEAL: "1",
          FAKE_CODEX_THREAD_ID: threadId,
          FAKE_CODEX_ROLLOUT: rollout,
        },
      },
    );
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(bridge.stdout).text(),
      new Response(bridge.stderr).text(),
      bridge.exited,
    ]);

    expect(stderr).toBe("");
    expect(exitCode).toBe(1);
    const envelopes = stdout.trim().split("\n").map((line) => JSON.parse(line));
    expect(envelopes[0]).toMatchObject({ ok: true, phase: "created", threadId });
    expect(envelopes[1]).toMatchObject({
      ok: true,
      phase: "accepted",
      threadId,
      turnId: "interrupted-turn",
    });
    expect(envelopes.at(-1)).toEqual({
      ok: false,
      code: "turn-interrupted",
      error: "The Codex turn was interrupted before it completed.",
    });
  });

  test("recovers an already interrupted durable submission without replaying it", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-app-server-recover-interrupted-"));
    const threadId = "019fae56-598a-70b0-83dd-539cda1c7714";
    const submissionId = "019fae56-598a-70b0-83dd-539cda1c7715";
    const sessions = path.join(fixtureHome, "sessions", "2026", "07", "29");
    mkdirSync(sessions, { recursive: true });
    const rollout = path.join(sessions, `rollout-${threadId}.jsonl`);
    const requestLog = path.join(fixtureHome, "requests.log");
    writeFileSync(
      rollout,
      [
        { type: "event_msg", payload: { type: "task_started", turn_id: "interrupted-turn" } },
        {
          type: "event_msg",
          payload: {
            type: "user_message",
            message: "Recover this interrupted task",
            client_id: submissionId,
          },
        },
      ].map((record) => JSON.stringify(record)).join("\n") + "\n",
    );

    const executable = path.join(fixtureHome, "fake-codex.cjs");
    writeFileSync(executable, `#!/usr/bin/env node
const fs = require('node:fs');
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
const send = (value) => process.stdout.write(JSON.stringify(value) + '\\n');
rl.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === undefined) return;
  if (message.method === 'initialize') return send({ id: message.id, result: {} });
  if (message.method === 'thread/resume') return send({
    id: message.id,
    result: { thread: {
      id: message.params.threadId,
      path: process.env.FAKE_CODEX_ROLLOUT,
      status: { type: 'idle' },
      turns: [{ id: 'interrupted-turn', status: 'interrupted', error: null }],
    } },
  });
  fs.appendFileSync(process.env.FAKE_CODEX_REQUEST_LOG, message.method + '\\n');
  send({ id: message.id, error: { message: 'unexpected replay' } });
});
`);
    chmodSync(executable, 0o755);

    const bridge = Bun.spawn(
      [
        process.execPath,
        path.join(import.meta.dir, "codex-desktop-bridge.cjs"),
        "submit",
        threadId,
        submissionId,
        "started-turn",
      ],
      {
        stdin: new TextEncoder().encode("Recover this interrupted task"),
        stdout: "pipe",
        stderr: "pipe",
        env: {
          ...process.env,
          CODEX_HOME: fixtureHome,
          TALKIE_CODEX_EXECUTABLE: executable,
          FAKE_CODEX_ROLLOUT: rollout,
          FAKE_CODEX_REQUEST_LOG: requestLog,
        },
      },
    );
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(bridge.stdout).text(),
      new Response(bridge.stderr).text(),
      bridge.exited,
    ]);

    expect(stderr).toBe("");
    expect(exitCode).toBe(1);
    expect(existsSync(requestLog)).toBe(false);
    const envelopes = stdout.trim().split("\n").map((line) => JSON.parse(line));
    expect(envelopes[0]).toMatchObject({
      ok: true,
      phase: "accepted",
      threadId,
      turnId: "interrupted-turn",
    });
    expect(envelopes.at(-1)).toEqual({
      ok: false,
      code: "turn-interrupted",
      error: "The Codex turn was interrupted before it completed.",
    });
  });

  test("reconciles a durable submission already completed by Codex without replaying it", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-app-server-reconcile-"));
    const threadId = "019fae56-598a-70b0-83dd-539cda1c7708";
    const submissionId = "019fae56-598a-70b0-83dd-539cda1c7709";
    const sessions = path.join(fixtureHome, "sessions", "2026", "07", "29");
    mkdirSync(sessions, { recursive: true });
    const rollout = path.join(sessions, `rollout-${threadId}.jsonl`);
    const requestLog = path.join(fixtureHome, "requests.log");
    writeFileSync(
      rollout,
      [
        { type: "event_msg", payload: { type: "task_started", turn_id: "existing-talkie-turn" } },
        {
          type: "event_msg",
          payload: {
            type: "user_message",
            message: "Do not replay this",
            client_id: "desktop-generated-client-id",
          },
        },
        {
          type: "event_msg",
          payload: {
            type: "task_complete",
            turn_id: "existing-talkie-turn",
            last_agent_message: "Recovered exactly once",
          },
        },
      ].map((record) => JSON.stringify(record)).join("\n") + "\n",
    );

    const executable = path.join(fixtureHome, "fake-codex.cjs");
    writeFileSync(executable, `#!/usr/bin/env node
const fs = require('node:fs');
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
const send = (value) => process.stdout.write(JSON.stringify(value) + '\\n');
rl.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === undefined) return;
  if (message.method === 'initialize') return send({ id: message.id, result: {} });
  if (message.method === 'thread/resume') return send({
    id: message.id,
    result: { thread: { id: message.params.threadId, path: process.env.FAKE_CODEX_ROLLOUT, status: { type: 'idle' }, turns: [] } },
  });
  fs.appendFileSync(process.env.FAKE_CODEX_REQUEST_LOG, message.method + '\\n');
  send({ id: message.id, error: { message: 'unexpected replay' } });
});
`);
    chmodSync(executable, 0o755);

    const bridge = Bun.spawn(
      [
        process.execPath,
        path.join(import.meta.dir, "codex-desktop-bridge.cjs"),
        "queue",
        threadId,
        submissionId,
        "queued-turn",
      ],
      {
        stdin: new TextEncoder().encode("Do not replay this"),
        stdout: "pipe",
        stderr: "pipe",
        env: {
          ...process.env,
          CODEX_HOME: fixtureHome,
          TALKIE_CODEX_EXECUTABLE: executable,
          FAKE_CODEX_ROLLOUT: rollout,
          FAKE_CODEX_REQUEST_LOG: requestLog,
        },
      },
    );
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(bridge.stdout).text(),
      new Response(bridge.stderr).text(),
      bridge.exited,
    ]);

    expect(stderr).toBe("");
    expect(exitCode).toBe(0);
    expect(existsSync(requestLog)).toBe(false);
    const envelopes = stdout.trim().split("\n").map((line) => JSON.parse(line));
    expect(envelopes[0]).toMatchObject({
      ok: true,
      phase: "accepted",
      turnId: "existing-talkie-turn",
      delivery: "queued-turn",
    });
    expect(envelopes.at(-1)).toMatchObject({
      ok: true,
      turnId: "existing-talkie-turn",
      delivery: "queued-turn",
      response: "Recovered exactly once",
    });
  });

  test("queues behind an active app-server turn and then starts the same task", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-app-server-queue-"));
    const threadId = "019fae56-598a-70b0-83dd-539cda1c7706";
    const submissionId = "019fae56-598a-70b0-83dd-539cda1c7707";
    const sessions = path.join(fixtureHome, "sessions", "2026", "07", "29");
    mkdirSync(sessions, { recursive: true });
    const rollout = path.join(sessions, `rollout-${threadId}.jsonl`);
    writeFileSync(
      rollout,
      JSON.stringify({ type: "event_msg", payload: { type: "task_started", turn_id: "existing-turn" } }) + "\n",
    );

    const executable = path.join(fixtureHome, "fake-codex.cjs");
    writeFileSync(executable, `#!/usr/bin/env node
const fs = require('node:fs');
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
const send = (value) => process.stdout.write(JSON.stringify(value) + '\\n');
let resumeCount = 0;
rl.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === undefined) return;
  if (message.method === 'initialize') return send({ id: message.id, result: {} });
  if (message.method === 'thread/resume') {
    resumeCount += 1;
    const active = resumeCount === 1;
    send({ id: message.id, result: { thread: {
      id: message.params.threadId,
      path: process.env.FAKE_CODEX_ROLLOUT,
      status: { type: active ? 'active' : 'idle' },
      turns: active ? [{ id: 'existing-turn', status: 'inProgress' }] : [],
    } } });
    if (active) setTimeout(() => fs.appendFileSync(process.env.FAKE_CODEX_ROLLOUT,
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_complete', turn_id: 'existing-turn', last_agent_message: 'Existing done' } }) + '\\n'), 20);
    return;
  }
  if (message.method === 'turn/start') {
    send({ id: message.id, result: { turn: { id: 'queued-turn-id' } } });
    fs.appendFileSync(process.env.FAKE_CODEX_ROLLOUT,
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_started', turn_id: 'queued-turn-id' } }) + '\\n' +
      JSON.stringify({ type: 'event_msg', payload: { type: 'user_message', message: message.params.input[0].text, client_id: message.params.clientUserMessageId } }) + '\\n' +
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_complete', turn_id: 'queued-turn-id', last_agent_message: 'Queued task completed' } }) + '\\n');
  }
});
`);
    chmodSync(executable, 0o755);

    const bridge = Bun.spawn(
      [process.execPath, path.join(import.meta.dir, "codex-desktop-bridge.cjs"), "queue", threadId, submissionId],
      {
        stdin: new TextEncoder().encode("Wait, then run here"),
        stdout: "pipe",
        stderr: "pipe",
        env: {
          ...process.env,
          CODEX_HOME: fixtureHome,
          TALKIE_CODEX_EXECUTABLE: executable,
          FAKE_CODEX_ROLLOUT: rollout,
        },
      },
    );
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(bridge.stdout).text(),
      new Response(bridge.stderr).text(),
      bridge.exited,
    ]);

    expect(stderr).toBe("");
    expect(exitCode).toBe(0);
    const envelopes = stdout.trim().split("\n").map((line) => JSON.parse(line));
    expect(envelopes[0]).toMatchObject({ ok: true, phase: "accepted", delivery: "queued-turn" });
    expect(envelopes.at(-1)).toMatchObject({
      ok: true,
      threadId,
      turnId: "queued-turn-id",
      delivery: "queued-turn",
      response: "Queued task completed",
    });
  });
});

describe.serial("Codex task creation and pagination", () => {
  test("creates the task and starts its first turn in one app-server lifetime", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-create-submit-"));
    const threadId = "019fae56-598a-70b0-83dd-539cda1c7710";
    const submissionId = "019fae56-598a-70b0-83dd-539cda1c7711";
    const sessions = path.join(fixtureHome, "sessions", "2026", "07", "29");
    mkdirSync(sessions, { recursive: true });
    const rollout = path.join(sessions, `rollout-${threadId}.jsonl`);
    const requestLog = path.join(fixtureHome, "requests.json");
    const openLog = path.join(fixtureHome, "open.json");
    writeFileSync(rollout, "");
    const database = new Database(path.join(fixtureHome, "state_5.sqlite"));
    database.exec("CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT NOT NULL)");
    database.query("INSERT INTO threads (id, rollout_path) VALUES (?, ?)").run(threadId, rollout);
    database.close();

    const executable = path.join(fixtureHome, "fake-codex.cjs");
    writeFileSync(executable, `#!/usr/bin/env node
const fs = require('node:fs');
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
const requests = [];
const send = (value) => process.stdout.write(JSON.stringify(value) + '\\n');
rl.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === undefined) return;
  if (message.method === 'initialize') return send({ id: message.id, result: {} });
  requests.push({ method: message.method, params: message.params });
  fs.writeFileSync(process.env.FAKE_CODEX_REQUEST_LOG, JSON.stringify(requests));
  if (message.method === 'thread/start') return send({ id: message.id, result: { thread: {
    id: process.env.FAKE_CODEX_THREAD_ID,
    cwd: message.params.cwd,
    preview: '',
    createdAt: 123,
  } } });
  if (message.method === 'turn/start') {
    send({ id: message.id, result: { turn: { id: 'first-turn' } } });
    fs.appendFileSync(process.env.FAKE_CODEX_ROLLOUT,
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_started', turn_id: 'first-turn' } }) + '\\n' +
      JSON.stringify({ type: 'event_msg', payload: { type: 'user_message', message: message.params.input[0].text, client_id: message.params.clientUserMessageId } }) + '\\n' +
      JSON.stringify({ type: 'event_msg', payload: { type: 'task_complete', turn_id: 'first-turn', last_agent_message: 'Fresh task completed' } }) + '\\n');
  }
});
`);
    chmodSync(executable, 0o755);

    const openExecutable = path.join(fixtureHome, "fake-open.cjs");
    writeFileSync(openExecutable, `#!/usr/bin/env node
const fs = require('node:fs');
fs.writeFileSync(process.env.FAKE_CODEX_OPEN_LOG, JSON.stringify(process.argv.slice(2)));
`);
    chmodSync(openExecutable, 0o755);

    const bridge = Bun.spawn(
      [
        process.execPath,
        path.join(import.meta.dir, "codex-desktop-bridge.cjs"),
        "create-submit",
        fixtureHome,
        submissionId,
      ],
      {
        stdin: new TextEncoder().encode("Start this fresh task"),
        stdout: "pipe",
        stderr: "pipe",
        env: {
          ...process.env,
          CODEX_HOME: fixtureHome,
          TALKIE_CODEX_EXECUTABLE: executable,
          FAKE_CODEX_THREAD_ID: threadId,
          FAKE_CODEX_ROLLOUT: rollout,
          FAKE_CODEX_REQUEST_LOG: requestLog,
          FAKE_CODEX_OPEN_LOG: openLog,
          TALKIE_CODEX_OPEN_EXECUTABLE: openExecutable,
        },
      },
    );
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(bridge.stdout).text(),
      new Response(bridge.stderr).text(),
      bridge.exited,
    ]);

    expect(stderr).toBe("");
    expect(exitCode).toBe(0);
    const envelopes = stdout.trim().split("\n").map((line) => JSON.parse(line));
    expect(envelopes[0]).toMatchObject({
      ok: true,
      phase: "created",
      threadId,
      task: { id: threadId, cwd: fixtureHome },
    });
    expect(envelopes[1]).toMatchObject({
      ok: true,
      phase: "accepted",
      threadId,
      turnId: "first-turn",
      delivery: "started-turn",
      task: { id: threadId, cwd: fixtureHome },
    });
    expect(envelopes.at(-1)).toMatchObject({
      ok: true,
      threadId,
      turnId: "first-turn",
      delivery: "started-turn",
      response: "Fresh task completed",
    });
    expect(JSON.parse(readFileSync(requestLog, "utf8"))).toEqual([
      { method: "thread/start", params: { cwd: fixtureHome } },
      {
        method: "turn/start",
        params: {
          threadId,
          input: [{ type: "text", text: "Start this fresh task", text_elements: [] }],
          clientUserMessageId: submissionId,
        },
      },
    ]);
    for (let attempt = 0; attempt < 50 && !existsSync(openLog); attempt += 1) {
      await Bun.sleep(10);
    }
    expect(JSON.parse(readFileSync(openLog, "utf8"))).toEqual([
      "-g",
      `codex://threads/${threadId}`,
    ]);
  });

  test("creates a task with cwd and no Codex configuration overrides", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-create-"));
    const requestLog = path.join(fixtureHome, "request.json");
    const executable = path.join(fixtureHome, "fake-codex.cjs");
    writeFileSync(executable, `#!/usr/bin/env node
const fs = require('node:fs');
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
const send = (value) => process.stdout.write(JSON.stringify(value) + '\\n');
rl.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === undefined) return;
  if (message.method === 'initialize') return send({ id: message.id, result: {} });
  if (message.method === 'thread/start') {
    fs.writeFileSync(process.env.FAKE_CODEX_REQUEST_LOG, JSON.stringify(message.params));
    return send({ id: message.id, result: { thread: {
      id: 'created-task',
      cwd: message.params.cwd,
      preview: '',
      createdAt: 123,
      gitInfo: { branch: 'master', originUrl: 'https://github.com/arach/talkie.git' },
    } } });
  }
});
`);
    chmodSync(executable, 0o755);

    const bridge = Bun.spawn(
      [process.execPath, path.join(import.meta.dir, "codex-desktop-bridge.cjs"), "create", fixtureHome],
      {
        stdout: "pipe",
        stderr: "pipe",
        env: {
          ...process.env,
          CODEX_HOME: fixtureHome,
          TALKIE_CODEX_EXECUTABLE: executable,
          FAKE_CODEX_REQUEST_LOG: requestLog,
        },
      },
    );
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(bridge.stdout).text(),
      new Response(bridge.stderr).text(),
      bridge.exited,
    ]);

    expect(stderr).toBe("");
    expect(exitCode).toBe(0);
    expect(JSON.parse(readFileSync(requestLog, "utf8"))).toEqual({ cwd: fixtureHome });
    expect(JSON.parse(stdout.trim())).toEqual({
      ok: true,
      task: {
        id: "created-task",
        title: "New task",
        preview: "",
        cwd: fixtureHome,
        project: "talkie",
        gitBranch: "master",
        gitOriginURL: "https://github.com/arach/talkie.git",
        updatedAt: 123,
      },
    });
  });

  test("passes opaque cursors and skips internal-only pages without losing the next page", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-list-"));
    const requestLog = path.join(fixtureHome, "requests.jsonl");
    const executable = path.join(fixtureHome, "fake-codex.cjs");
    writeFileSync(executable, `#!/usr/bin/env node
const fs = require('node:fs');
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
const send = (value) => process.stdout.write(JSON.stringify(value) + '\\n');
rl.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === undefined) return;
  if (message.method === 'initialize') return send({ id: message.id, result: {} });
  if (message.method !== 'thread/list') return;
  fs.appendFileSync(process.env.FAKE_CODEX_REQUEST_LOG, JSON.stringify(message.params) + '\\n');
  if (!message.params.cursor) return send({ id: message.id, result: {
    data: [{ id: 'delegated', preview: '<codex_delegation>internal</codex_delegation>', cwd: '/tmp' }],
    nextCursor: 'opaque-page-2',
  } });
  return send({ id: message.id, result: {
    data: [{
      id: 'user-task', name: 'Ship it', preview: 'Finish the feature',
      cwd: '/Users/example/dev/talkie', updatedAt: 456,
      gitInfo: { branch: 'master', originUrl: 'https://github.com/arach/talkie.git' },
    }],
    nextCursor: 'opaque-page-3',
  } });
});
`);
    chmodSync(executable, 0o755);

    const bridge = Bun.spawn(
      [process.execPath, path.join(import.meta.dir, "codex-desktop-bridge.cjs"), "list", "2"],
      {
        stdout: "pipe",
        stderr: "pipe",
        env: {
          ...process.env,
          CODEX_HOME: fixtureHome,
          TALKIE_CODEX_EXECUTABLE: executable,
          FAKE_CODEX_REQUEST_LOG: requestLog,
        },
      },
    );
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(bridge.stdout).text(),
      new Response(bridge.stderr).text(),
      bridge.exited,
    ]);

    expect(stderr).toBe("");
    expect(exitCode).toBe(0);
    const requests = readFileSync(requestLog, "utf8").trim().split("\n").map(JSON.parse);
    expect(requests).toEqual([
      {
        limit: 2,
        sortKey: "recency_at",
        sortDirection: "desc",
        sourceKinds: ["cli", "vscode", "appServer"],
        useStateDbOnly: true,
      },
      {
        limit: 2,
        sortKey: "recency_at",
        sortDirection: "desc",
        sourceKinds: ["cli", "vscode", "appServer"],
        useStateDbOnly: true,
        cursor: "opaque-page-2",
      },
    ]);
    expect(JSON.parse(stdout.trim())).toMatchObject({
      ok: true,
      tasks: [{ id: "user-task", title: "Ship it", project: "talkie" }],
      nextCursor: "opaque-page-3",
    });
  });
});

describe.serial("Codex task catalog", () => {
  test("returns only public commentary and technical completion signals", () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-activity-"));
    const taskId = "019fa94d-8b11-7030-a252-5debffd976ae";
    const sessions = path.join(fixtureHome, "sessions", "2026", "07", "28");
    mkdirSync(sessions, { recursive: true });
    process.env.CODEX_HOME = fixtureHome;
    const rollout = path.join(sessions, `rollout-${taskId}.jsonl`);
    writeFileSync(rollout, [
      { type: "event_msg", timestamp: "2026-07-28T10:00:00Z", payload: { type: "task_started", turn_id: "turn-1" } },
      { type: "response_item", timestamp: "2026-07-28T10:00:00Z", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "Please fix the host signal." }] } },
      { type: "response_item", timestamp: "2026-07-28T10:00:00Z", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "<environment_context>private metadata</environment_context>" }] } },
      { type: "response_item", payload: { type: "reasoning", summary: "private" } },
      { type: "event_msg", timestamp: "2026-07-28T10:00:01Z", payload: { type: "agent_reasoning", text: "private" } },
      { type: "event_msg", timestamp: "2026-07-28T10:00:02Z", payload: { type: "agent_message", phase: "commentary", message: "Tracing the host signal." } },
      { type: "event_msg", timestamp: "2026-07-28T10:00:03Z", payload: { type: "patch_apply_end", turn_id: "turn-1", success: true } },
      { type: "event_msg", timestamp: "2026-07-28T10:00:04Z", payload: { type: "agent_message", phase: "final_answer", message: "The host signal is fixed." } },
      { type: "event_msg", timestamp: "2026-07-28T10:00:05Z", payload: { type: "task_complete", turn_id: "turn-1", last_agent_message: "The host signal is fixed.", duration_ms: 5_000 } },
      { type: "event_msg", timestamp: "2026-07-28T10:01:00Z", payload: { type: "task_started", turn_id: "turn-2" } },
      { type: "event_msg", timestamp: "2026-07-28T10:01:01Z", payload: { type: "agent_message", phase: "commentary", message: "Verifying the phone." } },
    ].map(JSON.stringify).join("\n") + "\n");

    const database = new Database(path.join(fixtureHome, "state_5.sqlite"), { create: true });
    database.exec("CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT NOT NULL);");
    database.prepare("INSERT INTO threads VALUES (?, ?)").run(taskId, rollout);
    database.close();

    expect(taskRolloutPath(taskId)).toBe(rollout);
    expect(readTurnActivity(rollout)).toEqual({
      ok: true,
      active: true,
      turnId: "turn-2",
      updates: [
        {
          id: "2026-07-28T10:01:01Z-1",
          kind: "commentary",
          text: "Verifying the phone.",
          timestamp: "2026-07-28T10:01:01Z",
        },
      ],
      history: [
        {
          id: "turn-1",
          status: "completed",
          startedAt: "2026-07-28T10:00:00Z",
          completedAt: "2026-07-28T10:00:05Z",
          durationMs: 5_000,
          instructions: ["Please fix the host signal."],
          updates: [
            {
              id: "2026-07-28T10:00:02Z-1",
              kind: "commentary",
              text: "Tracing the host signal.",
              timestamp: "2026-07-28T10:00:02Z",
            },
            {
              id: "2026-07-28T10:00:03Z-2",
              kind: "tool",
              text: "PATCH APPLIED",
              timestamp: "2026-07-28T10:00:03Z",
            },
          ],
          response: "The host signal is fixed.",
        },
      ],
    });
    expect(JSON.stringify(readTurnActivity(rollout))).not.toContain("private");
    expect(JSON.stringify(readTurnActivity(rollout))).not.toContain("environment_context");
  });
});

describe.serial("Codex Desktop queued follow-ups", () => {
  test("serializes native queue state mutations for one task", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-queue-lock-"));
    process.env.CODEX_HOME = fixtureHome;
    const order: string[] = [];

    await Promise.all([
      withQueuedFollowUpMutationLock("task-1", async () => {
        order.push("first-start");
        await Bun.sleep(20);
        order.push("first-end");
      }),
      withQueuedFollowUpMutationLock("task-1", async () => {
        order.push("second-start");
        order.push("second-end");
      }),
    ]);

    expect(order).toEqual(["first-start", "first-end", "second-start", "second-end"]);
  });

  test("trusts rollout activity when a Desktop snapshot still says idle", () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-active-turn-"));
    const rollout = path.join(fixtureHome, "rollout.jsonl");
    writeFileSync(rollout, [
      { type: "event_msg", payload: { type: "task_started", turn_id: "visible-turn" } },
      { type: "event_msg", payload: { type: "user_message", message: "Desktop request" } },
    ].map(JSON.stringify).join("\n") + "\n");

    expect(resolveDesktopTurnState(rollout, "idle")).toEqual({
      activeTurnId: "visible-turn",
      decision: {
        snapshotRuntimeStatus: "idle",
        rolloutActiveTurnId: "visible-turn",
      },
    });
  });

  test("keeps the original active turn when a concurrent turn completes", () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-concurrent-turn-"));
    const rollout = path.join(fixtureHome, "rollout.jsonl");
    writeFileSync(rollout, [
      { type: "event_msg", payload: { type: "task_started", turn_id: "visible-turn" } },
      { type: "event_msg", payload: { type: "task_started", turn_id: "hidden-turn" } },
      { type: "event_msg", payload: { type: "task_complete", turn_id: "hidden-turn" } },
    ].map(JSON.stringify).join("\n") + "\n");

    expect(resolveDesktopTurnState(rollout, "active").activeTurnId).toBe("visible-turn");
  });

  test("preserves queues for other tasks when appending a Talkie message", () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-queue-"));
    process.env.CODEX_HOME = fixtureHome;
    const existing = {
      "other-task": [{ id: "existing", text: "Keep me" }],
    };
    writeFileSync(
      path.join(fixtureHome, ".codex-global-state.json"),
      JSON.stringify({ "queued-follow-ups": existing }),
    );

    const queued = appendQueuedFollowUp(readQueuedFollowUps(), "talkie-task", {
      id: "talkie-message",
      text: "Queue me",
    });

    expect(queued).toEqual({
      "other-task": [{ id: "existing", text: "Keep me" }],
      "talkie-task": [{ id: "talkie-message", text: "Queue me" }],
    });
  });

  test("builds a native Desktop follow-up with the selected task context", () => {
    const message = makeQueuedFollowUp("Visible from Talkie", {
      cwd: "/Users/example/dev/talkie",
      latestCollaborationMode: { mode: "default" },
    });

    expect(message).toMatchObject({
      text: "Visible from Talkie",
      cwd: "/Users/example/dev/talkie",
      context: {
        prompt: "Visible from Talkie",
        workspaceRoots: ["/Users/example/dev/talkie"],
        collaborationMode: { mode: "default" },
      },
    });
    expect(message.id).toBeString();
    expect(message.createdAt).toBeNumber();
  });

  test("observes a queued instruction when Desktop replaces its client id", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-queued-turn-"));
    const rollout = path.join(fixtureHome, "rollout.jsonl");
    writeFileSync(rollout, [
      { type: "event_msg", payload: { type: "task_started", turn_id: "unrelated-turn" } },
      { type: "event_msg", payload: { type: "user_message", message: "Desktop message" } },
      { type: "event_msg", payload: { type: "task_complete", turn_id: "unrelated-turn", last_agent_message: "Unrelated" } },
      { type: "event_msg", payload: { type: "task_started", turn_id: "talkie-turn" } },
      {
        type: "event_msg",
        payload: {
          type: "user_message",
          message: "Talkie queued message",
          client_id: "desktop-generated-client-id",
        },
      },
      { type: "event_msg", payload: { type: "task_complete", turn_id: "talkie-turn", last_agent_message: "Talkie response" } },
    ].map(JSON.stringify).join("\n") + "\n");

    await expect(waitForQueuedTurn(
      rollout,
      0,
      "Talkie queued message",
      0,
      "talkie-submission-id",
    )).resolves.toEqual({
      turnId: "talkie-turn",
      response: "Talkie response",
    });
  });

  test("distinguishes identical queued instructions by their queue position", async () => {
    fixtureHome = mkdtempSync(path.join(tmpdir(), "talkie-codex-duplicate-queue-"));
    const rollout = path.join(fixtureHome, "rollout.jsonl");
    writeFileSync(rollout, [
      { type: "event_msg", payload: { type: "task_started", turn_id: "first-turn" } },
      { type: "event_msg", payload: { type: "user_message", message: "Same spoken message" } },
      { type: "event_msg", payload: { type: "task_complete", turn_id: "first-turn", last_agent_message: "First response" } },
      { type: "event_msg", payload: { type: "task_started", turn_id: "second-turn" } },
      { type: "event_msg", payload: { type: "user_message", message: "Same spoken message" } },
      { type: "event_msg", payload: { type: "task_complete", turn_id: "second-turn", last_agent_message: "Second response" } },
    ].map(JSON.stringify).join("\n") + "\n");

    await expect(waitForQueuedTurn(rollout, 0, "Same spoken message", 1)).resolves.toEqual({
      turnId: "second-turn",
      response: "Second response",
    });
  });
});
