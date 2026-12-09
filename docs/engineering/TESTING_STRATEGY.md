# Validation

Use focused checks for the component being changed. See [setup](local-development.md)
for dependency installation and exact native build commands.

- `bun run check`: parse maintained shell/Python scripts and the root manifest.
- `bun run test:server`: local bridge, workflow, and transport contracts.
- `bun run test:cli`: CLI parsing, client behavior, and MCP catalog/lifecycle.
- CLI and SDK `typecheck` / `build`: TypeScript API and output checks.
- `scripts/pin-deps.sh --check`: native dependency declarations match pins.
- `scripts/ci/check-legacy-recordings-boundary.sh`: legacy model dependency limits.
- Native project builds: compile the main app, Agent, and retained helpers.
- Native tests: shared capture, dictionary, recording, and runtime contracts.

Installed interaction needs a separate check: microphone permissions, screen
capture permissions, Accessibility, actual audio recording and delivery, meeting
capture, camera bubbles, and agent context handoff. Unsigned compilation does not
establish those behaviors. Use synthetic content and keep evidence outside Git.

Keep tests tied to behavior. Source-text checks must follow the current contract
without hiding failures or mirroring arbitrary implementation details.
