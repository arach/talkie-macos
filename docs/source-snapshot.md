# Source snapshot scope

This public repository starts with the macOS source for Talkie 2.6.9 (62).

## Focus

- macOS dictation, audio recordings, and meeting recordings.
- Screenshots, screen video, and camera bubbles for the agent feedback loop.
- Context management, dictionaries, and agent actions.
- The local bridge, CLI, SDK, embedded editor, and required Swift helpers.
- Existing workflow and custom-app support as advanced capabilities.

## Excluded from the current tree

- iOS and Watch apps, their extensions, and CloudKit sync.
- Private screenshots, recordings, conversations, app databases, and local state.
- Copied research assets, design studies, and optional terminology datasets.
- Marketing/admin sites and account-specific publishing infrastructure.
- Obsolete harness configuration, disabled source copies, demos, and unused tools.

Legacy database migration identifiers and persisted fields remain where needed
for existing local libraries. Their presence does not enable the removed sync
service. Third-party copyright and license notices remain with retained assets.

The original author is stepping back from active maintenance. Independent
maintainers choose their own accounts, infrastructure, and release process.
There is no promise of review, releases, hosted-service access, or support.

Read [contributor setup](engineering/local-development.md) before building.
Compilation, tests, and installed native behavior are separate checks. See
[third-party notices](../THIRD_PARTY_NOTICES.md) before redistribution.
