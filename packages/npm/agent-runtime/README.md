# @talkie/agent-runtime

Talkie-facing wrapper for background agent session adapters. This source version
pins the public `@openscout/agent-sessions` 0.2.78 package, which includes its own
Apache-2.0 license. Talkie's wrapper uses [PolyForm Noncommercial 1.0.0](LICENSE).

From the repository root:

```bash
cd packages/npm/agent-runtime
bun install --frozen-lockfile --ignore-scripts
node bin/talkie-agent-runtime.mjs doctor
node --test test/*.test.mjs
```

The doctor verifies the adapter exports used by Talkie's Node dispatcher. Tests
exercise the real Echo adapter without calling an external provider. Codex,
Claude Code, OpenCode, and Pi require their separately installed tools and any
applicable accounts or credentials. These checks do not establish that those
providers are installed or authenticated.

The native app's runtime installer manages its own installation directory.
Changing this source package does not update a previously installed or published
runtime automatically.
