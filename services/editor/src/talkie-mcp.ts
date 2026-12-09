import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { errorMessage, HttpError } from "./errors.ts";
import type { ToolCall } from "./types.ts";

interface JsonRpcResponse {
  id?: number;
  result?: unknown;
  error?: { message?: string };
}

export class TalkieMcpClient {
  private child: ChildProcessWithoutNullStreams | null = null;
  private nextId = 1;
  private buffer = "";
  private ready: Promise<void> | null = null;
  private protocolNoise = "";
  private pending = new Map<number, { resolve: (value: unknown) => void; reject: (error: Error) => void; timer: ReturnType<typeof setTimeout> }>();
  readonly toolCalls: ToolCall[] = [];

  constructor(private readonly executable: string, private readonly timeoutMs = 20_000) {}

  async callTool(name: string, input: unknown): Promise<unknown> {
    await this.start();
    const started = performance.now();
    try {
      const response = await this.request("tools/call", { name, arguments: input ?? {} }) as { isError?: boolean; content?: unknown };
      const isError = Boolean(response?.isError);
      this.toolCalls.push({ name, durationMs: Math.round(performance.now() - started), isError });
      const decoded = decodeToolResult(response);
      if (isError) throw new Error(typeof decoded === "string" ? decoded : JSON.stringify(decoded));
      return decoded;
    } catch (error) {
      if (!this.toolCalls.at(-1) || this.toolCalls.at(-1)?.name !== name) {
        this.toolCalls.push({ name, durationMs: Math.round(performance.now() - started), isError: true });
      }
      throw error;
    }
  }

  async listToolNames(): Promise<string[]> {
    await this.start();
    const result = await this.request("tools/list", {}) as { tools?: Array<{ name?: string }> };
    return (result.tools ?? []).map((tool) => tool.name).filter((name): name is string => typeof name === "string");
  }

  async stop(): Promise<void> {
    const child = this.child;
    this.child = null;
    this.ready = null;
    if (!child || child.exitCode !== null) return;
    child.kill("SIGTERM");
    await Promise.race([
      new Promise<void>((resolve) => child.once("exit", () => resolve())),
      new Promise<void>((resolve) => setTimeout(resolve, 500)),
    ]);
    if (child.exitCode === null) child.kill("SIGKILL");
  }

  private async start(): Promise<void> {
    if (this.ready) return this.ready;
    this.child = spawn(this.executable, ["mcp"], { stdio: ["pipe", "pipe", "pipe"] });
    this.child.stdout.setEncoding("utf8");
    this.child.stdout.on("data", (chunk: string) => this.receive(chunk));
    let stderr = "";
    this.child.stderr.setEncoding("utf8");
    this.child.stderr.on("data", (chunk: string) => { stderr = (stderr + chunk).slice(-4_000); });
    this.child.once("error", (error) => {
      this.rejectAll(error);
    });
    this.child.once("exit", (code) => {
      const unsupported = this.protocolNoise.trim() === "Command not found: mcp";
      this.rejectAll(unsupported
        ? new McpUnavailableError("Installed Talkie CLI does not support MCP")
        : new Error(`Talkie MCP exited ${code}${stderr.trim() ? `: ${stderr.trim()}` : this.protocolNoise ? " after non-JSON output" : ""}`));
    });
    this.ready = this.request("initialize", {
      protocolVersion: "2025-06-18",
      capabilities: {},
      clientInfo: { name: "talkie-workflow-editor", version: "1" },
    }).then(() => {
      this.child?.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" })}\n`);
    });
    return this.ready;
  }

  private request(method: string, params: unknown): Promise<unknown> {
    if (!this.child) return Promise.reject(new Error("Talkie MCP is not running"));
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`Talkie MCP ${method} timed out`));
      }, this.timeoutMs);
      this.pending.set(id, { resolve, reject, timer });
      this.child!.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id, method, params })}\n`);
    });
  }

  private receive(chunk: string): void {
    this.buffer += chunk;
    const lines = this.buffer.split("\n");
    this.buffer = lines.pop() ?? "";
    for (const line of lines) {
      if (!line.trim()) continue;
      let message: JsonRpcResponse;
      try { message = JSON.parse(line) as JsonRpcResponse; }
      catch {
        this.protocolNoise = (this.protocolNoise + line).slice(-2_000);
        continue;
      }
      if (typeof message.id !== "number") continue;
      const pending = this.pending.get(message.id);
      if (!pending) continue;
      clearTimeout(pending.timer);
      this.pending.delete(message.id);
      if (message.error) pending.reject(new Error(message.error.message ?? "Talkie MCP error"));
      else pending.resolve(message.result);
    }
  }

  private rejectAll(error: unknown): void {
    const rejection = error instanceof Error ? error : new Error(errorMessage(error));
    for (const pending of this.pending.values()) {
      clearTimeout(pending.timer);
      pending.reject(rejection);
    }
    this.pending.clear();
  }
}

class McpUnavailableError extends Error {}

class TalkieCliCommandError extends Error {
  constructor(readonly command: string, readonly exitCode: number | null) {
    super(`Talkie CLI ${command} failed${exitCode === null ? "" : ` with exit code ${exitCode}`}`);
  }
}

function decodeToolResult(response: { content?: unknown }): unknown {
  if (!Array.isArray(response.content)) return response;
  const text = response.content
    .filter((item): item is { type: "text"; text: string } => Boolean(item && typeof item === "object" && (item as { type?: unknown }).type === "text" && typeof (item as { text?: unknown }).text === "string"))
    .map((item) => item.text)
    .join("\n");
  if (!text) return response.content;
  try { return JSON.parse(text); } catch { return text; }
}

export async function fetchRecording(executable: string, recordingId: string): Promise<unknown> {
  const client = new TalkieMcpClient(executable);
  try {
    const value = await client.callTool("talkie_get", { id: recordingId });
    if (value && typeof value === "object" && "error" in value) throw new Error(String((value as { error: unknown }).error));
    return value;
  } catch (error) {
    if (!(error instanceof McpUnavailableError)) throw publicTalkieError(error);
    return fetchRecordingWithCli(executable, recordingId);
  } finally {
    await client.stop();
  }
}

export async function listRecordings(executable: string, limit: number): Promise<unknown[]> {
  const client = new TalkieMcpClient(executable);
  try {
    const value = await client.callTool("talkie_list", { type: "all", limit });
    if (!Array.isArray(value)) throw new Error("Talkie returned an invalid recording list");
    return normalizeList(value)
      .filter((item) => ["memo", "dictation", "meeting", "capture", "note", "selection"].includes(String(item.type)));
  } catch (error) {
    if (!(error instanceof McpUnavailableError)) throw publicTalkieError(error);
    return listRecordingsWithCli(executable, limit);
  } finally {
    await client.stop();
  }
}

async function listRecordingsWithCli(executable: string, limit: number): Promise<unknown[]> {
  try {
    const [memos, dictations, meetings] = await Promise.all([
      talkieJson(executable, ["memos", "--limit", String(limit)]),
      talkieJson(executable, ["dictations", "--limit", String(limit)]),
      talkieJson(executable, ["search", "--type", "meeting", "--limit", String(limit)]),
    ]);
    return [
      ...normalizeList(memos, "memo"),
      ...normalizeList(dictations, "dictation"),
      ...normalizeList(meetings, "meeting"),
    ]
      .sort((left, right) => String((right as { createdAt?: unknown }).createdAt ?? "").localeCompare(String((left as { createdAt?: unknown }).createdAt ?? "")))
      .slice(0, limit);
  } catch (error) {
    throw publicTalkieError(error);
  }
}

async function fetchRecordingWithCli(executable: string, recordingId: string): Promise<unknown> {
  for (const command of ["memos", "dictations"] as const) {
    try {
      return await talkieJson(executable, [command, recordingId]);
    } catch (error) {
      if (!(error instanceof TalkieCliCommandError)) throw publicTalkieError(error);
    }
  }
  throw new HttpError("Recording was not found by the installed Talkie CLI", 404);
}

function normalizeList(value: unknown, fallbackType?: "memo" | "dictation" | "meeting"): Array<Record<string, unknown>> {
  if (!Array.isArray(value)) throw new Error(`Talkie returned an invalid ${fallbackType ?? "recording"} list`);
  return value
    .filter((item): item is Record<string, unknown> => Boolean(item && typeof item === "object"))
    .map((item) => normalizeRecording(item, fallbackType));
}

function normalizeRecording(item: Record<string, unknown>, fallbackType?: "memo" | "dictation" | "meeting"): Record<string, unknown> {
  const type = typeof item.type === "string" ? item.type : fallbackType;
  const authoredTitle = firstText(item.title, item.displayTitle);
  const preview = boundedPreview(firstText(item.text, item.transcription, item.summary));
  const date = friendlyDate(item.createdAt);
  const title = authoredTitle || [preview, date].filter(Boolean).join(" · ") || `Untitled ${type ?? "recording"}`;
  return { ...item, type, title };
}

function firstText(...values: unknown[]): string {
  for (const value of values) {
    if (typeof value !== "string") continue;
    const text = value.replace(/\s+/g, " ").trim();
    if (text) return text;
  }
  return "";
}

function boundedPreview(value: string, limit = 72): string {
  const characters = Array.from(value);
  if (characters.length <= limit) return value;
  return `${characters.slice(0, limit - 1).join("").trimEnd()}…`;
}

function friendlyDate(value: unknown): string {
  if (typeof value !== "string" && typeof value !== "number") return "";
  const date = new Date(value);
  if (!Number.isFinite(date.getTime())) return "";
  const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  return `${months[date.getUTCMonth()]} ${date.getUTCDate()}, ${date.getUTCFullYear()}`;
}

async function talkieJson(executable: string, args: string[], timeoutMs = 20_000): Promise<unknown> {
  const child = spawn(executable, [...args, "--json"], { stdio: ["ignore", "pipe", "pipe"] });
  let stdout = "";
  let stderr = "";
  child.stdout.setEncoding("utf8");
  child.stderr.setEncoding("utf8");
  child.stdout.on("data", (chunk: string) => { stdout = (stdout + chunk).slice(-20_000_000); });
  child.stderr.on("data", (chunk: string) => { stderr = (stderr + chunk).slice(-4_000); });
  let timedOut = false;
  const timeout = setTimeout(() => { timedOut = true; child.kill("SIGTERM"); }, timeoutMs);
  const exitCode = await new Promise<number | null>((resolvePromise, reject) => {
    child.once("error", reject);
    child.once("exit", resolvePromise);
  }).finally(() => clearTimeout(timeout));
  if (timedOut) throw new HttpError(`Talkie CLI ${args[0]} timed out`, 504);
  if (exitCode !== 0) throw new TalkieCliCommandError(args[0], exitCode);
  try { return JSON.parse(stdout); }
  catch {
    // Do not echo CLI output: recordings and filesystem diagnostics can be private.
    throw new HttpError(`Talkie CLI ${args[0]} returned invalid JSON`, 502);
  }
}

function publicTalkieError(error: unknown): HttpError {
  if (error instanceof HttpError) return error;
  if (error instanceof TalkieCliCommandError) return new HttpError(error.message, 502);
  const message = error instanceof Error ? error.message : String(error);
  if (message.includes("ENOENT") || message.includes("spawn")) return new HttpError("Configured Talkie CLI executable is unavailable", 503);
  if (message.includes("timed out")) return new HttpError("Talkie did not respond before the timeout", 504);
  return new HttpError("Talkie recording service is unavailable", 502);
}
