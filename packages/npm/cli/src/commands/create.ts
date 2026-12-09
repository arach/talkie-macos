import { randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import type { Command } from "../gunshi-command";
import { getFormatOptions, output } from "../format";
import { TALKIE_APP_PATHS } from "../ports";
import { createNoteRequestSchema, noteDataSchema, parseNoteDataJSON } from "../create-contract";
import { talkieAppFetch } from "../talkie-app-client";

type CreateNoteOptions = {
  text?: string;
  file?: string;
  stdin?: boolean;
  data?: string;
  title?: string;
  source?: string;
  open?: boolean;
};

type CreateResponse = {
  ok?: boolean;
  result?: {
    schemaVersion: number;
    id: string;
    type: "note";
    title?: string;
    createdAt: string | number;
    created: boolean;
  };
  openURL?: string;
  error?: string;
};

export type CreateNoteResult = {
  schemaVersion: number;
  id: string;
  type: "note";
  title?: string;
  createdAt: string | number;
  created: boolean;
  openURL?: string;
};

/**
 * Create a validated Markdown note via Talkie.app HTTP (POST /library/objects).
 * Shared by `talkie create note` and MCP `talkie_create_note`.
 */
export async function createNote(opts: {
  title?: string;
  text: string;
  source?: string;
  open?: boolean;
  db?: string;
}): Promise<CreateNoteResult> {
  void opts.db;
  const data = noteDataSchema.parse({
    markdown: opts.text,
    title: opts.title,
    source: opts.source ? { type: "memo", id: opts.source } : undefined,
  });

  const request = createNoteRequestSchema.parse({
    schemaVersion: 1,
    type: "note",
    data,
    origin: { kind: "cli" },
    idempotencyKey: `cli:${randomUUID()}`,
  });
  const body = JSON.stringify(request);
  const response = await talkieAppFetch(TALKIE_APP_PATHS.libraryObjects, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body,
  });
  const payload = await response.json().catch(() => ({})) as CreateResponse;
  if (!response.ok || payload.ok !== true || !payload.result) {
    throw new Error(payload.error ?? `Talkie rejected the create request (${response.status})`);
  }

  if (opts.open && payload.openURL) {
    const child = Bun.spawn(["/usr/bin/open", payload.openURL], { stdout: "ignore", stderr: "pipe" });
    const exitCode = await child.exited;
    if (exitCode !== 0) throw new Error("The note was created, but Talkie could not open it");
  }

  return {
    ...payload.result,
    openURL: payload.openURL,
  };
}

export function registerCreateCommand(program: Command): void {
  const create = program.command("create").description("Create a first-class Talkie object");
  create
    .command("note")
    .description("Create a validated Markdown note in the Talkie library")
    .option("--text <markdown>", "inline Markdown content")
    .option("--file <path>", "read Markdown content from a file")
    .option("--stdin", "read Markdown content from standard input")
    .option("--data <json>", "validated JSON note data")
    .option("--title <title>", "note title")
    .option("--source <memo-id>", "source memo UUID")
    .option("--open", "open the created note in Talkie")
    .action(async (opts: CreateNoteOptions, command: Command) => {
      const contentInputs = [opts.text !== undefined, opts.file !== undefined, opts.stdin === true, opts.data !== undefined]
        .filter(Boolean).length;
      if (contentInputs !== 1) {
        throw new Error("Choose exactly one of --text, --file, --stdin, or --data");
      }
      if (opts.data !== undefined && (opts.title !== undefined || opts.source !== undefined)) {
        throw new Error("--data cannot be combined with --title or --source");
      }

      const data = opts.data !== undefined
        ? parseNoteDataJSON(opts.data)
        : noteDataSchema.parse({
            markdown: opts.text ?? (opts.file ? await readFile(opts.file, "utf8") : await Bun.stdin.text()),
            title: opts.title,
            source: opts.source ? { type: "memo", id: opts.source } : undefined,
          });

      const created = await createNote({
        text: data.markdown,
        title: data.title,
        source: data.source?.id,
        open: opts.open,
      });

      const fmt = getFormatOptions(command.optsWithGlobals());
      if (fmt.json) {
        const { openURL, ...result } = created;
        output({ ok: true, result, openURL }, fmt);
      } else {
        const verb = created.created ? "Created" : "Found";
        console.log(`${verb} note ${created.id}`);
      }
    });
}
