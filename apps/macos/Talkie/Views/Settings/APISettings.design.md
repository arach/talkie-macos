# Providers settings — native macOS

## Overview

Surface guidance for `APISettings.swift`, subordinate to the repository `DESIGN.md`.
Preserve Talkie's existing identity and theme. Present providers as one readable directory for managing API keys.
“Configured” means a key is stored; it does not claim successful authentication or provider availability.

## Colors

Use existing `Theme.current` tokens. Keep provider icons, Add/Edit controls, menus, and Cancel neutral.
Reserve the global accent for the prominent Save key action and existing system focus treatment.
Do not introduce provider brand colors, success-green badges, or a separate settings palette.

## Typography

Use readable provider display names as row primaries and natural sentence-case action labels.
Keep native settings chrome on the existing SF/theme typography; use monospaced text for key previews only.
Place the masked key immediately beneath its configured provider, with an adjacent reveal/hide control.
Use one aggregate configured count; omit repeated status badges and the redundant API keys section heading.
Keep Add/Edit as borderless icon buttons — a plus on an unconfigured row, a pencil on a configured one —
sized and tinted to match the reveal and options glyphs beside them. Add custom provider opens its editor directly.
Keep the encryption footer short; disclose AES-GCM and local workflow sharing in its help text.
Use shared `typeRowTitle` for provider names, `typeCaption` for status, `typeSectionTitle` for the directory heading, and `typeTechnicalValue` for masked keys.
Use the shared role spacing without per-screen letter-spacing overrides; let status move below the name when width is constrained.

## Layout

Keep one directory surface with shared row dividers, not individual provider cards or separate configured/available groups.
Give every row one line: icon, name, key material, actions. Names share a fixed 140-point column so key previews,
editors, and actions line up down the list; dividers inset to the same text column as the names.
Hold the options slot open on unconfigured rows so Add key and Edit key stay in one column.
Retain the existing settings header and the shared 860-point settings page width.
Let toolbar actions wrap below the summary when space is constrained.
Use a 36-point minimum row height with `Spacing.sm` vertical and `Spacing.md` horizontal padding,
and token-based hairline separators. The row must not change height when it enters or leaves editing.

## Components

- Use native buttons, menus, and secure input; preserve keyboard and accessibility semantics.
- Add and Edit swap that row's key column for the editor in place — no second form unfolding beneath the row.
- Built-in providers own their identifier: show the name, not an editable Provider ID field. Only a custom slot names itself,
  and its identifier field takes the name column.
- Focus the secure key field when editing opens; Return saves and Escape cancels.
- Keep Save prominent and Cancel secondary, both at small control size. Disable Save when the normalized provider ID is empty.
- Show the remove control only on configured providers, as a trash glyph rather than an options menu — a menu
  holding two items cost a click to reach either. Removal keeps destructive semantics and confirms first,
  since the key cannot be recovered. Get key lives in the inline editor, where a row without a key needs it.
- Name icon-only and abbreviated controls for the provider and action, and give each a help tooltip.
  Reveal must remain an explicit user action.

## Do's and Don'ts

- Keep configuration status distinct from network validation.
- Preserve the existing shared theme and credential behavior while refining presentation.
- Avoid redundant explanations, uppercase provider names, status-color decoration, and modal key editors.

Validation record: the final native build passed and was installed under `~/Applications/dev/Talkie`.
Refreshed review captures are `.impeccable/review/providers-macos.png` and
`.impeccable/review/providers-edit-macos.png` at repository root. Live accessibility inspection confirmed
secure API key field focus on opening, Escape cancellation, and provider-specific Reveal labels; Add/Cancel
were checked. No actual credentials were changed and no provider network tests were run.

Typography refinement (2026-09-08): native Talkie build passed; installed dev app
was relaunched and Providers visually inspected at the current window size.
The type detector and whitespace checks passed. Narrow-window and dark-mode
runtime checks were not repeated for this pass.

Density pass (2026-09-09): rows collapsed to a single 36-point line with a shared name column,
the inline editor moved into the row's key column, the editable Provider ID field limited to custom
slots, the page width brought to the shared 860 points, and the configured count pluralized.

Icon actions (2026-09-10): the row's Add key / Edit key text buttons became plus and pencil glyphs, and the
options menu became a trash glyph, so the trailing column reads as one row of icons. Get API key left the row
for the editor's Get key link. Row typography also lightened with the shared `typeRowTitle` and
`typeTechnicalValue` tokens dropping to regular weight.
