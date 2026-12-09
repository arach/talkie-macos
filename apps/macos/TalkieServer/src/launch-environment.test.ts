import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, test } from "bun:test";

const serverRoot = path.resolve(import.meta.dir, "..");

describe("TalkieServer launch environments", () => {
  test("checked-in launchd jobs declare production and dev explicitly", () => {
    const productionPlist = readFileSync(
      path.join(serverRoot, "launchd/to.talkie.bridge.plist"),
      "utf8"
    );
    const devPlist = readFileSync(
      path.join(serverRoot, "launchd/to.talkie.bridge-dev.plist"),
      "utf8"
    );

    expect(productionPlist).toContain("<key>TALKIE_ENV</key>");
    expect(productionPlist).toContain("<string>production</string>");
    expect(devPlist).toContain("<key>TALKIE_ENV</key>");
    expect(devPlist).toContain("<string>dev</string>");
  });

  test("the installer passes an environment to both generated jobs", () => {
    const installer = readFileSync(path.join(serverRoot, "bin/bridge"), "utf8");

    expect(installer).toContain('"bridge.log" "production"');
    expect(installer).toContain('"bridge-dev.log" "dev"');
    expect(installer).toContain("<key>TALKIE_ENV</key>");
  });
});
