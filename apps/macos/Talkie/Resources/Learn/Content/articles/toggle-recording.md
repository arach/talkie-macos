---
id: toggle-recording
title: Toggle Recording
summary: Press ⌥⌘T to start a recording, press it again to stop and transcribe. How the toggle behaves in each state, and how to rebind it.
category: shortcuts
tags: [toggle, recording, hotkey, dictation, push-to-talk, shortcuts]
updated: 2026-09-18
surfaces:
  - { label: "Shortcut settings", url: "talkie://settings/agent" }
shortcuts:
  - { chord: "⌥⌘T",       action: "Toggle Recording",          default: false }
  - { chord: "Right ⌥",    action: "Push-to-Talk (hold)",       default: false }
  - { chord: "Right ⌥ ×2", action: "Hands-free latch",          default: false }
  - { chord: "Left ⌘ ×2",  action: "Screenshot HUD (double-tap)", default: false }
  - { chord: "⌥⌘E",        action: "Compose",                   default: false }
related: [hyper-keys, context-rules, workflows]
agent_facts:
  - "Toggle Recording defaults to ⌥⌘T. Press once to start recording, press again to stop and transcribe."
  - "The toggle does nothing while Talkie is transcribing, routing, or refining. It never interrupts processing."
  - "Push-to-Talk is a separate binding that records only while the key is held. Its default is a single key: hold right ⌥."
  - "A Push-to-Talk binding may be one modifier key on its own — right ⌥, left ⌥, Fn, or any left/right ⌘, ⌥, ⌃, ⇧. Left and right are separate keys."
  - "Double-tapping the Push-to-Talk key latches hands-free dictation: recording continues after the key is released, and a single tap of the same key stops and transcribes."
  - "Double-tapping left ⌘ opens the Screenshot capture HUD. Double-tapping left ⌥ blooms the Talk to Agents panel."
  - "Holding Command in addition to a toggle chord that has no Command sends the current selection to Compose instead of recording."
  - "Talkie Agent owns the registration. A chord already claimed by macOS or another app fails to register and the settings row turns red."
---

Toggle Recording is the primary dictation shortcut. Press it once and Talkie
starts listening. Press it again and Talkie stops, transcribes, and delivers the
text. The default chord is **⌥⌘T**. Demo builds use ⌃⌥⇧T so a demo build
does not fight the release build for the same keys.

The setting lives in **Talkie Agent → Settings → Shortcuts**, under RECORDING,
labeled "Toggle Recording · Press to start/stop".

## What each press does

The toggle reads the current recording state and acts on it. It is not a plain
on/off switch.

| State                            | Press does                                  |
| -------------------------------- | ------------------------------------------- |
| Idle                             | Start recording                             |
| Listening                        | Stop, then transcribe and deliver the text  |
| Transcribing, routing, refining  | Nothing. The press is ignored               |

The third row is deliberate. Once audio is captured, a stray press must not
cancel or restart the job in flight. Wait for the pill to return to idle.

To discard a recording instead of transcribing it, select the cancel control on
the recording surface (pill, notch, or sidecar) while Talkie is listening. Talkie
deletes the captured audio, returns to idle, and frees the microphone. No
transcript is saved. Cancel has no default chord of its own.

## Toggle compared to push-to-talk

Both bindings produce the same transcript. They differ in how you hold the keys.

- **Toggle** (⌥⌘T): two presses. Use it for anything longer than a sentence, and
  when you need your hands free while you speak.
- **Push-to-Talk** (right ⌥): one hold. Recording starts on key down and stops on
  key up. Use it for short phrases.

Push-to-Talk is off by default. Turn it on with the Push-to-Talk switch in the
same Shortcuts section. Talkie registers the Push-to-Talk binding only while
that switch is on.

### Single-key push-to-talk

Push-to-Talk accepts a **single modifier key** as its binding. Click the
Push-to-Talk row in Shortcuts, then press and release right ⌥ — the row reads
"Right ⌥". Any lone modifier works: left or right ⌘, ⌥, ⌃, or ⇧, and Fn. Left
and right are separate keys, so left ⌥ keeps typing accents while right ⌥ talks.

A binding recorded as a chord (like ⌥⌘;) still works. It registers with macOS
as a normal hotkey.

### Hands-free latch

Double-tap the Push-to-Talk key to latch recording on without holding anything.
Recording continues while you talk with both hands free. Tap the same key once
to stop and transcribe — a tap while latched means "stop", not "cancel".

Double-tap is its own binding in the **DOUBLE-TAP** group of Shortcuts, so it
can move to a different key than the hold. Out of the box the pair is:

| Gesture          | Default   | Does                                    |
| ---------------- | --------- | --------------------------------------- |
| Hold             | right ⌥   | Record while held                       |
| Double-tap       | right ⌥   | Latch recording on, or stop a latched one |

Double-tap also drives capture and the agent voice panel. **Screenshot**
(double-tap left ⌘) opens the capture HUD on the screenshot tab, and
**Talk to Agents** (double-tap left ⌥) blooms the voice panel latched. Both are
editable in the same DOUBLE-TAP group.

A quick tap of the Push-to-Talk key on its own — without a second tap — starts a
recording and immediately discards it. Nothing is transcribed and no transcript
is saved.

## The Command modifier shortcut to Compose

If your toggle chord does not already include Command, then holding Command with
it while Talkie is idle does not start a recording. Talkie reads the selected
text in the frontmost app and opens Compose with that text.

With the default ⌥⌘T, Command is already part of the chord, so this behavior is
unavailable. It applies to a rebound chord such as ⌥⌃L. To open Compose from a
selection without relying on the modifier, use the Compose binding (default
⌥⌘E).

Shift is not part of the hotkey path. Hold Shift while you stop from the floating
recording pill to route the transcript to the scratchpad instead of pasting it.
The hotkey always uses your normal delivery route.

## Rebind the chord

1. Open **Talkie Agent → Settings → Shortcuts**.
2. Select the chord button on the Toggle Recording row. The button reads
   "Press keys...".
3. Press the new combination. The button shows the new chord, and Talkie
   re-registers it immediately. No restart is needed.
4. To abandon the change, press Escape or select the X in the button.

Include at least one of ⌘, ⌥, ⌃, or ⇧. The recorder accepts a bare key, but a
bare key is a global registration: every press of that key anywhere in macOS goes
to Talkie instead of the app you are typing in.

The full Shortcuts page has a Reset control per row and a **Restore Default
Shortcuts** button at the bottom. The compact Shortcuts card in the quick
settings panel does not show Reset.

## When the chord does not fire

Check the Shortcuts page first. Each row carries a registration dot: green means
Talkie holds the chord, red means registration failed, and a dimmed dot means the
action is off. A banner at the bottom lists every hotkey that is not registered.

Common causes:

- **Another app owns the chord.** macOS gives a global chord to one registrant.
  Apple's screenshot shortcuts and terminal bindings are frequent conflicts.
  Pick a different chord.
- **Another Talkie action uses the same keys.** The settings row shows "Same keys
  as ... — only one will register". Change one of the two bindings.
- **Talkie Agent is not running.** The Agent process owns every global hotkey. If
  the menu bar icon is gone, the chords are gone with it.

The Agent's tooltip always shows the chord it currently holds: hover the menu bar
icon and read "Talkie Agent (⌥⌘T to record)". If the tooltip disagrees with the
settings page, the binding was saved but not registered.
