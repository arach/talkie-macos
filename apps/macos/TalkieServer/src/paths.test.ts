import { describe, expect, test } from "bun:test";
import {
  COMPANION_RUNTIME_SIGNAL_FILE,
  LOCAL_BRIDGE_CLIENT_KEY_FILE,
  TALKIE_APP_SUPPORT,
  TALKIE_SETTINGS_FILE,
  resolveSessionCachePath,
  resolveTalkieAppSupportPath,
  resolveTalkieDocumentsPath,
  resolveTalkiePathEnvironment,
} from "./paths";

describe("Talkie Application Support path", () => {
  test("uses an explicit app-owned root", () => {
    expect(resolveTalkieAppSupportPath({
      HOME: "/Users/example",
      TALKIE_APP_SUPPORT_PATH: "/Users/example/Library/Application Support/Talkie.dev",
    })).toBe("/Users/example/Library/Application Support/Talkie.dev");
  });

  test("keeps an unknown standalone server away from production", () => {
    expect(resolveTalkieAppSupportPath({ HOME: "/Users/example" }))
      .toBe("/Users/example/Library/Application Support/Talkie.dev");
  });

  test("allows an explicit production standalone server", () => {
    expect(resolveTalkieAppSupportPath({
      HOME: "/Users/example",
      TALKIE_ENV: "production",
    })).toBe("/Users/example/Library/Application Support/Talkie");
  });

  test("ignores an empty override", () => {
    expect(resolveTalkieAppSupportPath({
      HOME: "/Users/example",
      TALKIE_APP_SUPPORT_PATH: "   ",
    })).toBe("/Users/example/Library/Application Support/Talkie.dev");
  });

  test("keeps companion and identity paths under one environment root", () => {
    expect(TALKIE_SETTINGS_FILE.startsWith(`${TALKIE_APP_SUPPORT}/`)).toBe(true);
    expect(COMPANION_RUNTIME_SIGNAL_FILE.startsWith(`${TALKIE_APP_SUPPORT}/`)).toBe(true);
    expect(LOCAL_BRIDGE_CLIENT_KEY_FILE.startsWith(`${TALKIE_APP_SUPPORT}/`)).toBe(true);
  });

  test("unknown processes resolve to dev for every local root", () => {
    const environment = { HOME: "/Users/example" };

    expect(resolveTalkiePathEnvironment(environment)).toBe("dev");
    expect(resolveTalkieDocumentsPath(environment)).toBe("/Users/example/Documents/Talkie.dev");
    expect(resolveSessionCachePath(environment))
      .toBe("/Users/example/Library/Application Support/Talkie.dev/Bridge/SessionCache");
  });

  test("production preserves deployed Documents and session-cache paths", () => {
    const environment = { HOME: "/Users/example", TALKIE_ENV: "production" };

    expect(resolveTalkieDocumentsPath(environment)).toBe("/Users/example/Documents/Talkie");
    expect(resolveSessionCachePath(environment)).toBe("/Users/example/.talkie/cache");
  });
});
