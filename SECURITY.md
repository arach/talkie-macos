# Security Policy

Talkie is primarily a local-first macOS app, but it can expose local bridge and gateway endpoints for the macOS app, paired clients, browser extensions, and workflow tooling. Treat those endpoints as part of the security boundary.

## Maintenance status

The original author is stepping back from active development. There is no
guaranteed security response, fix, supported release line, or response deadline.
Assess this before using Talkie with sensitive recordings or exposing its bridge
to other devices. Fork maintainers are responsible for their own security policy.

## Report scope

For public security reports, focus on code and behavior in this repository:

- macOS app and helper code
- `apps/macos/TalkieServer/`
- `packages/npm/cli/`, `packages/npm/sdk/`, `packages/npm/companion/`
- workflow and gateway code under `packages/swift/` and `docs/specs/`

The original release infrastructure, websites, and owner-specific deployment systems are excluded from this snapshot.

## Reporting

If the repository's Security tab offers **Report a vulnerability**, use
[GitHub's private vulnerability reporting](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately).
Availability depends on the repository settings; this document does not imply
that reporting is enabled or monitored.

If no private reporting route is available, a public issue may ask only for a
private security contact. Omit vulnerability details, working exploits, tokens,
private keys, and user data. Ordinary GitHub issues are not a private channel.

Include:

- Affected component and commit or release
- Reproduction steps
- Expected and actual behavior
- Whether the issue requires local access, LAN access, Tailscale access, or a paired device
- Any logs with secrets removed

## Local Bearer Authentication

TalkieServer generates a local bearer token on startup. With the default
development environment, it writes the token to:

```text
~/Library/Application Support/Talkie.dev/Bridge/.config/.local-auth-token
```

Production uses `Talkie` and staging uses `Talkie.staging` in place of
`Talkie.dev`. `TALKIE_APP_SUPPORT_PATH` can override the app-support directory.

The token file is created with `0600` permissions inside app-support directories created with `0700` permissions. Sensitive local routes such as inference, workflow execution, CLI/headless operations, and security event ingestion require `Authorization: Bearer <token>`.

Local development mode binds to `127.0.0.1` and may also expose a Unix socket at `/tmp/talkie-server.sock`, which is chmodded to `0600`.

Local mode logs query parameters and portions of request and response bodies.
These logs can contain transcripts, prompts, or provider data. Use synthetic
payloads for testing, and inspect logs for sensitive content before sharing them.

## Paired Device HMAC

Outside local mode, paired-device requests use HMAC-SHA256 request authentication. Requests include:

- `X-Device-ID`
- `X-Timestamp`
- `X-Nonce`
- `X-Signature`

The signature covers method, path and query, timestamp, nonce, and body hash. The server applies a short timestamp tolerance and nonce replay tracking. Unknown, expired, or unpaired devices must re-pair.

Pairing and health endpoints have limited auth exemptions so devices can discover and establish trust. Treat pairing approval behavior as security-sensitive, especially when enabling LAN mode.

## Tailscale And LAN Modes

Default non-local server mode expects Tailscale and binds to the machine's Tailscale IPv4 address. This keeps paired-device access on the tailnet instead of the general LAN.

Explicit nearby/LAN mode requires:

```bash
(cd apps/macos/TalkieServer && bun run src/server.ts --nearby --allow-lan)
```

Use LAN mode only on trusted networks. Non-local modes require manual pairing
approval by default. `--auto-approve` explicitly disables that default;
`--require-approval` explicitly retains manual approval.

## Secret Policy

Do not commit secrets. This includes:

- Provider API keys such as OpenAI, Anthropic, Gemini, and Groq keys
- Auth tokens, bearer tokens, HMAC keys, private keys, or pairing material
- Signing or notarization credentials
- Local app-support files, logs, or databases that include user content

Provider keys may come from environment variables or local app settings. The macOS app has Keychain-backed credential paths, while TalkieServer can read provider keys from environment or shared local settings. Public docs and examples should use placeholders only.

Keep service credentials in Keychain or your CI secret store and inject them only
into the process that needs them. Owner-specific hosted services and credential
migration scripts are excluded from this source snapshot.

If a secret is committed, revoke it immediately, rotate any related credentials, and remove it from history before publishing a public branch.
