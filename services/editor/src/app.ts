import { timingSafeEqual } from "node:crypto";
import { readFile, stat } from "node:fs/promises";
import { extname, join, relative, resolve, sep } from "node:path";
import type { EditorConfig } from "./config.ts";
import { HttpError, errorMessage } from "./errors.ts";
import { RunManager } from "./run-manager.ts";
import { EditorStore } from "./store.ts";
import { listRecordings } from "./talkie-mcp.ts";

const MAX_BODY_BYTES = 5 * 1024 * 1024;

export interface EditorContext {
  config: EditorConfig;
  store: EditorStore;
  runs: RunManager;
}

export type ExtraApiHandler = (request: Request, url: URL, context: EditorContext) => Response | null | Promise<Response | null>;

export function createEditorHandler(context: EditorContext, extraApiHandler?: ExtraApiHandler): (request: Request) => Promise<Response> {
  return async (request) => {
    const url = new URL(request.url);
    try {
      enforceOrigin(request, context.config);
      if (url.pathname.startsWith("/api/")) {
        enforceAuth(request, context.config.token);
        const response = await handleApi(request, url, context);
        if (response) return withCors(response, request, context.config);
        if (extraApiHandler) {
          const extra = await extraApiHandler(request, url, context);
          if (extra) return withCors(extra, request, context.config);
        }
        throw new HttpError("not found", 404);
      }
      return serveUi(url.pathname, context.config.uiRoot);
    } catch (error) {
      const status = error instanceof HttpError ? error.status : 500;
      if (status === 500) console.error("[editor]", error);
      return withCors(json({ error: status === 500 ? "internal error" : errorMessage(error) }, status), request, context.config);
    }
  };
}

async function handleApi(request: Request, url: URL, context: EditorContext): Promise<Response | null> {
  const { store, runs, config } = context;
  if (request.method === "GET" && url.pathname === "/api/health") {
    return json({ ok: true, service: "talkie-editor", runner: "unsandboxed-local", recovered: true });
  }
  if (request.method === "GET" && url.pathname === "/api/recordings") {
    const limit = boundedLimit(url.searchParams.get("limit"), 100, 200);
    return json({ recordings: await listRecordings(config.talkieCli, limit) });
  }
  if (request.method === "GET" && url.pathname === "/api/workspaces") return json({ workspaces: (await store.listWorkspaces()).map(publicWorkspace) });
  const workspaceMatch = url.pathname.match(/^\/api\/workspaces\/([^/]+)$/);
  if (workspaceMatch && request.method === "PUT") {
    const body = await readJsonBody<{ workflowId?: unknown; name?: unknown; entryPoint?: unknown; legacyBehaviorId?: unknown }>(request);
    if (typeof body.workflowId !== "string" || typeof body.name !== "string" || typeof body.entryPoint !== "string") throw new HttpError("workflowId, name, and entryPoint are required", 400);
    if (body.legacyBehaviorId !== undefined && typeof body.legacyBehaviorId !== "string") throw new HttpError("legacyBehaviorId must be a string", 400);
    if (body.workflowId.trim().toLowerCase() !== workspaceMatch[1].trim().toLowerCase()) throw new HttpError("workflowId does not match request path", 400);
    const registered = await store.registerWorkspace({ workflowId: body.workflowId, name: body.name, entryPoint: body.entryPoint, legacyBehaviorId: body.legacyBehaviorId as string | undefined });
    return json({ workspace: publicWorkspace(registered.workspace) }, registered.created ? 201 : 200);
  }
  if (workspaceMatch && request.method === "GET") return json({ workspace: publicWorkspace(await store.getWorkspace(workspaceMatch[1])) });
  if (workspaceMatch && request.method === "DELETE") {
    await store.unregisterWorkspace(workspaceMatch[1]);
    return new Response(null, { status: 204 });
  }

  const filesMatch = url.pathname.match(/^\/api\/workspaces\/([^/]+)\/files$/);
  if (filesMatch) {
    const path = url.searchParams.get("path");
    if (!path) throw new HttpError("path is required", 400);
    if (request.method === "GET") {
      const file = await store.readWorkspaceFile(filesMatch[1], path);
      return json({ path: file.path, source: file.source, hash: file.hash, revision: file.workspace.revision });
    }
    if (request.method === "PUT") {
      const body = await readJsonBody<{ source?: unknown; expectedRevision?: unknown }>(request);
      if (typeof body.source !== "string" || typeof body.expectedRevision !== "string") throw new HttpError("source and expectedRevision are required", 400);
      return json({ workspace: publicWorkspace(await store.writeWorkspaceFile(filesMatch[1], path, body.source, body.expectedRevision)) });
    }
    if (request.method === "DELETE") {
      const body = await readJsonBody<{ expectedRevision?: unknown }>(request);
      if (typeof body.expectedRevision !== "string") throw new HttpError("expectedRevision is required", 400);
      return json({ workspace: publicWorkspace(await store.deleteWorkspaceFile(filesMatch[1], path, body.expectedRevision)) });
    }
  }

  if (request.method === "GET" && url.pathname === "/api/runs") {
    const limit = boundedLimit(url.searchParams.get("limit"), 50, 200);
    return json({ runs: await store.listRuns(limit, url.searchParams.get("workflowId") ?? undefined) });
  }
  if (request.method === "POST" && url.pathname === "/api/runs") {
    const body = await readJsonBody<{ workflowId?: unknown; recordingId?: unknown; runId?: unknown; inputSnapshot?: unknown; definitionSnapshot?: unknown; parentRunId?: unknown }>(request);
    if (typeof body.workflowId !== "string" || typeof body.recordingId !== "string" || typeof body.runId !== "string") throw new HttpError("workflowId, recordingId, and runId are required", 400);
    if (body.parentRunId !== undefined && typeof body.parentRunId !== "string") throw new HttpError("parentRunId must be a string", 400);
    return json({ run: await runs.start(body.workflowId, body.recordingId, body.runId, body.inputSnapshot, body.parentRunId as string | undefined, body.definitionSnapshot) }, 202);
  }
  const runMatch = url.pathname.match(/^\/api\/runs\/([^/]+)$/);
  if (runMatch && request.method === "GET") return json({ run: await store.getRun(runMatch[1]) });
  const cancelMatch = url.pathname.match(/^\/api\/runs\/([^/]+)\/cancel$/);
  if (cancelMatch && request.method === "POST") return json({ run: await runs.cancel(cancelMatch[1]) });
  return null;
}

function publicWorkspace(workspace: Awaited<ReturnType<EditorStore["getWorkspace"]>>) {
  const { conversationId: _conversationId, ...publicValue } = workspace;
  return publicValue;
}

function enforceAuth(request: Request, token: string): void {
  const supplied = request.headers.get("authorization")?.match(/^Bearer (.+)$/)?.[1] ?? request.headers.get("x-talkie-editor-token") ?? "";
  const expectedBytes = Buffer.from(token);
  const suppliedBytes = Buffer.from(supplied);
  if (expectedBytes.length !== suppliedBytes.length || !timingSafeEqual(expectedBytes, suppliedBytes)) throw new HttpError("unauthorized", 401);
}

function enforceOrigin(request: Request, config: EditorConfig): void {
  const origin = request.headers.get("origin");
  if (origin && !config.origins.has(origin)) throw new HttpError("origin is not allowed", 403);
}

function withCors(response: Response, request: Request, config: EditorConfig): Response {
  const origin = request.headers.get("origin");
  if (!origin || !config.origins.has(origin)) return response;
  const headers = new Headers(response.headers);
  headers.set("access-control-allow-origin", origin);
  headers.set("vary", "Origin");
  return new Response(response.body, { status: response.status, statusText: response.statusText, headers });
}

async function readJsonBody<T>(request: Request): Promise<T> {
  const declared = Number(request.headers.get("content-length") ?? "0");
  if (declared > MAX_BODY_BYTES) throw new HttpError("request body exceeds 5 MiB", 413);
  const text = await request.text();
  if (Buffer.byteLength(text) > MAX_BODY_BYTES) throw new HttpError("request body exceeds 5 MiB", 413);
  try { return JSON.parse(text) as T; } catch { throw new HttpError("invalid JSON body", 400); }
}

function boundedLimit(value: string | null, fallback: number, max: number): number {
  const parsed = Number(value ?? fallback);
  return Number.isSafeInteger(parsed) && parsed > 0 ? Math.min(parsed, max) : fallback;
}

async function serveUi(pathname: string, uiRoot: string): Promise<Response> {
  const requested = pathname === "/" ? "index.html" : decodeURIComponent(pathname.slice(1));
  const candidate = resolve(uiRoot, requested);
  const rel = relative(uiRoot, candidate);
  if (rel === ".." || rel.startsWith(`..${sep}`)) throw new HttpError("not found", 404);
  const selected = await stat(candidate).then((info) => info.isFile() ? candidate : null).catch(() => null) ?? join(uiRoot, "index.html");
  const content = await readFile(selected).catch((error: NodeJS.ErrnoException) => {
    if (error.code === "ENOENT") throw new HttpError("editor UI is not built", 404);
    throw error;
  });
  const extension = extname(selected);
  // Fonts are the one immutable asset here: several megabytes of Cormorant and
  // JetBrains that would otherwise be revalidated on every editor load.
  const caching = FONT_TYPES[extension] ? "public, max-age=604800, immutable" : "no-cache";
  return new Response(content, { headers: { "content-type": contentType(extension), "cache-control": caching } });
}

const FONT_TYPES: Record<string, string> = { ".ttf": "font/ttf", ".otf": "font/otf", ".woff": "font/woff", ".woff2": "font/woff2" };

function contentType(extension: string): string {
  return ({ ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8", ".json": "application/json; charset=utf-8", ".svg": "image/svg+xml", ...FONT_TYPES } as Record<string, string>)[extension] ?? "application/octet-stream";
}

function json(body: unknown, status = 200): Response {
  return Response.json(body, { status, headers: { "cache-control": "no-store" } });
}
