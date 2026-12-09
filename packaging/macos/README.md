# Talkie for Mac release packaging

Build, sign, notarize and verify the Talkie for Mac DMG.

The DMG holds one `Talkie.app`:

```
Talkie.app
└── Contents
    ├── Library/LoginItems/TalkieAgent.app
    │   └── Contents
    │       ├── Helpers/TalkieMeetingRecorder.app
    │       ├── Helpers/TalkieServer            (bun-compiled, signed)
    │       └── Resources/codex-desktop-bridge.cjs
    └── Resources/LaunchAgents/to.talkie.agent.plist
```

## Prerequisites

- Xcode and bun
- The Developer ID Application certificate named by `TALKIE_DEVELOPER_ID_APP`
- The Developer ID provisioning profile named by `TALKIE_MAC_CORE_PROFILE_NAME`
- Notarization credentials stored with `xcrun notarytool store-credentials`
- A private signing env file (see `../../Config/README.md`)

## Build

Build from a clean export so the DMG holds committed code only:

```bash
mkdir -p /tmp/talkie-release/src
git archive HEAD | tar -x -C /tmp/talkie-release/src
cd /tmp/talkie-release/src
TALKIE_SIGNING_ENV_FILE=/path/to/private/signing.env \
TALKIE_RELEASE_BUILD_DIR=/tmp/talkie-release/build \
    ./packaging/macos/build.sh --version 2.6.3 --build 56
```

Both native projects resolve Hudson over HTTPS at the same committed revision.
Run `scripts/pin-deps.sh --check` to verify their declarations and lockfiles.

`./release.sh X.Y.Z` wraps the same build with credential preflight and the
unsigned smoke builds.

## Environment variables

Required signing identifiers:

- `TALKIE_TEAM_ID`
- `TALKIE_DEVELOPER_ID_APP`
- `TALKIE_MAC_CORE_PROFILE_NAME`

Optional:

- `TALKIE_NOTARY_PROFILE` (default `notarytool`)
- `TALKIE_RELEASE_BUILD_DIR` (default `<repo>/build`): archives, exports, logs
- `TALKIE_DERIVED_DATA_PATH` (default `$TALKIE_RELEASE_BUILD_DIR/DerivedData`)
- `SKIP_NOTARIZE=1`, `SKIP_CLEAN=1`: local test builds only

The bundle identifiers `to.talkie.app.mac`, `to.talkie.app.agent` and
`to.talkie.recorder` are fixed. Changing one resets macOS privacy grants, so
the build refuses other values.

## Output

- `packaging/macos/Talkie-for-Mac.dmg`
- `packaging/macos/releases/<version>/Talkie-for-Mac.dmg`

`verify-dmg.sh` checks the DMG signature, the stapled ticket, Gatekeeper, each
nested bundle's identifier, version, team and hardened runtime, the Agent
launch plist and the recorder entitlements.

## Troubleshooting

```bash
xcrun notarytool history --keychain-profile notarytool
xcrun notarytool log <submission-id> --keychain-profile notarytool
./verify-dmg.sh Talkie-for-Mac.dmg X.Y.Z BUILD_NUMBER
```
