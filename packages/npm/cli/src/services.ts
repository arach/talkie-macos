/**
 * Talkie local HTTP client for gateway (TalkieServer), app (Talkie.app), and
 * agent (TalkieAgent BridgeServer).
 *
 * Auth (read before calling live routes):
 *
 * - **Gateway** (default port in `ports.ts` `BRIDGE_PORTS.gateway`, env
 *   `TALKIE_GATEWAY_PORT`, live port in `Bridge/.config/bridge-service.json`):
 *   Paired iOS devices authenticate with HMAC-SHA256 (`X-Device-ID`,
 *   `X-Timestamp`, `X-Nonce`, `X-Signature`; see TalkieServer `auth/hmac.ts`).
 *   Same-machine CLI/MCP callers use the bearer token TalkieServer writes on
 *   startup to `Bridge/.config/.local-auth-token` (see `auth/local.ts`). Attach
 *   `Authorization: Bearer <token>` for local-only routes (`/devices`, `/pair/*`)
 *   and sensitive routes (`/workflows/*`, `/inference/*`, `/cli`, `/headless`).
 *   `GET /health` is exempt.
 *
 * - **App** (default `BRIDGE_PORTS.appHTTP`, env `TALKIE_APP_HTTP_PORT`):
 *   Trusted local clients sign with ECDSA P-256 (`X-Talkie-*` headers). The CLI
 *   identity lives in `CLI/talkie-cli-p256.json`; see `talkie-app-client.ts` and
 *   `Talkie/Services/TalkieServer.swift`.
 *
 * - **Agent** (default `BRIDGE_PORTS.agentHTTP`, env `TALKIE_AGENT_HTTP_PORT`):
 *   Routes under `/v1/agent/*`; health at `GET /v1/agent/health` (legacy `/health`
 *   aliases to agent health in `BridgeRouter.swift`). Meeting-control mutations
 *   require the persistent bearer token at `Bridge/agent-control-token`; ordinary
 *   Agent automation remains loopback-only.
 *
 * Port resolution precedence: gateway manifest port > env override > default constant
 * from `ports.ts` (never hardcode port numbers here).
 *
 * App-support directory (bearer token + gateway manifest) precedence:
 *   1. `TALKIE_APP_SUPPORT_PATH`
 *   2. `TALKIE_ENV=dev|staging|production` (Talkie.dev / Talkie.staging / Talkie)
 *   3. `sources.appSupportPath` / `serviceRequest` `init.appSupportPath`
 *      (MCP derives this from the parent of `--db`)
 *   4. `~/Library/Application Support/Talkie`
 */

import { Buffer } from "node:buffer";
import { createHash, generateKeyPairSync, randomUUID, sign } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { BRIDGE_PORTS, TALKIE_APP_PATHS } from "./ports";

export type TalkieService = "gateway" | "app" | "agent";

export type TalkieServiceErrorPayload = {
  error: string;
  service: TalkieService;
  status?: number;
  hint?: string;
};

export class TalkieServiceError extends Error {
  readonly service: TalkieService;
  readonly status?: number;
  readonly hint?: string;

  constructor(
    message: string,
    options: { service: TalkieService; status?: number; hint?: string },
  ) {
    super(message);
    this.name = "TalkieServiceError";
    this.service = options.service;
    this.status = options.status;
    this.hint = options.hint;
  }

  toPayload(): TalkieServiceErrorPayload {
    return {
      error: this.message,
      service: this.service,
      status: this.status,
      hint: this.hint,
    };
  }
}

/** Shape a thrown error for CLI --json / MCP text content. */
export function serviceErrorPayload(error: unknown): TalkieServiceErrorPayload | { error: string } {
  if (error instanceof TalkieServiceError) return error.toPayload();
  return { error: error instanceof Error ? error.message : String(error) };
}

export interface ServicePortSources {
  env?: NodeJS.ProcessEnv;
  readGatewayManifestPort?: () => number | undefined;
  appSupportPath?: string;
}

const SERVICE_DEFAULTS: Record<TalkieService, number> = {
  gateway: BRIDGE_PORTS.gateway,
  app: BRIDGE_PORTS.appHTTP,
  agent: BRIDGE_PORTS.agentHTTP,
};

const SERVICE_ENV_KEYS: Record<TalkieService, string | null> = {
  gateway: "TALKIE_GATEWAY_PORT",
  app: "TALKIE_APP_HTTP_PORT",
  agent: "TALKIE_AGENT_HTTP_PORT",
};

const SERVICE_HINTS: Record<TalkieService, string> = {
  gateway: "Start TalkieServer (TalkieAgent supervises it). Override port with TALKIE_GATEWAY_PORT.",
  app: "Open Talkie.app. Override port with TALKIE_APP_HTTP_PORT.",
  agent: "Start TalkieAgent. Override port with TALKIE_AGENT_HTTP_PORT.",
};

const HEALTH_PATHS: Record<TalkieService, string> = {
  gateway: "/health",
  app: "/health",
  agent: "/v1/agent/health",
};

const LOCAL_AUTH_RELATIVE = join("Bridge", ".config", ".local-auth-token");
const GATEWAY_MANIFEST_RELATIVE = join("Bridge", ".config", "bridge-service.json");

function isValidPort(value: unknown): value is number {
  return typeof value === "number"
    && Number.isInteger(value)
    && value > 0
    && value <= 65_535;
}

function parsePortEnv(raw: string | undefined): number | undefined {
  if (!raw?.trim()) return undefined;
  const value = Number.parseInt(raw.trim(), 10);
  return isValidPort(value) ? value : undefined;
}

export function resolveAppSupportPath(sources: ServicePortSources = {}): string {
  const env = sources.env ?? process.env;
  const configured = env.TALKIE_APP_SUPPORT_PATH?.trim();
  if (configured) return configured;

  const home = env.HOME ?? homedir();
  const talkieEnv = env.TALKIE_ENV?.trim().toLowerCase();
  if (talkieEnv === "production" || talkieEnv === "staging" || talkieEnv === "dev") {
    const directoryName = talkieEnv === "production"
      ? "Talkie"
      : talkieEnv === "staging"
        ? "Talkie.staging"
        : "Talkie.dev";
    return join(home, "Library", "Application Support", directoryName);
  }

  if (sources.appSupportPath) return sources.appSupportPath;

  // Nothing explicit: pick the env whose server actually left a footprint.
  // A live TalkieServer writes Bridge/.config/.local-auth-token on startup,
  // so on a dev machine (prod never installed) bare CLI verbs find the dev
  // gateway instead of 401ing against a prod dir that has no token. Prod
  // wins when both exist, matching the old default.
  const base = join(home, "Library", "Application Support");
  for (const directoryName of ["Talkie", "Talkie.dev", "Talkie.staging"]) {
    const candidate = join(base, directoryName);
    if (existsSync(join(candidate, LOCAL_AUTH_RELATIVE))) return candidate;
  }
  return join(base, "Talkie");
}

function readGatewayManifestPortFromDisk(appSupportPath: string): number | undefined {
  const manifestPath = join(appSupportPath, GATEWAY_MANIFEST_RELATIVE);
  if (!existsSync(manifestPath)) return undefined;

  try {
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8")) as {
      service?: string;
      port?: number;
    };
    if (manifest.service === "talkie-bridge" && isValidPort(manifest.port)) {
      return manifest.port;
    }
  } catch {
    // Fall through to env/default.
  }
  return undefined;
}

export function resolveServicePort(
  service: TalkieService,
  sources: ServicePortSources = {},
): number {
  const env = sources.env ?? process.env;
  const appSupportPath = resolveAppSupportPath(sources);

  if (service === "gateway") {
    const manifestPort = sources.readGatewayManifestPort
      ?? (() => readGatewayManifestPortFromDisk(appSupportPath));
    const fromManifest = manifestPort();
    if (isValidPort(fromManifest)) return fromManifest;

    const envKey = SERVICE_ENV_KEYS.gateway;
    const fromEnv = parsePortEnv(envKey ? env[envKey] : undefined);
    if (fromEnv !== undefined) return fromEnv;

    return SERVICE_DEFAULTS.gateway;
  }

  const envKey = SERVICE_ENV_KEYS[service];
  const fromEnv = parsePortEnv(envKey ? env[envKey] : undefined);
  if (fromEnv !== undefined) return fromEnv;

  return SERVICE_DEFAULTS[service];
}

function serviceOrigin(service: TalkieService, sources?: ServicePortSources): string {
  const port = resolveServicePort(service, sources);
  return `http://127.0.0.1:${port}`;
}

function readLocalAuthToken(appSupportPath: string): string | null {
  const tokenPath = join(appSupportPath, LOCAL_AUTH_RELATIVE);
  try {
    if (!existsSync(tokenPath)) return null;
    const token = readFileSync(tokenPath, "utf8").trim();
    return token.length > 0 ? token : null;
  } catch {
    return null;
  }
}

function gatewayAuthHeaders(
  path: string,
  method: string,
  appSupportPath: string,
): Record<string, string> | undefined {
  const token = readLocalAuthToken(appSupportPath);
  if (!token) return undefined;
  // Health is exempt; attach bearer everywhere else so local-only routes work.
  if (method === "GET" && path === "/health") return undefined;
  return { Authorization: `Bearer ${token}` };
}

function connectionError(service: TalkieService, cause: unknown): TalkieServiceError {
  const detail = cause instanceof Error ? cause.message : String(cause);
  return new TalkieServiceError(`Could not reach Talkie ${service} service: ${detail}`, {
    service,
    hint: SERVICE_HINTS[service],
  });
}

function httpError(service: TalkieService, status: number, body: unknown): TalkieServiceError {
  const detail = errorDetail(body) ?? `HTTP ${status}`;
  // A 4xx is the service answering; the "start the service" hint only fits
  // when it did not.
  const hint = status >= 500 ? SERVICE_HINTS[service] : undefined;
  return new TalkieServiceError(`Talkie ${service} request failed: ${detail}`, {
    service,
    status,
    hint,
  });
}

/** Pull a human-readable message out of `{ error: "…" }` or the bridge
 *  envelope `{ error: { code, message } }`; plain text bodies pass through. */
function errorDetail(body: unknown): string | undefined {
  if (typeof body === "string") return body.trim() || undefined;
  if (!body || typeof body !== "object" || !("error" in body)) return undefined;
  const error = (body as { error: unknown }).error;
  if (typeof error === "string") return error;
  if (error && typeof error === "object") {
    const { message, code } = error as { message?: unknown; code?: unknown };
    if (typeof message === "string") return message;
    if (typeof code === "string") return code;
  }
  return undefined;
}

export async function serviceHealth(
  service: TalkieService,
  timeoutMs = 2_500,
  sources?: ServicePortSources,
): Promise<{ up: boolean; detail?: unknown }> {
  try {
    const detail = await serviceRequest<unknown>(
      service,
      HEALTH_PATHS[service],
      { method: "GET", timeoutMs },
      sources,
    );
    return { up: true, detail };
  } catch (error) {
    if (error instanceof TalkieServiceError) {
      return { up: false, detail: { message: error.message, hint: error.hint, status: error.status } };
    }
    return { up: false, detail: error instanceof Error ? error.message : String(error) };
  }
}

type ServiceRequestInit = {
  method?: string;
  body?: unknown;
  timeoutMs?: number;
  headers?: Record<string, string>;
  /** Fallback app-support dir; env `TALKIE_APP_SUPPORT_PATH` / `TALKIE_ENV` still win. */
  appSupportPath?: string;
};

export async function serviceRequest<T>(
  service: TalkieService,
  path: string,
  init: ServiceRequestInit = {},
  sources: ServicePortSources = {},
): Promise<T> {
  const normalizedPath = path.startsWith("/") ? path : `/${path}`;
  const method = (init.method ?? "GET").toUpperCase();
  const timeoutMs = init.timeoutMs ?? 10_000;
  const merged: ServicePortSources = {
    ...sources,
    appSupportPath: sources.appSupportPath ?? init.appSupportPath,
  };
  const appSupportPath = resolveAppSupportPath(merged);

  if (service === "app") {
    let response: Response;
    try {
      response = await appSignedFetch(serviceOrigin("app", merged), normalizedPath, {
        method,
        headers: init.headers,
        body: init.body,
        timeoutMs,
      });
    } catch (error) {
      throw connectionError(service, error);
    }

    const payload = await readResponseBody(response);
    if (!response.ok) throw httpError(service, response.status, payload);
    return payload as T;
  }

  const origin = serviceOrigin(service, merged);
  const url = new URL(normalizedPath, origin);
  const headers = new Headers(init.headers);

  if (service === "gateway") {
    const auth = gatewayAuthHeaders(normalizedPath, method, appSupportPath);
    if (auth) {
      for (const [key, value] of Object.entries(auth)) headers.set(key, value);
    }
  }

  let body: BodyInit | undefined;
  if (init.body !== undefined) {
    if (!headers.has("Content-Type")) headers.set("Content-Type", "application/json");
    body = JSON.stringify(init.body);
  }

  let response: Response;
  try {
    response = await fetch(url, {
      method,
      headers,
      body,
      signal: AbortSignal.timeout(timeoutMs),
    });
  } catch (error) {
    throw connectionError(service, error);
  }

  const payload = await readResponseBody(response);
  if (!response.ok) throw httpError(service, response.status, payload);
  return payload as T;
}

async function readResponseBody(response: Response): Promise<unknown> {
  const text = await response.text();
  if (!text.trim()) return null;
  try {
    return JSON.parse(text);
  } catch {
    return text;
  }
}

const APP_CLIENT_ID = "to.talkie.cli";
const APP_DISPLAY_NAME = "Talkie CLI";
const APP_REQUESTED_CAPABILITIES = ["library.write"];

type AppClientKeyFile = {
  privateKeyPem: string;
  publicKeyDerBase64: string;
};

let appIdentityCache: AppClientKeyFile | undefined;

async function appSignedFetch(
  origin: string,
  path: string,
  init: {
    method?: string;
    headers?: HeadersInit;
    body?: unknown;
    timeoutMs: number;
  },
): Promise<Response> {
  const url = new URL(path, origin);
  const headers = new Headers(init.headers);
  let body: BodyInit | undefined;
  if (init.body !== undefined) {
    if (!headers.has("Content-Type")) headers.set("Content-Type", "application/json");
    body = JSON.stringify(init.body);
  }

  const signed = signAppRequest(url, {
    method: init.method,
    headers,
    body,
    signal: AbortSignal.timeout(init.timeoutMs),
  });

  let response: Response;
  try {
    response = await fetch(url, signed);
  } catch (error) {
    throw error;
  }

  if (response.status !== 401 && response.status !== 403) return response;

  await requestAppAccess(url);
  return fetch(url, signAppRequest(url, {
    method: init.method,
    headers,
    body,
    signal: AbortSignal.timeout(init.timeoutMs),
  }));
}

function signAppRequest(url: URL, init: RequestInit): RequestInit {
  const identity = loadOrCreateAppIdentity();
  const method = (init.method ?? "GET").toUpperCase();
  const body = appBodyBytes(init.body);
  const bodyHash = createHash("sha256").update(body).digest("hex");
  const timestamp = Math.floor(Date.now() / 1000).toString();
  const nonce = randomUUID();
  const canonical = [method, `${url.pathname}${url.search}`, timestamp, nonce, bodyHash].join("\n");
  const signature = sign("sha256", Buffer.from(canonical), identity.privateKeyPem).toString("base64");
  const headers = new Headers(init.headers);
  headers.set("X-Talkie-Client-ID", APP_CLIENT_ID);
  headers.set("X-Talkie-Timestamp", timestamp);
  headers.set("X-Talkie-Nonce", nonce);
  headers.set("X-Talkie-Body-SHA256", bodyHash);
  headers.set("X-Talkie-Signature", signature);
  return { ...init, method, headers };
}

async function requestAppAccess(url: URL): Promise<void> {
  const identity = loadOrCreateAppIdentity();
  const response = await fetch(new URL(TALKIE_APP_PATHS.localClientAccess, url), {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      clientId: APP_CLIENT_ID,
      displayName: APP_DISPLAY_NAME,
      publicKey: identity.publicKeyDerBase64,
      requestedCapabilities: APP_REQUESTED_CAPABILITIES,
    }),
    signal: AbortSignal.timeout(45_000),
  });
  const payload = await response.json().catch(() => undefined) as { ok?: boolean; message?: string } | undefined;
  if (!response.ok || payload?.ok !== true) {
    throw new Error(payload?.message ?? "Talkie CLI access was not approved");
  }
}

function loadOrCreateAppIdentity(): AppClientKeyFile {
  if (appIdentityCache) return appIdentityCache;
  const file = join(homedir(), "Library", "Application Support", "Talkie", "CLI", "talkie-cli-p256.json");
  if (existsSync(file)) {
    appIdentityCache = JSON.parse(readFileSync(file, "utf8")) as AppClientKeyFile;
    return appIdentityCache;
  }

  const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const identity = {
    privateKeyPem: privateKey.export({ type: "pkcs8", format: "pem" }).toString(),
    publicKeyDerBase64: publicKey.export({ type: "spki", format: "der" }).toString("base64"),
  };
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, JSON.stringify(identity, null, 2));
  chmodSync(file, 0o600);
  appIdentityCache = identity;
  return identity;
}

function appBodyBytes(body: BodyInit | null | undefined): Buffer {
  if (body === undefined || body === null) return Buffer.alloc(0);
  if (typeof body === "string") return Buffer.from(body, "utf8");
  if (body instanceof ArrayBuffer) return Buffer.from(body);
  if (ArrayBuffer.isView(body)) return Buffer.from(body.buffer, body.byteOffset, body.byteLength);
  throw new Error("Unsupported signed request body type");
}
