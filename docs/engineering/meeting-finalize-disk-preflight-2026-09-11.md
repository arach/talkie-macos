# Meeting finalize: free-space preflight and recovery backoff

Status: proposed
Date: 2026-09-11
Area: `TalkieMeetingCore` finalize, `TalkieAgent` meeting recovery

## Problem

Meeting finalization writes both feeds to disk with no check that the disk can
hold them. When the volume is full, the failure surfaces as an opaque CoreAudio
write error deep inside the encode, the recorder exits, and the automatic
recovery burns its single retry against the same full disk.

This is not hypothetical. Session `007470C6-5BCA-4300-B6A1-52E76362397A`
(2026-09-11, 1h39m37s, mic + Chrome system tap) hit it:

```
12:51:24  mds[129]  LOW DISK SPACE notification received (step 1)   # 3 min of warning
12:54:32  AudioFileObject.cpp:837   couldn't write new data
12:54:32  AudioFileObject.cpp:1190  Write Bytes Failed
12:54:32  AVAudioFile writeFromBuffer ... error -40
12:54:32  [meetingcore:audio] Meeting finalize failed; manifest preserved for recovery
12:54:40  [talkieagent:audio] Orphan meeting recovery failed; artifacts preserved
12:54:40  [talkieagent:ui]    Meeting HUD action failed - commandFailed("... Code=-40 ...")
```

No crash report is generated (the process exits through its own handler), so
the failure reads as an external kill during triage.

The recording itself was never at risk — committed segments are durable and the
manifest stays at `state: finalizing`. Freeing space and relaunching TalkieAgent
recovered the session whole (`mic.m4a`, `system.m4a`, and the stereo playback
mix, all 5977.86s). The defect is that the user had to be walked through that.

## Peak disk requirement

`MeetingFinalizer.finalize` renders **both** feeds to temporary 16 kHz mono
float32 `.caf` files under `tracks/` before any AAC encoding begins, and both
exist simultaneously:

    bytes ≈ feedCount × sessionFrameCount × 4 + AAC output

For the 99-minute session above that is 2 × ~382 MB plus ~70 MB of encodes —
roughly **870 MB of scratch for 366 MB of committed input**. The temporary CAFs
are removed by a `defer`, so a failed attempt leaves nothing behind.

## Required changes

1. **Preflight before `.encoding`.** In `MeetingFinalizer.finalize`, after the
   plans are built and `sessionFrameCount` is known, compare the computed
   requirement (plus a margin) against the destination volume's
   `volumeAvailableCapacityForImportantUsageKey`. Throw a new typed
   `FinalizeError.insufficientDiskSpace(requiredBytes:availableBytes:)` rather
   than discovering the problem mid-write as CoreAudio `-40`. Derive the
   requirement from the manifest and the canonical rate; do not hardcode a
   threshold.

2. **Back off in recovery.** `MeetingSessionController.recoverOrphanSessions`
   retries immediately and then gives up for the process lifetime. It should
   recognize the disk-space error specifically, leave the manifest in
   `finalizing` (it already does), and schedule a retry rather than consuming
   its only attempt — the condition is transient and often clears on its own.

3. **Say what is wrong in the HUD.** `MeetingHUDController` currently surfaces
   `commandFailed("... Code=-40 ...")`. With the typed error it should say the
   meeting is safe, is waiting on disk space, and how much is needed.

4. **Consider a non-relaunch recovery trigger.** `recoverOrphanSessions()` is
   called only from `TalkieAgent/App/AppDelegate.swift:252` at launch. Today the
   sole way to retry a stuck finalize is to restart the agent. A CLI verb or a
   HUD action would make this self-service.

## Acceptance criteria

- A finalize attempt against a volume without room fails before writing any
  audio, with an error naming the required and available bytes.
- The manifest stays at `state: finalizing` and every committed segment
  survives; no partial track or playback file is left behind.
- Once space is available, recovery completes without a process restart.
- A regression test covers the preflight arithmetic against a known manifest
  (frame counts in, byte requirement out) — no live disk-filling required.

## Non-goals

Do not touch the capture path, the committed-segment durability model, or the
clock-mapping/render logic. Capture and recovery both behaved correctly here;
only the preflight and the retry policy are in scope.
