import { randomUUID } from "node:crypto";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import type { Command } from "../gunshi-command";
import { getDb, queryAll, queryOne, findByIdPrefix, resolveDbPath } from "../db";
import {
  getFormatOptions,
  output,
  outputTable,
  formatDate,
  truncate,
} from "../format";
import { serviceRequest, TalkieServiceError } from "../services";
import { parseSince } from "./shared";

export const WORKFLOW_SOURCES = ["system", "user", "imported"] as const;

export type WorkflowDefinitionFile = {
  source: (typeof WORKFLOW_SOURCES)[number];
  path: string;
  slug: string;
  definition?: Record<string, unknown>;
  error?: string;
};

/** Stable IDs the macOS app assigns to bundled system workflows. */
const KNOWN_WORKFLOW_IDS: Record<string, string> = {
  "hey-talkie": "00000000-7A1C-1E00-0000-000000000001",
  transcribe: "00000000-7A1C-1E00-0000-000000000002",
};

export type RunWorkflowParams = {
  workflowId: string;
  objectId: string;
  params?: Record<string, unknown>;
  db?: string;
  appSupportPath?: string;
};

export type RunWorkflowResult = {
  runId: string;
  workflowId: string;
  workflowSlug: string;
  objectId: string;
  ok: boolean;
  result?: unknown;
  error?: string;
  hint?: string;
  next?: string;
};

export function workflowsBaseDir(dbOverride?: string): string {
  return join(dirname(resolveDbPath(dbOverride)), "workflows");
}

/** One pass over `{system,user,imported}/*.json` next to the DB. */
export function listWorkflowDefinitionFiles(dbOverride?: string): WorkflowDefinitionFile[] {
  const base = workflowsBaseDir(dbOverride);
  const files: WorkflowDefinitionFile[] = [];
  if (!existsSync(base)) return files;

  for (const source of WORKFLOW_SOURCES) {
    const dir = join(base, source);
    if (!existsSync(dir)) continue;
    for (const filename of readdirSync(dir)) {
      if (!filename.endsWith(".json")) continue;
      const path = join(dir, filename);
      const slug = filename.replace(/\.json$/i, "");
      try {
        const raw = JSON.parse(readFileSync(path, "utf8"));
        if (!raw || typeof raw !== "object") {
          files.push({ source, path, slug, error: "invalid json" });
          continue;
        }
        files.push({ source, path, slug, definition: raw as Record<string, unknown> });
      } catch {
        files.push({ source, path, slug, error: "invalid json" });
      }
    }
  }
  return files;
}

export function loadWorkflowDefinition(
  workflowId: string,
  dbOverride?: string,
): { id: string; slug: string; definition: Record<string, unknown> } {
  const needle = workflowId.trim().toLowerCase();
  const candidates = listWorkflowDefinitionFiles(dbOverride)
    .filter((file): file is WorkflowDefinitionFile & { definition: Record<string, unknown> } =>
      Boolean(file.definition));

  const match = candidates.find((candidate) => {
    const id = String(candidate.definition.id ?? "").toLowerCase();
    const name = String(candidate.definition.name ?? "").toLowerCase();
    const known = (KNOWN_WORKFLOW_IDS[candidate.slug] ?? "").toLowerCase();
    return (
      candidate.slug.toLowerCase() === needle
      || id === needle
      || name === needle
      || known === needle
    );
  });

  if (!match) {
    throw new Error(`workflow not found: ${workflowId}`);
  }

  const id = String(
    match.definition.id
      ?? KNOWN_WORKFLOW_IDS[match.slug]
      ?? match.slug,
  );
  return {
    id,
    slug: match.slug,
    definition: swiftifyWorkflow({ ...match.definition, id, slug: match.slug }),
  };
}

/** Simple workflow JSON uses lowercase enums; the Swift host Codable uses title-case raw values. */
function swiftifyWorkflow(definition: Record<string, unknown>): Record<string, unknown> {
  const steps = Array.isArray(definition.steps)
    ? definition.steps.map((step) => {
      if (!step || typeof step !== "object") return step;
      const row = { ...(step as Record<string, unknown>) };
      if (row.type === "trigger" && typeof row.searchLocation === "string") {
        const location = row.searchLocation.toLowerCase();
        row.searchLocation = location === "start"
          ? "Start"
          : location === "anywhere"
            ? "Anywhere"
            : "End";
      }
      return row;
    })
    : definition.steps;
  return { ...definition, steps };
}

function toIsoDate(value: unknown): string {
  if (typeof value === "string" && value.trim()) {
    const trimmed = value.trim();
    const parsed = Date.parse(
      /T/.test(trimmed) ? trimmed : trimmed.replace(" ", "T") + (trimmed.endsWith("Z") ? "" : "Z"),
    );
    if (!Number.isNaN(parsed)) return new Date(parsed).toISOString();
    const fallback = new Date(trimmed);
    if (!Number.isNaN(fallback.getTime())) return fallback.toISOString();
  }
  return new Date().toISOString();
}

function stringRecord(params?: Record<string, unknown>): Record<string, string> {
  if (!params) return {};
  const out: Record<string, string> = {};
  for (const [key, value] of Object.entries(params)) {
    if (value == null) continue;
    out[key] = typeof value === "string" ? value : JSON.stringify(value);
  }
  return out;
}

/**
 * POST /workflows/run via the T4 gateway client. The handler requires a full
 * workflow definition plus memoId/workflowId/runId (not ids-only).
 */
export async function runWorkflow(args: RunWorkflowParams): Promise<RunWorkflowResult> {
  getDb(args.db);
  const loaded = loadWorkflowDefinition(args.workflowId, args.db);
  const object = findByIdPrefix("recordings", args.objectId, "deletedAt IS NULL");
  if (!object) {
    throw new Error(`object not found: ${args.objectId}`);
  }

  const runId = randomUUID().toUpperCase();
  const objectId = String(object.id);
  const outputs = stringRecord(args.params);

  const gateway = await serviceRequest<{ ok?: boolean; result?: unknown; error?: string }>(
    "gateway",
    "/workflows/run",
    {
      method: "POST",
      timeoutMs: 120_000,
      appSupportPath: args.appSupportPath,
      body: {
        memoId: objectId,
        workflowId: loaded.id,
        runId,
        workflow: loaded.definition,
        context: {
          transcript: typeof object.text === "string" ? object.text : "",
          title: typeof object.title === "string" ? object.title : "",
          date: toIsoDate(object.createdAt),
          outputs,
          outputOrder: Object.keys(outputs),
        },
        options: { continueOnUnsupported: false },
      },
    },
  );

  return {
    runId,
    workflowId: loaded.id,
    workflowSlug: loaded.slug,
    objectId,
    ok: gateway?.ok !== false,
    result: gateway?.result,
    error: gateway?.ok === false ? gateway.error : undefined,
    next: "Poll talkie_workflow_runs (or `talkie workflows <runId>`) for persisted run rows.",
  };
}

export function registerWorkflowsCommand(program: Command): void {
  const workflowsCmd = program
    .command("workflows [id]")
    .description("List workflow runs, or get details for a specific run")
    .option("--limit <n>", "max results", "50")
    .option("--since <date>", "filter by date (e.g. 2025-02-01 or 7d)")
    .option("--status <status>", "filter by status (completed, failed, running)")
    .action((id: string | undefined, opts) => {
      const globalOpts = program.opts();
      getDb(globalOpts.db);
      const fmt = getFormatOptions(globalOpts);

      if (id) {
        return getWorkflowRun(id, fmt);
      }

      const limit = parseInt(opts.limit, 10);
      const since = opts.since ? parseSince(opts.since) : null;

      let query = `
        SELECT id, workflowName, workflowIcon, status, createdAt,
               durationMs, memoId, stepCount, triggerSource, errorMessage
        FROM workflow_runs
        WHERE 1=1
      `;
      const params: unknown[] = [];

      if (since) {
        query += ` AND createdAt >= ?`;
        params.push(since);
      }
      if (opts.status) {
        query += ` AND status = ?`;
        params.push(opts.status);
      }

      query += ` ORDER BY createdAt DESC LIMIT ?`;
      params.push(limit);

      const rows = queryAll(query, ...params);

      if (fmt.pretty) {
        outputTable(rows, [
          { key: "id", label: "ID", width: 8, format: (v) => String(v ?? "").slice(0, 8) },
          { key: "workflowName", label: "Workflow", width: 25, format: (v) => truncate(v as string, 25) },
          { key: "status", label: "Status", width: 10 },
          { key: "durationMs", label: "Duration", width: 10, format: (v) => v ? `${((v as number) / 1000).toFixed(1)}s` : "—" },
          { key: "stepCount", label: "Steps", width: 5 },
          { key: "createdAt", label: "Created", width: 20, format: (v) => formatDate(v as string) },
        ], fmt);
      } else {
        output(rows, fmt);
      }
    });

  workflowsCmd
    .command("run <workflowId>")
    .description("Run a workflow against a library object via TalkieServer")
    .option("--object <id>", "object id or unique prefix")
    .action(async (workflowId: string, opts: { object?: string }, cmd) => {
      const globalOpts = cmd.optsWithGlobals();
      const fmt = getFormatOptions(globalOpts);
      if (!opts.object) {
        console.error("Missing --object <id>. Pass a library object id or unique prefix.");
        process.exit(1);
      }

      try {
        const result = await runWorkflow({
          workflowId,
          objectId: opts.object,
          db: globalOpts.db,
        });
        if (fmt.pretty) {
          console.log(`Run ${result.runId}`);
          console.log(`Workflow: ${result.workflowSlug} (${result.workflowId})`);
          console.log(`Object:   ${result.objectId}`);
          console.log(`Ok:       ${result.ok}`);
          if (result.error) console.log(`Error:    ${result.error}`);
          if (result.next) console.log(`Next:     ${result.next}`);
          if (result.result != null) {
            console.log("\n## Result\n");
            console.log(JSON.stringify(result.result, null, 2));
          }
        } else {
          output(result, fmt);
        }
        if (!result.ok) process.exitCode = 1;
      } catch (error) {
        if (error instanceof TalkieServiceError) {
          if (fmt.pretty) {
            console.error(error.message);
            if (error.hint) console.error(error.hint);
          } else {
            output(error.toPayload(), fmt);
          }
          process.exit(1);
        }
        console.error(error instanceof Error ? error.message : String(error));
        process.exit(1);
      }
    });
}

function getWorkflowRun(
  id: string,
  fmt: { pretty: boolean; json: boolean }
): void {
  const run = findByIdPrefix("workflow_runs", id);

  if (!run) {
    console.error(`Workflow run not found: ${id}`);
    process.exit(1);
  }

  const steps = queryAll(
    `SELECT * FROM workflow_steps WHERE runId = ? ORDER BY stepNumber`,
    run.id as string
  );

  if (fmt.pretty) {
    const icon = run.workflowIcon ? `${run.workflowIcon} ` : "";
    console.log(`# ${icon}${run.workflowName}\n`);
    console.log(`ID:       ${run.id}`);
    console.log(`Status:   ${run.status}`);
    console.log(`Created:  ${formatDate(run.createdAt as string)}`);
    console.log(`Duration: ${run.durationMs ? `${((run.durationMs as number) / 1000).toFixed(1)}s` : "—"}`);
    console.log(`Trigger:  ${run.triggerSource}`);
    console.log(`Memo:     ${run.memoId}`);

    if (run.errorMessage) {
      console.log(`\n## Error\n${run.errorMessage}`);
    }

    if (steps.length > 0) {
      console.log(`\n## Steps\n`);
      for (const step of steps) {
        const status =
          step.status === "completed" ? "✓" : step.status === "failed" ? "✗" : "○";
        const dur = step.durationMs
          ? ` (${((step.durationMs as number) / 1000).toFixed(1)}s)`
          : "";
        console.log(
          `  ${status} Step ${step.stepNumber}: ${step.outputKey} [${step.stepType}]${dur}`
        );
        if (step.outputValue) {
          const preview = truncate(String(step.outputValue), 200);
          console.log(`    → ${preview}`);
        }
        if (step.errorMessage) {
          console.log(`    ✗ ${step.errorMessage}`);
        }
      }
    }

    if (run.finalOutputs) {
      try {
        const outputs = JSON.parse(run.finalOutputs as string);
        console.log(`\n## Outputs\n`);
        for (const [key, value] of Object.entries(outputs)) {
          console.log(`### ${key}\n${value}\n`);
        }
      } catch {}
    }
  } else {
    const result: Record<string, unknown> = { ...run };
    for (const jsonField of ["finalOutputs", "stepOutputsJSON"]) {
      if (result[jsonField]) {
        try { result[jsonField] = JSON.parse(result[jsonField] as string); } catch {}
      }
    }
    result.steps = steps.map((s) => {
      const step = { ...s };
      if (step.stepConfig) {
        try { step.stepConfig = JSON.parse(step.stepConfig as string); } catch {}
      }
      return step;
    });
    output(result, { pretty: false, json: true });
  }
}
