import { describe, expect, test } from "bun:test";
import { canonicalMacRunnerCommand } from "./canonical-runner";
import { SERVICES } from "./services";
import { launchViaLaunchd } from "./start";

describe("Talkie dev service identities", () => {
  test("keeps Agent app, launchd, and XPC identities separate", () => {
    const agent = SERVICES.find((service) => service.name === "TalkieAgent");

    expect(agent).toBeDefined();
    expect(agent?.prodBundleId).toBe("to.talkie.app.agent");
    expect(agent?.prodLaunchdLabel).toBe("to.talkie.agent");
    expect(agent?.devBundleId).toBe("to.talkie.agent.dev");
    expect(agent?.launchdLabel).toBe("to.talkie.agent.dev");
    expect(agent?.machServices).toEqual(["to.talkie.agent.xpc.dev"]);
    expect(agent?.canonicalMacRunnerProduct).toBe("TalkieAgent");
  });

  test("keeps direct services off the companion-staging runner", () => {
    const directServices = SERVICES.filter((service) => service.name !== "TalkieAgent");
    expect(directServices.every((service) => service.canonicalMacRunnerProduct === null)).toBe(true);
  });
});

describe("Talkie Agent command routing", () => {
  const projectRoot = "/work/talkie";
  const runner = "/work/talkie/apps/macos/run.sh";
  const agent = SERVICES.find((service) => service.name === "TalkieAgent")!;

  test.each([
    ["build", [runner, "TalkieAgent", "--no-launch"]],
    ["build-restart", [runner, "TalkieAgent"]],
    ["rebuild", [runner, "TalkieAgent"]],
    ["rebuild-skip-build", [runner, "TalkieAgent", "-e"]],
    ["start", [runner, "TalkieAgent", "-e"]],
    ["restart", [runner, "TalkieAgent", "-e"]],
    ["sync", [runner, "TalkieAgent"]],
    ["bridge", [runner, "TalkieAgent", "-e"]],
  ] as const)("routes %s through apps/macos/run.sh", (entryPoint, expected) => {
    expect(canonicalMacRunnerCommand(agent, projectRoot, entryPoint)).toEqual([...expected]);
  });

  test("passes rebuild clean through to the canonical runner", () => {
    expect(canonicalMacRunnerCommand(agent, projectRoot, "rebuild", { clean: true }))
      .toEqual([runner, "TalkieAgent", "--clean"]);
  });

  test("does not route a direct service through the Agent runner", () => {
    const talkie = SERVICES.find((service) => service.name === "Talkie")!;
    expect(canonicalMacRunnerCommand(talkie, projectRoot, "start")).toBeNull();
  });

  test("fails closed before a raw Agent app can reach launchctl", () => {
    expect(launchViaLaunchd(agent, "/tmp/raw/TalkieAgent.app")).toEqual({
      success: false,
      error: "TalkieAgent must be launched through apps/macos/run.sh",
    });
  });
});
