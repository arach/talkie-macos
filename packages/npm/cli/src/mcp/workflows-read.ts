/**
 * MCP workflow reads: definitions, run history, pending library work.
 *
 * Definitions live as JSON files next to the DB (`…/workflows/{system,user,imported}`),
 * the same store WorkflowFileRepository uses. The CLI `talkie workflows` verb
 * lists *runs* from `workflow_runs`, not definitions — `talkie_workflow_runs`
 * mirrors that table. There is no `talkie pending` library verb; this module
 * queries transcription / processing backlog and stuck runs from SQLite.
 */
import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import {
  listWorkflowDefinitionFiles,
  workflowsBaseDir,
} from "../commands/workflows";
import { findByIdPrefix, queryAll } from "../db";
import { text, type McpContext } from "./context";

function summarizeSteps(steps: unknown): Array<{ type: unknown; outputKey: unknown }> {
  if (!Array.isArray(steps)) return [];
  return steps.map((step) => {
    const row = step && typeof step === "object" ? (step as Record<string, unknown>) : {};
    return { type: row.type ?? null, outputKey: row.outputKey ?? null };
  });
}

function listWorkflowDefinitions(dbOverride?: string) {
  const workflows = listWorkflowDefinitionFiles(dbOverride).map((file) => {
    if (!file.definition) {
      return {
        slug: file.slug,
        source: file.source,
        path: file.path,
        error: file.error ?? "invalid json",
      };
    }
    const steps = summarizeSteps(file.definition.steps);
    return {
      id: file.definition.id ?? file.slug,
      slug: file.slug,
      name: file.definition.name ?? file.slug,
      description: file.definition.description ?? null,
      icon: file.definition.icon ?? null,
      color: file.definition.color ?? null,
      maintainer: file.definition.maintainer ?? null,
      source: file.source,
      stepCount: steps.length,
      steps,
    };
  });

  return {
    source: "application-support-json",
    path: workflowsBaseDir(dbOverride),
    workflows,
  };
}

function listWorkflowRuns(args: {
  objectId?: string;
  workflowId?: string;
  limit: number;
  status?: string;
}) {
  const clauses: string[] = ["1=1"];
  const params: unknown[] = [];

  if (args.objectId) {
    const row = findByIdPrefix("recordings", args.objectId, "deletedAt IS NULL");
    if (!row) return { error: `not found: ${args.objectId}` };
    clauses.push("memoId = ?");
    params.push(row.id);
  }
  if (args.workflowId) {
    clauses.push("workflowId = ?");
    params.push(args.workflowId);
  }
  if (args.status) {
    clauses.push("status = ?");
    params.push(args.status);
  }

  const runs = queryAll(
    `SELECT id, workflowId, workflowName, memoId, status, startedAt, completedAt,
            createdAt, runDate, durationMs, errorMessage, stepCount, triggerSource
     FROM workflow_runs
     WHERE ${clauses.join(" AND ")}
     ORDER BY COALESCE(startedAt, createdAt, runDate) DESC
     LIMIT ?`,
    ...params,
    args.limit
  );

  const runIds = runs.map((run) => run.id).filter((id) => id != null);
  const stepsByRun = new Map<string, Record<string, unknown>[]>();
  if (runIds.length > 0) {
    const placeholders = runIds.map(() => "?").join(", ");
    const steps = queryAll(
      `SELECT runId, outputKey, stepType, stepNumber, status, durationMs, errorMessage
       FROM workflow_steps
       WHERE runId IN (${placeholders})
       ORDER BY stepNumber`,
      ...runIds
    );
    for (const step of steps) {
      const key = String(step.runId);
      const list = stepsByRun.get(key) ?? [];
      list.push({
        name: step.outputKey ?? null,
        type: step.stepType ?? null,
        status: step.status ?? null,
        durationMs: step.durationMs ?? null,
        error: step.errorMessage ?? null,
      });
      stepsByRun.set(key, list);
    }
  }

  return {
    runs: runs.map((run) => ({
      id: run.id,
      workflowId: run.workflowId,
      workflowName: run.workflowName,
      objectId: run.memoId,
      status: run.status,
      startedAt: run.startedAt ?? run.createdAt ?? run.runDate ?? null,
      finishedAt: run.completedAt ?? null,
      durationMs: run.durationMs ?? null,
      error: run.errorMessage ?? null,
      triggerSource: run.triggerSource ?? null,
      steps: stepsByRun.get(String(run.id)) ?? [],
    })),
  };
}

function collectPendingWork() {
  const transcription = queryAll(`
    SELECT id, type, title, createdAt, transcriptionStatus, transcriptionError
    FROM recordings
    WHERE deletedAt IS NULL
      AND transcriptionStatus IS NOT NULL
      AND transcriptionStatus NOT IN ('success')
    ORDER BY createdAt DESC
  `);

  const awaiting = transcription.filter((row) =>
    ["pending", "queued", "processing"].includes(String(row.transcriptionStatus))
  );
  const failed = transcription.filter((row) =>
    ["failed", "error"].includes(String(row.transcriptionStatus))
  );

  const processing = queryAll(`
    SELECT id, type, title, createdAt,
           isProcessingSummary, isProcessingTasks, isProcessingReminders
    FROM recordings
    WHERE deletedAt IS NULL
      AND (isProcessingSummary = 1 OR isProcessingTasks = 1 OR isProcessingReminders = 1)
    ORDER BY createdAt DESC
  `);

  const pendingWorkflows = queryAll(`
    SELECT id, type, title, createdAt, pendingWorkflowIds
    FROM recordings
    WHERE deletedAt IS NULL
      AND pendingWorkflowIds IS NOT NULL
      AND pendingWorkflowIds != ''
      AND pendingWorkflowIds != '[]'
    ORDER BY createdAt DESC
  `);

  const stuckRuns = queryAll(`
    SELECT id, workflowName, memoId, status, startedAt, completedAt, createdAt, errorMessage
    FROM workflow_runs
    WHERE status NOT IN ('completed')
       OR (startedAt IS NOT NULL AND completedAt IS NULL)
    ORDER BY COALESCE(startedAt, createdAt) DESC
  `);

  return {
    awaitingTranscription: awaiting,
    failedTranscription: failed,
    processing,
    pendingWorkflows,
    stuckRuns,
    counts: {
      awaitingTranscription: awaiting.length,
      failedTranscription: failed.length,
      processing: processing.length,
      pendingWorkflows: pendingWorkflows.length,
      stuckRuns: stuckRuns.length,
    },
  };
}

export function registerWorkflowReadTools(server: McpServer, ctx: McpContext): void {
  server.tool(
    "talkie_workflows",
    "List workflow definitions from the JSON files next to the Talkie database (system/user/imported).",
    async () => text(listWorkflowDefinitions(ctx.dbOverride))
  );

  server.tool(
    "talkie_workflow_runs",
    "List workflow runs (newest first) with their steps. objectId accepts an id prefix.",
    {
      objectId: z.string().optional().describe("object id or unique prefix"),
      workflowId: z.string().optional(),
      limit: z.number().int().min(1).max(200).default(20),
      status: z.string().optional().describe("filter by run status, e.g. completed, failed, running"),
    },
    async ({ objectId, workflowId, limit, status }) =>
      text(listWorkflowRuns({ objectId, workflowId, limit, status }))
  );

  server.tool(
    "talkie_pending",
    "Objects awaiting transcription/processing, failed transcriptions, and stuck workflow runs.",
    async () => text(collectPendingWork())
  );
}
