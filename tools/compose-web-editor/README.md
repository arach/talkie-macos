# Compose editor source and isolated checks

This is the CodeMirror Compose editor, **not** the Monaco agent editor under
`services/editor/ui`.

The snapshot removed its original source (`d820eb1:tools/compose-web-editor/editor.js`)
while later commits continued changing the shipped bundle. This directory restores
that source and the existing Markdown/focus/review/caret extensions recovered from
the pre-change shipped artifact. The visual CSS remains in the app's existing
`ComposeWebEditor/index.html`; do not hand-edit the generated `editor.js` bundle.

## Build

```sh
cd tools/compose-web-editor
bun install --frozen-lockfile --ignore-scripts
bun run build
```

Build needs Bun only: `vendor/codemirror.js` freezes the exact CodeMirror/Lezer
runtime already shipped in commit `a9217dc`, extracted before Talkie's source
boundary without internal library changes. Provenance and MIT notices live next
to it. This avoids silently upgrading editor dependencies during regeneration.
The restored Talkie source includes all incumbent focus/review/caret extensions.

Tests own exact pinned dev dependencies (`jsdom` and `typescript`) in this
directory's `package.json` and `bun.lock`. The passive frozen-lock install reuses
Bun's cache and skips lifecycle scripts. Neither build nor tests resolve an
untracked `.studio`, environment module path, sibling checkout, or Git history.
No command launches an app or claims a speech session.

Output: `apps/macos/TalkieKit/Sources/TalkieKit/Resources/ComposeWebEditor/editor.js`.
Keep source and generated output together in a change. The restored build path is
explicit; no native build hook or service startup was added.

## Test

```sh
# From tools/compose-web-editor after the passive install above:
bun run test
```

Pure deterministic controller tests plus isolated rendered-DOM checks against a
freshly built bundle. No microphone, live ASR, Agent XPC, browser account, app
library or installed Talkie process is used. DOM tests stub geometry and use a
controlled clock for intermediate animation frames; they do not claim native AX
or pixel-level rendering acceptance.

Recognized text targets a 120 ms foreground reveal deadline, completed on the
next animation frame (normally within one additional display interval).
Superseding updates retain the earliest pending deadline. Corrections/removals
apply immediately. The controller never changes the latest recognized text in
Swift or adds words. Stop flushes recognized text immediately and keeps the
placeholder/preview until durable final persistence; nil/disposal cancels and
removes it. Reduce Motion disables reveal/fade and the recording pulse/blink.
Hidden documents flush instead of queuing background animation.

## Restoration contract checks

The tracked prior-artifact fixture reconstructs the exact shipped bundle and
verifies its source SHA-256. TypeScript-AST comparison checks every recovered
extension except the two intentionally changed preview functions, renaming only
identifier references, never property keys or literals. Public API/bridge tests
compare the rebuilt artifact against the prior bundle. Caret tests cover visible,
offscreen, missing and selected geometry plus deduplication. The native wire key
is `x` (from the rectangle's `left`), not `Decoration` or `left`.
