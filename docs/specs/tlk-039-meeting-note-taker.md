# TLK-039 - Meeting note taker

**Status**: Draft, rev 5 (see [Review history](#review-history))
**Owner**: Talkie macOS
**Studio**: /eng/tlk-039
**Date**: 2026-08-23
**Related**: [TLK-032](tlk-032-memo-recording-safety.md) (recording safety contract), [TLK-022](tlk-022-media-augmentation-pipeline.md) (sidecars, `TKAugmenterKind.diarization`), [TLK-025](tlk-025-chunked-recording-for-live-sidecar.md) (chunked capture primitive), [TLK-016](tlk-016-ambient-live-mode.md) (ambient buffer, parking lot), [talkie-private-archive PR #137](https://github.com/arach/talkie-private-archive/pull/137) (Meeting Notes workflow, the downstream consumer)

## Summary

A meeting is a new Talkie object type. It differs from a memo in three ways:

1. It records **two audio feeds**: the microphone and the meeting app's audio
   output.
2. It is **detected**, not only started by hand. Talkie notices that a meeting
   is probably happening and offers to record.
3. After the recording ends, Talkie sends the audio to a **cloud transcription
   provider** for speaker diarization, word-level timestamps, and audio-event
   annotations. Local transcription always runs first and publishes a usable
   meeting on its own; cloud annotation enriches it later.

macOS ships first. Meetings are macOS-local through M3 (see
[Data model and sync](#data-model-and-sync)). iOS follows after a dedicated
sync milestone, with a mic-only profile (iOS cannot capture other apps' audio,
so an iOS meeting is an in-person meeting).

## Design principles

1. **Never lose a recording.** The TLK-032 safety contract applies, extended
   for two feeds and multi-hour durations. Durability comes from layered
   fallbacks, not from one perfect path.
2. **Local first, cloud second, and the user knows which is which.** The local
   transcript publishes a complete meeting with no cloud dependency. Cloud
   annotation is a separate enrichment the user can set to on,
   ask-per-meeting, or local-only. Cloud failure degrades annotation quality,
   never meeting existence.
3. **Two feeds beat echo cancellation.** Mic and system audio stay separate
   tracks through the whole pipeline. Speaker attribution starts from track
   identity; diarization splits the remote track into individual speakers.
   No AEC dependency in v1.
4. **Detect, then ask. Record only on a user action.** Detection produces a
   prompt, never a recording. This rule has no exceptions in v1, including
   wake-from-sleep.
5. **The people in the room matter.** The user records other people's voices
   and can upload them. Talkie's position: recording consent is the user's
   responsibility, and Talkie reminds them at the moment of capture, discloses
   exactly what is captured (no more and no less than the true tap scope),
   and never records or uploads without an explicit user action.
6. **Meeting capture is additive, not a mode.** A running meeting never blocks
   dictation, a normal memo, footage capture, screenshots, or camera use.
   These captures may overlap. Each owner keeps its own lifecycle and output;
   starting or stopping one must not pause, stop, or corrupt another.

## Moving parts

```mermaid
flowchart TB
    subgraph Detection["Meeting detection (TalkieAgent)"]
        MIC_SIG["Mic-in-use listener\nkAudioDevicePropertyDeviceIsRunningSomewhere"]
        PROC_SIG["Mic-holder lookup\nkAudioHardwarePropertyProcessObjectList (14.4+)"]
        APP_SIG["App classifier\nbundle IDs, Zoom CptHost child process"]
        URL_SIG["Browser URL\nContextCaptureService (frontmost-based,\ncan be disabled in settings)"]
        SCORE["MeetingSignalScorer"]
        PROMPT["Prompt: notification +\nmenu-bar affordance (co-primary)"]
        MIC_SIG --> SCORE
        PROC_SIG --> SCORE
        APP_SIG --> SCORE
        URL_SIG --> SCORE
        SCORE --> PROMPT
    end

    subgraph Capture["Capture (Agent-supervised, detached owner)"]
        SESSION["MeetingSessionController\nserial command authority,\nwatchdog / recovery"]
        RECORDER["TalkieMeetingRecorder\ndetached process, lifetime lease,\npause / stop / discard"]
        MICFEED["Mic feed\ndedicated AVAudioEngine\nconcrete route identity"]
        SYSFEED["System feed — NEW\nSystemAudioTapService\nprocess-scoped Core Audio tap\non the classified meeting apps"]
        WRITERS["CommittedSegmentWriter x2\nring buffer off the callback,\n.partial → validate → F_FULLFSYNC\n→ atomic rename → dir sync"]
        MANIFEST["manifest.json\natomic, synced, committed\nsegments only"]
        PROMPT --> SESSION
        MANUAL["Manual start\n(hotkey / UI)"] --> SESSION
        SESSION --> RECORDER
        RECORDER --> MICFEED --> WRITERS
        RECORDER --> SYSFEED --> WRITERS
        WRITERS --> MANIFEST
    end

    subgraph Finalize["Finalize + recovery (TalkieAgent)"]
        MUX["Finalize: per-run affine clock map,\nresample to canonical timeline,\nper-feed mono tracks +\ncentered playback mix"]
        RECOVER["On-launch recovery sweep\n(Agent only; reconciliation matrix)"]
        WRITERS --> MUX
        MANIFEST -.crash.-> RECOVER
        RECOVER --> MUX
    end

    subgraph Pipeline["MeetingProcessingRun (per-node state graph)"]
        LOCAL["Local transcript\nEngineClient / Parakeet\nper track"]
        BASE["publishBaseline\n(meeting usable, transcript-only)"]
        CLOUD["Annotation jobs (per feed)\nElevenLabs Scribe v2:\nsystem track mono + diarize,\nmic track mono"]
        ENRICH["publishEnriched\n(speaker turns, events)"]
        MUX --> LOCAL --> BASE
        MUX --> CLOUD --> ENRICH
        BASE -.-> ENRICH
    end

    subgraph Store["Data model + UI"]
        OBJ["TalkieObject .meeting\nplayback mix in Audio/uuid.m4a\nassetsJSON turns + selection\n+ .tk immutable runs sidecar"]
        UI["Meeting detail view\nspeaker turns, correction UI,\nprocessing steps, pause markers"]
        WF["Meeting-audio payload v1\n→ Meeting Notes workflow"]
        BASE --> OBJ
        ENRICH --> OBJ
        OBJ --> UI
        OBJ --> WF
    end
```

## What exists, and in what condition

Reviewed against the codebase (rev 2 corrected rev 1 overclaims):

| Component | Condition for this feature |
| --- | --- |
| `MicCaptureService` / `MicSession` | Working fan-out mic engine; reference for device handling and conversion. **Not meeting-grade as-is**: temp-dir output, 7200 s global expiry, discards callback timestamps, no per-feed health callback, cancellation deletes artifacts. |
| `MicSessionFileWriter` | Reference for downmix/compression only. **Not a durability primitive**: `F_FULLFSYNC` runs only at session finalize, rotation hands segments to async compression that deletes-then-moves, and finalize appends 1.5 s of silence. |
| `MemoRecordingController.saveAudioFile` | The TLK-032 staged-promote pattern to copy, but it is private, Talkie-target, hardcoded to `Audio/`, and creates the pending row after stop, not at start. Pattern reuse, not code reuse. |
| `DurableQueue` | At-least-once job queue, Talkie-target-only, private stuck-job recovery, no stage graph. Usable as a **wake-up mechanism only**. |
| `UnifiedDatabase` | Falls back silently to an in-memory database when the shared DB fails to open (`UnifiedDatabase.swift:59-62`), and runs `synchronous = NORMAL`. Meeting persistence must fail loudly instead of accepting the in-memory fallback, and pipeline receipts must not claim unconditional power-loss durability (the manifest, which is fsynced, is the recovery source of truth). |
| `TKSidecar` | `upsert` keeps one entry per kind; a second `.diarization` write overwrites the first. Needs a runs-array payload (below). |
| Sync | **Memo-only**: discovery filters `type == .memo`, CloudKit desired keys omit `assetsJSON`. Meetings do not sync until a dedicated milestone. |
| `PowerStateManager` | Talkie-process-only. TalkieAgent needs its own sleep/wake observers. |
| `ContextCaptureService` | Frontmost-app browser URL capture, can be disabled by context-capture settings. A detection signal, not an always-on observer. |
| `NSAudioCaptureUsageDescription` | Already declared in both Info.plists; no capture code exists. |
| `APIKeyStore` + `TalkieSharedSettings` | Provider/key pattern ready (`elevenLabs` case exists), **but the Agent-side mirror is plaintext shared `UserDefaults`** (`APIKeyStore.swift:113-122`, `SharedSettings.swift:18-22`). The meeting cloud pipeline must not adopt that path: use a shared Keychain access group or a narrowly scoped credential broker. |
| Live sidecar path | Mid-recording segment transcription works today; base for M5 rolling summaries. |
| Archived Meeting Notes workflow | talkie-private-archive PR #137: transcribe → `voxTransform` → structured notes → Obsidian. Its `voxTransform` is stubbed waiting for diarized speaker turns. Reference consumer for M5; port requires contract work (see payload section). |

Greenfield: the system-audio tap, the meeting session controller and
committed-segment writer, manifest + recovery, the processing graph, the
annotation provider, the merge step, detection, and the `.meeting` type.

## Capture

### Ownership

TalkieAgent is the sole command authority and supervisor for active meeting
capture, recovery, and pipeline execution. A detached
`TalkieMeetingRecorder` process owns the live Core Audio resources, writers,
session lease, and normal finalization so an Agent rebuild or crash does not
interrupt capture. Talkie displays state and requests actions; it must not
scan or finalize meeting folders.

The recorder holds a lifetime kernel lock beside the manifest and publishes a
tokened PID/heartbeat lease. The Agent serializes commands and may adopt or
replace a recorder only after proving that exact process/session identity and
lock ownership. Recovery must acquire the same guard before mutating or
finalizing a session, so no two processes can write one meeting.

### System audio feed (new)

`SystemAudioTapService` uses Core Audio process taps (stable from macOS 14.4;
we require macOS 26, no version gate):

1. Default scope is a **process-scoped tap**: a stereo mixdown of the
   classified meeting processes, rebound when helper processes restart. A
   global tap (`stereoGlobalTapButExcludeProcesses:`) is a fallback mode for
   "record everything" cases, off by default.
2. **Scope honesty.** Taps bound processes, not tabs. For single-purpose apps
   (Zoom, Teams) the scope matches the meeting. For browsers, the tapped
   process can carry audio from unrelated tabs that share it. Disclosure copy
   must state the true scope per case: "Zoom's audio (everyone on the call)"
   for Zoom, "Chrome's audio, which may include other tabs" for a browser
   meeting. M1 measures each supported app's process topology (meeting audio
   + unrelated-tab audio playing concurrently); if a browser gives the
   meeting tab an exclusive audio process, the copy can tighten.
3. **Rebinding.** Prefer `CATapDescription.isProcessRestoreEnabled`
   (bundle-ID-based restore) where it covers the case; otherwise destroy and
   recreate the tap + aggregate device. Every rebuild closes the current
   clock run, records the gap in the manifest, and is bounded by an
   acceptance number (M1 measures the achievable gap).
4. `AudioHardwareCreateProcessTap`, then an aggregate device with
   `kAudioAggregateDeviceTapListKey`, then read via
   `AudioDeviceCreateIOProcIDWithBlock`.
5. Permission: the dedicated "record this computer's audio" TCC prompt from
   `NSAudioCaptureUsageDescription` (not the Screen Recording grant). The
   prompt is **pre-armed behind an explicit control**: an "Enable system
   audio capture" button in Settings → Meetings runs the test-capture probe
   with explanatory copy. The probe never runs on pane-open, and the prompt
   must not fire first at meeting start. First real meeting start either has
   the grant or degrades to mic-only per the durability ladder.

Reference implementation: AudioCap (github.com/insidegui/AudioCap).
ScreenCaptureKit audio is not used for meetings. `ScreenRecordingService`
keeps SCK for video; the two do not share a stream.

M1 measurements (not assumptions):

- Output volume, mute, and `CATapMuteBehavior` effects on tap PCM. Apple
  documents mute modes where audio is still captured while nothing reaches
  hardware, so "volume attenuates the tap" must be measured.
- Browser process topology and tab isolation per supported browser.
- Tap rebind gap under meeting-app helper restarts and device switching
  (AirPods connect/disconnect mid-meeting).

### Mic feed

The detached recorder uses its own `AVAudioEngine` input tap. This lifetime is
deliberately independent of TalkieAgent's `MicCaptureService`, so restarting
the Agent cannot stop a meeting and dictation remains a separate capture
owner. The engine deep-copies callback buffers, preserves callback host/sample
timestamps, reports route loss and recovery, and retries route changes without
stopping the surviving system-audio feed.

With **Follows macOS**, every successful engine start resolves and persists the
current default input's concrete Core Audio name and UID. A default-route
change restarts the engine, increments `formatGeneration`, and creates a new
manifest clock run. With a fixed selection, the recorder binds and verifies
that exact UID and never silently falls back to another microphone. Because
meeting, dictation, memo, and footage capture are independent Core Audio
clients, their signed multi-client overlap and route-switch matrix is a release
gate rather than an assumption from source inspection.

### Timestamps, synchronization, and drift

The two feeds run on different device clocks; drift over hours is expected.

1. Each capture callback emits a
   `CapturePacket(buffer, hostTime, sampleTime, format, formatGeneration)`.
   The timestamp comes from the audio callback itself, never from when an
   asynchronous writer receives the buffer.
2. A device or format change closes the current **clock run** and starts a new
   one. Segment files and the manifest record each run's range.
3. Finalization estimates an affine sample-time-to-host-time mapping per
   continuous run, resamples each run onto a canonical 16 kHz mono-per-feed
   timeline, and inserts silence only for measured gaps. Drift correction
   never deletes captured samples.
4. The 1.5 s trailing-silence behavior in the existing writer is disabled for
   meeting feeds.
5. Acceptance: play a reference tone through both paths for 1 h. Measure the
   **change** in cross-track offset between start and end (excluding fixed
   acoustic/device latency), which must stay under 100 ms, and the
   discontinuity at every clock-run transition, which must stay under one
   buffer duration.

### Writer backpressure contract

The audio callback only copies packets into a bounded ring buffer per feed.
Validation, `F_FULLFSYNC`, renames, and manifest rewrites run on a writer
thread, never on the callback. The contract:

- Bounded backlog with telemetry (high-water mark, dropped-packet count).
- On sustained writer stall (slow disk) the session surfaces a health warning
  and, past the backlog bound, records a gap rather than blocking capture.
- On storage exhaustion the session stops cleanly at the last committed
  segment and reports it; committed segments remain recoverable.

### Echo stance

When the user is on speakers, remote voices arrive twice: clean on the system
track and as room bleed on the mic track. v1 handles this at merge time:

- Both raw word streams are preserved. The merge marks likely bleed
  (mic-track words overlapping system-track words with high textual
  similarity within ±300 ms) rather than deleting words: short overlaps like
  "yes" and "right" can be genuine local speech.
- Bleed-marked words collapse only at display-turn construction. The
  underlying word data stays intact for re-merging.
- The system track is authoritative for remote speech.
- Apple's voice-processing AEC is an experiment flag, not a dependency.

Headphone users (the common meeting case) have no echo problem.

## Durability ladder

Extends TLK-032. Layout:

```
~/Library/Application Support/Talkie/MeetingRecordings/<uuid>/
  session.lock             # lease: owner PID + heartbeat
  manifest.json            # session state, feed configs, committed segments, clock runs, pauses
  mic/segment-000.wav ...
  system/segment-000.wav ...
  tracks/mic.m4a, system.m4a   # per-feed mono finalized tracks (provider input boundary)
~/Library/Application Support/Talkie/Audio/<uuid>.m4a
                           # playback canonical: centered listening mix
```

The session `<uuid>` **is** the `TalkieObject` UUID, so every store keys the
same identity. The playback canonical is a **centered mix** (dual-mono with
clipping protection), not one-feed-per-channel: existing playback is a plain
`AVAudioPlayer`, and a hard-panned file would put the user in one ear and the
meeting in the other. The role-separated `tracks/` files, not the playback
channels, are the provider input boundary.

The fallback layers, in order:

1. **Committed segments.** A segment is committed only after: `.partial` file
   closed, decoded and duration-checked, `F_FULLFSYNC`ed, atomically renamed,
   parent directory synced. The manifest is then rewritten through the same
   synced temp-file-and-rename protocol. Only committed segments appear in
   the manifest. Meeting segment interval: 30 s.
2. **DB checkpoint row.** A pending `TalkieObject` row (`.meeting`) is created
   at recording start. Capture outcome (`completed` / `interrupted` /
   `oneFeedLost` / `autoStopped` / `discarded`) is structured metadata in
   `metadataJSON` (`RecordingTranscriptionStatus` stays transcription-only).
3. **Reconciliation matrix.** The manifest, DB row, sidecar, and canonical
   cannot commit atomically together, so recovery enumerates the mismatch
   states explicitly and resolves each with idempotent upserts keyed by the
   shared UUID: manifest without row → create row; row without durable
   manifest → mark `discarded-empty`; canonical present but `audioFilename`
   unset → set it; row complete but promotion unfinished → re-run promotion;
   sidecar output present but graph node not advanced → re-commit the node.
   The manifest is the source of truth for capture; the DB is the source of
   truth for pipeline state.
4. **On-launch recovery sweep (Agent only).** TalkieAgent scans for lock
   files with dead leases, applies the reconciliation matrix, finalizes
   committed segments, and marks the capture outcome `interrupted` with the
   recovered duration. The detail view explains what happened and what was
   salvaged ("Recording was interrupted; 9:00 of 10:12 recovered") so
   recovery reads as safety, not data loss. Problem artifacts follow the
   TLK-032 `.problem` retention rule.
5. **One-feed degradation.** If a feed dies mid-meeting, the session keeps
   recording the surviving feed, surfaces a health warning in the HUD, and
   records the loss in the manifest. Feed failure must not stop the session.
   The canonical layout is stable under degradation: the missing feed's track
   is silence-filled over the lost interval, and no annotation request is
   sent for a lost track with a false role claim.
6. **Persisted pipeline graph.** See [Processing pipeline](#processing-pipeline).

Sleep and power-off: TalkieAgent registers its own sleep/wake observers
(`PowerStateManager` is Talkie-process-only). On `willSleep`/`willPowerOff`
the session commits the open segments and checkpoints the manifest. On wake,
if meeting signals are still present, Talkie **re-shows the detection prompt**
to resume as a new segment range. It never resumes capture on its own.

## Processing pipeline

`DurableQueue` is a wake-up mechanism, not pipeline truth. The truth is a
persisted `MeetingProcessingRun` that stores **state per node** of this graph,
not one linear stage:

```
finalize → localTranscribe → publishBaseline
                    ↘ annotate[mic] , annotate[system] → merge → publishEnriched
```

- **`publishBaseline` is a terminal usable state.** The meeting is complete
  with the local transcript regardless of what the annotation branch does.
  Annotation failure, retry, or local-only settings never regress a published
  baseline.
- Annotation jobs are **child records** keyed by
  `(runID, feedRole, provider, sourceHash)`, each with its own submission
  state, provider request ID, receipt, retry time, billed duration, and
  result hash (M3 creates two paid jobs per meeting).
- Every node is idempotent. Node output commit and graph advancement happen
  in one database transaction **for DB-held state**; file and sidecar outputs
  are reconciled through the matrix above, since they cannot join the DB
  transaction.
- **Provider submission is honestly at-least-once.** ElevenLabs exposes no
  idempotency key (`webhook_metadata` is correlation, not dedupe). The child
  record persists intent (source hash, feed role) before the POST and the
  provider request ID immediately after; recovery treats a
  submitted-without-ID child as possibly-billed and re-submits at most once,
  flagging the double-bill risk in the run record. If a provider offers an
  idempotency mechanism, the child uses it and the duplicate window closes.
- The pipeline executes in TalkieAgent. The queue implementation moves to a
  shared package or gets an Agent-side equivalent; stuck-job recovery becomes
  a public API as part of that move.
- Credentials: the Agent reads provider keys from a **shared Keychain access
  group** (or a narrowly scoped credential broker), not from the existing
  plaintext `TalkieSharedSettings` mirror.

## Meeting detection

A `MeetingSignalMonitor` in TalkieAgent combines cheap signals into a score:

| Signal | Mechanism | Weight |
| --- | --- | --- |
| Mic went live | `kAudioDevicePropertyDeviceIsRunningSomewhere` listener on default input, re-armed on default-device change | trigger |
| Who holds the mic | `kAudioHardwarePropertyProcessObjectList` + `kAudioProcessPropertyIsRunningInput` (no TCC needed) | strong |
| Meeting app running | `NSWorkspace` bundle IDs: `us.zoom.xos`, `com.microsoft.teams2`, Webex, Slack, FaceTime | medium |
| Zoom actually in a call | `CptHost` child process exists | strong |
| Browser meeting tab | `ContextCaptureService` URL matches `meet.google.com`, `zoom.us/j/`, ... (frontmost-based; a signal, not a guarantee) | medium |
| Meeting app producing audio | `kAudioProcessPropertyIsRunningOutput` on the classified process | confirmation |

Behavior:

1. The mic-in-use event triggers classification. On a meeting match, Talkie
   prompts. The notification and the menu-bar "meeting detected" state are
   **co-primary**, so Focus mode suppressing banners cannot hide the only
   entry point.
2. Prompt copy discloses the true capture scope, names its evidence, and
   carries the consent reminder. Zoom: "Zoom is using your mic — in a
   meeting? Recording captures your mic and Zoom's audio (everyone on the
   call). Make sure participants know." Browser: "...your mic and Chrome's
   audio, which may include other tabs." Actions: **Record / Not now /
   Never for Zoom meetings** (or "Never for Meet in Chrome"). The body ends
   with "Manage in Settings → Meetings."
3. The suppress action is scoped to the app × meeting-pattern unit it names
   and is undoable in Settings → Meetings → per-app list.
4. Calendar (EventKit) is a later enrichment for titles and attendees, not a
   detection dependency.
5. Meeting end: when meeting signals stop while recording, the session prompts
   to stop after a grace period. If the prompt is unanswered for 10 minutes
   **and** both feeds show silence, the session stops on its own, records
   capture outcome `autoStopped`, and the notification says it did.
   Unattended recording never runs past this bound, regardless of the 4 h
   ceiling.

## Cloud annotation

### Provider abstraction

```swift
protocol TranscriptAnnotationProvider {
    var id: String { get }              // "elevenlabs.scribe_v2"
    var capabilities: AnnotationCapabilities { get }  // diarization, events, maxDuration, maxFileSize, costPerHour, idempotencySupport
    func submit(_ request: AnnotationRequest) async throws -> AnnotationJob
    func result(for job: AnnotationJob) async throws -> AnnotationResult?
}
```

- `AnnotationRequest`: one audio track + role (`localMic` or `remoteMix`),
  language hint, speaker-count hint. One request per track; the merge step
  owns cross-track assembly.
- `AnnotationResult`: word-level `[AnnotatedWord]` (speaker, start, end,
  confidence), `[AudioEvent]`.
- Keys stored via `APIKeyStore` (the `elevenLabs` case exists); Agent access
  through the Keychain access group per the pipeline section.

### ElevenLabs execution profile (primary provider)

Facts as of 2026-08 (elevenlabs.io/docs): `POST /v1/speech-to-text`, model
`scribe_v2`, $0.22 per submitted audio hour, 10 h duration cap, file cap
documented inconsistently (3 GB capabilities page, 5 GB API reference; M0
verifies), `diarize: true` up to 32 speakers, `tag_audio_events`, word-level
timestamps, async via `webhook: true` (v1 polls; webhooks are a later
optimization).

**Multichannel mode is not usable for our diarization case**: ElevenLabs
documents `use_multi_channel` as requiring `diarize: false`, one speaker per
channel. It cannot split multiple remote speakers inside one channel.

M3 therefore submits **two mono requests**:

1. `tracks/system.m4a` with `diarize: true` → remote speakers.
2. `tracks/mic.m4a` without diarization → the local track. M3 explicitly
   assumes **one local speaker**; the display label is "You (mic)" and the
   assumption is stated in the transcript UI. If multiple local speakers are
   possible (conference-room laptop), diarizing the mic track is the M5+
   answer, and is required before M6's iOS in-person meetings.

The merge step joins both on the canonical timeline. Billing is per submitted
audio hour **per track**, so a 1 h meeting costs ~$0.44. Every user-facing
cost surface states cost **per meeting-hour (both tracks)**, never the
per-track rate. Multichannel mode remains an optimization only when every
channel isolates exactly one speaker (e.g. a confirmed 1:1 call).

**M0 provider test, before any pipeline code**: two independent mono jobs
from a real 75-minute meeting recording (system track diarized, mic track
plain), plus a 4-hour synthetic input; verifies duration/file caps, long-file
behavior, diarization quality, and actual billing.

### Fallback ladder

1. Local Parakeet transcript per track always runs first and publishes the
   baseline meeting.
2. A second provider (AssemblyAI `speaker_labels` at ~$0.17/hr, or Deepgram
   Nova-3) ships in M5 to prove the abstraction with two real
   implementations.
3. FluidAudio (already a dependency) ships Sortformer diarization; a local
   diarizer is a plausible offline fallback later. Out of scope for v1.

### Cloud consent and cost

- Settings → Meetings carries a **speaker annotation default**: on / ask per
  meeting / local-only, with the estimated cost **per meeting-hour (both
  tracks, currently ~$0.44)** shown next to the provider picker. "Ask per
  meeting" adds a one-time annotation prompt to the post-meeting detail view.
- The meeting detail shows each annotation job's actual billed duration and
  cost after the run.
- A per-meeting "keep this one local" choice is available before annotation
  jobs are enqueued.

### Merge and selection

1. Inputs: provider results per track (or local per-track transcripts when
   cloud is off/failed), the canonical timeline, clock-run map, pause ranges.
2. Assign display speakers: mic track → **"You (mic)"** (single-local-speaker
   assumption, stated); system-track speakers → "Speaker 1..n".
3. Mark bleed (see echo stance); collapse only at display-turn construction.
4. **One selection authority.** `TalkieObjectAssets.selectedAnnotationRunID`
   (the DB-held, M6-syncable field) is the only selection pointer; the
   sidecar stores immutable runs and no selection state. Selecting a run or
   applying a correction updates the normalized turns in `assetsJSON` **and**
   re-renders `TalkieObject.text` in the same database transaction, so text,
   turns, and selection can never disagree.
5. Corrections (rename, merge-two-speakers, per-turn reassignment) are stored
   as an operations list in `assetsJSON`, applied on top of the selected run,
   so they survive switching runs and never require a re-upload.
6. Speaker names are always editable by hand. A user-initiated **Find names
   from context** action may offer candidates from speaker-scoped
   self-introductions in the transcript, attendees on the best-overlapping
   calendar event, and text visible in the captured meeting apps through
   Accessibility. Transcript candidates retain their speaker association;
   calendar and Accessibility candidates are unassigned until the user maps
   them to a voice. Talkie never auto-assigns a candidate.
7. Context lookup is ephemeral. Talkie persists only the name the user
   confirms and its coarse source (`manual`, `transcript`, `calendar`, or
   `accessibility`), never calendar-event fields or an Accessibility tree.
   Calendar permission is requested only from the explicit lookup action.
   Accessibility is read only when Talkie is already trusted and does not
   prompt from the editor.

### Meeting-audio payload (workflow contract)

The merge emits a versioned payload for the workflow runtime, compatible with
the archived Meeting Notes workflow's contract
(`talkie.vox.transform.meeting-audio.v1`, talkie-private-archive PR #137):

```json
{
  "schema": "talkie.vox.transform.meeting-audio.v1",
  "pipeline": "meeting-audio",
  "status": "diarized | transcript-only",
  "revision": 3,
  "audio": { "objectId": "<uuid>", "duration": 3612.4 },
  "transcript": "...",
  "speakers": [{ "id": "spk_0", "label": "You (mic)" }],
  "turns": [{ "speaker": "spk_1", "start": 12.4, "end": 19.1, "text": "..." }],
  "pauses": [{ "start": 252.0, "end": 290.0 }],
  "warnings": ["system feed lost 41:02-41:19"]
}
```

Contract rules:

- `voxTransform` becomes a **read adapter** over the selected meeting data.
  It never triggers transcription or cloud processing (the archived
  workflow's `transcribe → voxTransform` head is replaced by the pipeline).
- `audio` references the object ID, never an absolute path: the payload must
  stay valid in a syncable world.
- `pauses` and `warnings` are part of the payload so generated notes cannot
  silently elide a pause gap or a lost-feed interval.
- **Re-emit rule**: the payload carries `revision`, incremented on
  `publishEnriched`, run switch, and correction. Workflows that consumed an
  earlier revision (e.g. a saved Obsidian note) re-run automatically on
  revision change and rewrite the same artifact; a consumer can opt out and
  is then labeled a one-shot snapshot in the detail view.
- M5 adds the workflow contract cases: a `.meeting` `WorkflowRecordType` and
  a meeting-audio asset requirement in `WorkflowInputContract`
  (`WorkflowDefinition.swift:96-115` has neither today), and the ported
  reference workflow declares both. Its extraction rules carry over: never
  invent owners or attendees; use speaker labels only when the payload
  contains speaker evidence.

## Data model and sync

- `TalkieObjectType.meeting`: no TTL, AI allowed, editable notes. Touch
  points: the enum, `TalkieDetailLayout.detailRecipe`, and the ~14 exhaustive
  type switches.
- `TalkieObjectAssets` gains `speakerTurns: [SpeakerTurn]?`,
  `audioEvents: [AudioEvent]?`, `speakerCorrections: [CorrectionOp]?`, and
  `selectedAnnotationRunID: String?` (the single selection authority).
  `WordSegment` gains optional `speaker`, `channel`, and `bleed` fields
  (additive, Codable-safe).
- The `.tk` diarization sidecar payload is `runs: [AnnotationRun]`, immutable,
  keyed by provider, model, request ID, source hash, and schema version.
  Full word-level provider output lives in the run; `assetsJSON` stores the
  normalized selection. (Required because `TKSidecar.upsert` keeps one entry
  per kind.)
- Capture outcome (`completed` / `interrupted` / `oneFeedLost` /
  `autoStopped` / `discarded`) is structured metadata in `metadataJSON`.
- **Sync: meetings are macOS-local through M3.** The current sync path is
  memo-only (discovery filters `.memo`; CloudKit desired keys omit
  `assetsJSON`). A dedicated sync-schema milestone (M6) extends discovery,
  tracking, and the CloudKit schema to meetings, including `speakerTurns`,
  corrections, and the selection pointer; iOS arrives after that milestone.

## External meeting intake contract

The first external-intake slice is a provider-neutral normalization boundary,
not a catalog of vendor integrations. A user or external tool converts an
export into `MeetingImportPackage` schema version 1. Talkie validates that
package before a later ingestion layer copies media or creates a meeting row.

- `MeetingImportAdapter` is a pure transformation: one already-received input
  becomes one normalized package. It does not authenticate with a provider,
  download files, copy media, write Talkie's database, or start transcription.
- `MeetingImportJSONAdapter` is the stable interchange path for user-authored
  converters. Provider-specific adapters can implement the same protocol later
  without adding provider concepts to the meeting core.
- A valid package contains at least one media item or a readable transcript.
  Imported notes are supplementary and cannot stand in for source evidence.
- Media entries preserve independent roles such as screen, camera, local mic,
  and remote mix. Their paths are POSIX paths relative to the package root;
  absolute paths and traversal are invalid. Byte existence and checksum
  verification belong to the later ingestion transaction.
- A transcript can contain canonical text, ordered segments, or both. Segment
  timing is optional. When supplied, start and end occur as a pair and use
  seconds from the meeting timeline. Converters must not invent timing,
  speakers, participants, or media that the source did not provide.
- Unknown JSON fields are ignored within schema version 1 so additive producer
  metadata does not break intake. A different schema version is rejected until
  Talkie explicitly supports it.

The complete field shape is illustrated in
[`tlk-039-normalized-meeting.example.json`](tlk-039-normalized-meeting.example.json).
Arrays remain present when empty so a converter's output is explicit and easy
to inspect.

This slice intentionally excludes Granola, Otter, Fathom, and other named
parsers; provider API sign-in; conversion UI; persistence; and large-file or
batch-ingestion machinery. Those become separate product slices if real usage
shows that users cannot reliably produce the normalized package themselves.

## UX

- **Prompt**: see detection behavior (scope-true copy, evidence, scoped
  suppress with named undo path, menu-bar co-primary).
- **During**: a compact HUD with elapsed time, two level meters (mic /
  system), feed-health badges, **Pause** (marks a pause range in the
  manifest, resumes into the same session), and **Discard** (with
  confirmation; deletes the meeting folder and marks the row `discarded`).
  The system meter shows a calibrated band ("in range / too low"), derived
  from the M1 attenuation measurements. The HUD offers a **discreet mode**
  (menu-bar-only indicator) for presenters; the stance is explicit: the HUD
  is a normal window and will appear in a shared screen unless discreet mode
  is on.
- **After**: the meeting opens in the standard TalkieObject detail with a
  durable processing step list driven by the run graph
  (`saved → transcribing → baseline ready → annotating → enriched`), speaker
  turns with rename / merge-speakers / per-turn reassignment, inline audio
  events, **inline pause markers** ("paused 4:12–4:50") so a pause gap is
  never mistaken for a transcription failure, and the annotation cost line.
  An `interrupted` or `autoStopped` meeting explains what happened and what
  was recovered. A compact People row keeps **Name speakers** available even
  while derived notes or digest output is stale. Its focused editor presents
  one field per detected voice and an optional context lookup; suggested
  names remain candidates until the user explicitly chooses and saves them.
- **Settings → Meetings**: detection on/off, per-app allow/never list,
  annotation default (on / ask per meeting / local-only) with cost per
  meeting-hour, provider picker + key status, retention policy for meeting
  originals, and the explicit "Enable system audio capture" pre-arm control.
  Denied-TCC recovery copy: "Talkie can't record your Mac's audio. Meeting
  recordings will be mic-only. Allow 'System Audio Recording' for Talkie in
  System Settings → Privacy & Security." with a deep link.

## Phasing

| Milestone | Scope | Proves / gates |
| --- | --- | --- |
| M0: provider test | Two mono jobs from a real 75-min recording + a 4 h synthetic; verify caps, billing, diarization quality | The provider plan, before any pipeline code |
| M1: system-audio spike | `SystemAudioTapService`, process-scoped tap, tracks from a real Zoom call; volume/mute/`CATapMuteBehavior`, browser tab-isolation topology, rebind-gap and restore-mode measurements; drift numbers | **Gates M2**: disclosure copy per app, meter calibration, rebind acceptance bound |
| M2: durable meeting session | `MeetingSessionController`, committed-segment writer with backpressure contract, lock file + manifest, reconciliation matrix, Agent recovery sweep, `.meeting` type, manual start/stop, HUD with pause/discard, centered playback mix | Kill -9 mid-meeting, relaunch, meeting exists with audio and an explanation; disk-full stops cleanly |
| M3: cloud annotation | Provider protocol + ElevenLabs impl, run graph with per-feed child jobs, publishBaseline/publishEnriched, merge + selection authority, annotation consent setting, post-meeting speaker naming with on-demand context suggestions | Baseline publishes with cloud off; enrichment lands later without regressing it; no unflagged duplicate submission; confirmed names re-render the canonical transcript |
| M4: detection | `MeetingSignalMonitor`, prompt flow (notification + menu bar), per-app preferences, auto-stop bound | Unscheduled Meet call in Chrome prompts within 10 s of joining |
| M5: enrichment | Second provider, mic-track diarization option, workflow contract cases + Meeting Notes port with re-emit rule, rolling summaries via live sidecar, persistent calendar metadata enrichment beyond ephemeral name suggestions | Provider swap without data-model changes; notes update on revision change |
| M6: sync + iOS | Meeting sync schema (CloudKit incl. turns/corrections/selection), iOS mic-only meetings (diarized mic track) on `RecordingSidecar` infra | A Mac meeting readable on iPhone; an in-person iOS meeting diarized |

## Exclusions (v1)

- No bot that joins meetings; capture is local-only.
- No real-time diarization during the meeting.
- No AEC dependency.
- No EventKit/calendar requirement; manual speaker naming works without it.
- No automatic recording without a user action per meeting; wake-from-sleep
  re-prompts, never resumes on its own.
- No global system-audio tap by default; capture scope is the classified
  meeting processes, disclosed honestly.
- No SCK video tie-in.
- No meeting sync before M6.
- No cloud credentials through the plaintext `TalkieSharedSettings` mirror.
- No built-in vendor export converters or provider sign-in in the normalized
  external-intake slice.

## Acceptance checks (contract level)

1. Start a meeting recording, `kill -9` both Talkie processes at minute 10,
   relaunch: a `.meeting` object exists with ≥ 9:00 of playable audio
   (30 s committed segments bound the loss), capture outcome `interrupted`,
   and the detail view states the recovered duration.
2. Record a 60-min Zoom call on AirPods with a mid-call device switch to
   built-in mic: both tracks cover the full duration; the drift in
   cross-track offset (end minus start) is under 100 ms; each clock-run
   transition's discontinuity is under one buffer; no samples deleted.
3. Disable networking, record a meeting: the baseline publishes with the
   local transcript; annotation child jobs sit in the run graph with retry
   times and complete after networking returns, without user action. Any
   possibly-duplicate submission after a crash is flagged in the run record
   (exactly-once only where the provider supports idempotency).
4. Revoke the audio-capture TCC grant, start a meeting: the session records
   mic-only, the HUD shows the system-feed failure, and the recovery copy
   names the permission with a System Settings deep link.
5. Join an unscheduled meet.google.com call in Chrome with Focus mode on: the
   menu-bar affordance appears even though the banner is suppressed; the
   prompt copy says Chrome's audio may include other tabs; "Never for Meet in
   Chrome" suppresses Chrome+Meet only and is reversible in Settings.
6. Leave a recording running after the meeting ends and walk away: the
   session stops on its own within 10 minutes of sustained silence, the
   outcome reads `autoStopped`, and the detail view says so.
7. Re-run annotation with a second provider on an existing meeting: both runs
   exist immutably in the sidecar; switching `selectedAnnotationRunID`
   updates turns and re-renders `text` in one transaction; prior corrections
   re-apply; no re-upload.
8. Fill the disk during a recording: the session stops at the last committed
   segment, reports storage exhaustion, and every committed segment is
   recoverable.
9. Rename "Speaker 1" to a real name after a Meeting Notes workflow saved a
   note: the payload revision increments and the saved note updates (or is
   labeled a one-shot snapshot if the consumer opted out).
10. Open **Name speakers** before or after digest generation: every detected
    voice is editable. Run **Find names from context** with Calendar denied
    and Accessibility untrusted: manual naming still works and the editor
    explains the unavailable sources. With access available, transcript,
    overlapping-invite, and visible-app candidates can be reviewed, but none
    changes a speaker until the user chooses it and saves. Inspect persistence:
    only confirmed labels and coarse sources are stored.
11. Normalize a recording-only package and a transcript-only package through
    the version-1 JSON adapter: independent media roles survive round-trip;
    the transcript imports without fabricated media or timing; traversal paths,
    partial segment timing, and unsupported schema versions are rejected.
11. Open **Name speakers** before or after digest generation: every detected
    voice is editable. Run **Find names from context** with Calendar denied
    and Accessibility untrusted: manual naming still works and the editor
    explains the unavailable sources. With access available, transcript,
    overlapping-invite, and visible-app candidates can be reviewed, but none
    changes a speaker until the user chooses it and saves. Inspect persistence:
    only confirmed labels and coarse sources are stored.
12. While a meeting records, run repeated Agent dictations, record a normal
    memo, and capture footage with microphone, system audio, and camera—first
    one at a time, then overlapping. Repeat on the built-in microphone and
    AirPods, including a live input-route switch. The meeting continues with
    monotonic packet/manifest progress and no unexplained feed-loss interval;
    every dictation transcribes, and every memo, footage capture, and meeting
    artifact is present and playable. Starting or stopping any one capture
    does not change another capture's lifecycle.

## Review history

- **rev 1** (2026-08-23): initial draft.
- **rev 2** (2026-08-23): revised after round-1 reviews.
  - Architecture (Codex, gpt-5.6-sol): two mono ElevenLabs submissions
    replace multichannel+diarize; committed-segment protocol and
    `MeetingProcessingRun` replace writer/queue overclaims; capture-callback
    timestamps + affine clock runs; process-scoped tap default; canonical
    promoted to `Audio/`; sync deferred to M6; sidecar runs array;
    degraded-feed layout and bleed marking; M0 provider test.
  - UX (Kimi K3): consent position and prompt disclosure; wake re-prompt;
    annotation consent default and cost visibility; scoped suppress labels;
    menu-bar co-primary; HUD pause/discard/discreet/calibrated meters;
    auto-stop bound; TCC pre-arm; speaker correction; interrupted-state
    explanation.
- **rev 3** (2026-08-23): revised after round-2 re-reviews (all round-1
  findings verified resolved by both reviewers).
  - Architecture (Codex): pipeline became a baseline+enrichment graph with
    per-feed child annotation jobs and honest at-least-once provider
    semantics; cross-store reconciliation matrix + lock file + shared UUID;
    centered playback mix (no hard-panning); single selection authority with
    transactional text re-render and correction ops; writer backpressure and
    disk-full contract; full versioned meeting-audio payload with
    `voxTransform` as read adapter and workflow contract cases; Keychain
    access group for Agent credentials; drift measured as delta; M0/M1
    scopes hardened into gates.
  - UX (Kimi): scope-true disclosure copy for browser taps; cost stated per
    meeting-hour (~$0.44); TCC probe behind an explicit control; visible
    pause markers and pauses in the payload; "You (mic)" labeling with
    stated single-speaker assumption; payload re-emit rule for stale notes;
    `autoStopped` outcome case.
- **rev 4** (2026-08-28): made post-meeting speaker naming a first-class
  correction surface. Added user-initiated, review-only participant-name
  suggestions from transcript self-introductions, the overlapping calendar
  invite, and visible meeting-app Accessibility text, with explicit
  permission and ephemeral-data boundaries.
- **rev 4 follow-up** (2026-08-31): made capture coexistence a release invariant.
  Meeting capture is explicitly non-modal and must survive overlapping
  dictation, memo, footage, camera, and route-switch activity with all outputs
  verified.
- **rev 5** (2026-08-31): aligned the capture architecture with the detached
  recorder implementation. Documented Agent supervision versus lifetime
  recorder ownership, guarded recovery, independent mic-engine coexistence,
  fixed/default routing, and durable concrete-device clock-run identity.
