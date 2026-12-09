# TLK-054 — Mission web workspace

**Status**: Design and simulator reload verified; broader acceptance gaps recorded below
**Owner**: Talkie iOS + Mission web workspace
**Date**: 2026-09-12
**Studio**: /eng/tlk-054
**Surface**: /mission-workspace (planned Studio follow-up; route not verified)

## Goal

Deliver an iPad Mission workspace whose task catalog, selection, history, and
text actions run in an embedded web app. Keep microphone capture, playback,
permissions, and Talk/Stop/Replay controls native. A browser preview must render
the same workspace assets so a CSS edit can be reviewed without an iOS rebuild.
Completion requires a simulator build, browser interaction evidence, and iPad
visual and accessibility evidence. A build alone does not satisfy acceptance.

The visual direction takes inspiration from Ambient CSS. Record which lighting,
edge, and surface treatments were implemented and show them in the running
workspace. This contract does not claim that Ambient assets are installed or
that its source has been reviewed.

## Verified starting points

- `CodexLaneStore` currently owns catalog updates, selected channels, pinned
  lanes, capture control, submission, and pending turns. Catalog requests already
  use a host generation check to reject old responses.
- `BridgeManager` exposes typed operations for catalog pages, task validation,
  history, turn submission, turn status, task creation, and approval decisions.
  These operations require a connected bridge.
- `MissionDeckLayout` uses a stable layout hierarchy to preserve held capture
  through window resizing. The web integration must preserve that behavior.
- Existing iOS regression coverage includes `CodexChannelStoreTests`,
  `CodexChannelHistoryTests`, and `CodexLaneStoreTurnStatusTests`.

## Ownership

The web app owns workspace presentation and interaction state: selected task,
catalog pagination, history loading, text draft, and text submission intent.
The Mac remains the authority for durable tasks and execution status. Native
code provides authenticated transport and device audio services. A typed
transport adapter is compatible with web ownership; a native screen mirrored
into HTML is not the target architecture.

Native controls consume a validated destination from the web workspace. On a
host change, native code must invalidate that destination before another capture
can dispatch. A web reload must not retarget an in-flight recording or replay.
An active capture keeps its original destination or cancels explicitly.

## Acceptance checks

| Area | Required observable result |
| --- | --- |
| Catalog | Initial load, next page, retry, empty state, and disconnected state work in the web app. Duplicate task IDs do not create duplicate rows. |
| Selection | Selecting an unpinned task updates history and the native capture destination without changing lane bindings. Clearing selection disarms task submission. |
| History | Selecting A then B while A loads leaves B visible when A completes. Content is rendered as text or sanitized markup, including hostile HTML fixtures. |
| Text actions | A draft submits to the displayed task on the active host. Pending, accepted, completed, and failed states remain distinct. A transport failure preserves the draft for recovery. |
| Retries | A retry of the same logical submission reuses its submission identity. A double click cannot create two logical submissions. No automatic replay of a mutation occurs after a host change. |
| Native strip | Talk, Stop, Replay, and microphone selection retain their existing behavior and accessible labels. Native audio state remains accurate through web reload, resizing, and orientation changes. |
| Host change | Delay catalog, history, and submission responses from host A; switch to B; then release A responses. No A result repopulates B or arms B with an A destination. |
| Browser preview | Load the same workspace assets with a fixture transport. Change a CSS token and reload or hot-reload the browser without running Xcode. Exercise selection, history, and text action states. |
| Embedded assets | A simulator installation opens the bundled workspace without requiring the preview server. A missing asset or web failure presents a recoverable error instead of a blank Mission area. |
| Visual continuity | Native and web share documented color, type, spacing, and state roles. Lighting does not obscure selected, disabled, busy, or focus states. |
| Accessibility | Keyboard focus reaches every web action and native control in a predictable order. VoiceOver identifies selected tasks and loading/error states. At accessibility text sizes and narrow iPad widths, controls and history remain reachable without clipped text. |
| Motion | Reduce Motion disables decorative movement while preserving action feedback. |

## Typed bridge requirements

Use an explicit allowlist of operations and versioned request/response envelopes.
Each request needs a correlation identity and host/session generation. Validate
payload types, required fields, and supported message modes before dispatch.
Resolve or reject every request once; reject malformed and unknown operations.
Clear pending requests when the page or host session changes.

Only the trusted workspace main frame can invoke the bridge. Untrusted history,
links, subframes, and navigation destinations must not acquire bridge access.
Do not expose a general URL fetch, filesystem access, or arbitrary native method
invocation to JavaScript.

Keep pairing tokens, credentials, authorization headers, and private connection
configuration out of JavaScript payloads, DOM, browser storage, and console logs.
Return public task/history fields and sanitized errors. Verify this boundary
with representative payload fixtures and bridge rejection tests.

## Verification plan

1. Run focused bridge unit checks for malformed envelopes, unknown operations,
   untrusted frames, duplicate submission, and expired host generations.
2. Run the existing channel selection, history, and turn-status suites against
   the changed iOS integration. Use the shared `TalkieTests` scheme with parallel
   testing disabled and the stable iOS DerivedData cache.
3. Exercise browser fixtures for empty, loading, disconnected, failure, and
   populated states. Record the preview command and asset directory after they
   exist; do not substitute a separate design mock for the shipped assets.
4. Build and install on an available iPad simulator. Capture the web workspace
   and native strip together in wide and narrow layouts. Verify keyboard and
   VoiceOver behavior separately from screenshot review.
5. Test a real paired Mac when available. A fixture submission or simulator
   screenshot does not prove live text dispatch, microphone capture, or replay.
   Record unavailable checks as pending.

## Delivery record and Studio follow-up

Implementation evidence must name changed sources, focused checks and results,
the installed simulator build, browser and iPad captures, and remaining gaps.
Update the status only to the evidence level reached. No implementation or
runtime evidence was gathered while writing this contract.

Create or link the `/mission-workspace` Studio study and make this document
available at `/eng/tlk-054`. Both routes are planned follow-up work. Use that
surface to review the native strip boundary and Ambient-inspired treatments.

## Implementation evidence

The Mission branch now mounts `MissionWorkspaceWebView` above native Audio,
Talk, Stop, and Replay controls. The bundled workspace owns channel browsing,
assignment, selection, history presentation, and the text draft. Native exposes
validated RPC operations, retains credentials and durable turn receipts, and
rejects destination changes during held capture or transcription.

The design uses local CSS inspired by Ambient directional highlights, raised
channel faces, and recessed empty channels. It does not install Ambient CSS.
Native and web retain the black, ivory, and orange Mission palette.

The same web assets have a browser-only `?fixture=1` preview, clearly labeled
sample content with no Mac connection. Refreshing the browser reflects CSS edits;
release builds use bundled assets. Debug simulator builds can opt into the local
design reload described below; the first installation of that native capability
requires a build.

- iOS simulator app build passed with the web folder preserved in the bundle.
- Nine JavaScript contract tests passed, including design reload gating for
  drafts, pending actions, and native recording state.
- Browser channel selection and task-picker keyboard dismissal were verified.
- Focused native tests were interrupted to reduce machine load; they have not passed.
- Installed iPad portrait and landscape layouts were inspected on 2026-09-13.
- No live task instructions have been submitted during validation.
- Studio route creation remains a separate follow-up.

## Simulator design iteration

Serve the workspace from the repository root:

```sh
python3 -m http.server 8767 --bind 127.0.0.1 \
  --directory 'apps/ios/Talkie iOS/Resources/MissionWorkspace'
```

Launch the debug simulator app with
`SIMCTL_CHILD_MISSION_WORKSPACE_PREVIEW_URL=http://127.0.0.1:8767` in the
environment of `xcrun simctl launch <device-id> to.talkie.app`. The app then
exposes **Reload design** separately from task-history **Refresh**. The loader
fetches the known workspace and composer files into a new local cache directory before
switching documents. It accepts only the literal loopback host, rejects
redirects, and keeps the bridge attached to an exact local document. A failed
download leaves the current document in place. Drafts, pending actions, and
native capture prevent design reload.

This capability is compiled only for debug simulator builds. It does not provide
remote web loading or physical-iPad design updates.

## Scout/Lattices design review — 2026-09-13

Claude delivered an isolated browser study at
`/tmp/mission-design-handoff/study-01-instrument/`, served on port 8768 with
`?fixture=1`. Its screenshot and report were inspected. The study is a review
artifact, not evidence of installed native behavior.

The implemented direction retains the approved textured, full-width channel
slots, an ivory selected edge, reduced rounding, and smaller titles. The study's
narrow-rail sizing and inset keyboard-focus corrections were transferred. Its
flat-surface replacement and serif conversation typography remain proposals;
the user's approved texture and existing sans-serif typography are retained.

The workspace now reuses the vendored HudsonKit composer, with exact local
copies of its JavaScript and CSS and Mission-owned style tokens. Browser
rendering and Cmd+Enter submission were verified using sample data only. The
layout fits at 430 CSS pixels without horizontal document overflow. Ten web
checks pass against the actual component, including IME handling, retry
identity, and absent unsupported controls. Attachment input, composer dictation,
contextual Steer/Queue/Stop, and slash commands are not implemented; these
controls remain absent from the working composer.

Current simulator inspection shows the textured rail and native audio controls.
The paired Mac returned a database-access error for the initially displayed
task. Selecting channel 01 then loaded its real history and showed the ivory
selected edge; this narrows the history gap to the failed request rather than
all history loading. The native reload build passed, was installed, and launched
on iPad Pro 13-inch (M5), iOS 26.5. A temporary CSS marker appeared through
**Reload design** without rebuilding; a second reload removed it. All three
downloaded assets matched the source files byte-for-byte. The selected channel,
real task history, and native control strip remained available across reload
and portrait/landscape rotation. An unsent test draft disabled Reload design;
the draft was then removed without submission.

History now shows an explicit loading message while awaiting the Mac, instead
of the initial unbound-channel message. All nine web checks passed after that
change. Simulator evidence is saved under
`/tmp/mission-design-handoff/acceptance/`. No task or microphone action was
issued during this check. VoiceOver, physical-device behavior, and the stopped
native regression suites remain unverified.

Final shared-composer acceptance passed on the installed simulator build. The
initial ES-module entry did not start under WebKit local-file loading; the
workspace now builds its editable `mission.entry.js` and vendored composer into
a standalone classic-script `mission.js`, without relaxing WebKit security.
The reproducible bundle freshness check and all ten web checks pass.

The serialized native build passed, and the installed app rendered the actual
Hudson composer with real channel history in portrait and landscape. Reload
design fetched all five runtime assets byte-for-byte equal to their sources.
An unsent composer draft disabled design reload; clearing it restored reload,
and a subsequent reload retained the selected channel and restored history.
No message was sent. The native Talk/Stop/Replay strip remained visible; audio
capture and playback were not exercised. Final shared-composer screenshot:
`/tmp/mission-design-handoff/acceptance/mission-composer-landscape.png`.
