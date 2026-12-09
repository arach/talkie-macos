# Agent instructions

Always solve the root cause before looking for workarounds or quick fixes.
Preserve unrelated work and inspect Git state before changing files.

## Scope

Talkie is a macOS 26 companion built with Swift 6.2 and SwiftUI. Its core is
dictation, audio and meeting recordings, screenshots, screen video, camera
bubbles, context, dictionaries, and agent actions. Existing workflow and custom
app infrastructure remains supported as an advanced capability. Mobile apps and
CloudKit sync are outside this snapshot.

- `apps/macos/Talkie/`: main library, settings, context, and agent workspace.
- `apps/macos/TalkieAgent/`: dictation, capture, and system integration.
- `apps/macos/TalkieMeetingRecorder/`: meeting recording helper.
- `apps/macos/TalkieHeadless/`: extension execution helper.
- `apps/macos/TalkieKit/` and `packages/swift/`: shared native libraries.
- `apps/macos/TalkieServer/`: local Bun bridge and agent/workflow routes.
- `packages/npm/`: CLI, SDK, and agent runtime.
- `services/editor/`: embedded editor UI and service.

Read [contributor setup](docs/engineering/local-development.md) and any nested
instructions before working in a component. Historical specs are design context;
verify implementation claims against the code. Private evidence and Studio
studies from the original development repository are not included.

## Build and check

Use Bun for TypeScript. Do not add a third-party framework without asking first.
Install dependencies passively with `bun install --frozen-lockfile --ignore-scripts`.
Root `bun run setup` installs server, CLI, and SDK dependencies. The server's own
`setup` command installs and starts a service; it is a separate operation.

```bash
bun run check
bun run test:server
bun run test:cli
scripts/pin-deps.sh --check
scripts/ci/check-legacy-recordings-boundary.sh
```

Use the setup guide's unsigned Xcode commands for compile checks. For configured
signed development, use `apps/macos/run.sh TalkieAgent Talkie --no-launch` to build
or omit `--no-launch` when launch is intended. The launcher installs dev apps
under `~/Applications/dev/Talkie/`. Never use `open -a Talkie` for a dev relaunch;
it can select an installed release. Use the launcher or a verified dev path.

Keep DerivedData under `~/Library/Caches/codex-builds/`, with stable per-project
paths and environment overrides. Serialize builds sharing a cache. Do not create
DerivedData under temporary directories. Prefer `-parallel-testing-enabled NO`
for one-off test runs. Delete only identified, unused, disposable caches; never
move build caches to Trash.

Distinguish static checks, compilation, tests, and installed runtime behavior.
A passing build does not prove microphone, screen capture, Accessibility,
pairing, or external agent functionality. Do not launch or overwrite installed
apps solely to validate compilation.

## Swift conventions

- Use Swift concurrency and `Task.sleep(for:)`; avoid GCD and nanosecond sleeps.
- Use the project's MainActor default isolation. Mark `@Observable` classes
  `@MainActor`; use `@concurrent` for CPU work that belongs off the main actor.
- Prefer `@Observable` over `ObservableObject` and `@Published`.
- Use `NavigationStack`, `Button` for actions, `foregroundStyle`, and
  `clipShape(.rect(cornerRadius:))`. Avoid deprecated SwiftUI APIs.
- Use zero-argument or old/new-value `onChange` closures.
- Extract subviews into structs. Group by feature; private helpers may share a file.
- Prefer Swift string and URL APIs, format styles, and safe optional unwrapping.
- Use Swift Testing for unit tests. Add UI tests only when unit tests cannot
  establish the behavior.

For colors, typography, surfaces, and theme changes, first read
[theme overrides](docs/agents/theme-overlay.md). Prefer the existing hot-reloaded
settings schema before adding Swift styling.

Use `TalkieLogger` (`Log(.category)`) for native logging, never direct `os.log`,
`Logger`, `NSLog`, or permanent `print` debugging. Use `TalkieEnvironment` and
runtime identity helpers for paths and identifiers; do not hardcode installed
app paths or developer checkout paths.

## Data, workflows, and MCP

Preserve existing local database migration identifiers and persisted decoding
compatibility. Removing a feature must not reset or discard a user's library.
New optional fields use `decodeIfPresent` where appropriate.

TWF workflow slugs and step IDs use kebab-case; variables use `{{TRANSCRIPT}}`,
`{{step-id}}`, or `{{step-id.field}}`. Keep round-trip encoding lossless. Do not
add required fields without migration.

For agent access to user data, prefer `talkie mcp` tools over opening app SQLite
directly. See [MCP reference](docs/mcp-server.md). MCP stdout is the protocol
channel; diagnostics go to stderr. SQLite access is read-only; writes use the
app, gateway, or agent API. Add tools through a domain registrar, the import/call
seam in `commands/mcp.ts`, and the catalog in `src/mcp/tools.ts`.

## Repository hygiene

Keep private captures, recordings, transcripts, credentials, app databases,
copied research, and build output outside Git. Use synthetic test fixtures.
Keep signing overrides in ignored local files. Preserve third-party notices.

Run checks relevant to the change and report any untested runtime behavior.
Use concise gitmoji commit messages. Do not add generated-by footers or co-author
attributions. Keep this repository private until the owner approves publication.
