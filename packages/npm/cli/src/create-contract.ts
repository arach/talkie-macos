import { z } from "zod";

const sourceSchema = z.object({
  type: z.literal("memo"),
  id: z.uuid(),
}).strict();

export const noteDataSchema = z.object({
  markdown: z.string()
    .refine((value) => value.trim().length > 0, "Note markdown cannot be empty")
    .refine(
      (value) => Buffer.byteLength(value, "utf8") <= 1_048_576,
      "Note markdown exceeds the 1 MiB limit",
    ),
  title: z.string().trim().min(1).max(200).optional(),
  source: sourceSchema.optional(),
}).strict();

export const createNoteRequestSchema = z.object({
  schemaVersion: z.literal(1),
  type: z.literal("note"),
  data: noteDataSchema,
  origin: z.object({ kind: z.literal("cli") }).strict(),
  idempotencyKey: z.string().trim().min(1).max(200),
}).strict();

export type CreateNoteRequest = z.infer<typeof createNoteRequestSchema>;

export function parseNoteDataJSON(value: string): z.infer<typeof noteDataSchema> {
  let parsed: unknown;
  try {
    parsed = JSON.parse(value);
  } catch {
    throw new Error("--data must contain valid JSON");
  }
  return noteDataSchema.parse(parsed);
}
