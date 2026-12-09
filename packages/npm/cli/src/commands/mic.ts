/**
 * TalkieAgent dictation microphone: list devices, pin one, or follow the
 * system default via GET/POST /v1/agent/mic.
 */
import type { Command } from "../gunshi-command";
import { getFormatOptions, output } from "../format";
import { serviceErrorPayload, serviceRequest } from "../services";

const MIC_PATH = "/v1/agent/mic";

export type MicDevice = {
  uid: string;
  name: string;
  isDefault: boolean;
};

export type MicSelected = {
  uid: string;
  name: string;
};

export type MicResolved = {
  uid: string;
  name: string;
  isDefault: boolean;
  reason: "system_default" | "fixed_device" | "fallback";
};

export type MicStatus = {
  mode: "systemDefault" | "fixedUID";
  selected: MicSelected | null;
  resolved: MicResolved | null;
  devices: MicDevice[];
};

export type MicArgs = {
  device?: string;
  default?: boolean;
  appSupportPath?: string;
};

type MicPrintKind = "list" | "set" | "default";

/** Shared by `talkie mic` and MCP `talkie_mic`. */
export async function runMic(args: MicArgs = {}): Promise<MicStatus> {
  const appSupportPath = args.appSupportPath;
  if (args.default) {
    return serviceRequest<MicStatus>("agent", MIC_PATH, {
      method: "POST",
      appSupportPath,
      body: { default: true },
    });
  }

  if (args.device !== undefined) {
    const device = args.device.trim();
    if (!device) {
      throw new Error("device is required");
    }
    return serviceRequest<MicStatus>("agent", MIC_PATH, {
      method: "POST",
      appSupportPath,
      body: { device },
    });
  }

  return serviceRequest<MicStatus>("agent", MIC_PATH, {
    method: "GET",
    appSupportPath,
  });
}

export function registerMicCommand(program: Command): void {
  const mic = program
    .command("mic")
    .description("Show or change the TalkieAgent dictation microphone")
    .action(async (_opts, command: Command) => {
      await handle({}, "list", command);
    });

  mic
    .command("list")
    .description("List input devices and the current microphone")
    .action(async (_opts, command: Command) => {
      await handle({}, "list", command);
    });

  mic
    .command("set <device>")
    .description("Pin the dictation microphone by name or uid")
    .action(async (device: string, _opts, command: Command) => {
      await handle({ device }, "set", command);
    });

  mic
    .command("default")
    .description("Follow the system default microphone")
    .action(async (_opts, command: Command) => {
      await handle({ default: true }, "default", command);
    });
}

async function handle(args: MicArgs, kind: MicPrintKind, command: Command): Promise<void> {
  const fmt = getFormatOptions(command.optsWithGlobals());
  try {
    const result = await runMic(args);
    printPayload(result, kind, fmt);
  } catch (error) {
    fail(error, fmt);
  }
}

function printPayload(
  result: unknown,
  kind: MicPrintKind,
  fmt: ReturnType<typeof getFormatOptions>,
): void {
  if (fmt.json || !fmt.pretty) {
    output(result, { pretty: false, json: true });
    return;
  }

  if (!isMicStatus(result)) {
    output(result, { pretty: false, json: true });
    return;
  }

  if (kind === "set") {
    console.log(`Microphone: ${result.resolved?.name ?? "(none)"}`);
    return;
  }

  if (kind === "default") {
    const name = result.resolved?.name;
    console.log(name ? `Microphone: system default (${name})` : "Microphone: system default");
    return;
  }

  printDeviceList(result);
}

function printDeviceList(status: MicStatus): void {
  const listed = new Set(status.devices.map((device) => device.uid));
  if (status.devices.length === 0 && !status.selected) {
    console.log("(no input devices)");
  } else {
    for (const device of status.devices) {
      console.log(formatDeviceLine(device, status));
    }
    if (status.selected && !listed.has(status.selected.uid)) {
      console.log(formatDeviceLine(status.selected, status, true));
    }
  }

  if (status.mode === "systemDefault") {
    console.log("Mode: system default");
  } else {
    const name = status.selected?.name ?? status.resolved?.name ?? "unknown";
    console.log(`Mode: fixed (${name})`);
  }

  if (status.mode === "fixedUID" && status.resolved?.reason === "fallback") {
    const fixed = status.selected?.name ?? "the fixed device";
    console.log(`Warning: ${fixed} is unavailable; recording would use ${status.resolved.name}`);
  }
}

function formatDeviceLine(
  device: { uid: string; name: string },
  status: MicStatus,
  unavailable = false,
): string {
  const isResolved = status.resolved?.uid === device.uid;
  const isSelected = status.selected?.uid === device.uid;
  const prefix = isResolved ? "*" : " ";
  const marks: string[] = [];
  if (isSelected) marks.push("•");
  if (unavailable) marks.push("(unavailable)");
  const suffix = marks.length > 0 ? `  ${marks.join("  ")}` : "";
  return `${prefix} ${device.name}${suffix}`;
}

function isMicStatus(value: unknown): value is MicStatus {
  if (!value || typeof value !== "object") return false;
  const row = value as Record<string, unknown>;
  return row.mode === "systemDefault" || row.mode === "fixedUID";
}

function fail(error: unknown, fmt: ReturnType<typeof getFormatOptions>): never {
  const payload = serviceErrorPayload(error);
  if (fmt.json || !fmt.pretty) {
    output(payload, { pretty: false, json: true });
  } else {
    console.error(payload.error);
    if ("hint" in payload && payload.hint) console.error(payload.hint);
  }
  process.exit(1);
}
