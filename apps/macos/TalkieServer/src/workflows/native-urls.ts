import { appHTTPPort } from "../ports";

const nativeTalkieBaseURL = new URL(`http://127.0.0.1:${appHTTPPort}/`);

export const nativeWorkflowStepURL = new URL("workflows/host/execute-step", nativeTalkieBaseURL);

export function nativeWorkflowRunURL(workflowId: string): URL {
  return new URL(`api/workflows/${encodeURIComponent(workflowId)}/runs`, nativeTalkieBaseURL);
}
