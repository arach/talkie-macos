# Talkie workflow workspace service

The supervised Bun service supplies code projects, agent conversations, and
execution artifacts for native Talkie workflows. `WorkflowDefinition` and
`WorkflowService` own workflow identity and membership; the editor workspace
registry is a derived adapter. See [TLK-043](../../docs/specs/tlk-043-code-backed-workflows.md)
for the domain and external-authoring contract.

Code runs locally with the user's permissions. It runs against an existing
recording; creating or editing project files does not execute the workflow.

## Configuration

- `TALKIE_EDITOR_TOKEN`: required; API clients use `Authorization: Bearer <token>`.
- `TALKIE_EDITOR_DATA`: environment-specific durable Editor directory, supplied
  by TalkieAgent in packaged use.
- `TALKIE_CLI`: installed Talkie CLI executable used for recording/tool access.
- `TALKIE_DB`: environment-specific recording database supplied by TalkieAgent;
  CLI recording access must use the same environment as native execution.
- `TALKIE_EDITOR_PORT`: loopback port, default `43128`.
- `TALKIE_EDITOR_AGENT_RUNTIME` and `TALKIE_EDITOR_NODE`: existing packaged
  dispatcher bridge and its Node runtime.
- `TALKIE_EDITOR_OWNER_PID` and `TALKIE_EDITOR_OWNER_STARTED_AT`: supervisor
  identity. Both are required together; loss of that exact owner stops the
  editor and its owned agent/runner process groups.
- `TALKIE_EDITOR_ORIGINS`: optional comma-separated exact origin allowlist.

The server binds to `127.0.0.1`. Every `/api/*` route requires authentication.
Requests with an Origin must match the configured allowlist. JSON request bodies
are bounded to 1 MiB. Do not put tokens in committed source or agent prompts.

## Native workflow authoring API

The main app's authenticated local API owns domain operations. Use its existing
signed local-client transport with `workflow.read`, `workflow.write`, and
`workflow.execute` capabilities; the editor bearer token authenticates only the
editor service. Agents can also edit the canonical files returned by the domain
info endpoint while the app is closed.

- `GET /api/workflows/domain`: environment-specific definition directories and
  configuration path.
- `GET /api/workflows` and `GET /api/workflows/:id`: canonical definitions and
  preference snapshots.
- `POST /api/workflows` and `PUT /api/workflows/:id`:
  `{definition,slug?,expectedModifiedAt?}`.
- `PUT /api/workflows/:id/preferences`: the complete preference snapshot.
- `DELETE /api/workflows/:id`: remove membership; optionally supply
  `{expectedModifiedAt}` to detect a concurrent edit.
- `POST /api/workflows/:id/runs`: `{recordingId,runId?,parameters?}`.
- `GET /api/workflow-runs?workflowId=&recordingId=`: native execution history.
- `POST /api/workflow-runs/:runId/cancel`: `{workflowId}`.

The existing automation service exposes supported trigger configuration through
`/api/workflow-automations`. Its capability response identifies which trigger
forms execute today. Authoring access does not imply new scheduler capabilities.

Native and API deletion share the same service. Deletion retains project files
and execution artifacts and attempts to unregister the editor adapter when its
service is available. An offline editor does not prevent canonical deletion;
its stale adapter registration can be removed separately when it returns.

## Workspace adapter API

Native domain operations create/register a canonical workflow before using this
adapter. Merely adding a source directory does not create a workflow.

- `GET /api/health`: service readiness.
- `GET /api/recordings?limit=`: existing recordings through Talkie CLI/MCP.
- `PUT /api/workspaces/:workflowId`: idempotent registration with
  `{workflowId,name,entryPoint,legacyBehaviorId?}`. The path and body UUID agree.
- `GET /api/workspaces/:workflowId`: `{workspace}` including project revision,
  relative file manifest, entry point, and timestamps.
- `GET /api/workspaces`: registered workspace adapters, not the native library.
- `DELETE /api/workspaces/:workflowId`: unregister the adapter while retaining
  files and execution artifacts. Domain deletion is a separate native operation.
- `GET /api/workspaces/:workflowId/files?path=`: `{source,revision,path}`.
- `PUT /api/workspaces/:workflowId/files?path=`: `{source,expectedRevision}`.
- `DELETE /api/workspaces/:workflowId/files?path=`: `{expectedRevision}`.

File writes use a revision of the complete deterministic project manifest, not
only the selected file. External edits are observed before comparison. Stale
writes return a conflict instead of overwriting another agent's work. Relative
paths are constrained to the project; symlinks and escapes are rejected.

## Execution adapter API

The native workflow executor owns input-contract checks, pending actions, and
app run history. Its request supplies the canonical workflow/run UUID and frozen
input to the execution adapter.

- `POST /api/runs`: `{workflowId,runId,recordingId,inputSnapshot?,definitionSnapshot?,parentRunId?}`.
  A repeat of the same normalized request returns the existing run; reusing its
  identity for different input returns a conflict.
- `GET /api/runs?workflowId=&limit=`: execution artifact summaries.
- `GET /api/runs/:id`: one execution artifact record.
- `POST /api/runs/:id/cancel`: terminate the owned process group, with bounded
  escalation. Native cancellation also updates the app's workflow history.

Runs freeze the actual multi-file project and recording before launching a new
process. Imported helpers resolve within the snapshot. Subsequent project edits
cannot alter that run's source. Records preserve the revision, snapshot paths,
input, previous/parent run relationships, timestamps, result, logs, tool calls,
and errors. On startup, unfinished execution records become `interrupted`.

The declared entry point default-exports a function:

```ts
import { instruction } from './helpers/instruction.ts';

export default async function analyze(recording, api) {
  api.log(`Analyzing ${recording.title ?? recording.id}`);
  return api.analyze(instruction);
}
```

`api.recording` and `api.talkie.getRecording()` return the frozen input.
`api.talkie.callTool(name,input)` uses the existing Talkie MCP tool contract.
`api.analyze(instruction)` uses TalkieServer's configured inference provider;
provider/model/timing are recorded without credentials.

## Conversation and UI

`GET /api/agent/status?workflowId=`, `POST /api/agent/invoke`, and
`POST /api/agent/stop` use the existing TalkieAgent dispatcher and durable
conversation history. Agent context points at the multi-file project, including
its entry point and the current recording context. Adoption retains the earlier
conversation association. `GET /api/agent/chats?workflowId=` lists persisted
workflow chats, and `POST /api/agent/chats` creates one. Status accepts an optional
`conversationId` query; invoke and stop accept it in the body. Omission selects
the original conversation. History, provider resume, steering, and stop remain
scoped to that workflow chat.

The native app supplies the workflow list and selected UUID. The embedded view
uses Hudson's composer, runtime picker, and modular workspace package. Existing
workflows start on Overview, with purpose, inputs, latest-run status, tool actions,
and an inline composer. Sending replaces Overview with Chat in the same position;
Chat has a previous-conversation selector and New chat action. Overview, Test,
Code, Terminal, and Chat remain independent panels. The Workspace action restores
the saved panel arrangement without forcing it into the initial view. With no
custom arrangement, Workspace opens Code on the left and Chat on the right.
Overview reads as one page: it hides the workspace package's arrangement chrome
(peer toolbar and panel headers) and the panel-adding row, and offers an Open
workspace action beside the chat heading that performs the same restore as the
Workspace view. Workspace keeps every arrangement control, including the panel
visibility menu that re-shows hidden panels.
Reset layout explicitly restores that default; existing custom layouts survive. Code has a
keyboard-accessible file tree and a Files toggle. Dragging uses a compact labeled
preview and a dim accent destination. Panel moves use a component-local pointer gesture with a movement threshold,
pointer capture, and cancellation cleanup.
The embedded code workspace owns drop handling, so the app-wide library importer
does not consume panel reorders or editor attachments. The native terminal hides during dragging
so it does not cover the target. Panel changes retain draft messages, editor
buffers, and the real native terminal. Chat drafts are stored per conversation.
The UI never creates a separate workflow identity.

Hudson places Dictate beside Send in its shared composer action group. Talkie
provides the typed start/stop/cancel callback and capture state; returned text
updates the controlled draft value. Credentials and transcription transport stay
in Talkie. The control is hidden when the native bridge is unavailable.
Composer appearance belongs to the shared package; Talkie supplies only `--hud-*`
values (surface, accent, and the accent label color). The shared package provides
the tinted control rail, quiet icon-only Dictate button, one runtime picker, and
a single filled Send button. The preview uses the same package styles as the
shipped bundle.
Dictate uses Talkie's existing microphone capture and transcription service.
Stopping appends recognized text to the current draft and focuses the composer
at the end; it never sends automatically. Changing workflow or chat cancels
capture and rejects late results. Recording selection belongs in Overview/Test,
not in the message composer. Monaco loads only when Code is first shown, and
recording/runtime catalogs load without blocking Overview.

## Development and verification

```bash
cd services/editor
TALKIE_EDITOR_TOKEN=development-token bun run dev
bun test
cd ui
bun install
bun run typecheck
bun run build
```

The Hudson tarball filename includes its content prefix to avoid stale local
package caching. Validate the editor in the native app after changing its runtime
integration; a TypeScript build does not verify native interaction.

### Workspace examples

The Workspace toolbar's **Examples** picker applies one of three starting points:

| Example | Panels | Proportions |
| --- | --- | --- |
| Write with an agent | Code, Chat | 60 / 40 columns |
| Review a result | Overview, Test | 40 / 60 columns |
| Debug a workflow | Code, Chat, Test, Terminal | 2 × 2 grid; 60 / 40 columns and rows |

Choosing an example replaces the selected workflow's saved arrangement. It does
not edit source, send a message, or run the workflow. Panels remain movable,
hideable, and resizable; Reset layout restores Code and Chat.

Load bundled component CSS before `style.css`. The arrangement toolbar is moved
outside the workspace root, so `#workspace-navigation` must also supply Hudson's
workspace color tokens. This keeps Panels and panel-action menus opaque and
preserves their colors when the toolbar is outside its original ancestor.
