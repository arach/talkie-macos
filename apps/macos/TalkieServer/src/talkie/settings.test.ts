import { describe, expect, test } from "bun:test";
import {
  resolveSettingsConfigPath,
  resolveSharedSettingsSuite,
 handedOverKeychainValue } from "./settings";

describe("Talkie server settings isolation", () => {
  test("does not fall back when an app-owned settings path is absent", () => {
    const explicitPath = "/Users/example/Library/Application Support/Talkie.dev/settings/config.json";
    const productionPath = "/Users/example/Library/Application Support/Talkie/settings/config.json";

    expect(resolveSettingsConfigPath(
      {
        HOME: "/Users/example",
        TALKIE_SETTINGS_CONFIG_PATH: explicitPath,
      },
      (path) => path === productionPath,
    )).toBeNull();
  });

  test("uses the dev root for an unknown standalone server", () => {
    const expected = "/Users/example/Library/Application Support/Talkie.dev/settings/config.json";
    expect(resolveSettingsConfigPath(
      { HOME: "/Users/example" },
      (path) => path === expected,
    )).toBe(expected);
  });

  test("uses only an environment-owned shared settings suite", () => {
    expect(resolveSharedSettingsSuite({})).toBe("to.talkie.app.shared.dev");
    expect(resolveSharedSettingsSuite({ TALKIE_ENV: "production" }))
      .toBe("to.talkie.app.shared");
    expect(resolveSharedSettingsSuite({
      TALKIE_SHARED_SETTINGS_SUITE: "to.talkie.custom",
    })).toBe("to.talkie.custom");
  });
});

describe("supervisor keychain handoff", () => {
  test("prefers the env value the supervisor handed over", () => {
    expect(
      handedOverKeychainValue("openai_api_key", {
        TALKIE_KEYCHAIN_OPENAI_API_KEY: "  sk-from-supervisor  ",
      }),
    ).toBe("sk-from-supervisor");
  });

  test("returns null when nothing was handed over or the value is blank", () => {
    expect(handedOverKeychainValue("openai_api_key", {})).toBeNull();
    expect(
      handedOverKeychainValue("openai_api_key", {
        TALKIE_KEYCHAIN_OPENAI_API_KEY: "   ",
      }),
    ).toBeNull();
  });
});
