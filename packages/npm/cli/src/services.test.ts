import { afterEach, describe, expect, test } from "bun:test";
import {
  resolveAppSupportPath,
  resolveServicePort,
  serviceErrorPayload,
  serviceRequest,
  TalkieServiceError,
  type ServicePortSources,
} from "./services";
import { BRIDGE_PORTS } from "./ports";

const savedEnv = { ...process.env };

afterEach(() => {
  process.env = { ...savedEnv };
});

describe("resolveServicePort", () => {
  test("gateway prefers manifest over env and default", () => {
    const sources: ServicePortSources = {
      env: { TALKIE_GATEWAY_PORT: "19999" },
      readGatewayManifestPort: () => 19_900,
    };
    expect(resolveServicePort("gateway", sources)).toBe(19_900);
  });

  test("gateway uses env when manifest is absent", () => {
    const sources: ServicePortSources = {
      env: { TALKIE_GATEWAY_PORT: "19999" },
      readGatewayManifestPort: () => undefined,
    };
    expect(resolveServicePort("gateway", sources)).toBe(19_999);
  });

  test("gateway falls back to default constant", () => {
    expect(resolveServicePort("gateway", { env: {}, readGatewayManifestPort: () => undefined }))
      .toBe(BRIDGE_PORTS.gateway);
  });

  test("app resolves env before default", () => {
    expect(resolveServicePort("app", { env: { TALKIE_APP_HTTP_PORT: "20001" } })).toBe(20_001);
    expect(resolveServicePort("app", { env: {} })).toBe(BRIDGE_PORTS.appHTTP);
  });

  test("agent resolves env before default", () => {
    expect(resolveServicePort("agent", { env: { TALKIE_AGENT_HTTP_PORT: "20002" } })).toBe(20_002);
    expect(resolveServicePort("agent", { env: {} })).toBe(BRIDGE_PORTS.agentHTTP);
  });
});

describe("resolveAppSupportPath", () => {
  test("TALKIE_APP_SUPPORT_PATH wins over env and --db fallback", () => {
    expect(resolveAppSupportPath({
      env: { HOME: "/tmp", TALKIE_ENV: "dev", TALKIE_APP_SUPPORT_PATH: "/explicit" },
      appSupportPath: "/from-db",
    })).toBe("/explicit");
  });

  test("TALKIE_ENV wins over --db fallback", () => {
    expect(resolveAppSupportPath({
      env: { HOME: "/tmp", TALKIE_ENV: "dev" },
      appSupportPath: "/from-db",
    })).toBe("/tmp/Library/Application Support/Talkie.dev");
  });

  test("unset TALKIE_ENV uses --db parent as app-support", () => {
    expect(resolveAppSupportPath({
      env: { HOME: "/tmp" },
      appSupportPath: "/from-db",
    })).toBe("/from-db");
  });

  test("defaults to production Talkie when nothing is set", () => {
    expect(resolveAppSupportPath({ env: { HOME: "/tmp" } }))
      .toBe("/tmp/Library/Application Support/Talkie");
  });
});

describe("serviceErrorPayload", () => {
  test("TalkieServiceError.toPayload matches the MCP/CLI shape", () => {
    const error = new TalkieServiceError("Could not reach Talkie agent service", {
      service: "agent",
      hint: "Start TalkieAgent.",
    });
    expect(error.toPayload()).toEqual({
      error: "Could not reach Talkie agent service",
      service: "agent",
      status: undefined,
      hint: "Start TalkieAgent.",
    });
    expect(serviceErrorPayload(error)).toEqual(error.toPayload());
  });

  test("generic errors collapse to { error }", () => {
    expect(serviceErrorPayload(new Error("boom"))).toEqual({ error: "boom" });
    expect(serviceErrorPayload("nope")).toEqual({ error: "nope" });
  });
});

describe("serviceRequest errors", () => {
  test("returns actionable TalkieServiceError when nothing listens", async () => {
    const closedPort = 1;
    const sources: ServicePortSources = {
      env: { TALKIE_AGENT_HTTP_PORT: String(closedPort) },
    };

    await expect(
      serviceRequest("agent", "/v1/agent/health", { timeoutMs: 500 }, sources),
    ).rejects.toMatchObject({
      name: "TalkieServiceError",
      service: "agent",
      hint: expect.stringContaining("TalkieAgent"),
    });
  });
});
