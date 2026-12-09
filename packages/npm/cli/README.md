# @talkie/cli

**Voice memos, dictations, screenshots, and screen clips — from the terminal.**

[Talkie](https://usetalkie.com) is a voice-first productivity suite for macOS. This package is the official CLI: query your local library, pipe paths into agent workflows, install/upgrade the app, and manage local agent workflows.

[![npm version](https://img.shields.io/npm/v/@talkie/cli.svg)](https://www.npmjs.com/package/@talkie/cli)
[![platform](https://img.shields.io/badge/platform-macOS-black)](https://usetalkie.com)
[![runtime](https://img.shields.io/badge/runtime-Bun-fbf0df)](https://bun.sh)
[![license](https://img.shields.io/badge/license-PolyForm%20Noncommercial-blue)](LICENSE)

```bash
npm install -g @talkie/cli
talkie doctor
talkie clips 1 --paths
```

## What you can do

| Area | Commands | Examples |
|------|----------|----------|
| **Voice** | `memos`, `dictations`, `search`, `stats` | Transcripts, summaries, FTS5 search |
| **Capture** | `captures`, `screenshots`, `clips` | Screen clips, tray shots, OCR, contact sheets |
| **Automation** | `--json`, `--paths`, `workflows` | Agent-friendly paths and machine output |
| **App** | `install`, `upgrade`, `doctor`, `open` | Install Talkie.app, permissions, paths |
| **Devices** | `pair`, `terminal` | Bridge pairing + SSH terminal |

Built for **humans in a terminal** and **agents in a loop**. Pretty tables in a TTY; JSON when piped.

## Install

Requires [Bun](https://bun.sh) ≥ 1.0 and macOS. Talkie.app is needed for local data (`talkie install`).

```bash
# npm (recommended for most setups)
npm install -g @talkie/cli

# bun
bun add -g @talkie/cli

# one-liner — installs Bun if needed, then CLI + app
curl -fsSL go.usetalkie.com/install | bash
```

From the monorepo:

```bash
cd packages/npm/cli && bun install && bun link
```

## Quick start

```bash
talkie doctor                 # app, CLI, permissions, services
talkie open                   # launch Talkie.app
talkie agent                  # launch TalkieAgent in the background
talkie memos --limit 5        # recent voice memos
talkie screenshots 3 --paths  # saved screenshot paths
talkie clips 5 --paths        # saved screen recording paths
talkie search "launch plan"   # full-text search
talkie stats                  # usage overview
```

Desktop app:

```bash
talkie install                # download Talkie.app → /Applications
talkie upgrade                # install a newer release when available
talkie install --check        # compare installed vs latest
```

## Example output

```text
$ talkie captures --kind clip --limit 2 --pretty
ID          Kind   Source     Created              Target   Size        Duration  Path
f1bb9aa8    clip   recording  Jul 9, 2026 at 06:46 region   3838x1374   31s       …/Videos/…f1bb9aa8…
6effeaf5    clip   recording  Jul 9, 2026 at 06:43 region   3838x1374   1m 4s     …/Videos/…6effeaf5…
```

```bash
# Agent recipe: latest clips as paths, then inspect one
talkie clips 5 --paths
talkie captures f1bb9aa8 --context
```

## Requirements

| Requirement | Notes |
|-------------|-------|
| **macOS** | Darwin only (`os: ["darwin"]`) |
| **Bun** ≥ 1.0 | CLI runtime (`#!/usr/bin/env bun`) |
| **Talkie.app** | Local SQLite + media library |

Optional: `brew install qrencode` for terminal QR codes (`talkie pair`, `talkie terminal pair`).

## Output modes

| Context | Default |
|---------|---------|
| Interactive terminal | Human-readable tables (`--pretty`) |
| Piped / non-TTY | JSON (`--json`) |

```bash
talkie memos --pretty
talkie memos --json | jq '.[0].text'
talkie screenshots 5 --paths          # plain paths, one per line
```

### Global flags

| Flag | Description |
|------|-------------|
| `--json` | Force JSON |
| `--pretty` | Force tables |
| `--db <path>` | Override SQLite database path; capture media is read beside that database |

## Data commands

### `talkie memos [id]`

List voice memos, or fetch one by ID prefix (full transcript, summary, tasks).

```bash
talkie memos
talkie memos --since 7d --limit 10
talkie memos a1b2c3
```

### `talkie dictations [id]`

List live keyboard dictations, or fetch one by ID prefix.

```bash
talkie dictations --since 24h
talkie dictations f9e8d7
```

### `talkie search [query]`

Full-text search **and** filter-only queries (SQLite FTS5). Query text is optional.

```bash
talkie search "product launch"
talkie search "email draft" --type dictation --limit 5

# Filter-only (no text query)
talkie search --type dictation --app Cursor --since 24h
talkie search --has screenshots --since 7d --pretty
talkie search --longer-than 60 --sort longest --since 30d
```

| Flag | Description |
|------|-------------|
| `--type` | `memo` \| `dictation` |
| `--since` / `--until` | Relative (`7d`, `24h`) or absolute date |
| `--app` | Target app name or bundle ID |
| `--source` | `mac`, `iphone`, `watch`, `live` |
| `--has` | `screenshots`, `clips`, `summary`, `tasks`, `audio`, `segments`, … |
| `--longer-than` / `--shorter-than` | Duration in seconds |
| `--sort` | `newest`, `oldest`, `longest`, `shortest`, `relevance` |

### `talkie captures [id]`

Screenshots and screen clips from **tray**, **library**, and **recordings**.

These commands list saved files. They do not take a screenshot or start recording. Screenshots, screencaps, and screengrabs are still images. Clips and videos are screen recordings. captures lists both kinds. In captures [id], the argument is an ID, filename, or path; use --limit for a count. In screenshots [n] and clips [n], the argument is a count. All three commands search all sources by default. --source tray restricts results to the tray and legacy buffer; --all-sources remains supported. Production is the default store. --db or TALKIE_DB selects another database and its adjacent media directories. --all-sources does not mean all app environments.

```bash
talkie captures
talkie captures --limit 5
talkie captures --kind screenshot --source tray
talkie captures --kind clip --limit 10
talkie captures d9d3cc46 --ocr
talkie captures f1bb9aa8 --context
```

| Flag | Description |
|------|-------------|
| `--kind` | `screenshot`, `clip`, `video`, or `all` |
| `--source` | `all` (default), `tray` (live/legacy tray and buffer), `recording`, or `library` |
| `--since` | Capture/file date filter |
| `--recording` | Attached recording ID prefix |
| `--app` | App, window, display, or filename |
| `--ocr` | Include OCR text when available |
| `--paths` / `--path` | Print absolute paths only |
| `--open` / `--reveal` | Open file or show in Finder |
| `--context` | Visual-context bundle metadata |
| `--contact-sheet` / `--frames` | Print contact sheet / frames dir paths |

### `talkie screenshots [n]` · `talkie clips [n]`

Shortcuts for agents and scripts. All sources are searched by default; use `--source tray` for tray-only results. `--all-sources` remains supported.

```bash
talkie screenshots 3 --paths
talkie screencaps 3 --paths          # alias
talkie screengrabs 5 --paths         # alias
talkie clips 3 --paths
talkie clips 1 --paths               # latest screen recording
talkie clips 5 --all-sources --json
talkie screenshots 10 --all-sources --json
talkie --db "$HOME/Library/Application Support/Talkie.dev/talkie.sqlite" clips 1 --paths
```

Aliases: `screencaps`, `screencap`, `screen-caps`, `screen-captures`, `screengrab`, `screengrabs`, `screen-clips`, `screenclips`, `videos`.

### `talkie workflows [id]`

Workflow run history and step outputs.

```bash
talkie workflows --status completed
talkie workflows --status failed
talkie workflows a1b2c3
```

### `talkie stats`

Dictation counts, word totals, streaks, and top apps.

## App & setup

| Command | Description |
|---------|-------------|
| `talkie install` | Download and install Talkie.app |
| `talkie upgrade` / `update` | Upgrade when a newer release exists |
| `talkie install --check` | Compare installed vs latest |
| `talkie uninstall` | Remove Talkie.app from `/Applications` |
| `talkie open` | Open Talkie.app |
| `talkie agent` | Launch the newest installed TalkieAgent (`--restart`, `--dev`, or `--production`) |
| `talkie open agent` | Alias-style route to launch TalkieAgent |
| `talkie where` | Show app, CLI, and data paths |
| `talkie doctor` | Permissions, services, local tooling readiness |

`talkie install` supports `--target <version>`, `--force`, `--launch`, and `--no-restart`.

### `talkie mic`

Show or change the TalkieAgent dictation microphone.

```bash
talkie mic                      # list devices; * is the current input
talkie mic list                 # same as talkie mic
talkie mic set "AirPods Pro"    # pin a device by name or uid
talkie mic default              # follow the system default
```

A Shortcuts "Run Shell Script" step with `talkie mic set "AirPods Pro"` works today.

## Bridge & terminal

| Command | Description |
|---------|-------------|
| `talkie pair` | Mac Bridge pairing QR |
| `talkie pair pending` | Pending pairing requests |
| `talkie pair approve <id>` | Approve a request |
| `talkie pair reject <id>` | Reject a request |
| `talkie terminal pair` | SSH terminal access QR |
| `talkie terminal status` | SSH pairing status |

Pairing flows accept `--payload`, `--no-qr`, and `--wait` where applicable.

## Local data

```bash
talkie data                   # storage locations + size
talkie data path              # Application Support path
talkie data archive           # zip backup
talkie data clean             # wipe local data (destructive)
```

## Tips

- **ID prefixes** — `talkie memos a1b2` matches any ID starting with `a1b2`
- **`--since`** — relative (`7d`, `24h`, `30m`) or absolute (`2026-06-01`)
- **Agents** — prefer `--paths` and `--json` for stable machine-readable output
- **jq** — `talkie memos --since 7d --json | jq '[.[] | {title, summary}]'`

## For AI agents

See [SKILL.md](./SKILL.md) in this package for the agent-oriented command reference, capture path conventions, and visual-context layout under Application Support.

## Development (monorepo)

Published `@talkie/cli` does **not** include dev tooling. In the Talkie repo:

```bash
cd packages/npm/cli && bun link   # creates ~/.bun/bin/talkie-dev

talkie-dev status
talkie-dev rebuild agent
talkie-dev logs agent --pretty
```

## Links

- Product: [usetalkie.com](https://usetalkie.com)
- Repo: [github.com/arach/talkie-macos](https://github.com/arach/talkie-macos) (`packages/npm/cli`)
- Issues: [github.com/arach/talkie-macos/issues](https://github.com/arach/talkie-macos/issues)
- npm: [npmjs.com/package/@talkie/cli](https://www.npmjs.com/package/@talkie/cli)

## License

[PolyForm Noncommercial 1.0.0](LICENSE) for this source revision. Previously published packages
retain their included license. Third-party dependencies keep their own terms;
see [third-party notices](https://github.com/arach/talkie-macos/blob/main/THIRD_PARTY_NOTICES.md).
