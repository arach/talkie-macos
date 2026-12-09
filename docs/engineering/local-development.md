# Contributor setup and local development

Talkie contains native macOS apps, a Bun server, and TypeScript packages. You
can inspect the source and work on server or CLI code without the original
Apple account. The native packages resolve from public HTTPS sources. Compilation, signed
installation, and runtime behavior are separate checks; see the limits below.

Run commands from the repository root unless a command changes directory.

## Requirements

- Native apps: an Apple Silicon Mac, Xcode 26 with the required platform SDKs,
  and its Swift 6.2 or newer toolchain. The app deployment target is macOS 26;
  lower floors in shared Swift packages do not lower app requirements.
- TypeScript work: Bun 1.4.0, as pinned by the root manifest. Individual
  packages have their own manifests and lockfiles; this is not one root Bun
  workspace.
- Agent-session execution additionally uses Node.js/npm and external agent
  tools. The `@talkie/agent-runtime` manifest requires Node.js 20 or newer.
- Package resolution needs network access. Speech models are separate runtime
  downloads, and hosted LLM features need your own provider credentials.

Inspect the installed tools without building or installing anything:

```bash
xcodebuild -version
xcrun swift --version
bun --version
```

## Start with server, CLI, or SDK work

Install only the component you need. These commands retain the committed
lockfiles and skip lifecycle scripts:

```bash
(cd apps/macos/TalkieServer && bun install --frozen-lockfile --ignore-scripts)
(cd packages/npm/cli && bun install --frozen-lockfile --ignore-scripts)
(cd packages/npm/sdk && bun install --frozen-lockfile --ignore-scripts)
```

`bun run setup` runs these three passive installs. It does not start the server
or register launchd. To deliberately install and start the local bridge, use
`bun run setup` inside `apps/macos/TalkieServer` after reviewing its setup script.

Useful checks after installing the relevant dependencies:

```bash
bun run check
(cd apps/macos/TalkieServer && bun test)
(cd apps/macos/TalkieServer && bun run smoke:local-security)
(cd packages/npm/cli && bun test)
(cd packages/npm/cli && bun run typecheck && bun run build)
(cd packages/npm/sdk && bun run typecheck && bun run build)
```

The security smoke test starts a temporary server on loopback port 18765,
uses a temporary home and Unix socket, and cleans up its server and files.
Set `TALKIE_SMOKE_PORT` if that port is occupied. It checks local transport
behavior; it does not validate native apps, providers, or capture permissions.

To run the server interactively:

```bash
(cd apps/macos/TalkieServer && bun run start:local)
```

Local mode binds to loopback and creates local state. Native app, transcription,
agent, and provider routes still depend on their respective services. Stop the
foreground process with Control-C. See [the MCP reference](../mcp-server.md)
for CLI transports.

Local mode logs query parameters and portions of request and response bodies.
Use synthetic data, and inspect logs for transcripts, prompts, credentials, and
other sensitive content before sharing them.

The CLI declares its TypeScript compiler. The SDK build emits JavaScript and
TypeScript declarations, and its `prepack` hook builds before packaging.

## Native dependencies

| Component | Dependency configuration |
| --- | --- |
| Talkie macOS | Local TalkieKit, DebugKit, and WFKit; public GRDB, Termini, and Hudson. |
| TalkieAgent | Local TalkieKit, DebugKit, and TalkieEngineCore; public Hudson and Vox. ASR runs in-process through VoxEngine, with the encoder on the Neural Engine; speech synthesis and meeting annotation still go through `voxd` via VoxClient. |
| Agent editor UI | Bun build of `services/editor/ui`, with a reproducible Apache HudsonKit archive in `vendor/`. |

Both macOS projects pin Hudson revision
`a713d03f050e2e9f317450c65fa5d0422b804b06` over HTTPS and retain their resolved
package graphs. There are no Git submodules, private SSH dependencies, or sibling
checkout overrides. The unused native OpenScout capability dependency is removed.

`scripts/prepare-local-package-checkouts.sh` now resolves the public macOS package
graphs into a stable cache. It does not clone sibling repositories, require GitHub
credentials, or change global Git configuration. Run `scripts/pin-deps.sh --check`
to check that project declarations and locks agree. Review lockfile changes after
an intentional dependency update.

Native build scripts set `HUDSONKIT_WITH_VOICE=0` and
`HUDSONKIT_WITH_TERMINAL=0`. TalkieAgent runs ASR in-process with VoxEngine, still sends speech synthesis to its private Vox host, and links Termini
directly; Hudson's unused optional voice/terminal products are excluded. Use the same
environment for raw Xcode commands.

The lean companion defaults to no embedded terminal: it does not prepare console
configuration, seed shell initialization scripts, install the console companion,
or start a console PTY. Terminal navigation, settings, and editor controls are
hidden. Existing shell configuration is left untouched; ordinary app data and
direct workflow/agent command execution remain available.

For a developer build with embedded terminals, run
`TALKIE_WITH_EMBEDDED_TERMINAL=1 ./apps/macos/run.sh Talkie` from the repository
root. The runner adds the Swift `TALKIE_WITH_EMBEDDED_TERMINAL` compilation
condition. Raw Xcode builds can opt in with the same compilation condition.
Termini is still resolved and linked by the project in both configurations; this
capability gate does not strip the dependency from the package graph or binary.
The opt-in terminal build retains its existing shell initialization behavior.

The agent runtime pins `@openscout/agent-sessions@0.2.78`, with its Apache license
retained in [third-party notices](../../THIRD_PARTY_NOTICES.md). External agent
CLIs still require separate installation and authentication. The server's Claude
route uses an existing `claude` on PATH or `TALKIE_CLAUDE_BIN` and never downloads
it implicitly.

## Unsigned compilation checks

These commands attempt project builds without an Apple signing identity. They are compile checks, not an
installation or runtime acceptance procedure. They may download dependencies.

```bash
mkdir -p "$HOME/Library/Caches/codex-builds"
TALKIE_MACOS_CACHE="${TALKIE_MACOS_DERIVED_DATA_DIR:-$HOME/Library/Caches/codex-builds/talkie-macos-talkie}"
HUDSONKIT_WITH_VOICE=0 HUDSONKIT_WITH_TERMINAL=0 xcodebuild \
  -project apps/macos/Talkie/Talkie.xcodeproj \
  -scheme Talkie -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$TALKIE_MACOS_CACHE" \
  -onlyUsePackageVersionsFromResolvedFile -scmProvider system \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= build
```

TalkieAgent also builds its editor UI and requires Bun. Set
`TALKIE_SKIP_LAUNCH_SERVICES_REGISTRATION=1` for a raw compile check to suppress
its custom app-registration build phase. Xcode may still register a compiled
macOS app with LaunchServices as a built-in build task; these commands do not
launch or install it. The repository's
`scripts/ci/build-apple-smoke.sh macos` sets this automatically and builds the
retained macOS targets.
XcodeGen is needed only when regenerating projects from `project.yml`.
Committed Xcode projects are already present. Hosted CI runs are manual.

Reuse each cache path and serialize builds that share it. Do not place
DerivedData in temporary directories. Prefer `-parallel-testing-enabled NO`
for one-off native test runs.

## Running native apps

Unsigned compilation does not prove that microphone, Accessibility, screen
capture, Keychain sharing, App Groups, or cross-app XPC work. The macOS launcher
requires a stable Apple Development identity for Talkie, TalkieAgent, and the
meeting recorder, including when `--no-launch` is specified. Follow
[Signing Configuration](../../Config/README.md) before using it.

For a configured development environment, use `apps/macos/run.sh` to build and
launch the apps; it installs under `~/Applications/dev/Talkie/`. Do not use
`open -a Talkie`, which can select a separately installed release. Agent launch can also install server and
agent-runtime dependencies into the local development environment.

The app uses a local GRDB library. This snapshot does not include the mobile
apps or CloudKit sync service. Legacy data fields and migrations remain for
compatibility with local libraries.

For your own signed builds, use ignored `Config/Signing.local.xcconfig` and the
settings in [Signing Configuration](../../Config/README.md). Configure your own
team, bundle identifiers, and shared groups consistently. Canonical identifiers
do not grant access to the original developer's registrations or data.

Keep credentials, provider keys, certificates, provisioning profiles, and App
Store Connect keys out of Git. Use Keychain or your CI secret store.

## Reporting validation

Include the component, commit, tool versions, command, and result with a change.
Distinguish static checks, compilation, tests, installed runtime behavior, and
microphone, capture, and agent interaction checks. If package access, signing, or external
services block a check, record that limit without claiming the check passed.
