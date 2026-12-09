# Granite runtime

Talkie's optional Granite provider loads the native runtime in-process. Vox stays
pinned; the provider adds one final-transcription choice alongside existing ASR.

Build from an existing clean checkout of transcribe.cpp at
`4d7c1ccefd39e5a9ea36cca5f8fefc6dcc14b99b` (v0.4.1):

```sh
python3 tools/native/granite_runtime.py build --source /path/to/transcribe.cpp
python3 tools/native/granite_runtime.py verify
```

This makes no network requests. The bounded two-worker build targets Apple
Silicon and macOS 26; output lives under
`~/Library/Caches/codex-builds/talkie-granite/<revision>/macos26-arm64/runtime`.
The five libraries use private names and sibling-relative dependencies. Metal
shader sources are embedded. No external metallib, OpenMP or backend plugins
are required. `runtime.json` records full source identity and artifact hashes.

`apps/macos/run.sh` embeds a prepared runtime in TalkieAgent before signing.
Set `TALKIE_GRANITE_RUNTIME_DIR` to override the cache or
`TALKIE_GRANITE_RUNTIME_REQUIRED=1` to make a missing runtime fail the build.
Without a prepared runtime the other ASR providers remain usable. Direct Xcode
and release/CI builds must invoke the embed command before their final signing:

```sh
python3 tools/native/granite_runtime.py embed --app /path/to/TalkieAgent.app --identity "Apple Development"
```

Embedding changes the bundle and requires sealing its outer signature afterward.
The runner signs nested libraries with the app identity, without app entitlements,
then seals the app. Runtime MIT licenses are included in the bundle. The upstream
header is copied verbatim under TalkieGraniteC/vendor and checked against source
before building. Keep the runtime's two MIT notices when redistributing it.

Import the existing benchmarked Q8 file explicitly, without downloading:

```sh
python3 tools/native/granite_runtime.py install-model \
  --source /path/to/granite-speech-5.0-470m-turboctc-Q8_0.gguf \
  --environment dev
```

The default environment is `dev`, writing to
`~/Library/Application Support/Talkie.dev/TalkieEngine/Models/GraniteSpeech5/granite-speech-5.0-470m-Q8_0.gguf`.
Use `--environment production` explicitly for the release environment at
`~/Library/Application Support/TalkieEngine/Models/GraniteSpeech5/granite-speech-5.0-470m-Q8_0.gguf`.
Import checks the exact 505,663,136-byte file and its SHA-256, uses APFS cloning
when available, verifies the staged inode, and publishes it atomically. An
existing identical model is left alone; different existing content is rejected.
The provider also verifies the file before loading. Neither import nor unload
rewrites a currently mapped file. Load creates a single Metal model/session; all
runs are serialized. Cancel may run concurrently via its atomic flag; destruction
must wait until inference returns. Runtime code remains mapped until process exit
while model, session and GPU buffers are released on unload. Granite v0.4.1 emits
raw final text without word timestamps and does not implement streaming.

After importing the model, build and launch the development app with
`TALKIE_GRANITE_RUNTIME_REQUIRED=1 apps/macos/run.sh TalkieAgent Talkie`.
In **Settings > Models > Transcription**, select **Granite Speech 470M Q8
(Experimental)**. Apple supplies the live preview; Granite produces the final
transcript. The selection persists across launches. Switching final models
releases the previous model before loading the new one.

Long recordings use ordered, non-overlapping native windows of at most 30 seconds,
preferring quiet boundaries in the final five seconds of each window. Continuous
speech may be split at the window limit; recognition at such joins is experimental. Audio is converted to
16 kHz mono using its original valid frame count, without silence padding or
truncation. No word timings are fabricated.
