# TLK-043: Code-backed workflows

**Status**: Implemented; installed native checks passed; configured analysis blocked by provider quota
**Date**: 2026-09-05
**Studio**: /eng/tlk-043

## Requirement

An external agent can author and change the complete workflow without operating
Talkie's UI. This includes identity, metadata, applicability, execution
settings, trigger and condition definitions, project files, and tests. Talkie presents and executes the same domain
objects. A new editable workflow field must have a canonical external
representation; an app-only setting would violate this contract. Runtime
capability reporting describes what executes, without restricting authoring to
fields that the current host can execute. There is no separate `Behavior` domain and no automatic replacement
`Skill` domain.

The existing `WorkflowDefinition`, `WorkflowService`, `WorkflowExecutor`, and
`WorkflowRunModel` remain the app contract. Definitions being file-backed does
not reduce them to folders. The definition establishes membership and identity;
an arbitrary directory of source files does not.

## Representation and ownership

`WorkflowDefinition` gains an optional `codeWorkspace` reference with a workspace
identifier and a relative entry point. A definition with no reference retains
its existing typed-step execution. A code-backed definition executes a project,
not a fabricated graph step. Native Codable and TWF conversion must preserve the
reference and identity in both directions.

| State | Authority |
| --- | --- |
| Identity, name, input contract, execution representation | Existing workflow definition |
| Enabled, pinned, auto-run, order, action preferences | Existing `workflows/config.json` contract |
| Supported event automations | Existing automation service and repository |
| Source and test files | Referenced workspace project |
| App execution and history | Existing executor and workflow run model |
| Immutable project/input snapshots and runner diagnostics | Editor execution artifacts, keyed by workflow/run UUID |
| Conversation and agent activity | Existing durable agent dispatcher |

All paths resolve within the selected Talkie environment. External agents can
edit canonical declarative files; service APIs provide validated operations and
runtime actions. API availability requires the owning process to run, but no UI
interaction is required. Direct database writes are not an authoring interface.

The workflow configuration store must reload external changes before merging or
synchronizing preferences. Watching only definition directories is insufficient:
changes to the canonical configuration file must also reach the native list.

## Project and run semantics

Projects contain multiple files with one declared entry point. File APIs use
relative paths and reject escapes and symlinks. A deterministic manifest defines
the revision of the complete project. Optimistic writes compare that project
revision, including edits made outside the app.

A run freezes the project and recording input before execution. Relative imports
resolve inside the frozen project. Later source edits cannot change the saved
run. The native executor validates the workflow input contract and owns app run
identity, cancellation, pending actions, and persisted history. The local runner
provides execution and provenance artifacts; its ledger is not a second workflow
library.

The IDE preserves unsaved file buffers and detects external changes. Tests and
agent submissions save pending project edits or report a conflict before acting.

## Adoption and deletion

The first editor implementation stored `Editor/behaviors` objects. Adoption
creates native workflow definitions with stable identities and preserves their
project files, existing conversations, attachments, and historical artifacts.
Adoption must be idempotent. Durable adoption receipts prevent a deleted
workflow from reappearing merely because its retained workspace still exists.

Deleting a workflow removes domain membership. Retaining its workspace and run
artifacts is independent of that operation. Existing TWF workflows remain intact
and use their existing detail and management views.

## Native and embedded views

The app sidebar remains. The native second column lists workflows and owns
selection and existing management actions. A selected code-backed workflow
opens an Overview with its purpose, inputs, latest-run status, and an inline
message composer. Add Code, Add Terminal, and Add Test actions reveal tools on
demand. Sending a message replaces Overview with Chat in that same position;
Chat provides previous-conversation selection and a New chat action. Conversation
metadata persists per workflow and the dispatcher remains the history authority.

Overview, Test, Code, Terminal, and Chat are peer panels. Users choose their order,
size, and arrangement. Workspace restores the saved layout; entering Overview
preserves that saved arrangement. Code provides a nested file tree. A compact
drag preview and dim accent destination make panel placement visible before drop.
Rearranging or hiding panels retains conversation drafts, unsaved code, and the
live terminal session.

Hudson owns the reusable composer, runtime picker, and peer-panel workspace.
Talkie owns workflow adapters and project/test content. The terminal uses existing
native PTY machinery; a web slot communicates geometry to the native host.

Navigation may recreate the web view. Persisted workflow selection, conversation,
project buffers, and recording choice provide continuity; warm web-view retention
is not implied.

## Verification gates

- Existing native and TWF definitions round-trip without changing their meaning.
- External definition and preference edits appear in the native list.
- External CRUD and supported automation operations work without UI interaction.
- Adoption is repeatable; deleting an adopted workflow does not rediscover it.
- Multi-file execution resolves imports and captures immutable project/input data.
- Native and external runs share workflow identity and native history.
- Existing workflows open Overview; Workspace restores their layout and panels retain context.
- Agent supervision, shutdown, recovery, and environment isolation remain intact.

The acceptance report in the editor runtime records measured results
separately from this contract. Studio review is a follow-up; this implementation
does not add a Studio study or modify a running Studio service.
