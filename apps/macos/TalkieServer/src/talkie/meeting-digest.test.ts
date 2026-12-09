import { describe, expect, test } from "bun:test";
import {
  DIGEST_SCHEMA,
  MINIMUM_PASSAGE_SECONDS,
  buildMeetingDigest,
  derivePassages,
  deriveVoices,
  TARGET_PASSAGE_SECONDS,
  dominantVoice,
  groupPassages,
  passageShare,
  passageSpeakingTime,
  titlePassages,
  type DigestPause,
  type DigestTurn,
} from "./meeting-digest";
import sample from "./fixtures/meeting-sample.json";

function turn(speaker: string, start: number, end: number, text = "…"): DigestTurn {
  return { speakerID: speaker, speakerLabel: speaker, start, end, text };
}

// ── Ported from MeetingChaptersTests.swift (TalkieKit) ────────────────
// These are the behavioural contract of the segmentation rule. Two of them
// ("very tight transcript", "dense turn-taking punctuated by topic
// silences") are the ones that killed earlier algorithms — keep them honest.

describe("derivePassages", () => {
  test("no turns yields no passages", () => {
    expect(derivePassages([])).toEqual([]);
  });

  test("a meeting too short to split stays one passage", () => {
    // Under 2 × the minimum there is nowhere to cut that leaves two passages
    // both worth aiming at.
    const turns = [turn("local", 0, 20), turn("remote_0", 21, 40)];
    const passages = derivePassages(turns);
    expect(passages.length).toBe(1);
    expect(passages[0].start).toBe(0);
    expect(passages[0].end).toBe(40);
  });

  test("a long silence becomes a passage boundary", () => {
    // Dense conversation, one four-minute gap, dense conversation.
    const turns: DigestTurn[] = [];
    for (let i = 0; i < 10; i++) {
      const start = i * 20;
      turns.push(turn(i % 2 === 0 ? "local" : "remote_0", start, start + 18));
    }
    const resume = 440;
    for (let i = 0; i < 10; i++) {
      const start = resume + i * 20;
      turns.push(turn(i % 2 === 0 ? "local" : "remote_0", start, start + 18));
    }

    const passages = derivePassages(turns);
    expect(passages.length).toBeGreaterThanOrEqual(2);
    expect(passages.some((p) => Math.abs(p.start - resume) < 1)).toBe(true);
  });

  test("an explicit capture pause always cuts", () => {
    const turns: DigestTurn[] = [];
    for (let i = 0; i < 20; i++) {
      const start = i * 20;
      turns.push(turn("local", start, start + 19));
    }
    const pauses: DigestPause[] = [{ start: 200, end: 205 }];

    const passages = derivePassages(turns, pauses);
    expect(passages.some((p) => Math.abs(p.start - 200) < 1)).toBe(true);
  });

  test("a capture pause beats a nearby gap cut for its boundary", () => {
    // The collision real recordings produce: the room goes quiet a dozen
    // seconds BEFORE the user stops the recording. Both silences are cut
    // candidates and they are closer together than the seek floor — only one
    // survives, and it must be the pause, or the hatched splice on the tape
    // sits mid-passage instead of on a boundary.
    const turns: DigestTurn[] = [];
    let cursor = 0;
    const speak = (seconds: number) => {
      turns.push(turn(turns.length % 2 === 0 ? "local" : "remote_0", cursor, cursor + seconds));
      cursor += seconds;
    };
    for (let i = 0; i < 20; i++) speak(6); // 0–120, dense
    cursor += 11; // the pre-pause lull (a gap cut candidate at 131)
    speak(4); // 131–135
    const pauseStart = cursor; // 135: recording stopped here
    cursor += 12;
    for (let i = 0; i < 20; i++) speak(6); // dense again

    const passages = derivePassages(turns, [{ start: pauseStart, end: pauseStart + 12 }]);
    expect(passages.some((p) => Math.abs(p.start - pauseStart) < 0.5)).toBe(true);
    expect(passages.some((p) => Math.abs(p.start - 131) < 0.5)).toBe(false);
  });

  test("no passage is shorter than the seek floor", () => {
    // Pauses every ten seconds would shred the tape into slivers.
    const turns: DigestTurn[] = [];
    for (let i = 0; i < 40; i++) {
      const start = i * 10;
      turns.push(turn("local", start, start + 9));
    }
    const pauses: DigestPause[] = [];
    for (let i = 1; i < 40; i++) pauses.push({ start: i * 10, end: null });

    const passages = derivePassages(turns, pauses);
    for (const p of passages) {
      expect(p.end - p.start).toBeGreaterThanOrEqual(MINIMUM_PASSAGE_SECONDS);
    }
  });

  test("voice count and shares come from turn time, not wall time", () => {
    // 100s passage, only 30s of speech in it — a share denominator taken
    // from the span would deflate both speakers.
    const turns = [turn("local", 0, 20), turn("remote_0", 20, 30)];
    const passages = derivePassages(turns, [], 100);
    expect(passages.length).toBe(1);

    const passage = passages[0];
    expect(passage.voices.length).toBe(2);
    expect(passageSpeakingTime(passage)).toBe(30);
    expect(Math.abs(passageShare(passage, "local") - 2 / 3)).toBeLessThan(0.001);
    expect(Math.abs(passageShare(passage, "remote_0") - 1 / 3)).toBeLessThan(0.001);
    expect(dominantVoice(passage)).toBe("local");
  });

  test("fragmented alternating turns do not inflate the voice count", () => {
    // The merger stores simultaneous speech as alternating micro-turns. The
    // count must see two people, not forty.
    const turns: DigestTurn[] = [];
    for (let i = 0; i < 40; i++) {
      const start = i * 2;
      turns.push(turn(i % 2 === 0 ? "local" : "remote_0", start, start + 2));
    }
    const passages = derivePassages(turns, [], 80);
    expect(passages.every((p) => p.voices.length === 2)).toBe(true);
  });

  test("voices are ordered by first appearance in the passage", () => {
    const turns = [
      turn("remote_1", 0, 10),
      turn("local", 10, 20),
      turn("remote_0", 20, 30),
      turn("local", 30, 40),
    ];
    const passages = derivePassages(turns, [], 40);
    expect(passages[0].voices).toEqual(["remote_1", "local", "remote_0"]);
  });

  test("notes blocks land on passages by overlap, not by index", () => {
    const passages = [
      { index: 0, start: 0, end: 100 },
      { index: 1, start: 100, end: 200 },
    ];
    // A run written against an older segmentation: its first block covers
    // what is now the SECOND passage. Index-matching would shift the tape.
    const blocks = [
      { start: 110, end: 190, title: "Cutover date", summary: "Weekend of the 14th." },
    ];

    const titled = titlePassages(passages, blocks);
    expect(titled[0].title).toBeNull();
    expect(titled[1].title).toBe("Cutover date");
    expect(titled[1].summary).toBe("Weekend of the 14th.");
  });

  test("passages tile the timeline without gaps or overlaps", () => {
    const turns: DigestTurn[] = [];
    for (let i = 0; i < 60; i++) {
      const start = i * 15;
      turns.push(turn(i % 3 === 0 ? "local" : "remote_0", start, start + 12));
    }
    const pauses: DigestPause[] = [
      { start: 180, end: 190 },
      { start: 500, end: 510 },
    ];

    const passages = derivePassages(turns, pauses);
    expect(passages.length).toBeGreaterThan(1);
    for (let i = 1; i < passages.length; i++) {
      expect(passages[i - 1].end).toBe(passages[i].start);
    }
    expect(passages.map((p) => p.index)).toEqual(passages.map((_, i) => i));
  });

  test("dense turn-taking punctuated by topic silences cuts only on the silences", () => {
    // The shape of every real conversation, and the one a percentile rule
    // gets wrong: a dense mass of ~0.35s turn-taking gaps plus a handful of
    // long silences. The 90th percentile of this distribution is 0.35s,
    // which would make EVERY gap a boundary and slice the tape arbitrarily.
    const turns: DigestTurn[] = [];
    let cursor = 0;
    const boundaries: number[] = [];

    for (let block = 0; block < 5; block++) {
      if (block > 0) {
        cursor += 10; // the topic silence
        boundaries.push(cursor);
      }
      for (let line = 0; line < 12; line++) {
        if (line > 0) cursor += 0.35; // ordinary turn-taking
        const speaker = line % 2 === 0 ? "local" : "remote_0";
        turns.push(turn(speaker, cursor, cursor + 5));
        cursor += 5;
      }
    }

    const passages = derivePassages(turns);

    // One passage per block — not one per 30 seconds.
    expect(passages.length).toBe(5);
    for (const boundary of boundaries) {
      expect(passages.some((p) => Math.abs(p.start - boundary) < 0.5)).toBe(true);
    }
  });

  test("passage count stays within what the meeting can hold", () => {
    // Many long silences in a short meeting: capacity, not candidate count,
    // decides how many passages there are.
    const turns: DigestTurn[] = [];
    let cursor = 0;
    for (let i = 0; i < 20; i++) {
      turns.push(turn("local", cursor, cursor + 4));
      cursor += 4 + 8; // every gap is a "significant" silence
    }
    const span = cursor - 8;
    const capacity = Math.floor(span / MINIMUM_PASSAGE_SECONDS);

    const passages = derivePassages(turns);
    expect(passages.length).toBeLessThanOrEqual(capacity);
    expect(
      passages.every((p) => p.end - p.start >= MINIMUM_PASSAGE_SECONDS),
    ).toBe(true);
  });

  test("a very tight transcript does not cut inside the turn-taking noise", () => {
    // The failure mode a purely median-relative threshold has: when turns
    // are packed at 0.1s apart, median × 4 is 0.4s and every gap qualifies
    // again. The jump rule keeps the 0.1s mass below the seam.
    const turns: DigestTurn[] = [];
    let cursor = 0;
    const boundaries: number[] = [];
    for (let block = 0; block < 4; block++) {
      if (block > 0) {
        cursor += 9;
        boundaries.push(cursor);
      }
      for (let line = 0; line < 30; line++) {
        if (line > 0) cursor += 0.1;
        turns.push(turn(line % 2 === 0 ? "local" : "remote_0", cursor, cursor + 2));
        cursor += 2;
      }
    }

    const passages = derivePassages(turns);
    expect(passages.length).toBe(4);
    for (const boundary of boundaries) {
      expect(passages.some((p) => Math.abs(p.start - boundary) < 0.5)).toBe(true);
    }
  });
});

// ── The digest document ───────────────────────────────────────────────

describe("buildMeetingDigest", () => {
  test("assembles a versioned, self-describing document", () => {
    const turns = [
      turn("local", 0, 20, "Let's get started with the plan."),
      turn("remote_0", 21, 40, "Sounds good."),
    ];
    const digest = buildMeetingDigest({
      meetingId: "6E4A0000-0000-0000-0000-000000000001",
      title: "Weekly sync",
      createdAt: "2026-08-23T16:31:00Z",
      duration: 45,
      audioRevision: 3,
      turns,
      pauses: [],
    });

    expect(digest.schema).toBe(DIGEST_SCHEMA);
    expect(digest.meetingId).toBe("6E4A0000-0000-0000-0000-000000000001");
    expect(digest.title).toBe("Weekly sync");
    expect(digest.duration).toBe(45);
    expect(digest.generator.audioRevision).toBe(3);
    expect(digest.generator.minimumPassageSeconds).toBe(MINIMUM_PASSAGE_SECONDS);
    expect(digest.passages.length).toBe(1);
    expect(digest.passages[0].excerpt).toBe("Let's get started with the plan.");
    expect(digest.passages[0].turns.length).toBe(2);
    expect(digest.voices.map((v) => v.id)).toEqual(["local", "remote_0"]);
    expect(digest.energy.values.length).toBeGreaterThan(0);
  });

  test("voices roster puts you first, then the room by talk time", () => {
    const turns = [
      turn("remote_1", 0, 5),
      turn("remote_0", 5, 30),
      turn("local", 30, 40),
    ];
    const voices = deriveVoices(turns);
    expect(voices.map((v) => v.id)).toEqual(["local", "remote_0", "remote_1"]);
    const totalShare = voices.reduce((sum, v) => sum + v.share, 0);
    expect(Math.abs(totalShare - 1)).toBeLessThan(0.001);
  });

  test("a long excerpt is trimmed at a word boundary", () => {
    const words = Array.from({ length: 40 }, (_, i) => `word${i}`).join(" ");
    const digest = buildMeetingDigest({
      meetingId: "m",
      turns: [turn("local", 0, 10, words)],
    });
    expect(digest.passages[0].excerpt.endsWith("…")).toBe(true);
    expect(digest.passages[0].excerpt.split(/\s+/).length).toBe(16);
  });

  test("energy sits on a fixed scale, not this meeting's own peak", () => {
    const turns: DigestTurn[] = [];
    for (let i = 0; i < 30; i++) {
      turns.push(turn(i % 2 === 0 ? "local" : "remote_0", i * 4, i * 4 + 3.5));
    }
    const digest = buildMeetingDigest({ meetingId: "m", turns, duration: 120 });
    const values = digest.energy.values;
    expect(values.every((v) => v >= 0 && v <= 1)).toBe(true);
    // Two people trading the floor every four seconds is a real conversation
    // and still nowhere near the ceiling — which takes four voices at roughly
    // eighteen changes a minute. A series that peaks at exactly 1 here is the
    // old per-meeting normalization coming back.
    expect(Math.max(...values)).toBeLessThan(1);
    expect(digest.energy.peak).toBe(Math.max(...values));
    expect(digest.energy.algo).toBe("velocity-voices-density/1");
  });

  test("a monologue reads quieter than the same minutes of conversation", () => {
    // Identical density and identical duration; the only difference is
    // whether the floor ever changes hands. This is the property the whole
    // metric exists for, and the property the previous one could not express.
    const solo: DigestTurn[] = [];
    for (let i = 0; i < 30; i++) solo.push(turn("local", i * 4, i * 4 + 3.5));

    const pair: DigestTurn[] = [];
    for (let i = 0; i < 30; i++) {
      pair.push(turn(i % 2 === 0 ? "local" : "remote_0", i * 4, i * 4 + 3.5));
    }

    const mean = (values: number[]) => values.reduce((a, b) => a + b, 0) / values.length;
    const soloEnergy = mean(buildMeetingDigest({ meetingId: "a", turns: solo, duration: 120 }).energy.values);
    const pairEnergy = mean(buildMeetingDigest({ meetingId: "b", turns: pair, duration: 120 }).energy.values);

    expect(pairEnergy).toBeGreaterThan(soloEnergy * 1.5);
  });

  test("a cut in dead air does not manufacture an empty passage", () => {
    // A capture pause after the last turn (or a duration padded past speech)
    // used to emit a trailing passage with zero turns, zero voices and an
    // empty excerpt — a seek target that goes nowhere. Found by composer
    // review of PR #213.
    const digest = buildMeetingDigest({
      meetingId: "m",
      duration: 200,
      turns: [
        turn("local", 0, 40),
        turn("remote_0", 41, 80),
      ],
      pauses: [{ start: 120, end: 150 }],
    });
    expect(digest.passages.every((p) => p.turns.length > 0)).toBe(true);
    expect(digest.passages.every((p) => p.voices.length > 0)).toBe(true);
    // Indexes stay dense after the skip.
    expect(digest.passages.map((p) => p.index)).toEqual(
      digest.passages.map((_, i) => i),
    );
  });

  test("an excerpt quotes speech, never the hold music", () => {
    // Providers emit non-speech audio as inline annotations. They are part of
    // the transcript and must survive in the turns, but a passage labelled
    // "[upbeat music]" describes nothing — and on the current library thirteen
    // of fourteen meetings opened with one.
    const digest = buildMeetingDigest({
      meetingId: "m",
      turns: [
        turn("local", 0, 3, "[upbeat music]"),
        turn("local", 3, 6, "[on hold music] Good. So here is where we landed."),
      ],
    });
    expect(digest.passages[0].excerpt).toBe("Good. So here is where we landed.");
  });

  test("a passage carries its own mean engagement", () => {
    // So a summary can ask which stretch was liveliest without resampling the
    // series itself — one answer, computed once, in the document.
    const turns: DigestTurn[] = [];
    // A quiet monologue, a topic-length silence, then the same minutes traded
    // rapidly between two people. The silence is what makes them two passages.
    for (let i = 0; i < 20; i++) turns.push(turn("local", i * 4, i * 4 + 3.5));
    const after = 20 * 4 + 25;
    for (let i = 0; i < 25; i++) {
      const at = after + i * 4;
      turns.push(turn(i % 2 === 0 ? "local" : "remote_0", at, at + 3.5));
    }
    const digest = buildMeetingDigest({ meetingId: "m", turns, duration: 220 });
    expect(digest.passages.length).toBe(2);
    expect(digest.passages.every((p) => p.energy >= 0 && p.energy <= 1)).toBe(true);
    // The conversation half must outscore the monologue half — that ordering
    // is the whole reason a summary can pick a passage worth quoting.
    expect(digest.passages[1].energy).toBeGreaterThan(digest.passages[0].energy);
  });

  test("silence reads as zero rather than as a floor", () => {
    // One turn at the start of a long recording. The stretch after it has no
    // speech at all and must score nothing — without the density term a lone
    // speaker change inside an empty window would still register.
    const digest = buildMeetingDigest({
      meetingId: "m",
      turns: [turn("local", 0, 6), turn("remote_0", 6, 10), turn("local", 200, 206)],
      duration: 210,
    });
    expect(Math.min(...digest.energy.values)).toBe(0);
  });
});

// ── The real 5:02 — genuine turns, five speakers, one capture pause ──

describe("meeting-sample fixture", () => {
  const digest = buildMeetingDigest({
    meetingId: "fixture",
    title: sample.title,
    duration: sample.duration,
    turns: sample.turns as DigestTurn[],
    pauses: sample.pauses as DigestPause[],
  });

  test("derives a multi-passage navigator from gaps alone", () => {
    expect(digest.passages.length).toBeGreaterThanOrEqual(2);
    // Passages tile the recording.
    for (let i = 1; i < digest.passages.length; i++) {
      expect(digest.passages[i - 1].end).toBe(digest.passages[i].start);
    }
  });

  test("the capture pause forces a splice", () => {
    const pauseStart = sample.pauses[0].start;
    expect(
      digest.passages.some((p) => Math.abs(p.start - pauseStart) < 0.5),
    ).toBe(true);
  });

  test("all five voices survive with you first", () => {
    expect(digest.voices.length).toBe(5);
    expect(digest.voices[0].id).toBe("local");
    expect(digest.voices.every((v) => v.speakingTime > 0)).toBe(true);
  });

  test("round-trips through JSON as a plain document", () => {
    const parsed = JSON.parse(JSON.stringify(digest));
    expect(parsed.schema).toBe(DIGEST_SCHEMA);
    expect(parsed.passages.length).toBe(digest.passages.length);
    expect(parsed.energy.values.length).toBe(digest.energy.values.length);
  });
});

// ── Long-meeting segmentation ─────────────────────────────────────────
// The gap seam answers "where did the silences separate". On a long
// continuous conversation it correctly answers "nowhere", which used to
// yield one passage spanning ninety-nine minutes. These pin the second
// question: is what came back still aimable?

describe("derivePassages over long meetings", () => {
  /** One hour of even turn-taking: uniform gaps, so no seam exists. */
  function continuous(seconds: number, step = 20.5): DigestTurn[] {
    const turns: DigestTurn[] = [];
    for (let start = 0; start + step < seconds; start += step) {
      turns.push(turn(turns.length % 2 === 0 ? "local" : "remote_0", start, start + step - 0.5));
    }
    return turns;
  }

  test("a continuous meeting still segments into aimable passages", () => {
    const passages = derivePassages(continuous(3600));
    // Without the target rule this is 1. With it, roughly one per target.
    expect(passages.length).toBeGreaterThan(5);
    for (const passage of passages) {
      expect(passage.end - passage.start).toBeLessThanOrEqual(TARGET_PASSAGE_SECONDS * 1.5 + 0.01);
    }
  });

  test("passages still tile the timeline after subdivision", () => {
    const passages = derivePassages(continuous(3600));
    for (let i = 1; i < passages.length; i++) {
      expect(passages[i].start).toBe(passages[i - 1].end);
    }
  });

  test("subdivision cuts land on silences, never on a clock", () => {
    const turns = continuous(3600);
    // Every real gap starts where some turn starts.
    const gapStarts = new Set(turns.map((t) => t.start));
    const passages = derivePassages(turns);
    for (let i = 1; i < passages.length; i++) {
      expect(gapStarts.has(passages[i].start)).toBe(true);
    }
  });

  test("an unbroken stretch stays whole without stopping the rest", () => {
    // Twelve minutes of single-turn monologue — no silence to cut on —
    // followed by half an hour of ordinary turn-taking.
    const turns: DigestTurn[] = [turn("local", 0, 720, "one long uninterrupted answer")];
    for (let start = 721; start < 2500; start += 20.5) {
      turns.push(turn(turns.length % 2 === 0 ? "local" : "remote_0", start, start + 20));
    }
    const passages = derivePassages(turns);
    // The monologue cannot be split, so it survives at full length …
    expect(passages[0].end - passages[0].start).toBeGreaterThan(TARGET_PASSAGE_SECONDS * 1.5);
    // … and the conversation after it still segments.
    expect(passages.length).toBeGreaterThan(2);
  });

  test("short meetings are untouched by the target rule", () => {
    // Four minutes, under the target: one passage, exactly as before.
    const turns = continuous(240);
    expect(derivePassages(turns).length).toBe(1);
  });
});

// ── Themes ────────────────────────────────────────────────────────────

describe("groupPassages", () => {
  const passages = [
    { index: 0, start: 0, end: 100 },
    { index: 1, start: 100, end: 200 },
    { index: 2, start: 200, end: 300 },
    { index: 3, start: 300, end: 400 },
  ];

  test("no blocks yields no themes", () => {
    expect(groupPassages(passages, [])).toEqual([]);
  });

  test("a block covering several passages becomes one theme", () => {
    const themes = groupPassages(passages, [{ start: 0, end: 300, title: "Funding" }]);
    expect(themes.length).toBe(1);
    expect(themes[0].title).toBe("Funding");
    expect(themes[0].passages).toEqual([0, 1, 2]);
    expect(themes[0].start).toBe(0);
    expect(themes[0].end).toBe(300);
  });

  test("a discontiguous block splits rather than spanning a hole", () => {
    // Same subject at both ends, a different one in the middle: three themes,
    // not one theme with a gap in it.
    const themes = groupPassages(passages, [
      { start: 0, end: 100, title: "Growth" },
      { start: 100, end: 300, title: "Funding" },
      { start: 300, end: 400, title: "Growth" },
    ]);
    expect(themes.map((t) => t.title)).toEqual(["Growth", "Funding", "Growth"]);
    expect(themes.map((t) => t.passages)).toEqual([[0], [1, 2], [3]]);
  });

  test("a passage matching no block belongs to no theme", () => {
    const themes = groupPassages(passages, [{ start: 200, end: 400, title: "Later" }]);
    expect(themes.length).toBe(1);
    expect(themes[0].passages).toEqual([2, 3]);
  });

  test("an untitled block still groups, under an addressable label", () => {
    const themes = groupPassages(passages, [{ start: 0, end: 200, title: "  " }]);
    expect(themes.length).toBe(1);
    expect(themes[0].passages).toEqual([0, 1]);
    expect(themes[0].title.length).toBeGreaterThan(0);
  });

  test("themes are indexed in order", () => {
    const themes = groupPassages(passages, [
      { start: 0, end: 200, title: "A" },
      { start: 200, end: 400, title: "B" },
    ]);
    expect(themes.map((t) => t.index)).toEqual([0, 1]);
  });
});

describe("buildMeetingDigest themes", () => {
  test("a fresh digest carries no themes and does not wait for any", () => {
    const digest = buildMeetingDigest({
      meetingId: "m1",
      turns: [turn("local", 0, 30), turn("remote_0", 31, 60)],
    });
    expect(digest.themes).toEqual([]);
    expect(digest.passages.length).toBeGreaterThan(0);
  });

  test("theme blocks title and group the passages they cover", () => {
    // Forty minutes of even turn-taking, so segmentation is structural and
    // the blocks land on whatever passages came back.
    const turns: DigestTurn[] = [];
    for (let start = 0; start + 20.5 < 2400; start += 20.5) {
      turns.push(turn(turns.length % 2 === 0 ? "local" : "remote_0", start, start + 20));
    }
    const digest = buildMeetingDigest({
      meetingId: "m1",
      turns,
      themes: [
        { start: 0, end: 1200, title: "Funding", summary: "Where the round stands" },
        { start: 1200, end: 2400, title: "Hiring" },
      ],
    });
    expect(digest.themes.length).toBe(2);
    expect(digest.themes.map((t) => t.title)).toEqual(["Funding", "Hiring"]);
    // Every passage is claimed, in order, exactly once.
    const claimed = digest.themes.flatMap((t) => t.passages);
    expect(claimed).toEqual(digest.passages.map((p) => p.index));
    // Grouping only: a theme spanning four passages must not stamp its title
    // on each of them, or the strip prints one heading four times.
    expect(digest.passages.every((p) => p.title === null)).toBe(true);
  });

  test("a digest built without blocks is titled and grouped by nothing", () => {
    const digest = buildMeetingDigest({
      meetingId: "m1",
      turns: [turn("local", 0, 30), turn("remote_0", 31, 60)],
    });
    expect(digest.themes).toEqual([]);
    expect(digest.passages.every((p) => p.title === null)).toBe(true);
  });

  test("the generator records the target it segmented against", () => {
    const digest = buildMeetingDigest({ meetingId: "m1", turns: [turn("local", 0, 30)] });
    expect(digest.generator.targetPassageSeconds).toBe(TARGET_PASSAGE_SECONDS);
    expect(digest.generator.algo).toBe("largest-gap-jump+target-subdivide");
  });
});
