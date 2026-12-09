# TLK-037 — Keyboard-Driven Capture Selection

**Status**: Implemented in source; native artifact acceptance pending
**Owner**: TalkieKit + TalkieAgent + Talkie macOS
**Date**: 2026-08-16
**Studio**: /eng/tlk-037
**Related**: TLK-029 (capture automation), macOS Capture HUD, TalkieKit ScreenCaptureOverlay

## Summary

Talkie's Hyper+S and Hyper+R capture HUD already lets a keyboard user choose
Screenshot or Recording and then choose Region, Full Screen, or Window. The
next step breaks that keyboard flow. Region selection requires a mouse drag,
and window selection requires pointer hover and click.

This spec makes target selection keyboard-complete for screenshots and screen
recordings. A user must be able to start capture, move or resize a region,
navigate windows or displays, confirm the target, and cancel without touching
the mouse. Pointer interaction remains available and updates the same selection
state.

The implementation should use macOS accessibility information to make the
initial target and navigation order more intelligent, but ScreenCaptureKit and
Core Graphics remain the authority for what can actually be captured.

## Product outcome

After invoking Hyper+S or Hyper+R, the user can complete the entire target
selection flow with the keyboard:

1. Choose Region, Full Screen, or Window in the existing HUD.
2. See a valid target highlighted immediately.
3. Adjust or change that target using a consistent keyboard grammar.
4. Confirm with Return or cancel with Escape.
5. Receive a screenshot or recording of exactly the highlighted target.

Screenshot and recording selection use the same commands and visual language.
The capture result, not merely an emitted key event, is the acceptance proof.

## Current system

The existing capture HUD is not the problem. Preserve its current interaction:

- Left and Right switch between Screenshot and Recording.
- A selects Region, S selects Full Screen, and D selects Window.
- Tab changes the target mode.
- Return commits the selected mode.
- Escape cancels.

The gap begins after that HUD commits a mode:

- `apps/macos/TalkieKit/Sources/TalkieKit/Capture/ScreenCaptureOverlay.swift`
  owns the overlay used by TalkieAgent screenshots and recordings.
- Region selection is implemented through `mouseDown`, `mouseDragged`, and
  `mouseUp`.
- Window selection builds capturable candidates from
  `CGWindowListCopyWindowInfo`, but selection is driven by hover and click.
- `handleControlKey` currently supports mode switching and Escape, not target
  navigation.
- `apps/macos/Talkie/Services/Screenshots/ScreenCaptureOverlay.swift` is a
  divergent copy with similar behavior. Adding separate key handlers to both
  copies would deepen the root problem.

At the time this spec was written, the checkout also contained a pre-existing
change in
`apps/macos/TalkieAgent/TalkieAgent/Services/Capture/CaptureHUDController.swift`
that makes the selection overlay visible during recordings and in the demo
environment. That work is outside this spec and must be preserved.

## Principles

1. **The highlighted target is the capture contract.** Return must capture the
   thing currently outlined. If the target becomes invalid, Talkie must select
   a deterministic replacement or refuse to confirm; it must not silently
   capture something else.
2. **Keyboard and pointer share one state.** Mouse movement, keyboard movement,
   accessibility focus, and drawing must not maintain competing target models.
3. **Stable beats clever while navigating.** Candidate order is frozen for a
   selection session so windows do not jump under the user's fingers.
4. **Accessibility enriches capture truth.** AX can identify focus, titles,
   frames, and spatial relationships. It cannot manufacture a capturable
   window ID.
5. **The overlay teaches the commands.** The user should not need to memorize a
   hidden mode. Help may become quieter after use, but the initial state must
   explain the available actions.
6. **No mouse regression.** Existing drag, hover, click, frozen-background, and
   scrolling-capture behavior must remain intact.

## Interaction contract

### Commands shared by every target mode

| Command | Result |
| --- | --- |
| Return | Confirm the current valid target |
| Escape | Cancel capture and dismiss every overlay |
| Tab / Shift-Tab | Move to the next / previous target in the current mode |
| Existing mode commands | Switch mode without leaving the selection flow |

Key repeat must work for commands that move or resize geometry. Focus must not
escape into another app while a capture selection overlay is active.

Changing modes should restore the last valid target for that mode when safe.
If no prior target exists, seed a new valid target using the rules below.

### Region

Keyboard region selection has two operations:

- **Arrow keys move the whole target rectangle.**
- **H/J/K/L resize the target in the left/down/up/right directions.**

Both expansion and contraction must be available from the keyboard. The final
choice of inverse modifier, fine/coarse modifiers, step sizes, and whether
H/J/K/L push an edge or move an active edge belongs to Fable, provided the
result is discoverable and satisfies the acceptance cases. A reasonable system
offers a normal step, a fine step for precise alignment, and a coarse step for
fast travel.

Required behavior:

- The first region command materializes a visible default rectangle if one is
  not already selected.
- The seed rectangle is large enough to understand in context and small enough
  to make movement meaningful.
- Moving and resizing are clamped to one display's capturable bounds.
- The region cannot shrink below a documented minimum size.
- The size label updates continuously.
- Modifier changes may control snapping, precision, contraction, or speed, but
  all active modifiers are shown in the overlay help.
- Reaching an edge stops cleanly. It never wraps to another display or falls
  back to full-screen capture.
- Pointer drag and keyboard edits continue from the same rectangle.

### Window

Window mode begins with a real capturable window highlighted. The initial
candidate priority is:

1. The focused accessibility window, if it can be matched to a capturable
   window.
2. The capturable window under the pointer.
3. The frontmost remaining capturable window.

Window navigation supports two complementary models:

- Tab and Shift-Tab cycle through a stable front-to-back session list.
- Arrow keys select the nearest viable candidate in the requested spatial
  direction.

The selected-window treatment identifies at least the application, window
title when available, dimensions or display, and position in the candidate
set. This information must remain legible over both bright and dark content and
must not rely on color alone.

If the selected window closes or becomes uncapturable, Talkie selects the next
deterministic candidate and announces the change. If no candidates remain,
Return is disabled and the overlay presents an honest empty state.

### Full screen and multiple displays

With one display, Full Screen may retain the current immediate-selection feel.
With multiple displays, the user must be able to cycle displays by keyboard and
see the entire selected display highlighted before capture starts.

Fable may choose Tab, arrows, or both for display cycling, as long as the choice
is consistent with window navigation and is taught in the overlay. Selection
must survive displays with negative global coordinates and mixed scale factors.
A disconnected display invalidates its target instead of redirecting capture
silently.

## Accessibility and OS understanding

ScreenCaptureKit or a capture-equivalent Core Graphics window identifier is
the authority for the final target. Accessibility data augments that candidate
set with semantic and navigational information.

### Matching accessibility windows to capture candidates

Match an accessibility window to a capturable window using multiple signals:

- owning process identifier;
- substantial frame overlap in a normalized coordinate system;
- title or role as a supporting signal, never the sole identity;
- frontmost or focused state as a ranking input.

The matcher must tolerate missing titles, sheets, panels, minimized windows,
mixed display scales, and AX coordinates that use a different origin than
capture geometry. A failed match falls back to the capture candidate list. It
must never produce a synthetic capture ID.

Do not present a new Accessibility permission prompt in the middle of capture.
When permission is unavailable, use Core Graphics or ScreenCaptureKit order,
the window under the pointer, and any safe application metadata already
available.

### Assistive technology behavior

The overlay exposes a meaningful accessibility element with:

- the active mode;
- the selected application's name and window title, or the selected region's
  position and dimensions;
- Confirm and Cancel actions;
- available movement or navigation actions.

Selection changes produce a concise VoiceOver announcement. Repeated movement
must be throttled or coalesced so holding a key does not flood speech. Visual
keyboard help and status are not color-only, do not steal accessibility focus,
and remain excluded from the finished screenshot or recording unless an
existing demo/recording-visibility rule explicitly requests otherwise.

## Selection model and architecture

Solve this at the state-model boundary, not as a longer `NSEvent` switch.

Create one testable selection model, owned by TalkieKit, that represents:

- mode;
- current display;
- region geometry;
- stable window candidates and selected candidate;
- navigation and resize commands;
- confirmation validity;
- invalidation and refresh behavior.

The model should be independent of `NSEvent`, `NSPanel`, and drawing where
practical. AppKit translates events into commands. The overlay observes model
state and draws it. Pointer and keyboard input dispatch the same commands.

TalkieAgent and the main Talkie app must consume the same model and command
semantics. Prefer making TalkieKit's overlay authoritative and migrating the
main app away from its duplicate. If immediate consolidation is unsafe, share
the complete model and prove behavioral parity; do not land two independent
implementations.

Freeze window candidates when a selection session begins. Refresh only when
explicitly requested or when the current candidate becomes invalid. A refresh
must preserve selection by stable capture identity when possible.

## Visual and interaction latitude for Fable

The contract above is intentionally precise about outcomes and intentionally
open about presentation. Fable owns:

- the region seed geometry and movement increments;
- the exact modifier grammar for fine, coarse, expansion, contraction, and
  snapping;
- the selected-target label, keyboard legend, motion, and transition timing;
- how help quiets down after the user demonstrates fluency;
- window highlight depth, index treatment, and semantic metadata layout;
- whether multi-display selection uses one re-homed panel or coordinated
  panels;
- the details of spatial candidate scoring;
- tasteful additions that make keyboard capture feel native, fast, and
  trustworthy.

Those choices must preserve Talkie's existing visual language, work over real
desktop content, meet the accessibility requirements, and avoid introducing a
second configuration surface. This is a capture interaction, not a general
window manager.

## Failure behavior

| Condition | Required behavior |
| --- | --- |
| No capturable windows | Show a clear empty state; Return does nothing |
| Selected window disappears | Select the deterministic successor or become empty |
| Accessibility permission unavailable | Continue with capture-native candidates; do not prompt mid-flow |
| Display disconnects | Invalidate or reseed visibly; never redirect invisibly |
| Overlay loses key focus | Reacquire safely or cancel; do not send navigation keys into another app |
| Geometry reaches a display edge | Clamp without wrapping or changing mode |
| Capture target and highlight disagree | Refuse capture and log the invalidation reason |

Use `TalkieLogger` for diagnostic events. Log mode, command, candidate counts,
and invalidation reasons, but do not log window titles or screen content.

## Non-goals

- Changing the Hyper+S or Hyper+R chords.
- Redesigning the initial Screenshot / Recording / Region / Full Screen /
  Window HUD beyond integration necessary for the target overlay.
- Remote-control or HTTP automation changes from TLK-029.
- Screen-content OCR, object selection, or semantic element capture.
- Changes to video encoding, storage, duration controls, or recording stop UI.
- New third-party dependencies.
- A user-facing keybinding editor in this slice.

## Test strategy

### Unit tests

Use deterministic fixtures for the selection model and cover:

- region move, expand, contract, key repeat, normal/fine/coarse steps, minimum
  size, and display-edge clamping;
- displays with negative origins and different scale factors;
- stable next/previous candidate cycling;
- spatial window selection in all four directions, including ties;
- focused AX window to capture-window matching by PID and frame;
- fallback when AX metadata is absent or contradictory;
- candidate removal, refresh, and selection preservation;
- mode switching and restoration of per-mode state;
- confirmation refusal for an invalid target.

Prefer tests on the pure model. Add integration coverage around AppKit event
translation only where it catches behavior the model tests cannot.

### Native acceptance

Run these cases in the verified dev Talkie build from
`~/Applications/dev/Talkie/`. A successful event injection or visible overlay
alone is not enough; inspect the produced artifact.

1. **Keyboard-only recording region**
   - Invoke Hyper+R.
   - Select Region without the mouse.
   - Move the rectangle with arrows and both expand and contract it with
     H/J/K/L plus the implemented modifier grammar.
   - Confirm, record for at least two seconds, and stop.
   - Open the clip and verify that its dimensions and content match the final
     highlighted rectangle.
2. **Keyboard-only screenshot region**
   - Repeat the region flow with Hyper+S.
   - Verify the saved screenshot matches the highlighted bounds and excludes
     selection chrome.
3. **Window cycling**
   - Open at least three overlapping windows from two applications.
   - Verify the focused window is seeded when accessible.
   - Cycle forward and backward, then navigate spatially with arrows.
   - Capture one screenshot and one recording; verify each artifact contains
     the named highlighted window and not its neighbor.
4. **Multiple displays**
   - Cycle displays entirely by keyboard.
   - Verify negative-origin or differently scaled displays if available.
   - Confirm that the artifact comes from the highlighted display.
5. **Pointer regression**
   - Drag a region, hover and click a window, cancel, and switch modes using the
     existing pointer flows.
6. **Accessibility fallback**
   - Validate selection with AX permission available.
   - Validate that capture remains keyboard-operable without AX permission and
     does not prompt mid-flow.
7. **VoiceOver**
   - Confirm initial target, target changes, dimensions, Confirm, and Cancel are
     understandable without reading the screen.
   - Hold a movement key and verify announcements are coalesced.

## Acceptance criteria

- A user can complete Region, Window, and multi-display Full Screen selection
  from Hyper+S and Hyper+R without touching the mouse.
- Arrow-driven movement, H/J/K/L resizing, next/previous window cycling, and
  spatial window navigation are visible, reversible, and taught in context.
- Return captures exactly the highlighted valid target; Escape leaves no
  overlay, task, or capture behind.
- Screenshot and recording use the same selection model and command grammar.
- AX improves the initial target and labels when available, while capture works
  safely without it.
- Mouse behavior and scrolling capture do not regress.
- TalkieKit contains one tested selection model; the two apps do not acquire
  divergent target-navigation implementations.
- Focused unit tests pass, the canonical macOS build passes, and native
  acceptance records the actual screenshot and recording artifacts inspected.

## Implemented interaction

The shared TalkieKit selector now uses this keyboard grammar for both Talkie
and TalkieAgent:

- Arrow keys move a region by 8 points; Shift+Arrow moves by 40 points and
  Option+Arrow moves by 1 point.
- H/J/K/L grow the left, bottom, top, and right edges. Holding Shift contracts
  the corresponding edge; Option uses the 1-point precision step.
- Tab and Shift-Tab move forward and backward through a stable window list.
  Arrow keys select the nearest capturable window in the requested direction,
  including windows on another display.
- Return or Enter confirms the highlighted valid target. Escape cancels.
- Full Screen selection is keyboard-cyclable when more than one display is
  connected.

Accessibility focus is sampled before the overlay becomes the key window, then
matched to a real capture candidate. AX failure falls back to the window under
the pointer and the stable capture-native ordering. Keyboard and pointer input
mutate the same `CaptureSelectionModel` state.

The duplicate main-app overlay is removed from the Talkie target; Talkie and
TalkieAgent now compile the authoritative TalkieKit overlay and selection model.

## Verification status

Verified for the split source changes on 2026-08-16:

- 27 focused `CaptureSelection` tests passed, including negative-origin,
  cross-display spatial navigation.
- The overlay integration files pass Swift frontend parsing and the Xcode
  project has no remaining reference to the removed duplicate overlay.
- No app build or installed-bundle acceptance is claimed by these split PRs.

The remaining acceptance work is to invoke the global shortcut from a physical
keyboard, inspect the visible selector while moving and resizing it, and verify
the resulting screenshot and recording artifacts. The current UI automation
bridge can send keys only to a target app; it cannot originate the global
Carbon hotkey, so it is not evidence for this final result-level check.

## Implementation evidence anchors

The following anchors describe the checkout at commit
`1b32ff189913d64bbdf2589b2084cb83bc8e09ae` and are starting points, not a
mandate to keep the current structure:

- `apps/macos/TalkieAgent/TalkieAgent/Services/Capture/CaptureHUDController.swift`
  — `beginChord`, `handleKey`, and `syncArmedRegionOverlay`.
- `apps/macos/TalkieKit/Sources/TalkieKit/Capture/ScreenCaptureOverlay.swift`
  — `selectRegionSelection`, `selectWindow`, `buildWindowCandidates`, and
  `handleControlKey`.
- `apps/macos/TalkieAgent/TalkieAgent/Services/ScreenRecording/ScreenRecordingService.swift`
  — `selectTarget`, `selectRegion`, and `selectWindow`.
- `apps/macos/Talkie/Services/Screenshots/ScreenCaptureOverlay.swift`
  — divergent main-app overlay to consolidate or share with the model.
- `apps/macos/TalkieAgent/TalkieAgent/Services/ContextCaptureService.swift`
  — existing accessibility-backed focused-window and window inventory work.
- `apps/macos/TalkieAgent/TalkieAgent/Views/Settings/AccessibilityInventorySection.swift`
  — existing AX inspection patterns; settings UI is not itself the production
  selection service.

## Studio follow-up

Review the command grammar, overlay hierarchy, window metadata, and validation
artifacts at `/eng/tlk-037`. A separate visual-study route is optional. Native
desktop content and keyboard behavior are the decisive review surface for this
feature.
