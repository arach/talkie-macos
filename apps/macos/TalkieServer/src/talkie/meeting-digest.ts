/**
 * Meeting digest — the single implementation of meeting-structure derivation.
 *
 * This module segments a meeting into passages (the seek targets behind the
 * tape), derives the turn-based energy envelope, and assembles the whole
 * thing into a `talkie.meeting.digest/3` document. It replaces two earlier
 * copies of the same algorithm — MeetingChapters.swift in TalkieKit and
 * derivePassages() in the design studio — which had already disagreed with
 * each other. Everything that wants meeting structure (the app's tape viewer,
 * the studio, the user's own tooling) consumes this one implementation, via
 * POST /v1/meeting/digest or the digest files it produces.
 *
 * Passages are computed from the stored turns and pauses, never from a notes
 * run. That is deliberate: the tape is a CONTROL, and a control that only
 * appears once someone presses Generate is not one. A notes run that carries
 * titles and summaries decorates existing passages via `titlePassages`.
 *
 * What this deliberately does NOT compute is overlap. The merge groups a
 * globally time-sorted word stream by speaker, so genuinely simultaneous
 * speech is stored as alternating micro-turns, and the word-level intervals
 * that could recover it are not persisted. A distinct-voice count per passage
 * is immune to that artifact — fragmenting one turn into forty does not
 * invent a speaker — which is why the digest reports how many voices a
 * passage held rather than how much of it was crosstalk.
 *
 * The digest is a USER-FACING document ("your data, your files"): it is
 * written as a .json sibling next to the meeting's .md transcript. Keep the
 * schema legible and versioned; breaking changes bump the `schema` string.
 */

// ── Inputs ────────────────────────────────────────────────────────────

export interface DigestTurn {
  speakerID: string;
  speakerLabel: string;
  start: number;
  end: number;
  text: string;
}

export interface DigestPause {
  start: number;
  /** Null/absent when the capture was still paused at finalize. */
  end?: number | null;
}

export interface MeetingDigestInput {
  meetingId: string;
  title?: string | null;
  /** ISO-8601 creation time of the meeting, echoed into the document. */
  createdAt?: string | null;
  duration?: number | null;
  /**
   * The meeting's annotation revision (assets.meetingAudioRevision) at the
   * time the digest was requested. Echoed into `generator.audioRevision` so
   * consumers can tell a stale digest from a current one.
   */
  audioRevision?: number | null;
  turns: DigestTurn[];
  pauses?: DigestPause[];
  /**
   * Subject blocks from a notes run, used to title and group the passages
   * this build derives. Optional by design: the structure comes from the
   * audio, and these only decorate it. Absent means an untitled, ungrouped
   * tape — which is a working tape, not a degraded one.
   */
  themes?: DigestBlock[];
}

/** A titled span from a notes run, matched onto passages by overlap. */
export interface DigestBlock {
  start: number;
  end: number;
  title?: string | null;
  summary?: string | null;
}

// ── Document ──────────────────────────────────────────────────────────

export const DIGEST_SCHEMA = "talkie.meeting.digest/3";

export interface DigestVoice {
  id: string;
  label: string;
  /** Total seconds this voice spent speaking. */
  speakingTime: number;
  /** Fraction of all speaking time, 0…1. */
  share: number;
  turnCount: number;
}

export interface DigestPassageTurn {
  voice: string;
  start: number;
  end: number;
  text: string;
}

export interface DigestPassage {
  index: number;
  start: number;
  end: number;
  /** Distinct voice ids, in first-appearance order within this passage. */
  voices: string[];
  /**
   * Speaking seconds per voice, clipped to the passage — a turn straddling a
   * boundary is counted on each side only for the part that falls there. The
   * share denominator is the sum of these, NOT the passage span: a passage
   * with a long silence in it would otherwise deflate everyone who spoke.
   */
  shares: Record<string, number>;
  /** Opening words of the passage — its honest label before any notes run. */
  excerpt: string;
  /**
   * Mean engagement across this passage, on the same fixed scale as
   * `energy.values`.
   *
   * Carried per passage so a summary can ask "which stretch of this meeting
   * was the liveliest" without resampling the series itself. That question
   * has one answer, and it belongs here rather than in each viewer's
   * arithmetic — the same rule the rest of this document follows.
   */
  energy: number;
  /** Title/summary from a notes run, when one has decorated this passage. */
  title: string | null;
  summary: string | null;
  /** Turns overlapping this passage (unclipped; a straddler appears twice). */
  turns: DigestPassageTurn[];
}

export interface DigestEnergy {
  start: number;
  end: number;
  /**
   * How the values were computed, so a consumer can tell a v2 series from a
   * re-derivation of its own. Bumped independently of the schema when the
   * terms change but the document shape does not.
   */
  algo: string;
  /**
   * The largest value in `values`.
   *
   * Present because the series is NOT normalized. A surface that wants this
   * meeting's full dynamic range — the detail tape, where you are looking at
   * one meeting — divides by this. A surface comparing meetings to each other
   * — a Home row — uses the values as they are. Storing the peak lets both
   * exist without the document picking a side.
   */
  peak: number;
  /** Normalized busy-ness per bucket, 0…1; values.length buckets. */
  values: number[];
}

/**
 * A run of consecutive passages that belong to one subject.
 *
 * Themes are the only part of this document that are not derived from the
 * audio, and they are additive for that reason: passages segment a meeting
 * structurally and always exist, while themes arrive only when a notes run
 * has said what the meeting was ABOUT. A viewer with no themes still has a
 * navigable tape; a viewer with them can collapse ninety minutes into a
 * handful of headings. Nothing here waits on a provider.
 *
 * Themes never overlap and never reorder: each one owns a contiguous,
 * ascending slice of `passages`, and a passage belongs to at most one.
 */
export interface DigestTheme {
  index: number;
  title: string;
  summary: string | null;
  /** Start of this theme's first passage. */
  start: number;
  /** End of this theme's last passage. */
  end: number;
  /** Indices into `passages` — contiguous and ascending. */
  passages: number[];
}

export interface MeetingDigest {
  schema: typeof DIGEST_SCHEMA;
  meetingId: string;
  title: string | null;
  createdAt: string | null;
  generatedAt: string;
  duration: number;
  generator: {
    name: string;
    algo: string;
    jumpRatio: number;
    minimumPassageSeconds: number;
    targetPassageSeconds: number;
    audioRevision: number | null;
  };
  voices: DigestVoice[];
  passages: DigestPassage[];
  /**
   * Empty until a notes run groups the passages. Additive to the schema: a
   * consumer that does not know about themes reads the same document it
   * always did.
   */
  themes: DigestTheme[];
  energy: DigestEnergy;
  pauses: { start: number; end: number | null }[];
}

// ── Editorial constants ───────────────────────────────────────────────

/**
 * Shortest span that can still be a useful seek target.
 *
 * A passage is something you aim at and jump to. Below roughly half a minute
 * it stops being a destination and becomes a sliver — too small to hit with a
 * pointer, too short to summarize. This is the one genuinely editorial
 * constant here; every other bound is derived from it or from the recording's
 * own gap distribution.
 */
export const MINIMUM_PASSAGE_SECONDS = 30;

/**
 * How large the multiplicative jump between adjacent sorted gaps must be
 * before it counts as the seam between two populations.
 *
 * A real conversation's gap distribution is bimodal — a dense mass of
 * turn-taking pauses, plus a handful of long silences where the subject
 * actually changed. Earlier revisions tried to name the boundary with a
 * constant: a percentile (which lands inside the dense mass — on a
 * five-minute, five-person meeting the 90th percentile is 0.35s and every gap
 * becomes a boundary), then the median times a multiple, then that with an
 * absolute floor bolted on because the multiple degenerates when the median
 * is 0.1s.
 *
 * Every one of those assumes a shape. This does not: sort the gaps, find the
 * largest ratio between neighbours, and put the threshold at the geometric
 * mean across that jump. The seam is wherever the data actually separates, so
 * a deliberate meeting and a rapid-fire one both segment on their own terms
 * without a floor to rescue them.
 */
export const BOUNDARY_JUMP_RATIO = 3.0;

/**
 * Longest a passage may run before it stops being a destination.
 *
 * BOUNDARY_JUMP_RATIO answers "where did this meeting's silences separate
 * into two populations". On a long, continuous conversation the honest answer
 * is "they did not" — two people trading turns for ninety-nine minutes have
 * one gap population, no jump clears the ratio, and the meeting comes back as
 * a single passage. That is a true description of the audio and a useless
 * control: a seek target spanning the whole recording is not one.
 *
 * So this is the second question, asked only of stretches the seam left
 * whole: is this still short enough to aim at? Five minutes is about the
 * longest span a reader will scrub into blind, and it keeps a ninety-minute
 * meeting near twenty passages — a list you can scroll rather than a wall.
 *
 * Note what this does NOT do: it never cuts on a clock. A stretch over the
 * target is split at the largest silence inside it, so every boundary in this
 * module still comes from the recording. A stretch with no usable silence
 * stays whole and long, which is the honest answer for unbroken speech.
 */
export const TARGET_PASSAGE_SECONDS = 300;

/**
 * How far past the target a span may run before it is worth splitting.
 *
 * Splitting the moment a span clears the target produces runts: a 400-second
 * stretch cut at its 300-second mark leaves 100 seconds behind, and the tape
 * fills with slivers that are technically passages and practically noise.
 * Allowing half a target of slack means a span settles anywhere in roughly
 * five to seven minutes instead of being sawn down to the line.
 */
const SPLIT_SLACK = 1.5;

/**
 * Sub-10ms gaps are merge artefacts, not silences; including them
 * manufactures an enormous ratio at the bottom of the sort.
 */
const MERGE_ARTIFACT_GAP_SECONDS = 0.01;

/**
 * Nominal seconds per energy bucket. Two seconds is the finest slice of a
 * conversation that still means "a moment" rather than "a syllable"; viewers
 * resample to their own width from here.
 */
export const ENERGY_BUCKET_SECONDS = 2;

/**
 * What the energy series weighs, and why velocity leads.
 *
 * The first version of this weighted density at 0.62 and voice count at 0.38,
 * then divided the whole series by the meeting's own loudest bucket. Both
 * halves of that turned out to be wrong, and the failure was only visible
 * once the series was drawn next to itself across several meetings:
 *
 *   - DENSITY SATURATES. In a real meeting somebody is talking almost all of
 *     the time, so a term measuring "was speech happening" sits at its ceiling
 *     from the first minute to the last. Weighted at 0.62 it made the series a
 *     constant with notches cut into it where people breathed. On the sample
 *     meeting the stored values ran 0.986, 0.991, 0.995, 1, 0.991 — a flat
 *     line pretending to be a shape.
 *
 *   - PER-MEETING NORMALIZATION LIES ACROSS MEETINGS. Dividing by the local
 *     peak is right on a detail page, where you are looking at one meeting and
 *     want its full range. On a list it makes every meeting peak at 1, so a
 *     one-voice dictation — whose density barely varies at all — printed at
 *     full height end to end and claimed maximum engagement for somebody
 *     talking to themselves.
 *
 * What actually varies, and what a person means when they point at a stretch
 * of a meeting and call it the lively part, is how fast the floor changed
 * hands. Four people finishing each other's sentences and one person reading a
 * status update have identical density and nothing else in common.
 *
 * So velocity leads. Density stays, at a quarter, precisely so silence still
 * reads as silence — without it a long gap containing one speaker change would
 * score as lively.
 *
 * Known limit: the merger stores genuinely simultaneous speech as alternating
 * micro-turns, so heavy crosstalk inflates velocity — a shouting match reads
 * hotter than an orderly debate of the same tempo. Accepted: crosstalk IS a
 * lively stretch, and true overlap is unrecoverable from this data (the
 * source stream is time-sorted words, not per-speaker tracks).
 */
/** Names the terms above, so a consumer can tell which generation it holds. */
const ENERGY_ALGO = "velocity-voices-density/1";

const ENERGY_VELOCITY_WEIGHT = 0.45;
const ENERGY_VOICES_WEIGHT = 0.3;
const ENERGY_DENSITY_WEIGHT = 0.25;

/**
 * Voice count at which the crowd term saturates. Beyond this the room is
 * simply "full" and extra speakers stop adding signal.
 */
const ENERGY_VOICES_CEILING = 4;

/**
 * Speaker changes per minute that count as a fully lively stretch.
 *
 * Fitted against the five-minute five-person sample, where the busiest
 * stretches run 15-20 changes per minute and the presented stretches run
 * 2-4. It wants checking against a recorded hour before anyone treats it as
 * settled; the synthetic long fixture cannot settle it.
 */
const ENERGY_VELOCITY_CEILING_PER_MINUTE = 18;

/**
 * How wide a window each sample looks through.
 *
 * Much wider than a bucket, and that is the point. Speaker changes are bursty:
 * measured inside a single two-second bucket the answer is 0 or 1 and the
 * series becomes noise rather than shape. Thirty seconds is about the shortest
 * stretch of a meeting anyone refers to as a stretch — and is already the
 * floor this file uses for a passage, so the two agree about what "a part of
 * the meeting" means.
 */
const ENERGY_WINDOW_SECONDS = 30;

/** An excerpt is a label, not a reading; trim it at a word boundary. */
const EXCERPT_WORD_LIMIT = 16;

// ── Passages ──────────────────────────────────────────────────────────

interface RawPassage {
  index: number;
  start: number;
  end: number;
  voices: string[];
  shares: Record<string, number>;
  turns: DigestTurn[];
}

/**
 * Segment a meeting from its stored turns and pauses.
 *
 * Returns an empty array when there is nothing to segment, and a single
 * passage when the meeting is too short or too uniform to split — which is
 * the honest answer for a meeting that never pauses for breath.
 */
export function derivePassages(
  turns: DigestTurn[],
  pauses: DigestPause[] = [],
  duration?: number | null,
): RawPassage[] {
  const ordered = turns
    .filter((t) => t.end > t.start)
    .sort((a, b) => a.start - b.start);
  if (ordered.length === 0) return [];

  const start = ordered[0].start;
  const end = Math.max(ordered[ordered.length - 1].end, duration ?? 0);
  if (end <= start) return [];

  // A meeting that cannot hold two passages is one passage.
  if (end - start < MINIMUM_PASSAGE_SECONDS * 2) {
    return [assemblePassage(0, start, end, ordered)];
  }

  const cuts = selectCuts(ordered, pauses, start, end);

  const passages: RawPassage[] = [];
  let lowerBound = start;
  [...cuts, end].forEach((cut) => {
    const slice = ordered.filter((t) => t.start < cut && t.end > lowerBound);
    // A span with no speech in it is not a passage. It happens when a cut
    // lands inside dead air — a capture pause after the last turn, or a
    // duration padded past speech — and the previous revision emitted it
    // anyway: zero turns, zero voices, an empty excerpt, a seek target that
    // goes nowhere. Skipping it here means the neighbouring passage's END
    // still marks where its speech stopped; the silent tail simply belongs
    // to no passage, which is the honest description of it.
    if (slice.length === 0) {
      lowerBound = cut;
      return;
    }
    passages.push(assemblePassage(passages.length, lowerBound, cut, slice));
    lowerBound = cut;
  });
  return passages;
}

/**
 * Times where the meeting plausibly changed subject, spacing-filtered.
 *
 * Two sources, both structural: an explicit capture pause (the strongest
 * signal there is — somebody stopped the recording), and a silence long
 * enough to sit past the seam in this meeting's own gap distribution.
 *
 * Pauses claim their cuts FIRST. On real recordings the two sources collide:
 * the silence the annotator hears just before a capture pause is often also
 * the largest gap in the distribution, a few seconds ahead of where the user
 * actually stopped recording. A first-come-wins spacing walk would keep that
 * gap cut and drop the pause — putting the boundary near the splice instead
 * of on it. So pause cuts are laid down first, and gap cuts fill whatever
 * room remains, most significant silence first.
 */
function selectCuts(
  turns: DigestTurn[],
  pauses: DigestPause[],
  start: number,
  end: number,
): number[] {
  // A meeting can only hold so many passages and still have each one be
  // worth aiming at. Derived from the span, not fixed.
  const span = turns[turns.length - 1].end - turns[0].start;
  const capacity = Math.max(Math.floor(span / MINIMUM_PASSAGE_SECONDS) - 1, 0);

  const kept = enforceMinimumSpacing(
    [...new Set(pauses.map((p) => p.start))].sort((a, b) => a - b),
    start,
    end,
  ).slice(0, capacity);

  const gaps: { at: number; length: number }[] = [];
  for (let i = 1; i < turns.length; i++) {
    const gap = turns[i].start - turns[i - 1].end;
    if (gap > 0) gaps.push({ at: turns[i].start, length: gap });
  }

  if (gaps.length > 0) {
    const threshold = boundaryThreshold(gaps.map((g) => g.length));

    // Longest first, so if the meeting cannot hold every candidate it keeps
    // the most significant silences rather than the earliest.
    const significant = gaps
      .filter((g) => g.length >= threshold)
      .sort((a, b) => b.length - a.length);

    for (const gap of significant) {
      if (kept.length >= capacity) break;
      if (clearsSpacing(gap.at, kept, start, end)) kept.push(gap.at);
    }
  }

  return subdivideLongSpans(kept, gaps, start, end, capacity);
}

/**
 * Split stretches the seam left longer than TARGET_PASSAGE_SECONDS.
 *
 * Repeatedly takes the widest span still over the target and cuts it at the
 * largest silence inside it. A span holding no silence that clears the
 * spacing floor is retired rather than abandoning the walk, so one unbroken
 * monologue cannot stop the rest of the meeting from segmenting.
 *
 * Terminates: every iteration either spends a cut (bounded by `capacity`) or
 * retires a span (bounded by the number of spans, which only grows when a cut
 * is spent).
 */
function subdivideLongSpans(
  kept: number[],
  gaps: { at: number; length: number }[],
  start: number,
  end: number,
  capacity: number,
): number[] {
  const cuts = [...kept].sort((a, b) => a - b);
  const retired = new Set<string>();

  while (cuts.length < capacity) {
    const bounds = [start, ...cuts, end];
    let widest = 0;
    let lower = -1;
    let upper = -1;
    for (let i = 1; i < bounds.length; i++) {
      const span = bounds[i] - bounds[i - 1];
      if (span <= widest) continue;
      if (retired.has(`${bounds[i - 1]}:${bounds[i]}`)) continue;
      widest = span;
      lower = bounds[i - 1];
      upper = bounds[i];
    }
    if (lower < 0 || widest <= TARGET_PASSAGE_SECONDS * SPLIT_SLACK) break;

    const cut = bestCutIn(gaps, lower, upper, cuts, start, end);
    if (!cut) {
      retired.add(`${lower}:${upper}`);
      continue;
    }
    cuts.push(cut.at);
    cuts.sort((a, b) => a - b);
  }

  return cuts;
}

/**
 * The best place to break one over-long span.
 *
 * Two things make a good cut and they pull against each other: the silence
 * should be a real one, and it should fall about a target's distance in, so
 * the passages either side are both worth aiming at. Taking the longest gap
 * alone fails badly on a transcript whose gaps are all the same length — every
 * candidate ties, the walk takes the earliest one each time, and a
 * ninety-minute meeting comes back as a hundred forty-second slivers. Taking
 * the nearest to target alone is just as wrong: it will pick a breath at
 * exactly five minutes over a four-minute silence ten seconds earlier.
 *
 * So score both. Length is the numerator because a real silence is the better
 * boundary; distance from the ideal cut divides it, measured in targets, so a
 * gap one whole target off must be twice the silence to win. Uniform gaps
 * reduce this to "nearest the target", which is the right default when the
 * recording offers no opinion.
 */
function bestCutIn(
  gaps: { at: number; length: number }[],
  lower: number,
  upper: number,
  cuts: number[],
  start: number,
  end: number,
): { at: number; length: number } | null {
  // A span under two targets wide has one cut left in it, so the ideal place
  // is the middle — that yields two passages of similar weight. A wider span
  // is walked a target at a time, and whatever is left over gets the same
  // treatment on the next pass.
  const span = upper - lower;
  const ideal =
    span < TARGET_PASSAGE_SECONDS * 2 ? lower + span / 2 : lower + TARGET_PASSAGE_SECONDS;
  let best: { at: number; length: number } | null = null;
  let bestScore = -Infinity;
  for (const gap of gaps) {
    if (gap.at <= lower || gap.at >= upper) continue;
    if (!clearsSpacing(gap.at, cuts, start, end)) continue;
    const score = gap.length / (1 + Math.abs(gap.at - ideal) / TARGET_PASSAGE_SECONDS);
    if (score > bestScore) {
      bestScore = score;
      best = gap;
    }
  }
  return best;
}

/** Whether a cut keeps every neighbouring passage at or above the floor. */
function clearsSpacing(cut: number, kept: number[], start: number, end: number): boolean {
  if (cut - start < MINIMUM_PASSAGE_SECONDS) return false;
  if (end - cut < MINIMUM_PASSAGE_SECONDS) return false;
  return kept.every((other) => Math.abs(other - cut) >= MINIMUM_PASSAGE_SECONDS);
}

/**
 * The gap length at which a silence stops being turn-taking.
 *
 * Returns Infinity when the gaps form one population — no jump clears
 * BOUNDARY_JUMP_RATIO — which yields no cuts and therefore one passage.
 */
function boundaryThreshold(lengths: number[]): number {
  const sorted = lengths
    .filter((l) => l > MERGE_ARTIFACT_GAP_SECONDS)
    .sort((a, b) => a - b);
  if (sorted.length < 2) return Infinity;

  let bestRatio = 1;
  let seam = -1;
  for (let i = 1; i < sorted.length; i++) {
    if (sorted[i - 1] <= 0) continue;
    const ratio = sorted[i] / sorted[i - 1];
    if (ratio > bestRatio) {
      bestRatio = ratio;
      seam = i;
    }
  }

  if (seam <= 0 || bestRatio < BOUNDARY_JUMP_RATIO) return Infinity;
  return Math.sqrt(sorted[seam] * sorted[seam - 1]);
}

/**
 * Drop cuts that would produce a passage too short to aim at.
 *
 * Walks forward keeping the first cut that clears the floor, which biases
 * toward earlier boundaries — the start of a topic rather than its tail.
 */
function enforceMinimumSpacing(cuts: number[], start: number, end: number): number[] {
  const kept: number[] = [];
  let lowerBound = start;
  for (const cut of cuts) {
    if (cut <= lowerBound) continue;
    if (cut - lowerBound < MINIMUM_PASSAGE_SECONDS) continue;
    if (end - cut < MINIMUM_PASSAGE_SECONDS) break;
    kept.push(cut);
    lowerBound = cut;
  }
  return kept;
}

function assemblePassage(
  index: number,
  start: number,
  end: number,
  turns: DigestTurn[],
): RawPassage {
  const voices: string[] = [];
  const shares: Record<string, number> = {};
  for (const turn of turns) {
    // Clip to the passage so a turn straddling a boundary is counted on each
    // side only for the part that actually falls there.
    const held = overlapLength(start, end, turn.start, turn.end);
    if (held <= 0) continue;
    if (!(turn.speakerID in shares)) voices.push(turn.speakerID);
    shares[turn.speakerID] = (shares[turn.speakerID] ?? 0) + held;
  }
  return { index, start, end, voices, shares, turns };
}

function overlapLength(aStart: number, aEnd: number, bStart: number, bEnd: number): number {
  return Math.max(0, Math.min(aEnd, bEnd) - Math.max(aStart, bStart));
}

// ── Passage helpers (shared semantics for every consumer) ─────────────

/** Total time anybody spent speaking in the passage — the share denominator. */
export function passageSpeakingTime(passage: { shares: Record<string, number> }): number {
  return Object.values(passage.shares).reduce((sum, held) => sum + held, 0);
}

/** Fraction of the passage's speaking time belonging to `voice`, 0…1. */
export function passageShare(
  passage: { shares: Record<string, number> },
  voice: string,
): number {
  const total = passageSpeakingTime(passage);
  const held = passage.shares[voice];
  if (total <= 0 || held === undefined) return 0;
  return held / total;
}

/** Who held the floor longest in the passage, if anyone did. */
export function dominantVoice(passage: { shares: Record<string, number> }): string | null {
  let best: string | null = null;
  let bestHeld = -Infinity;
  for (const [voice, held] of Object.entries(passage.shares)) {
    if (held > bestHeld) {
      best = voice;
      bestHeld = held;
    }
  }
  return best;
}

/**
 * Group passages into themes from a notes run's subject blocks.
 *
 * The sibling of `titlePassages`, and matched the same way: by time overlap
 * rather than by index, so a run written against an earlier segmentation
 * still lands on the right spans. Where titling answers "what is this
 * passage", this answers "which passages are the same subject".
 *
 * Two rules keep the result a control rather than a second opinion:
 *
 *   - CONTIGUOUS ONLY. A block that best-matches passages 2, 3 and 7 yields a
 *     theme over 2–3 and another over 7, not one theme with a hole in it. A
 *     theme is a span you can collapse; a discontiguous set is not.
 *   - EVERY PASSAGE KEEPS ITS PLACE. Passages matching no block simply belong
 *     to no theme. They stay in `passages`, in order, and a viewer renders
 *     them between themes rather than hiding them.
 *
 * Returns [] for empty input, which is the same thing the structural build
 * emits — so "no notes run yet" and "a notes run that grouped nothing" are
 * indistinguishable to a consumer, as they should be.
 */
export function groupPassages<P extends { index: number; start: number; end: number }>(
  passages: P[],
  blocks: { start: number; end: number; title?: string | null; summary?: string | null }[],
): DigestTheme[] {
  if (passages.length === 0 || blocks.length === 0) return [];

  // Best-overlapping block per passage, or null where nothing overlaps.
  const assigned = passages.map((passage) => {
    let best = -1;
    let bestOverlap = 0;
    blocks.forEach((block, index) => {
      const overlap = overlapLength(passage.start, passage.end, block.start, block.end);
      if (overlap > bestOverlap) {
        best = index;
        bestOverlap = overlap;
      }
    });
    return best;
  });

  const themes: DigestTheme[] = [];
  let runStart = 0;
  while (runStart < passages.length) {
    const block = assigned[runStart];
    if (block < 0) {
      runStart += 1;
      continue;
    }
    let runEnd = runStart;
    while (runEnd + 1 < passages.length && assigned[runEnd + 1] === block) runEnd += 1;

    const members = passages.slice(runStart, runEnd + 1);
    const title = blocks[block].title?.trim();
    themes.push({
      index: themes.length,
      // A block with no title still groups; falling back to the span keeps
      // the theme addressable rather than dropping the grouping on the floor.
      title: title && title.length > 0 ? title : `Passages ${members[0].index + 1}–${members[members.length - 1].index + 1}`,
      summary: blocks[block].summary ?? null,
      start: members[0].start,
      end: members[members.length - 1].end,
      passages: members.map((passage) => passage.index),
    });
    runStart = runEnd + 1;
  }
  return themes;
}

/**
 * Decorate passages with titles and summaries from a notes run.
 *
 * Blocks are matched to passages by time overlap rather than by index, so a
 * run written against an earlier segmentation still lands its titles on the
 * right spans instead of shifting the whole tape by one.
 */
export function titlePassages<P extends { start: number; end: number }>(
  passages: (P & { title?: string | null; summary?: string | null })[],
  blocks: { start: number; end: number; title?: string | null; summary?: string | null }[],
): (P & { title: string | null; summary: string | null })[] {
  return passages.map((passage) => {
    let best: (typeof blocks)[number] | null = null;
    let bestOverlap = 0;
    for (const block of blocks) {
      const overlap = overlapLength(passage.start, passage.end, block.start, block.end);
      if (overlap > bestOverlap) {
        best = block;
        bestOverlap = overlap;
      }
    }
    return {
      ...passage,
      title: best?.title ?? null,
      summary: best?.summary ?? null,
    };
  });
}

// ── Energy ────────────────────────────────────────────────────────────

/**
 * An engagement series across the meeting, one value per bucket.
 *
 * Computed from the TURNS, not from the audio. A real RMS envelope would need
 * an audio decode pass and somewhere to cache the result, and it would exist
 * only for meetings recorded after that pass shipped. Turn-derived energy
 * needs neither, works on every meeting already in the library, and measures
 * the thing a navigator is actually for. Loudness within speech is mostly
 * microphone distance, which is noise.
 *
 * Values are 0…1 on a FIXED scale shared by every meeting, where 1 means four
 * or more people trading the floor about eighteen times a minute without a
 * gap. Nothing real reaches it, and that is deliberate: a shared ceiling is
 * what lets two meetings be compared in a list. A surface that wants one
 * meeting's own full range divides by `energy.peak`, which the document
 * carries for exactly that purpose.
 *
 * Each sample looks through a window much wider than its bucket, so
 * neighbouring samples overlap heavily and the series comes out as an envelope
 * without a separate smoothing pass.
 */
export function deriveEnergy(
  turns: DigestTurn[],
  start: number,
  end: number,
  buckets: number,
): number[] {
  if (buckets <= 0) return [];
  if (end <= start || turns.length === 0) {
    return new Array(buckets).fill(0);
  }

  const span = end - start;
  const ordered = [...turns].sort((a, b) => a.start - b.start);
  const half = ENERGY_WINDOW_SECONDS / 2;

  return Array.from({ length: buckets }, (_, index) => {
    const center = start + ((index + 0.5) / buckets) * span;
    // The window is clamped to the meeting so the first and last samples are
    // not diluted by time that does not exist — otherwise every recording
    // gets a fade-in and a fade-out it did not have.
    const from = Math.max(center - half, start);
    const to = Math.min(center + half, end);
    const width = to - from;
    if (width <= 0) return 0;

    let occupied = 0;
    let changes = 0;
    let previous: string | null = null;
    const voices = new Set<string>();

    for (const turn of ordered) {
      if (turn.end <= from) continue;
      if (turn.start >= to) break;
      const overlap = Math.min(to, turn.end) - Math.max(from, turn.start);
      if (overlap <= 0) continue;
      occupied += overlap;
      voices.add(turn.speakerID);
      if (previous !== null && turn.speakerID !== previous) changes += 1;
      previous = turn.speakerID;
    }

    if (voices.size === 0) return 0;

    // Occupancy can exceed the window when people overlap; that is
    // information, not an error, so clamp only at the top.
    const density = Math.min(occupied / width, 1);
    const crowd = Math.min(voices.size, ENERGY_VOICES_CEILING) / ENERGY_VOICES_CEILING;
    const perMinute = (changes / width) * 60;
    const velocity = Math.min(perMinute / ENERGY_VELOCITY_CEILING_PER_MINUTE, 1);

    return round3(
      velocity * ENERGY_VELOCITY_WEIGHT +
        crowd * ENERGY_VOICES_WEIGHT +
        density * ENERGY_DENSITY_WEIGHT,
    );
  });
}

// ── Digest assembly ───────────────────────────────────────────────────

/** Voices roster: you first, then the room by talk time. */
export function deriveVoices(turns: DigestTurn[]): DigestVoice[] {
  const byId = new Map<string, DigestVoice>();
  for (const turn of turns) {
    const entry = byId.get(turn.speakerID) ?? {
      id: turn.speakerID,
      label: turn.speakerLabel,
      speakingTime: 0,
      share: 0,
      turnCount: 0,
    };
    entry.speakingTime += Math.max(0, turn.end - turn.start);
    entry.turnCount += 1;
    byId.set(turn.speakerID, entry);
  }
  const voices = [...byId.values()];
  const total = voices.reduce((sum, v) => sum + v.speakingTime, 0);
  for (const voice of voices) {
    voice.share = total > 0 ? voice.speakingTime / total : 0;
  }
  return voices.sort((a, b) => {
    if (a.id === "local") return -1;
    if (b.id === "local") return 1;
    return b.speakingTime - a.speakingTime;
  });
}

/**
 * Transcriber annotations for audio that is not speech.
 *
 * Providers emit these inline — `[upbeat music]`, `[outro jingle]`,
 * `[on hold music]`, `[BLANK_AUDIO]` — and they are legitimately part of the
 * transcript. They are NOT something a person said, so an excerpt that quotes
 * one is quoting the hold music as the meeting's opening remark. On the
 * current library thirteen of fourteen meetings began with one.
 */
const NON_SPEECH_MARKER = /^\s*[\[(][^\])]*[\])]\s*/;

/** Drops leading annotations, keeping whatever speech follows them. */
function stripMarkers(text: string): string {
  let rest = text.trim();
  // A turn can open with several: "[on hold music] [beep] Right, so…".
  while (NON_SPEECH_MARKER.test(rest)) {
    const next = rest.replace(NON_SPEECH_MARKER, "");
    if (next === rest) break;
    rest = next;
  }
  return rest.trim();
}

/**
 * The first words actually SPOKEN in a stretch.
 *
 * Skips turns that carry no speech at all and strips annotations from the
 * front of the one it settles on, because an excerpt is used as a label —
 * a passage titled "[upbeat music]" tells you nothing about the passage, and
 * on a summary row it is actively worse than showing nothing.
 */
function excerptFrom(turns: DigestTurn[]): string {
  const spoken = turns
    .map((t) => stripMarkers(t.text))
    .find((text) => text.length > 0);
  if (!spoken) return "";
  const words = spoken.split(/\s+/);
  if (words.length <= EXCERPT_WORD_LIMIT) return words.join(" ");
  return `${words.slice(0, EXCERPT_WORD_LIMIT).join(" ")}…`;
}

/**
 * The energy block, including the peak the series was NOT divided by.
 *
 * `peak` is computed here rather than by every consumer so that "this
 * meeting's own maximum" has one answer. A viewer that recomputes it from the
 * values it happens to have resampled will get a different number, and two
 * surfaces disagreeing about how loud a meeting was is the bug this whole
 * document exists to prevent.
 */
function energyDocument(
  turns: DigestTurn[],
  start: number,
  end: number,
  buckets: number,
  span: number,
): DigestEnergy {
  const values = span > 0 ? deriveEnergy(turns, start, end, buckets) : [];
  return {
    start: round3(start),
    end: round3(end),
    algo: ENERGY_ALGO,
    peak: values.length > 0 ? round3(Math.max(...values)) : 0,
    values,
  };
}

/**
 * Mean engagement across a span of the energy series.
 *
 * Used to score passages against each other. A mean rather than a peak: one
 * loud exchange does not make a stretch the liveliest part of a meeting, and
 * the question being asked is which passage to quote, not which instant.
 */
function meanEnergy(energy: DigestEnergy, from: number, to: number): number {
  const values = energy.values;
  const span = energy.end - energy.start;
  if (values.length === 0 || span <= 0) return 0;
  const lo = Math.max(Math.floor(((from - energy.start) / span) * values.length), 0);
  const hi = Math.min(
    Math.max(Math.ceil(((to - energy.start) / span) * values.length), lo + 1),
    values.length,
  );
  let total = 0;
  for (let i = lo; i < hi; i++) total += values[i];
  return round3(total / (hi - lo));
}

/** Round timeline values so the document stays legible; 1ms is plenty. */
function round3(value: number): number {
  return Math.round(value * 1000) / 1000;
}

export function buildMeetingDigest(input: MeetingDigestInput): MeetingDigest {
  const pauses = input.pauses ?? [];
  const passages = derivePassages(input.turns, pauses, input.duration);
  // Decoration, applied after the structure exists and never affecting it:
  // the same passages come back whether or not a notes run has spoken.
  //
  // Grouping ONLY. Theme blocks deliberately do not title the passages they
  // cover: a block spans several passages, so stamping its title on each one
  // prints the same heading four times under a band that already said it
  // once. A passage's own label is its excerpt — the thing that distinguishes
  // it from its neighbours. `titlePassages` stays for a per-passage titling
  // source, which is a different decoration than this one.
  const blocks = input.themes ?? [];
  const themes = groupPassages(
    passages.map((passage) => ({ index: passage.index, start: passage.start, end: passage.end })),
    blocks,
  );

  const first = passages[0];
  const last = passages[passages.length - 1];
  const start = first?.start ?? 0;
  const end = last?.end ?? 0;
  const span = Math.max(end - start, 0);
  const buckets = Math.max(Math.round(span / ENERGY_BUCKET_SECONDS), 1);

  const duration = Math.max(input.duration ?? 0, end);
  const energy = energyDocument(input.turns, start, end, buckets, span);

  return {
    schema: DIGEST_SCHEMA,
    meetingId: input.meetingId,
    title: input.title ?? null,
    createdAt: input.createdAt ?? null,
    generatedAt: new Date().toISOString(),
    duration: round3(duration),
    generator: {
      name: "talkie-server/meeting-digest",
      algo: "largest-gap-jump+target-subdivide",
      jumpRatio: BOUNDARY_JUMP_RATIO,
      minimumPassageSeconds: MINIMUM_PASSAGE_SECONDS,
      targetPassageSeconds: TARGET_PASSAGE_SECONDS,
      audioRevision: input.audioRevision ?? null,
    },
    voices: deriveVoices(input.turns).map((voice) => ({
      ...voice,
      speakingTime: round3(voice.speakingTime),
      share: round3(voice.share),
    })),
    passages: passages.map((passage) => ({
      index: passage.index,
      start: round3(passage.start),
      end: round3(passage.end),
      energy: meanEnergy(energy, passage.start, passage.end),
      voices: passage.voices,
      shares: Object.fromEntries(
        Object.entries(passage.shares).map(([voice, held]) => [voice, round3(held)]),
      ),
      excerpt: excerptFrom(passage.turns),
      title: null,
      summary: null,
      turns: passage.turns.map((turn) => ({
        voice: turn.speakerID,
        start: round3(turn.start),
        end: round3(turn.end),
        text: turn.text,
      })),
    })),
    energy,
    themes,
    pauses: pauses.map((p) => ({ start: round3(p.start), end: p.end == null ? null : round3(p.end) })),
  };
}
