import { describe, expect, test } from "bun:test";
import { captureContextFromMetadata } from "./library";

describe("captureContextFromMetadata", () => {
  test("returns app, window and context fields from dictation metadata", () => {
    const ctx = captureContextFromMetadata({
      app: { name: "Ghostty", bundleId: "com.mitchellh.ghostty", windowTitle: "~/dev/talkie" },
      endApp: { name: "Safari", bundleId: "com.apple.Safari", windowTitle: "Docs" },
      context: { terminalWorkingDir: "/Users/me/dev/talkie", browserURL: "" },
      performance: { engineMs: 120 },
    });
    expect(ctx).toEqual({
      app: { name: "Ghostty", bundleId: "com.mitchellh.ghostty", windowTitle: "~/dev/talkie" },
      endApp: { name: "Safari", bundleId: "com.apple.Safari", windowTitle: "Docs" },
      terminalWorkingDir: "/Users/me/dev/talkie",
    });
  });

  test("drops endApp when it matches where the capture started", () => {
    const app = { name: "ChatGPT", bundleId: "com.openai.chat", windowTitle: "ChatGPT" };
    expect(captureContextFromMetadata({ app, endApp: { ...app } })).toEqual({ app, endApp: null });
  });

  test("is null when nothing was recorded", () => {
    expect(captureContextFromMetadata(null)).toBeNull();
    expect(captureContextFromMetadata({ routing: { mode: "typing" } })).toBeNull();
  });
});
