import { expect, test } from "bun:test";
import { PreviewReveal } from "./preview-reveal.js";

function fixture(reduced = false) {
  let clock = 0, nextId = 0;
  const frames = new Map<number, () => void>();
  const seen: (string | null)[] = [];
  const reveal = new PreviewReveal({ emit: (text: string | null) => seen.push(text), now: () => clock,
    request: (cb: () => void) => { frames.set(++nextId, cb); return nextId; },
    cancel: (id: number) => frames.delete(id), reduced: () => reduced });
  return { reveal, seen, frames, advance(ms: number) {
    clock += ms; const pending = [...frames.values()]; frames.clear(); pending.forEach(cb => cb());
  }, reduce() { reduced = true; reveal.flush(); } };
}

test("recognized burst reveals incrementally and completes within 120 ms", () => {
  const f = fixture(); f.reveal.set("recognized synthetic phrase");
  expect(f.seen.at(-1)).toBe("");
  f.advance(30); const intermediate = f.seen.at(-1)!;
  expect(intermediate.length).toBeGreaterThan(0);
  expect(intermediate.length).toBeLessThan("recognized synthetic phrase".length);
  expect("recognized synthetic phrase".startsWith(intermediate)).toBe(true);
  f.advance(90); expect(f.seen.at(-1)).toBe("recognized synthetic phrase"); expect(f.frames.size).toBe(0);
});

test("superseding bursts cannot extend pending text beyond its first deadline", () => {
  const f = fixture(); f.reveal.set("one two"); f.advance(40);
  f.reveal.set("one two three"); f.advance(40); f.reveal.set("one two three four");
  f.advance(40); expect(f.seen.at(-1)).toBe("one two three four"); expect(f.frames.size).toBe(0);
});

test("revisions remove stale suffix immediately and never reveal old hypotheses", () => {
  const f = fixture(); f.reveal.set("hello world"); f.advance(120);
  f.reveal.set("hello earth"); expect(f.seen.at(-1)).toBe("hello ");
  f.advance(50); expect("hello earth".startsWith(f.seen.at(-1)!)).toBe(true);
  f.reveal.set("hello"); expect(f.seen.at(-1)).toBe("hello"); expect(f.frames.size).toBe(0);
  f.reveal.set(""); expect(f.seen.at(-1)).toBe(""); expect(f.frames.size).toBe(0);
});

test("grapheme-safe reveal keeps emoji and combining sequences intact", () => {
  const f = fixture(); const text = "👩🏽‍💻é界"; f.reveal.set(text); f.advance(1);
  expect(f.seen.at(-1)).toBe("👩🏽‍💻"); f.advance(119); expect(f.seen.at(-1)).toBe(text);
});

test("nil/disposal cancel work; finish flushes without removing recovery preview", () => {
  const f = fixture(); f.reveal.set("latest recognized words"); f.advance(20); f.reveal.finish();
  expect(f.seen.at(-1)).toBe("latest recognized words"); expect(f.frames.size).toBe(0);
  f.reveal.set("drained final partial"); expect(f.seen.at(-1)).toBe("drained final partial");
  f.reveal.set(null); expect(f.seen.at(-1)).toBeNull(); expect(f.frames.size).toBe(0);
  f.reveal.set("new capture"); expect(f.frames.size).toBe(1);
  f.reveal.dispose(); f.advance(500); expect(f.seen.at(-1)).toBeNull(); expect(f.frames.size).toBe(0);
});

test("Reduce Motion is immediate, including switching while animation is pending", () => {
  const f = fixture(true); f.reveal.set("no motion"); expect(f.seen.at(-1)).toBe("no motion"); expect(f.frames.size).toBe(0);
  const moving = fixture(); moving.reveal.set("pending recognized words"); moving.advance(20); moving.reduce();
  expect(moving.seen.at(-1)).toBe("pending recognized words"); expect(moving.frames.size).toBe(0);
});

function burst(reduced = false) {
  let clock = 0, nextId = 0;
  const frames = new Map<number, () => void>();
  const seen: [string | null, boolean][] = [];
  const reveal = new PreviewReveal({ emit: (text: string | null, typing = false) => seen.push([text, typing]), now: () => clock,
    request: (cb: () => void) => { frames.set(++nextId, cb); return nextId; },
    cancel: (id: number) => frames.delete(id), reduced: () => reduced, hold: 3, speed: 100 });
  return { reveal, seen, frames, text: () => seen.at(-1)?.[0] ?? "", typing: () => seen.at(-1)?.[1] ?? false,
    advance(ms: number) { clock += ms; const pending = [...frames.values()]; frames.clear(); pending.forEach(cb => cb()); } };
}

test("burst mode holds until three words are heard, then types at speed", () => {
  const f = burst();
  f.reveal.set("one"); f.reveal.set("one two"); expect(f.seen).toEqual([["", false]]); expect(f.frames.size).toBe(0);
  f.reveal.set("one two three"); expect(f.typing()).toBe(true);
  f.advance(50); expect(f.text()).toBe("one tw"); // 1 + 5 graphemes at 100/s
  f.reveal.set("one two three four"); // a running burst follows the latest target
  f.advance(200); expect(f.text()).toBe("one two three four"); expect(f.typing()).toBe(false); expect(f.frames.size).toBe(0);
  f.reveal.set("one two three four five"); expect(f.text()).toBe("one two three four");
});

test("burst mode trims a revision to the shared prefix, and finish shows what is held", () => {
  const f = burst();
  f.reveal.set("hello there world"); f.advance(1000); expect(f.text()).toBe("hello there world");
  f.reveal.set("hello their"); expect(f.text()).toBe("hello the");
  f.reveal.set("hello their own"); f.reveal.finish(); expect(f.text()).toBe("hello their own"); expect(f.frames.size).toBe(0);
  f.reveal.set(null); expect(f.text()).toBe("");
});
