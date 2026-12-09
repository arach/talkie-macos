import { Buffer } from "node:buffer";
import { createHash, generateKeyPairSync, randomUUID, sign } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { TALKIE_APP_HTTP_ORIGIN, TALKIE_APP_PATHS } from "./ports";

const CLIENT_ID = "to.talkie.cli";
const DISPLAY_NAME = "Talkie CLI";
const REQUESTED_CAPABILITIES = ["library.write"];

type LocalClientKeyFile = {
  privateKeyPem: string;
  publicKeyDerBase64: string;
};

let identityCache: LocalClientKeyFile | undefined;

export async function talkieAppFetch(path: string, init: RequestInit = {}): Promise<Response> {
  const url = new URL(path, TALKIE_APP_HTTP_ORIGIN);
  let response: Response;
  try {
    response = await fetch(url, signRequest(url, init));
  } catch {
    throw new Error("Could not reach Talkie.app. Open Talkie and try again.");
  }

  if (response.status !== 401 && response.status !== 403) return response;

  await requestAccess(url);
  return fetch(url, signRequest(url, init));
}

function signRequest(url: URL, init: RequestInit): RequestInit {
  const identity = loadOrCreateIdentity();
  const method = (init.method ?? "GET").toUpperCase();
  const body = bodyBytes(init.body);
  const bodyHash = createHash("sha256").update(body).digest("hex");
  const timestamp = Math.floor(Date.now() / 1000).toString();
  const nonce = randomUUID();
  const canonical = [method, `${url.pathname}${url.search}`, timestamp, nonce, bodyHash].join("\n");
  const signature = sign("sha256", Buffer.from(canonical), identity.privateKeyPem).toString("base64");
  const headers = new Headers(init.headers);
  headers.set("X-Talkie-Client-ID", CLIENT_ID);
  headers.set("X-Talkie-Timestamp", timestamp);
  headers.set("X-Talkie-Nonce", nonce);
  headers.set("X-Talkie-Body-SHA256", bodyHash);
  headers.set("X-Talkie-Signature", signature);
  return { ...init, method, headers };
}

async function requestAccess(url: URL): Promise<void> {
  const identity = loadOrCreateIdentity();
  const response = await fetch(new URL(TALKIE_APP_PATHS.localClientAccess, url), {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      clientId: CLIENT_ID,
      displayName: DISPLAY_NAME,
      publicKey: identity.publicKeyDerBase64,
      requestedCapabilities: REQUESTED_CAPABILITIES,
    }),
    signal: AbortSignal.timeout(45_000),
  });
  const payload = await response.json().catch(() => undefined) as { ok?: boolean; message?: string } | undefined;
  if (!response.ok || payload?.ok !== true) {
    throw new Error(payload?.message ?? "Talkie CLI access was not approved");
  }
}

function loadOrCreateIdentity(): LocalClientKeyFile {
  if (identityCache) return identityCache;
  const file = join(
    homedir(),
    "Library",
    "Application Support",
    "Talkie",
    "CLI",
    "talkie-cli-p256.json",
  );
  if (existsSync(file)) {
    identityCache = JSON.parse(readFileSync(file, "utf8")) as LocalClientKeyFile;
    return identityCache;
  }

  const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const identity = {
    privateKeyPem: privateKey.export({ type: "pkcs8", format: "pem" }).toString(),
    publicKeyDerBase64: publicKey.export({ type: "spki", format: "der" }).toString("base64"),
  };
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, JSON.stringify(identity, null, 2));
  chmodSync(file, 0o600);
  identityCache = identity;
  return identity;
}

function bodyBytes(body: BodyInit | null | undefined): Buffer {
  if (body === undefined || body === null) return Buffer.alloc(0);
  if (typeof body === "string") return Buffer.from(body, "utf8");
  if (body instanceof ArrayBuffer) return Buffer.from(body);
  if (ArrayBuffer.isView(body)) return Buffer.from(body.buffer, body.byteOffset, body.byteLength);
  throw new Error("Unsupported signed request body type");
}
