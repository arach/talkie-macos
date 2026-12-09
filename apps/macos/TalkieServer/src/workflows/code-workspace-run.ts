import { talkieServerFetch } from "../bridge/talkie-local-client";
import { nativeWorkflowRunURL } from "./native-urls";

export interface CodeWorkspaceRunRequest {
  workflowId: string;
  recordingId: string;
  runId: string;
  parameters: Record<string, string>;
}

export interface NativeWorkflowRunResponse {
  runId: string;
  workflowId: string;
  recordingId: string;
  outputs: Record<string, string>;
}

export class NativeWorkflowRunError extends Error {
  constructor(readonly status: number, message: string) { super(message); }
}

/** Detect the canonical Swift code workspace envelope before workflow-core normalization. */
export function hasCodeWorkspace(workflow: unknown): boolean {
  if (!workflow || typeof workflow !== "object" || Array.isArray(workflow)) return false;
  const value = (workflow as Record<string, unknown>).codeWorkspace;
  if (value === undefined || value === null) return false;
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new NativeWorkflowRunError(400, "Invalid codeWorkspace definition.");
  const codeWorkspace = value as Record<string, unknown>;
  if (typeof codeWorkspace.workspaceID !== "string" || typeof codeWorkspace.entryPoint !== "string") {
    throw new NativeWorkflowRunError(400, "codeWorkspace requires workspaceID and entryPoint.");
  }
  return true;
}

export async function runCodeWorkspace(
  request: CodeWorkspaceRunRequest,
  fetcher: typeof talkieServerFetch = talkieServerFetch,
): Promise<NativeWorkflowRunResponse> {
  const url = nativeWorkflowRunURL(request.workflowId);
  let response: Response;
  try {
    response = await fetcher(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ recordingId: request.recordingId, runId: request.runId, parameters: request.parameters }),
    });
  } catch (error) {
    throw new NativeWorkflowRunError(503, error instanceof Error ? error.message : "Could not reach Talkie's workflow runtime.");
  }
  const text = await response.text();
  let payload: Partial<NativeWorkflowRunResponse> & { ok?: boolean; error?: string } = {};
  try { payload = text ? JSON.parse(text) as typeof payload : {}; }
  catch { throw new NativeWorkflowRunError(response.ok ? 502 : response.status, "Talkie's workflow runtime returned an invalid response."); }
  if (!response.ok || payload.ok === false) throw new NativeWorkflowRunError(response.status, payload.error ?? `Workflow runtime failed with status ${response.status}.`);
  if (typeof payload.runId !== "string" || typeof payload.workflowId !== "string" || typeof payload.recordingId !== "string" || !payload.outputs || typeof payload.outputs !== "object") {
    throw new NativeWorkflowRunError(502, "Talkie's workflow runtime returned an incomplete response.");
  }
  return payload as NativeWorkflowRunResponse;
}
