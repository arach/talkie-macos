import { describe, expect, test } from "bun:test";
import { hasCodeWorkspace, NativeWorkflowRunError, runCodeWorkspace } from "./code-workspace-run";

describe("code workspace workflow forwarding", () => {
  test("forwards canonical identity to the authenticated native run endpoint", async () => {
    let requestURL = "";
    let requestBody: unknown;
    const result = await runCodeWorkspace({
      workflowId: "11111111-1111-4111-8111-111111111111",
      recordingId: "22222222-2222-4222-8222-222222222222",
      runId: "33333333-3333-4333-8333-333333333333",
      parameters: { audience: "engineering", format: "bullets" },
    }, async (input, init) => {
      requestURL = input.toString();
      requestBody = JSON.parse(String(init.body));
      return Response.json({
        runId: "33333333-3333-4333-8333-333333333333",
        workflowId: "11111111-1111-4111-8111-111111111111",
        recordingId: "22222222-2222-4222-8222-222222222222",
        outputs: { result: "done" },
      });
    });
    expect(new URL(requestURL).pathname).toBe("/api/workflows/11111111-1111-4111-8111-111111111111/runs");
    expect(requestBody).toEqual({
      recordingId: "22222222-2222-4222-8222-222222222222",
      runId: "33333333-3333-4333-8333-333333333333",
      parameters: { audience: "engineering", format: "bullets" },
    });
    expect(result.outputs).toEqual({ result: "done" });
  });

  test("propagates the native status and sanitized failure", async () => {
    await expect(runCodeWorkspace({ workflowId: "one", recordingId: "two", runId: "three", parameters: {} }, async () =>
      Response.json({ ok: false, error: "Workflow is disabled." }, { status: 422 }),
    )).rejects.toEqual(expect.objectContaining<Partial<NativeWorkflowRunError>>({ status: 422, message: "Workflow is disabled." }));
  });

  test("leaves typed-step workflows on the existing execution path and rejects malformed code metadata", () => {
    expect(hasCodeWorkspace({ id: "legacy", steps: [{ type: "transform" }] })).toBe(false);
    expect(hasCodeWorkspace({ codeWorkspace: { workspaceID: "id", entryPoint: "source.ts" }, steps: [] })).toBe(true);
    expect(() => hasCodeWorkspace({ codeWorkspace: {}, steps: [] })).toThrow("workspaceID and entryPoint");
  });
});
