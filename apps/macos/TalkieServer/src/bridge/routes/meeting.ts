/**
 * Meeting Routes
 *
 * POST /v1/meeting/digest — derive a `talkie.meeting.digest/3` document from
 * a meeting's turns and pauses.
 *
 * Called by the macOS app's post-meeting processing (after the merge stage)
 * to pre-cook the digest that the tape viewer, the transcripts folder, and
 * any user tooling consume. The derivation itself lives in
 * src/talkie/meeting-digest.ts — the single implementation of the
 * segmentation rule. This route is a thin validation shell around it.
 *
 * Local-only: strictly the local macOS app (bearer token), never a paired
 * device — see requiresLocalOnlyAuth.
 */

import {
  buildMeetingDigest,
  type DigestBlock,
  type DigestPause,
  type DigestTurn,
  type MeetingDigest,
} from "../../talkie/meeting-digest";

interface DigestRequestBody {
  meetingId?: unknown;
  title?: unknown;
  createdAt?: unknown;
  duration?: unknown;
  audioRevision?: unknown;
  turns?: unknown;
  pauses?: unknown;
  themes?: unknown;
}

interface DigestError {
  error: string;
}

function isFiniteNumber(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value);
}

function parseTurn(value: unknown): DigestTurn | null {
  if (typeof value !== "object" || value === null) return null;
  const t = value as Record<string, unknown>;
  if (typeof t.speakerID !== "string" || t.speakerID.length === 0) return null;
  if (!isFiniteNumber(t.start) || !isFiniteNumber(t.end)) return null;
  return {
    speakerID: t.speakerID,
    speakerLabel: typeof t.speakerLabel === "string" ? t.speakerLabel : t.speakerID,
    start: t.start,
    end: t.end,
    text: typeof t.text === "string" ? t.text : "",
  };
}

function parsePause(value: unknown): DigestPause | null {
  if (typeof value !== "object" || value === null) return null;
  const p = value as Record<string, unknown>;
  if (!isFiniteNumber(p.start)) return null;
  return {
    start: p.start,
    end: isFiniteNumber(p.end) ? p.end : null,
  };
}

/**
 * A subject block from a notes run. Dropped rather than defaulted when its
 * bounds are unusable: a block that cannot be placed on the timeline would
 * otherwise group passages by accident.
 */
function parseBlock(value: unknown): DigestBlock | null {
  if (typeof value !== "object" || value === null) return null;
  const b = value as Record<string, unknown>;
  if (!isFiniteNumber(b.start) || !isFiniteNumber(b.end)) return null;
  if (b.end <= b.start) return null;
  return {
    start: b.start,
    end: b.end,
    title: typeof b.title === "string" ? b.title : null,
    summary: typeof b.summary === "string" ? b.summary : null,
  };
}

export function meetingDigestRoute(body: unknown): MeetingDigest | DigestError {
  const request = (body ?? {}) as DigestRequestBody;

  if (typeof request.meetingId !== "string" || request.meetingId.length === 0) {
    return { error: "meetingId is required" };
  }
  if (!Array.isArray(request.turns)) {
    return { error: "turns must be an array" };
  }

  const turns: DigestTurn[] = [];
  for (const raw of request.turns) {
    const turn = parseTurn(raw);
    if (!turn) return { error: "each turn needs speakerID and numeric start/end" };
    turns.push(turn);
  }

  const pauses: DigestPause[] = [];
  if (request.pauses !== undefined) {
    if (!Array.isArray(request.pauses)) {
      return { error: "pauses must be an array when present" };
    }
    for (const raw of request.pauses) {
      const pause = parsePause(raw);
      if (!pause) return { error: "each pause needs a numeric start" };
      pauses.push(pause);
    }
  }

  const themes: DigestBlock[] = [];
  if (request.themes !== undefined) {
    if (!Array.isArray(request.themes)) {
      return { error: "themes must be an array when present" };
    }
    for (const raw of request.themes) {
      const block = parseBlock(raw);
      if (block) themes.push(block);
    }
  }

  return buildMeetingDigest({
    meetingId: request.meetingId,
    title: typeof request.title === "string" ? request.title : null,
    createdAt: typeof request.createdAt === "string" ? request.createdAt : null,
    duration: isFiniteNumber(request.duration) ? request.duration : null,
    audioRevision: isFiniteNumber(request.audioRevision) ? request.audioRevision : null,
    turns,
    pauses,
    themes,
  });
}
