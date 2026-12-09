# Contributor scripts

Run these commands from the repository root. Start with
[CONTRIBUTING.md](../CONTRIBUTING.md) for prerequisites and setup.

## Build and run

The canonical macOS runner is [`apps/macos/run.sh`](../apps/macos/run.sh).
It builds Talkie and TalkieAgent, including the detached meeting recorder.
TalkieAgent contains the local transcription engine.

```bash
./apps/macos/run.sh --list
./apps/macos/run.sh TalkieAgent Talkie --no-launch
```

The runner requires development signing. Omit `--no-launch` only when you
intend to install and launch the development apps. It can stop existing
instances; preserve any active work first.

For an unsigned compilation check without installing or launching apps:

```bash
./scripts/ci/build-apple-smoke.sh macos
```

The smoke script builds Talkie, TalkieAgent, TalkieMeetingRecorder and
TalkieHeadless. It uses
`$HOME/Library/Caches/codex-builds/talkie-apple-smoke` by default; set
`TALKIE_SMOKE_DERIVED_DATA_DIR` to override that cache. Serialize builds that
share a cache. A successful unsigned build does not verify native permissions
or live interaction.

For the optional Granite Q8 dictation provider, build the pinned native runtime
from an existing checkout and explicitly import a local model file:

```bash
python3 tools/native/granite_runtime.py build --source /path/to/transcribe.cpp
python3 tools/native/granite_runtime.py install-model --source /path/to/granite-q8.gguf --environment dev
```

These commands do not download anything. The macOS runner embeds and signs a
prepared runtime; without one it clears generated Granite artifacts and keeps
the existing providers available. See [native runtime setup](../tools/native/README.md)
for the source pin, cache paths, release packaging, and validation scope.

## Checks and project maintenance

```bash
bash scripts/check-syntax.sh
./scripts/pin-deps.sh --check
./scripts/ci/check-companion-region-capture-boundary.sh
./scripts/ci/check-legacy-recordings-boundary.sh
```

`check-syntax.sh` parses the root and CI shell helpers, app launchers, and Python helpers separately;
it does not execute their build, install or launch actions. The boundary
checks inspect source text. The legacy-recordings check retains the existing
limits and can fail on preexisting references.

| Helper | Purpose |
| --- | --- |
| `prepare-local-package-checkouts.sh` | Resolve public native dependencies into a stable cache. May download packages and update `Package.resolved`; review those changes. |
| `pin-deps.sh --check` | Verify the reviewed Hudson revision agrees across both app projects and their lockfiles. |
| `sync-xcode-files.py macos --check` | Report Swift files missing from the Talkie Xcode project. Use `live --check` for TalkieAgent. Without `--check` or `--diff`, it modifies the project. |
| `launchctl-status.sh` | Report Talkie launch registrations. Its explicit `--clean` option changes those registrations. |
| `audit-macos-typography.py` | Inventory font expressions in source; this is not a rendered UI audit. |

## Focused regression checks

These tests exercise local code without launching Talkie. Swift checks need
the macOS toolchain.

```bash
python3 scripts/tests/check-settings-search.py
python3 scripts/tests/check-selection-processing.py
python3 scripts/tests/test-readout-session.py
python3 scripts/tests/test-navigation-state.py
```

The navigation check covers route compatibility, history, and per-window
presentation ownership using synthetic dependencies. It does not launch the app.

`voice-intent-benchmark/` provides a CLI against TalkieKit's recognition test
corpus; its package header lists the run options.

## Performance diagnostics

The optional `record_time_profiler.sh`, `extract_time_samples.py` and
`top_hotspots.py` helpers record, export and summarize Instruments traces.
Recording attaches to a process or launches the explicit app path you pass;
it is separate from the checks above. Use each helper's `--help` for options.

### Shared Vox speech verification (explicit, real models)

After building the dependent Vox branch and Talkie's `talkie-speech-probe`, run:

```bash
python3 scripts/tests/verify-vox-daemon.py \
  --daemon /path/to/built/voxd \
  --probe "$HOME/Library/Caches/codex-builds/talkie-vox-engine/debug/talkie-speech-probe"
```

This starts and stops only its own private daemon, uses an isolated Vox store
under the user cache, and may download the selected model. It never installs or
restarts Talkie or the user's Vox service. The runner passes the token only in child process environments, never arguments
or logs. A supporting private host publishes its official owner-only `0600`
runtime capability and removes it on shutdown. It requires macOS `say`
and `ffmpeg`, generates synthetic audio with trailing silence, and checks real
file/PCM transcription, partials before stop, final word preservation, endpointing
and idle unload. It records executable hashes, counts/timings, and `vmmap`
footprints. These are **daemon/client** results, not installed Agent memory or
microphone/UI validation. See [TLK-055](../docs/specs/tlk-055-verification.md).

For speech-path measurements in the actual dev Agent executable, add
`--agent "$AGENT_EXECUTABLE"`, using the verified Debug build output rather
than an installed app. The Debug-only mode runs before launch ownership and
normal boot. It does not register XPC/hotkeys, start capture, launch servers or
replace an existing app. AppKit/SwiftUI and AppDelegate initialization still run;
this is not a full normal-UI workload or an isolated empty user library. The
runner keeps raw diagnostics private and records Agent plus daemon footprints
and separate streaming/batch preparation costs. Release builds do not contain
this verification hook.


Use `--discovery-only` without `--agent` to test the real private host's runtime
capability in two fresh client processes. The clients inherit neither
`VOX_SOCKET_PATH` nor `VOX_AUTH_TOKEN`. This test checks the host's `0600`
capability, expected daemon PID and cleanup on shutdown, without loading a model.

### Vox TTS account and format audit

Build `voxd` and `voxttsd` from the reviewed Vox revision, then run:

```bash
python3 scripts/tests/verify-vox-tts.py \
  --daemon /path/to/built/voxd \
  --probe "$HOME/Library/Caches/codex-builds/talkie-vox-engine/debug/talkie-speech-probe"
```

The real private daemon and bundled provider use local ElevenLabs/OpenAI HTTP
fixtures with synthetic keys. System TTS uses the native provider, without
playing audio. The script tests two-account voice/synthesis requests, invalid
and missing keys, WAV decoding, client/vendor cancellation and leaked request data.
Both cloud providers must close their cancelled outgoing connection while another
already-in-flight account request completes.
Neither daemon nor provider gets a global cloud key. The verifier fails if a
loaned key appears in Vox files/logs; that failure must not be treated as a green
TTS migration. See [the TTS verification record](../docs/specs/tlk-055-tts-verification.md).


### Vox meeting annotation audit

```bash
python3 scripts/tests/verify-vox-annotation.py \
  --daemon /path/to/built/voxd \
  --probe "$HOME/Library/Caches/codex-builds/talkie-vox-engine/debug/talkie-speech-probe"
```

Uses the production Talkie factory/adapter, real private daemon and loopback
Scribe/Deepgram fixtures. Verifies two selected accounts, nullable/provenance
fields, feed/merge mapping, status-only failures, cancellation, independent
capability discovery and no lent-key persistence. No paid call, real meeting,
ASR model load or installed app change. See
[the annotation record](../docs/specs/tlk-055-annotation-verification.md).


### Whole-word playback verification

The explicit development probe can validate native whole-word output through
Agent XPC and the same paragraph seek mapper used by the app:

```bash
talkie-speech-probe file /path/to/synthetic-16k-mono.wav \
  --expected-agent /verified/build-cache/TalkieAgent.app/Contents/MacOS/TalkieAgent \
  --verify-word-timings
```

This refuses the legacy Agent inventory/executable before inference. The outer
request budget includes cold preparation, not only warm inference. It emits
counts/interval checks, never transcript text. A passing unit test is not a
successful native run; the first normal-window run timed out during post-idle
preparation. See [the window record](../docs/specs/tlk-055-normal-agent-window.md).
