/**
 * TLK-040 T5: live dictation + text insert via TalkieAgent companion routes.
 *
 * - Toggle: POST /v1/agent/companion/trigger { shortcutId: "talkie-dictate" }
 * - Status: GET  /v1/agent/companion/runtime-state  (does not start listening)
 * - Text:   POST /v1/agent/companion/paste-text { text, bundleID?, submit? }
 *
 * `talkie-keyboard` starts screen recording, not text insert — see T5 Findings.
 */
import type { Command } from "../gunshi-command";
import { getFormatOptions, output } from "../format";
import { serviceErrorPayload, serviceRequest } from "../services";

const TRIGGER_PATH = "/v1/agent/companion/trigger";
const PASTE_PATH = "/v1/agent/companion/paste-text";
const STATUS_PATH = "/v1/agent/companion/runtime-state";

export type CompanionTriggerResponse = {
  ok?: boolean;
  handledShortcutId?: string | null;
  message?: string | null;
  error?: string | null;
  runtimeState?: unknown;
};

export type DictateArgs = {
  status?: boolean;
  text?: string;
  bundleID?: string;
  submit?: boolean;
  appSupportPath?: string;
};

/** Shared by `talkie dictate` and MCP `talkie_dictate`. */
export async function runDictate(args: DictateArgs = {}): Promise<unknown> {
  const appSupportPath = args.appSupportPath;
  if (args.status) {
    return serviceRequest("agent", STATUS_PATH, { method: "GET", appSupportPath });
  }

  if (args.text !== undefined) {
    const text = args.text.trim();
    if (!text) {
      throw new Error("text is required");
    }
    return serviceRequest<CompanionTriggerResponse>("agent", PASTE_PATH, {
      method: "POST",
      appSupportPath,
      body: {
        text,
        bundleID: args.bundleID,
        submit: args.submit ?? false,
      },
    });
  }

  return serviceRequest<CompanionTriggerResponse>("agent", TRIGGER_PATH, {
    method: "POST",
    appSupportPath,
    body: { shortcutId: "talkie-dictate" },
  });
}

export function registerDictateCommand(program: Command): void {
  program
    .command("dictate")
    .description("Toggle TalkieAgent dictation, or insert finished text into the frontmost app")
    .option("--status", "read companion runtime state without toggling dictation")
    .option("--text <text>", "insert text (companion paste-text); does not start the mic")
    .option("--app <bundleID>", "target app bundle ID for --text (default: frontmost)")
    .option("--submit", "press return after inserting --text")
    .action(async (opts: {
      status?: boolean;
      text?: string;
      app?: string;
      submit?: boolean;
    }, command: Command) => {
      const fmt = getFormatOptions(command.optsWithGlobals());
      try {
        const result = await runDictate({
          status: Boolean(opts.status),
          text: opts.text,
          bundleID: opts.app,
          submit: Boolean(opts.submit),
        });
        printPayload(result, fmt);
      } catch (error) {
        fail(error, fmt);
      }
    });
}

function printPayload(result: unknown, fmt: ReturnType<typeof getFormatOptions>): void {
  if (fmt.json || !fmt.pretty) {
    output(result, { pretty: false, json: true });
    return;
  }

  if (result && typeof result === "object") {
    const row = result as CompanionTriggerResponse & {
      shortcutStates?: unknown;
      error?: string;
    };
    if (row.message) {
      console.log(row.message);
      return;
    }
    if (Array.isArray(row.shortcutStates)) {
      const n = row.shortcutStates.length;
      console.log(n === 0 ? "Dictation idle" : `Dictation runtime: ${n} active shortcut${n === 1 ? "" : "s"}`);
      return;
    }
  }
  output(result, { pretty: false, json: true });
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
