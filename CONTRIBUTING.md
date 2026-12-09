# Contributing to Talkie

Contributions and independent forks are welcome. The original author is stepping
back from active development. A contribution does not come with a promise of
review, merge, release, or ongoing support. Keep changes useful in your own fork
if this repository does not respond.

## Getting started

1. Read the [setup guide](docs/engineering/local-development.md).
   It distinguishes package checks, unsigned compilation, signed apps, and native
   behavior. Compilation and runtime validation remain separate checks.
2. Read [AGENTS.md](AGENTS.md) and the instructions in the directory you will edit.
3. Choose a focused change with an observable result. Documentation corrections,
   reproducible bug fixes, and improvements to contributor setup are useful.

Use Bun for TypeScript packages. Install dependencies in the package that owns
them. Use `bun install --frozen-lockfile --ignore-scripts` for dependencies.
TalkieServer service installation is a separate explicit `setup` command.
Do not run release or deployment workflows to validate an ordinary contribution.

## Making a change

- Solve the root cause and keep unrelated work out of the patch.
- Follow the existing Swift and TypeScript conventions. Avoid new frameworks
  unless they are necessary and their licensing and maintenance costs are clear.
- Keep machine-specific signing and identifier changes in ignored local
  configuration. Do not replace the project's defaults with your Apple account.
- Submit only material you have permission to share under the applicable license.
  Talkie-owned contributions use [PolyForm Noncommercial 1.0.0](LICENSE).
  Preserve third-party licenses and notices. Consult [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Use synthetic recordings, transcripts, and screenshots for examples and tests.
  Never commit credentials, app databases, `.env` files, provisioning profiles,
  local logs, build caches, or generated releases.

## Validation

Run checks appropriate to the change. These checks need no native app build:

```bash
bun run check
(cd apps/macos/TalkieServer && bun run agent-kit:validate)
```

For native compilation and tests, use the commands and stable DerivedData paths
in the [setup guide](docs/engineering/local-development.md).
Disable parallel native testing for one-off runs unless it is needed.

If you change server authentication, bind behavior, CORS, Unix sockets, or `/cli`
routing, inspect and run the local security smoke test after installing its
dependencies:

```bash
(cd apps/macos/TalkieServer && bun run smoke:local-security)
```

Report what each check establishes. Compilation does not establish successful
microphone or capture permissions, pairing, or agent execution. If a
dependency or account requirement blocks a check, name that blocker and include
the checks you could run. Do not describe an unrun check as passing.

## Pull requests and bug reports

Include the problem, the resulting behavior, the affected commit or version, and
the commands you ran. Include failures and untested behavior. For UI changes,
include a screenshot or short recording with private content removed. Explain
any migration, pairing, security, or third-party license impact.

Small pull requests are welcome without waiting for a response to an issue.
For large changes, describe the direction first so others can assess it; this
does not guarantee review or acceptance.

Use [SECURITY.md](SECURITY.md) for sensitive reports. Public issues and pull
requests must not contain working credentials, private user content, or details
that would disclose an unaddressed vulnerability.
