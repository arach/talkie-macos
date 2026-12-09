import { pathToFileURL } from "node:url";
import { TalkieMcpClient } from "./talkie-mcp.ts";
import { analyzeRecording } from "./configured-inference.ts";
import type { RunnerResult } from "./types.ts";

const RESULT_PREFIX = "__TALKIE_EDITOR_RESULT__";

interface RunnerJob {
  sourcePath: string;
  recordingId: string;
  inputSnapshot: unknown;
  talkieCli: string;
}

const logs: string[] = [];
const originalWrite = process.stdout.write.bind(process.stdout);
const ownerPid = Number.parseInt(process.env.TALKIE_EDITOR_OWNER_PID ?? "", 10);
const ownerWatch = Number.isSafeInteger(ownerPid) && ownerPid > 1
  ? setInterval(() => {
      if (process.ppid === ownerPid) return;
      try { process.kill(-process.pid, "SIGKILL"); }
      catch { process.kill(process.pid, "SIGKILL"); }
    }, 250)
  : null;

function format(values: unknown[]): string {
  return values.map((value) => typeof value === "string" ? value : JSON.stringify(value, null, 2)).join(" ");
}

for (const level of ["log", "info", "warn", "error"] as const) {
  console[level] = (...values: unknown[]) => logs.push(level === "log" ? format(values) : `[${level}] ${format(values)}`);
}

function deepFreeze<T>(value: T): T {
  if (value && typeof value === "object" && !Object.isFrozen(value)) {
    Object.freeze(value);
    for (const child of Object.values(value as Record<string, unknown>)) deepFreeze(child);
  }
  return value;
}

async function main(): Promise<void> {
  const job = JSON.parse(await new Response(Bun.stdin.stream()).text()) as RunnerJob;
  const started = performance.now();
  const mcp = new TalkieMcpClient(job.talkieCli);
  let ok = false;
  let result: unknown = null;
  let error: string | null = null;
  try {
    const recording = deepFreeze(job.inputSnapshot);
    const module = await import(`${pathToFileURL(job.sourcePath).href}?run=${crypto.randomUUID()}`) as { default?: (recording: unknown, api: unknown) => unknown };
    if (typeof module.default !== "function") throw new Error("workflow entryPoint must default-export a function");
    const talkie = {
      getRecording: async (id = job.recordingId) => id === job.recordingId ? recording : mcp.callTool("talkie_get", { id }),
      callTool: (name: string, input: unknown = {}) => mcp.callTool(name, input),
    };
    const api = deepFreeze({
      recording,
      talkie,
      log: (...values: unknown[]) => logs.push(format(values)),
      analyze: async (instruction: string) => {
        const callStarted = performance.now();
        try {
          const analysis = await analyzeRecording(instruction, recording);
          mcp.toolCalls.push({
            name: "talkie_configured_inference",
            durationMs: Math.round(performance.now() - callStarted),
            isError: false,
            providerId: analysis.providerId,
            modelId: analysis.modelId,
          });
          return analysis;
        } catch (caught) {
          mcp.toolCalls.push({
            name: "talkie_configured_inference",
            durationMs: Math.round(performance.now() - callStarted),
            isError: true,
          });
          throw caught;
        }
      },
    });
    result = await module.default(recording, api);
    ok = true;
  } catch (caught) {
    error = caught instanceof Error ? (caught.stack ?? caught.message) : String(caught);
  } finally {
    await mcp.stop();
  }
  const output: RunnerResult = {
    ok,
    result,
    logs,
    toolCalls: mcp.toolCalls,
    error,
    durationMs: Math.round(performance.now() - started),
  };
  originalWrite(`${RESULT_PREFIX}${JSON.stringify(output)}\n`);
}

await main();
if (ownerWatch) clearInterval(ownerWatch);

export { RESULT_PREFIX };
