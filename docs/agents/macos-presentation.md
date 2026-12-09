# macOS presentation roles

Use the existing `Theme.current` roles for operating UI. This contract covers
Settings and model directories and is the default for new app screens. Home
instrument readouts, user-authored content, terminal rendering, SF Symbol
geometry, and appearance-picker specimens have separate layout requirements.
Do not use those exceptions for ordinary labels or controls.

| Purpose | Role | Base size / weight |
| --- | --- | --- |
| Page identity | `typePageTitle` | 32 regular; Cormorant on Porcelain, selected UI face otherwise |
| Section heading | `typeSectionTitle` | 15 semibold |
| Row primary / control label | `typeRowTitle` | 13 medium |
| Body / control content | `typeBody` | 13 regular |
| Supporting text | `typeCaption` | 11 regular |
| Technical label | `typeTechnicalLabel` | 11 semibold mono |
| Technical value | `typeTechnicalValue` | 11 medium mono |
| Code / path / editable technical text | `typeCode` | 13 regular mono |

Sizes follow the user's UI size setting; the theme's light-font preference still
applies to the existing UI roles. Technical text uses the selected UI face's
monospaced variant. Reading preferences remain independent for actual content.

Use `SettingsPageHeader` for page identity and `SettingsSectionHeading` for
section title plus optional supporting copy. Headings have one ink color; word
count does not select another color or italic style. Avoid duplicate eyebrows.
Use `SettingsPageContainer` for bounded content and regular native controls.
Small controls are permitted for dense secondary actions; do not add mini or
screen-specific button sizes. Keep native keyboard, focus and disabled behavior.

## Color

Use `Theme.current.background`, `surface1`, `surface2`, `foreground`,
`foregroundSecondary`, and `borderSubtle`/`divider`. The active accent belongs to
selection, primary action and live activity. Configuration metadata and provider
identity are neutral. Warning and error use `SemanticColor.warning` and `.error`.
Do not invent colors for model categories, provider families or section bars.
Legacy Midnight color accessors route into the shared theme; they are migration
aliases, not a second palette. Live appearance overrides remain authoritative.

## Inventory

Run `python3 scripts/audit-macos-typography.py` for Settings and Models, or pass
an explicit source directory to expand the inventory. `--json` includes counts
by file. Counts are source expressions, including symbols, previews and legacy
views; they are not a claim about how many styles are visible on screen.

When modifying a legacy screen, replace local text font expressions with the
roles above. Keep icon geometry separate. Do not add another font-size/weight
permutation because the old screen had one.
