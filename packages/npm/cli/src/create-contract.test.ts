import { describe, expect, test } from "bun:test";
import { createNoteRequestSchema, parseNoteDataJSON } from "./create-contract";

describe("Talkie create v1 contract", () => {
  test("accepts a note request", () => {
    const parsed = createNoteRequestSchema.parse({
      schemaVersion: 1,
      type: "note",
      data: { markdown: "# Product lens" },
      origin: { kind: "cli" },
      idempotencyKey: "cli:test",
    });
    expect(parsed.type).toBe("note");
  });

  test("rejects persistence-controlled fields", () => {
    expect(() => parseNoteDataJSON('{"markdown":"Hello","createdAt":"now"}')).toThrow();
  });

  test("rejects empty content", () => {
    expect(() => parseNoteDataJSON('{"markdown":"  "}')).toThrow();
  });

  test("preserves significant Markdown whitespace", () => {
    const markdown = "  indented code\n\n";
    expect(parseNoteDataJSON(JSON.stringify({ markdown })).markdown).toBe(markdown);
  });
});
