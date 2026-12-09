import { describe, expect, test } from "bun:test";
import {
  resolveAppearanceProfile,
  type TalkieSettingsFile,
} from "./companion";

function settingsWithAppearance(): TalkieSettingsFile {
  return {
    devices: {
      defaults: {
        appearance: {
          version: 1,
          theme: "porcelain",
          mode: "system",
          reduceMotionEnabled: false,
          applyRevision: 0,
        },
      },
    },
  };
}

describe("companion appearance resolution", () => {
  test("returns the Mac-authored default profile", () => {
    expect(resolveAppearanceProfile({}, settingsWithAppearance())).toEqual({
      version: 1,
      theme: "porcelain",
      mode: "system",
      reduceMotionEnabled: false,
      applyRevision: 0,
    });
  });

  test("applies class then device overrides", () => {
    const settings = settingsWithAppearance();
    settings.devices!.classes = {
      iphone: {
        appearanceOverride: {
          theme: "carbon",
          mode: "dark",
        },
      },
    };
    settings.devices!.overrides = {
      "phone-1": {
        appearanceOverride: {
          theme: "ember",
          reduceMotionEnabled: true,
        },
      },
    };

    expect(resolveAppearanceProfile(
      { deviceClass: "iphone", deviceId: "phone-1" },
      settings
    )).toEqual({
      version: 1,
      theme: "ember",
      mode: "dark",
      reduceMotionEnabled: true,
      applyRevision: 0,
    });
  });

  test("fails closed for unsupported profile values", () => {
    const settings = settingsWithAppearance();
    settings.devices!.defaults!.appearance!.theme = "unknown";

    expect(resolveAppearanceProfile({}, settings)).toBeUndefined();
  });

  test("carries the one-time apply command revision", () => {
    const settings = settingsWithAppearance();
    settings.devices!.defaults!.appearance!.applyRevision = 4;
    settings.devices!.defaults!.appearance!.applyRequestedAt = "2026-08-27T18:00:00Z";

    expect(resolveAppearanceProfile({}, settings)).toEqual({
      version: 1,
      theme: "porcelain",
      mode: "system",
      reduceMotionEnabled: false,
      applyRevision: 4,
      applyRequestedAt: "2026-08-27T18:00:00Z",
    });
  });
});
