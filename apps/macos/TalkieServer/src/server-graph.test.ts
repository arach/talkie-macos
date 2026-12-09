import { describe, expect, test } from "bun:test";
import path from "node:path";

const serverEntryPoint = path.join(import.meta.dir, "server.ts");

/**
 * `bun test` loads only the modules its tests import, so a route no test
 * reaches can carry a syntax error all the way into a release — which is how a
 * truncated `routes/compose.ts` passed CI for a week while leaving the bridge
 * unable to start at all. Building the real entry point covers every module the
 * server actually loads, and is the same graph `bun build --compile` ships.
 */
describe("server module graph", () => {
  test("every module the server imports parses and resolves", async () => {
    const result = await Bun.build({
      entrypoints: [serverEntryPoint],
      target: "bun",
    });

    const errors = result.logs
      .filter((entry) => entry.level === "error")
      .map((entry) => String(entry));

    expect(errors).toEqual([]);
    expect(result.success).toBe(true);
  });
});
