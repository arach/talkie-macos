# Local signing

`Signing.defaults.xcconfig` defines the macOS bundle identifiers, shared groups,
and unsigned compilation defaults. `Signing.xcconfig` includes these defaults
and optionally the ignored `Signing.local.xcconfig`.

For signed local builds, put your own Apple team and identity in
`~/.config/talkie/signing.env`:

```bash
TALKIE_DEVELOPMENT_TEAM="YOUR_TEAM_ID"
TALKIE_CODE_SIGNING_ALLOWED="YES"
TALKIE_CODE_SIGNING_REQUIRED="YES"
TALKIE_CODE_SIGN_IDENTITY="Apple Development"
```

`apps/macos/run.sh` reads `TALKIE_SIGNING_ENV_FILE` when set, then that global
file, then checkout-local `Config/signing.env`. It requires stable development
signing before installing Talkie, TalkieAgent, or TalkieMeetingRecorder,
including when `--no-launch` is specified. Dev apps install under
`~/Applications/dev/Talkie/`.

For Xcode directly, use ignored `Config/Signing.local.xcconfig`:

```xcconfig
TALKIE_DEVELOPMENT_TEAM = YOUR_TEAM_ID
TALKIE_CODE_SIGNING_ALLOWED = YES
TALKIE_CODE_SIGNING_REQUIRED = YES
```

Use your own registrations for signed builds. Keep shared Keychain and app group
settings consistent across the apps. The default identifiers do not grant access
to the original author's account or data.

Keep credentials, certificates, provisioning profiles, and provider keys outside
Git. See the [setup guide](../docs/engineering/local-development.md) for unsigned
compilation commands; the development launcher is a separate path.
