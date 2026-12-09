export type RunStatus = "queued" | "running" | "succeeded" | "failed" | "cancelled" | "interrupted";

export interface WorkspaceFile {
  path: string;
  hash: string;
  size: number;
}

export interface WorkflowWorkspace {
  workflowId: string;
  name: string;
  entryPoint: string;
  revision: string;
  files: WorkspaceFile[];
  conversationId: string;
  legacyBehaviorId?: string;
  createdAt: string;
  updatedAt: string;
}

export interface WorkflowChat {
  conversationId: string;
  title: string;
  createdAt: string;
  updatedAt: string;
  isDefault: boolean;
}

export interface ToolCall {
  name: string;
  durationMs: number;
  isError: boolean;
  providerId?: string;
  modelId?: string;
}

export interface ExecutionRun {
  id: string;
  workflowId: string;
  workflowName: string;
  workspaceRevision: string | null;
  projectSnapshotPath: string | null;
  entryPoint: string | null;
  sourceProvenance?: "complete" | "unavailable";
  recordingId: string;
  inputSnapshot: unknown;
  definitionSnapshot?: unknown;
  requestHash: string;
  parentRunId: string | null;
  parentRevision: string | null;
  previousRunId: string | null;
  status: RunStatus;
  createdAt: string;
  startedAt: string | null;
  finishedAt: string | null;
  durationMs: number | null;
  result: unknown;
  logs: string[];
  toolCalls: ToolCall[];
  error: string | null;
}

export interface RunnerResult {
  ok: boolean;
  result: unknown;
  logs: string[];
  toolCalls: ToolCall[];
  error: string | null;
  durationMs: number;
}
