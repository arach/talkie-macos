import {
  createAgentComposer,
  createAgentRuntimePicker,
  type AgentComposerAction,
  type AgentComposerAttachment,
  type AgentRuntimeCatalog,
  type AgentRuntimeValue,
} from 'hudsonkit/agent-composer';
import 'hudsonkit/agent-composer/styles';
import { createAgentWorkspace, type AgentWorkspacePanelLayoutState } from 'hudsonkit/agent-workspace';
import 'hudsonkit/agent-workspace/styles';
import type * as Monaco from 'monaco-editor';
let monaco: typeof Monaco;
let editorRuntime: Promise<typeof import('./monaco-runtime')> | null = null;
import knownModels from './runtime-models.json';
import { embeddedTerminalEnabled, nativeMessage, trackTerminalSlot, type WorkflowSelection } from './native-bridge.ts';
import { createWorkflowDetail, describeInputs, describeLatestRun } from './workflow-detail.ts';
import { createFileTree } from './file-tree.ts';
import { availableWorkspaceLayout, availableWorkspacePresets } from './workspace-presets.ts';
import { createDictationSession, type DictationState } from './dictation.ts';


type Workspace = WorkflowSelection & { revision: string; updatedAt: string; legacyBehaviorId?: string; files: Array<string | {path:string}> };
type Run = { id: string; workflowId: string; recordingId: string; status: string; workspaceRevision: string | null; sourceProvenance?: string; result?: unknown; error?: string; logs?: unknown[]; startedAt?: string; createdAt?: string };
type Activity = { steeringMessages?: {text: string; createdAt?: string}[]; executorAdapterType?: string; id: string; sessionId: string; instruction?: string; transcript?: string; output?: string; error?: string; state: string; modelId?: string; createdAt?: string };
type Agent = { id: string; name: string; isAvailable: boolean; adapterType: string };
type Recording = { id: string; title?: string; displayTitle?: string; type?: string; duration?: number };
type Chat = { conversationId: string; title: string; createdAt: string; updatedAt: string; isDefault: boolean };
type Attachment = AgentComposerAttachment & { mediaType: string; dataBase64: string };

const root = document.querySelector<HTMLDivElement>('#app')!;
const hasEmbeddedTerminal = embeddedTerminalEnabled();
const workspacePresets = availableWorkspacePresets(hasEmbeddedTerminal);
const layoutStorageKey = (workflowId: string | null) => `talkie.editor.layout.${hasEmbeddedTerminal ? '' : 'companion.'}${workflowId}`;
const $ = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;
const node = <K extends keyof HTMLElementTagNameMap>(tag: K, id?: string, className?: string) => {
  const element = document.createElement(tag);
  if (id) element.id = id;
  if (className) element.className = className;
  return element;
};
const el = <K extends keyof HTMLElementTagNameMap>(tag: K, text = '', className = '') => {
  const element = document.createElement(tag);
  element.textContent = text;
  element.className = className;
  return element;
};

const workspaceNavigation = node('nav', 'workspace-navigation'); workspaceNavigation.setAttribute('aria-label', 'Workflow view');
const overviewButton = el('button', 'Chat'); overviewButton.title = 'The workflow’s conversation, with its details beside it';
const restoreWorkspaceButton = el('button', 'Workspace'); restoreWorkspaceButton.title = 'Restore your saved panel layout';
const resetWorkspaceButton = el('button', 'Reset layout'); resetWorkspaceButton.id = 'reset-layout'; resetWorkspaceButton.title = 'Show Code on the left and Chat on the right'; resetWorkspaceButton.hidden = true;
const presetPicker = node('select', 'workspace-presets');
presetPicker.id = 'workspace-presets';
presetPicker.setAttribute('aria-label', 'Workspace examples');
presetPicker.hidden = true;
const presetPlaceholder = el('option', 'Examples'); presetPlaceholder.value = ''; presetPlaceholder.disabled = true;
presetPicker.append(presetPlaceholder);
for (const preset of workspacePresets) {
  const option = el('option', preset.name); option.value = preset.id; option.title = preset.description;
  presetPicker.append(option);
}
presetPicker.value = '';
const layoutMenu = node('details', 'layout-menu');
const layoutSummary = el('summary', 'Layout');
const layoutOptions = node('div', 'layout-options');
layoutOptions.append(presetPicker, resetWorkspaceButton);
layoutMenu.append(layoutSummary, layoutOptions);
layoutMenu.hidden = true;
workspaceNavigation.append(overviewButton, restoreWorkspaceButton, layoutMenu);
layoutMenu.addEventListener('keydown', event => {
  if (event.key === 'Escape') { layoutMenu.open = false; layoutSummary.focus(); }
});
document.addEventListener('pointerdown', event => {
  if (event.target instanceof Node && !layoutMenu.contains(event.target)) layoutMenu.open = false;
});
const workspaceHost = node('div', 'workspace-host');
root.append(workspaceNavigation, workspaceHost);
// The chat panel's own header is one row. The workflow name is already set
// twice above it — in the window header and in the workflow list — so it is
// not set a third time here; the section carries it as an aria-label instead,
// which is what a screen reader needs and a sighted reader does not.
const chatToolbar = node('div', 'chat-toolbar');
const chatSelector = node('select', 'chat-selector'); chatSelector.setAttribute('aria-label', 'Previous chats');
const newChatButton = el('button', 'New chat', 'quiet-action');
// A workflow keeps one long conversation. Older workflows may already have
// several; the selector stays for them so no history is stranded, and the
// toolbar disappears once there is nothing to choose between.
newChatButton.hidden = true;
chatToolbar.append(chatSelector, newChatButton);
const history = node('div', 'history'); history.setAttribute('aria-live', 'polite');
const composerHost = node('div', 'composer-host');
const artifactHeader = node('div', 'artifact-header');
const artifactName = el('strong', 'analyze.ts'); artifactName.id = 'artifact-name';
const revisionLabel = node('span', 'revision');
const headerSpacer = node('span', undefined, 'spacer');
const reloadButton = node('button', 'reload'); reloadButton.textContent = 'Load disk version'; reloadButton.hidden = true;
const saveButton = node('button', 'save'); saveButton.textContent = 'Save';
artifactHeader.append(artifactName, revisionLabel, headerSpacer, reloadButton, saveButton);
const code = node('div', 'code');
const results = node('section', 'results');
results.innerHTML = `<header><span class="eyebrow">Runs</span><span class="spacer"></span><button id="choose-run-recording">Choose recording</button><button id="cancel-run" hidden>Cancel run</button><button id="run" class="primary">Run on recording</button></header><p id="run-input">Choose an existing recording to test this workflow.</p><div id="run-list"></div><div id="result" class="result-empty">No runs yet.</div><div class="result-envelope" hidden><span id="result-provider" class="chrome-readout"></span><span class="spacer"></span><button id="toggle-raw" type="button" class="chrome">Raw JSON ›</button></div><details id="run-details"><summary>Run details</summary><pre id="run-metadata"></pre></details>`;

const ide = node('section', 'ide');
const fileToolbar = node('div', 'file-toolbar');
const fileTree = createFileTree(path => perform(() => openProjectFile(path)));
const fileSidebar = node('aside', 'file-sidebar'); fileSidebar.setAttribute('aria-label', 'Project navigation');
const codeContent = node('div', 'code-content');
const toggleFiles = el('button', 'Files'); toggleFiles.setAttribute('aria-expanded', 'true'); toggleFiles.setAttribute('aria-controls', 'file-sidebar');
artifactHeader.prepend(toggleFiles);
const addFileButton = el('button', 'New file');
const deleteFileButton = el('button', 'Delete file');
fileToolbar.append(addFileButton, deleteFileButton);
fileSidebar.append(fileToolbar, fileTree.element);
codeContent.append(artifactHeader, code);
ide.append(fileSidebar, codeContent);
toggleFiles.onclick = () => {
  fileSidebar.hidden = !fileSidebar.hidden; toggleFiles.setAttribute('aria-expanded', String(!fileSidebar.hidden)); editor?.layout();
};
const terminal = node('div', 'terminal-slot');
terminal.append(el('p', 'Terminal connects to this workflow’s workspace.'));
// The thread's own header: three quiet pills, the way a chat app keeps
// Share out of the way. The name is already in the window header above.
// The pills and the run card carry what the details column used to.
const threadHeader = node('header', 'thread-header', 'thread-header');
const threadPills = node('div', undefined, 'thread-pills');
const enabledPill = el('span', '', 'thread-pill thread-state');
const runPill = el('button', 'Run', 'thread-pill'); runPill.type = 'button';
const workspacePill = el('button', 'Workspace', 'thread-pill'); workspacePill.type = 'button';
workspacePill.title = 'Open the code, tests and terminal';
threadPills.append(enabledPill, runPill, workspacePill);
threadHeader.append(threadPills);
history.classList.add('s-thread-feed');
// The latest run sits at the foot of the thread, after the last reply.
const runCard = node('div', 'thread-run-card', 's-thread-step-card s-thread-run-card');
const chat = node('section', 'chat');
chat.append(threadHeader, chatToolbar, history, composerHost);
const nameChat = (name: string) => chat.setAttribute('aria-label', `${name} chat`);
nameChat('Workflow');
const detail = createWorkflowDetail({
  embeddedTerminalEnabled: hasEmbeddedTerminal,
  openPanel,
  chooseRecording: () => perform(showRecordings),
  run: () => { openPanel('test'); $('run').click(); },
  openWorkspace: () => restoreWorkspace(),
});
// The default view is the conversation alone, in a centered column. The
// thread header and run card carry what the details column used to.
const overviewPanelLayout = (): AgentWorkspacePanelLayoutState => ({
  arrangement: 'columns', order: ['chat', 'details', 'test', 'ide', 'terminal'],
  hiddenPanelIds: ['details', 'test', 'ide', 'terminal'], focusedPanelId: 'chat',
});
// The Overview-only layout earlier versions saved as a Workspace fallback.
const legacyOverviewLayout = (): AgentWorkspacePanelLayoutState => ({
  arrangement: 'columns', order: ['details', 'test', 'ide', 'terminal', 'chat'],
  hiddenPanelIds: ['test', 'ide', 'terminal', 'chat'], focusedPanelId: 'details',
});
// Code is what you edit; chat sits beside it as a reading column, so the
// split favours the editor rather than halving the window.
const defaultWorkspaceLayout = (): AgentWorkspacePanelLayoutState => ({
  arrangement: 'columns', order: ['ide', 'chat', 'details', 'test', 'terminal'],
  hiddenPanelIds: ['details', 'test', 'terminal'], focusedPanelId: 'ide',
  columnSizes: [3, 2],
});
let layoutWorkflowId: string | null = null;
let overviewMode = true;
let applyingLayout = false;
const workspace = createAgentWorkspace(workspaceHost, {}, {
  panels: [
    {id:'details',label:'Overview',content:detail.element},
    {id:'test',label:'Test',content:results},
    {id:'ide',label:'Code',content:ide},
    ...(hasEmbeddedTerminal ? [{id:'terminal',label:'Terminal',content:terminal}] : []),
    {id:'chat',label:'Chat',content:chat},
  ],
  panelLayout: availableWorkspaceLayout(overviewPanelLayout(), hasEmbeddedTerminal),
  onPanelLayoutChange(state, reason) {
    if (!applyingLayout && reason !== 'focus') overviewMode = false;
    if (!overviewMode && !applyingLayout && layoutWorkflowId) localStorage.setItem(layoutStorageKey(layoutWorkflowId), JSON.stringify(state));
    queueMicrotask(() => { syncPresentation(); terminalLayout(); editor?.layout(); });
  },
});
workspace.slots.notice.id = 'notice';
workspace.slots.notice.hidden = true;
workspace.update({ navigationVisible: false });
// Reuse the package controls inside the layout disclosure; moving their node
// preserves its existing handlers and panel state updates.
const arrangementToolbar = workspaceHost.querySelector<HTMLElement>('.hk-agent-workspace__peer-toolbar');
if (arrangementToolbar) layoutOptions.insertBefore(arrangementToolbar, presetPicker);
document.body.dataset.workflowView = 'overview';
const terminalLayout = trackTerminalSlot(terminal, () => selected?.workflowId ?? null);
function syncPresentation() {
  const layout = workspace.getPanelLayout();
  const chatVisible = !layout.hiddenPanelIds.includes('chat') && (layout.arrangement !== 'single' || layout.focusedPanelId === 'chat');
  detail.composerSlot.hidden = chatVisible;
  const destination = chatVisible ? chat : detail.composerSlot;
  if (composerHost.parentElement !== destination) destination.append(composerHost);
  overviewButton.setAttribute('aria-pressed', String(overviewMode));
  restoreWorkspaceButton.setAttribute('aria-pressed', String(!overviewMode));
  if (!editor && !workspace.getPanelLayout().hiddenPanelIds.includes('ide')) perform(() => loadSource());
  layoutMenu.hidden = overviewMode;
  if (overviewMode) layoutMenu.open = false;
  resetWorkspaceButton.hidden = overviewMode;
  presetPicker.hidden = overviewMode;
  // Overview is a single reading surface: it hides panel arrangement chrome.
  // Workspace keeps every arrangement control the workspace package provides.
  document.body.dataset.workflowView = overviewMode ? 'overview' : 'workspace';
}
function applyLayout(layout: AgentWorkspacePanelLayoutState) {
  applyingLayout = true;
  try { workspace.setPanelLayout(availableWorkspaceLayout(layout, hasEmbeddedTerminal)); } finally { applyingLayout = false; }
  syncPresentation(); terminalLayout();
}
function showOverview() { overviewMode = true; applyLayout(overviewPanelLayout()); }
function openPanel(id: string) {
  if (id === 'terminal' && !hasEmbeddedTerminal) return;
  overviewMode = false;
  workspace.showPanel(id); workspace.focusPanel(id); syncPresentation(); terminalLayout();
}
function enterChat() {
  const layout = workspace.getPanelLayout();
  if (layout.hiddenPanelIds.includes('chat')) {
    // Replace the overview at its current position; keep every other panel in place.
    const overviewIndex = layout.order.indexOf('details'), chatIndex = layout.order.indexOf('chat');
    [layout.order[overviewIndex], layout.order[chatIndex]] = [layout.order[chatIndex]!, layout.order[overviewIndex]!];
    layout.hiddenPanelIds = [...new Set([...layout.hiddenPanelIds.filter(id => id !== 'chat'), 'details'])];
    layout.focusedPanelId = 'chat';
    overviewMode = false; workspace.setPanelLayout(layout);
  }
  workspace.focusPanel('chat'); syncPresentation(); terminalLayout();
}
overviewButton.onclick = showOverview;
function restoreWorkspace() {
  if (!selected) return;
  overviewMode = false;
  const saved = storedJSON<AgentWorkspacePanelLayoutState | null>(layoutStorageKey(layoutWorkflowId), null)
    ?? (!hasEmbeddedTerminal ? storedJSON<AgentWorkspacePanelLayoutState | null>(`talkie.editor.layout.${layoutWorkflowId}`, null) : null);
  const previousDefault = legacyOverviewLayout();
  // Older versions used Overview as the Workspace fallback too. Recognize only
  // that exact layout so deliberate custom arrangements remain untouched.
  const isPreviousDefault = saved?.arrangement === previousDefault.arrangement
    && saved.focusedPanelId === previousDefault.focusedPanelId
    && saved.order.join(',') === previousDefault.order.join(',')
    && saved.hiddenPanelIds.length === previousDefault.hiddenPanelIds.length
    && previousDefault.hiddenPanelIds.every(id => saved.hiddenPanelIds.includes(id));
  applyLayout(saved && !isPreviousDefault ? saved : defaultWorkspaceLayout());
}
restoreWorkspaceButton.onclick = restoreWorkspace;
presetPicker.onchange = () => {
  const preset = workspacePresets.find(item => item.id === presetPicker.value);
  if (!preset || !selected) return;
  overviewMode = false;
  const layout = structuredClone(preset.layout);
  applyLayout(layout);
  if (layoutWorkflowId) localStorage.setItem(layoutStorageKey(layoutWorkflowId), JSON.stringify(layout));
  presetPicker.value = '';
};
resetWorkspaceButton.onclick = () => {
  overviewMode = false;
  const layout = defaultWorkspaceLayout();
  applyLayout(layout);
  if (layoutWorkflowId) localStorage.setItem(layoutStorageKey(layoutWorkflowId), JSON.stringify(layout));
};

const recordingDialog = node('dialog', 'recording-dialog');
recordingDialog.innerHTML = `<header><h2>Choose a recording</h2><span id="recording-count" class="chrome-readout"></span><button id="close-recordings" aria-label="Close">×</button></header><input id="recording-search" type="search" autofocus placeholder="Search recordings…" aria-label="Search recordings"><div id="recordings"></div>`;
document.body.append(recordingDialog);

const token = (window as any).__talkieEditorToken ?? new URLSearchParams(location.hash.slice(1)).get('token') ?? sessionStorage.getItem('talkie.editor.token') ?? '';
if (token) sessionStorage.setItem('talkie.editor.token', token);
if (location.hash) window.history.replaceState(null, '', location.pathname + location.search);

let selected: Workspace | null = null, runs: Run[] = [], activities: Activity[] = [], agents: Agent[] = [], recordings: Recording[] = [];
let recording: Recording | null = null, selectedRun: Run | null = null, revision = '', diskSource = '', draft = '', dirty = false, sending = false, polling = false;
let attachments: Attachment[] = [];
let chats: Chat[] = [], conversationId: string | null = null, defaultConversationId: string | null = null, changingChat = false, creatingChat = false;
const chatKey = () => `${selected?.workflowId ?? 'new'}${conversationId && conversationId !== defaultConversationId ? `/${conversationId}` : ''}`;
const pendingRuns = new Map<string, Run>();
const attachmentDrafts = new Map<string, Attachment[]>();
const models = new Map<string, Monaco.editor.ITextModel>();
let currentFile = '';
const fileKey = () => `${selected?.workflowId}/${currentFile}`;
let editor: Monaco.editor.IStandaloneCodeEditor | null = null;
let appliedSource = false;

function storedJSON<T>(key: string, fallback: T): T { try { return JSON.parse(localStorage.getItem(key) ?? 'null') ?? fallback; } catch { return fallback; } }
const preferences = storedJSON<{modelId?:string;effort?:string;runtimeId?:string}>('talkie.editor.runtime', {});
let runtimeValue: AgentRuntimeValue = { runtime: preferences.runtimeId ?? '', model: preferences.modelId ?? '', effort: preferences.effort ?? 'medium' };
const efforts = ['low', 'medium', 'high', 'xhigh'].map(value => ({ value, label: value === 'xhigh' ? 'XHigh' : value[0]!.toUpperCase() + value.slice(1) }));
function runtimeCatalog(): AgentRuntimeCatalog {
  return {
    efforts,
    runtimes: agents.map(agent => ({
      value: agent.id,
      label: agent.name,
      note: agent.isAvailable ? agent.name : `${agent.name} is unavailable`,
      disabled: !agent.isAvailable,
      models: (knownModels as Record<string, {value:string;label:string}[]>)[agent.id] ?? [],
      defaultEffort: 'medium',
    })),
  };
}

let dictationState: DictationState = 'idle';
const dictation = createDictationSession({
  send: nativeMessage,
  update(state) { dictationState = state; controls(); },
  append(text) { draft = draft.trimEnd() + (draft.trim() ? '\n' : '') + text; persistDraft(); controls(); composer.focus(); },
  error: notice,
});
window.__talkieWorkflowDictation = event => dictation.receive(event);

const composer = createAgentComposer(composerHost, {
  value: draft,
  placeholder: 'Ask about or change this workflow…',
  ariaLabel: 'Message agent',
  rows: 3,
  minHeightPx: 84,
  maxHeightPx: 220,
  onChange(value) { draft = value; persistDraft(); controls(); },
  onSubmit(action, value) { draft = value; perform(() => send(action)); },
  onStop() { perform(stopAgent); },
  onVoiceAction: window.webkit?.messageHandlers?.talkieWorkflow ? action => {
    if (action === 'cancel') dictation.cancel();
    else if (action === 'stop') dictation.stop();
    else if (selected && conversationId && !changingChat) dictation.start(selected.workflowId, conversationId);
  } : undefined,
  onFiles(files) { perform(() => addFiles(files)); },
  onRemoveAttachment(attachment) {
    attachments = attachments.filter(item => item.id !== attachment.id);
    controls();
  },

});
// The runtime chip sits with the verbs on the right of the control row —
// the same anatomy as the native Scope composer (attach ··· model · mic ·
// send). Hudson's tools slot is the first child of the trailing group;
// style.css orders the group so the chip lands just left of the mic.
const runtimeHost = node('div', 'runtime-host');
composer.setTools(runtimeHost);
const runtimePicker = createAgentRuntimePicker(runtimeHost, {
  catalog: runtimeCatalog(),
  value: runtimeValue,
  onChange(value) {
    runtimeValue = value;
    localStorage.setItem('talkie.editor.runtime', JSON.stringify({ runtimeId: value.runtime, modelId: value.model, effort: value.effort }));
  },
});
// Hudson ends the trigger caption with a text chevron ("⌄") that sits on the
// baseline. style.css draws one centred on the caption instead, so the text
// glyph is stripped each time Hudson re-renders the caption.
const stripTextChevron = () => {
  const text = runtimePicker.trigger.textContent ?? '';
  const bare = text.replace(/\s*\u2304\s*$/, '');
  if (bare !== text) runtimePicker.trigger.textContent = bare;
};
new MutationObserver(stripTextChevron).observe(runtimePicker.trigger, { childList: true, characterData: true, subtree: true });
stripTextChevron();
// Hudson re-renders the whole picker on every update(), replacing the row
// under the pointer — which flickered while the panel was open, because
// controls() runs on every 1.8s poll. Only push a change through.
let runtimeSignature = '';
function syncRuntimePicker() {
  const next = { catalog: runtimeCatalog(), value: runtimeValue, disabled: sending };
  const signature = JSON.stringify(next);
  if (signature === runtimeSignature) return;
  runtimeSignature = signature;
  runtimePicker.update(next);
  runtimeValue = runtimePicker.value();
}

/* Failures arrive as whatever threw them — a SQLite exception carries its
   whole INSERT statement and its ?,?,? placeholders. Printing that across
   the top of the page tells the reader nothing they can act on, so the
   notice leads with one human line and keeps the machine text behind a
   disclosure for when it is actually wanted. */
const failureKinds: Array<[RegExp, string, string]> = [
  [/foreign\s*key/i, 'Foreign key constraint', 'The run finished, but Talkie couldn’t record it.'],
  [/unique\s*constraint/i, 'Unique constraint', 'The run finished, but Talkie couldn’t record it.'],
  [/\b(SQLite|SQL)\b|\bINSERT INTO\b/i, 'Database error', 'The run finished, but Talkie couldn’t record it.'],
  [/timed?\s*out/i, 'Timed out', 'This took too long and was stopped.'],
  [/network|fetch failed|ECONNREFUSED/i, 'Not reachable', 'Talkie couldn’t reach the editor service.'],
];
function notice(message = '') {
  const slot = workspace.slots.notice;
  slot.hidden = !message;
  if (!message) { slot.replaceChildren(); return; }
  const matched = failureKinds.find(([pattern]) => pattern.test(message));
  // A short message is already a sentence; only long or machine-shaped text
  // gets summarised, so we never hide something that reads fine as it is.
  const summarise = matched && (message.length > 120 || /[(){};?]|INSERT INTO/.test(message));
  const line = el('div', '', 'notice-line');
  line.append(el('p', summarise ? matched![2] : message, 'notice-message'));
  if (matched) line.append(el('span', matched[1], 'notice-kind'));
  slot.replaceChildren(line);
  if (summarise) {
    const details = document.createElement('details');
    details.append(el('summary', 'Details'), el('pre', message));
    slot.append(details);
  }
}
async function api<T = any>(path: string, options: RequestInit = {}): Promise<T> {
  const response = await fetch(`/api${path}`, { ...options, headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', ...options.headers } });
  const data = await response.json();
  if (!response.ok) throw new Error(data.error ?? `${response.status} ${response.statusText}`);
  return data;
}
function perform(work: () => Promise<void>) { void work().catch(error => notice(error.message)); }
function isActive() { return activities.some(activity => ['acked', 'working', 'queued', 'running'].includes(activity.state)); }
function persistDraft() { localStorage.setItem(`talkie.editor.prompt.${chatKey()}`, draft); }
function controls() {
  const active = isActive();
  chatSelector.disabled = changingChat || creatingChat || sending || !selected || !chats.length;
  newChatButton.disabled = changingChat || creatingChat || sending || !selected;
  restoreWorkspaceButton.disabled = !selected;
  const steerSupported = activities.find(activity => activity.state === 'working')?.executorAdapterType === 'codex';
  composer.update({
    value: draft,
    disabled: sending || changingChat || !selected,
    sending,
    active,
    steerSupported,
    canSend: Boolean(selected && conversationId && !changingChat && draft.trim()),
    attachments,
    contextItems: [],
    voice: { status: dictationState, canCancel: ['preparing', 'recording', 'transcribing'].includes(dictationState) },
    status: active ? (activities.find(activity => activity.state === 'working')?.state ?? 'Queued') : null,
  });
  syncRuntimePicker();
  saveButton.disabled = !dirty || !editor?.getModel() || editor.getModel() !== models.get(fileKey());
  deleteFileButton.disabled = !selected || currentFile === selected.entryPoint;
  addFileButton.disabled = !selected;
  fileTree.update(selected?.files ?? [], currentFile, !selected);
  $<HTMLButtonElement>('run').disabled = !selected || !recording || runs.some(run => ['queued', 'running'].includes(run.status));
  $('choose-run-recording').textContent = recording ? 'Change recording' : 'Choose recording';
  $('cancel-run').hidden = !runs.some(run => ['queued', 'running'].includes(run.status));
  revisionLabel.textContent = dirty ? 'Unsaved edits' : revision ? revision.slice(0, 10) : '';
  $('run-input').textContent = recording ? `${recording.title ?? recording.displayTitle ?? recording.id} · runs local code with your permissions` : 'Choose an existing recording to test this workflow.';
  detail.update({ workflow: selected, recording, runs });
  renderThreadChrome();
}

async function initEditor() {
  if (editor) return;
  ({ monaco } = await (editorRuntime ??= import('./monaco-runtime')));
  if (editor) return;
  monaco.editor.defineTheme('talkie-dark', {
    base: 'vs-dark', inherit: true,
    rules: [
      { token: 'comment', foreground: '858B91', fontStyle: '' },
      { token: 'keyword', foreground: 'BAADD5' },
      { token: 'string', foreground: 'B6C5A5' },
      { token: 'number', foreground: 'CEB892' },
      { token: 'type.identifier', foreground: 'A4BFCA' },
      { token: 'delimiter', foreground: 'A5A9AF' },
    ],
    colors: {
      'editor.background': '#1D1E20', 'editor.foreground': '#D3D5D8',
      'editorLineNumber.foreground': '#656A72',
      'editorLineNumber.activeForeground': '#B0B3B8',
      'editor.lineHighlightBackground': '#242629',
      'editor.selectionBackground': '#3B424D',
      'editorIndentGuide.background1': '#303338',
      'editorIndentGuide.activeBackground1': '#555B64',
      'editorCursor.foreground': '#D3D5D8',
    },
  });
  editor = monaco.editor.create(code, { model: null, automaticLayout: true, minimap: {enabled:false}, fontSize:13, lineHeight:22, fontLigatures:false, lineNumbersMinChars:3, renderLineHighlight:'gutter', roundedSelection:false, scrollBeyondLastLine:false, padding:{top:18,bottom:18}, theme: matchMedia('(prefers-color-scheme: dark)').matches ? 'talkie-dark' : 'vs', fontFamily:'JetBrains Mono, SFMono-Regular, Menlo, monospace' });
  editor.onDidChangeModelContent(() => {
    if (appliedSource || !selected || editor?.getModel() !== models.get(fileKey())) return;
    dirty = editor!.getValue() !== diskSource;
    if (dirty) localStorage.setItem(`talkie.editor.buffer.${fileKey()}`, JSON.stringify({ source: editor!.getValue(), revision, baseSource: diskSource }));
    else localStorage.removeItem(`talkie.editor.buffer.${fileKey()}`);
    controls();
  });
  editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyS, () => perform(save));
}
function detachEditor() {
  appliedSource = true;
  editor?.setModel(null);
  appliedSource = false;
}
async function openProjectFile(path: string) {
  detachEditor(); currentFile = path; dirty = false; controls();
  await loadSource();
}
async function loadSource(force = false) {
  if (!selected) return;
  const id = selected.workflowId;
  const metadata = (await api(`/workspaces/${id}`)).workspace as Workspace;
  if (selected?.workflowId !== id) return;
  selected = { ...metadata, ...selected, files: metadata.files, revision: metadata.revision, updatedAt: metadata.updatedAt, legacyBehaviorId: metadata.legacyBehaviorId };
  if (metadata.legacyBehaviorId) {
    for (const kind of ['prompt', 'recording']) {
      const key = `talkie.editor.${kind}.${id}`;
      const legacy = localStorage.getItem(`talkie.editor.${kind}.${metadata.legacyBehaviorId}`);
      if (localStorage.getItem(key) === null && legacy !== null) {
        localStorage.setItem(key, legacy);
        if (kind === 'prompt' && !draft && (!conversationId || conversationId === defaultConversationId)) draft = legacy;
        if (kind === 'recording' && !recording) recording = recordings.find(item => item.id === legacy) ?? null;
      }
    }
    const legacyBuffer = localStorage.getItem(`talkie.editor.buffer.${metadata.legacyBehaviorId}`);
    const key = `talkie.editor.buffer.${id}/${metadata.entryPoint}`;
    if (legacyBuffer && localStorage.getItem(key) === null) { localStorage.setItem(key, legacyBuffer); localStorage.removeItem(`talkie.editor.buffer.${metadata.legacyBehaviorId}`); }
  }
  const paths = metadata.files.map(file => typeof file === 'string' ? file : file.path);
  if (!currentFile) currentFile = paths.includes(selected.entryPoint) ? selected.entryPoint : paths[0] ?? selected.entryPoint;
  fileTree.update(paths, currentFile, false);
  if (!paths.includes(currentFile)) {
    if (dirty) { notice('This file was removed on disk. Your unsaved buffer is retained. Choose another file or save to restore it.'); return; }
    detachEditor(); currentFile = selected.entryPoint;
  }
  if (!editor && workspace.getPanelLayout().hiddenPanelIds.includes('ide')) { controls(); return; }
  const path = currentFile;
  const key = `${id}/${path}`;
  const data = await api<{source:string;revision:string;path:string}>(`/workspaces/${id}/files?path=${encodeURIComponent(path)}`);
  if (selected?.workflowId !== id || currentFile !== path) return;
  if (dirty && !force) { reloadButton.hidden = data.revision === revision; return; }
  await initEditor();
  if (selected?.workflowId !== id || currentFile !== path) return;
  let model = models.get(key);
  if (!model) { model = monaco.editor.createModel(data.source, 'typescript', monaco.Uri.parse(`file:///workspaces/${id}/${path}`)); models.set(key, model); }
  const savedBuffer = !force ? storedJSON<{source:string;revision:string;baseSource?:string}|null>(`talkie.editor.buffer.${key}`, null) : null;
  artifactName.textContent = data.path?.split('/').at(-1) ?? 'analyze.ts';
  appliedSource = true;
  editor!.setModel(model);
  if (model.getValue() !== (savedBuffer?.source ?? data.source)) model.setValue(savedBuffer?.source ?? data.source);
  appliedSource = false;
  diskSource = data.source; revision = savedBuffer && savedBuffer.baseSource !== data.source ? savedBuffer.revision : data.revision; dirty = model.getValue() !== diskSource;
  if (force) localStorage.removeItem(`talkie.editor.buffer.${key}`);
  reloadButton.hidden = !dirty || revision === data.revision;
  controls();
}
async function save() {
  if (!selected || !editor || !dirty) return;
  if (editor.getModel() !== models.get(fileKey())) throw new Error('Wait for this file to finish loading before saving.');
  const id = selected.workflowId, path = currentFile, key = fileKey(), source = editor.getValue(), expectedRevision = revision;
  const data = await api(`/workspaces/${id}/files?path=${encodeURIComponent(path)}`, {method:'PUT', body:JSON.stringify({source, expectedRevision})});
  const savedRevision = data.revision ?? data.workspace?.revision;
  if (selected?.workflowId !== id || currentFile !== path) {
    const buffer = models.get(key)?.getValue();
    if (buffer !== undefined && buffer !== source) localStorage.setItem(`talkie.editor.buffer.${key}`, JSON.stringify({source:buffer, revision:savedRevision,baseSource:source}));
    else localStorage.removeItem(`talkie.editor.buffer.${key}`);
    return;
  }
  revision = savedRevision; diskSource = source; dirty = editor.getValue() !== source;
  if (dirty) localStorage.setItem(`talkie.editor.buffer.${key}`, JSON.stringify({source:editor.getValue(), revision,baseSource:source}));
  else localStorage.removeItem(`talkie.editor.buffer.${key}`);
  controls();
}

async function saveProject() {
  if (!selected) return;
  const workflowId = selected.workflowId;
  await save();
  const prefix = `talkie.editor.buffer.${workflowId}/`;
  const keys = Object.keys(localStorage).filter(key => key.startsWith(prefix));
  for (const key of keys) {
    const path = key.slice(prefix.length);
    const captured = localStorage.getItem(key);
    const buffer = storedJSON<{source:string;revision:string;baseSource?:string}|null>(key, null);
    if (!buffer) continue;
    const remote = await api(`/workspaces/${workflowId}/files?path=${encodeURIComponent(path)}`);
    let savedRevision = remote.revision;
    if (remote.source !== buffer.source) {
      if (remote.revision !== buffer.revision && remote.source !== buffer.baseSource) throw new Error(`${path} changed on disk. Open it in Code to resolve the conflict before testing.`);
      const saved = await api(`/workspaces/${workflowId}/files?path=${encodeURIComponent(path)}`, {method:'PUT',body:JSON.stringify({source:buffer.source,expectedRevision:remote.revision})});
      savedRevision = saved.revision ?? saved.workspace?.revision;
    }
    if (localStorage.getItem(key) === captured) localStorage.removeItem(key);
    else {
      const newer = storedJSON<{source:string;revision:string;baseSource?:string}|null>(key, null);
      const pendingSource = newer?.source ?? models.get(`${workflowId}/${path}`)?.getValue();
      // Undo can remove the stored draft while the older save is in flight.
      if (pendingSource !== undefined && pendingSource !== buffer.source) localStorage.setItem(key, JSON.stringify({source:pendingSource, revision:savedRevision, baseSource:buffer.source}));
      else localStorage.removeItem(key);
    }
    if (selected?.workflowId === workflowId && currentFile === path && editor && editor.getModel() === models.get(`${workflowId}/${path}`)) {
      diskSource = buffer.source; revision = savedRevision; dirty = editor.getValue() !== diskSource; controls();
    }
  }
  await loadSource();
}

async function select(selection: WorkflowSelection | null) {
  if (selection) selection = {...selection, workflowId:selection.workflowId.toLowerCase()};
  if (selected?.workflowId === selection?.workflowId && selection) {
    selected = {...selected, ...selection} as Workspace;
    nameChat(selection.name);
    controls();
    return;
  }
  dictation.cancel();
  detachEditor();
  persistDraft(); attachmentDrafts.set(chatKey(), attachments);
  attachments = [];
  conversationId = null; defaultConversationId = null; chats = []; changingChat = Boolean(selection);
  chatSelector.replaceChildren(); delete chatSelector.dataset.signature;
  chatToolbar.hidden = true;
  selected = selection ? {...selection, revision:'', updatedAt:'', files:[]} : null;
  dirty = false; currentFile = ''; activities = []; runs = []; selectedRun = null; revision = ''; diskSource = '';
  localStorage.setItem('talkie.editor.selection', selection?.workflowId ?? '');
  draft = localStorage.getItem(`talkie.editor.prompt.${selection?.workflowId ?? 'new'}`) ?? '';
  recording = recordings.find(item => item.id === localStorage.getItem(`talkie.editor.recording.${selection?.workflowId ?? 'new'}`)) ?? null;
  layoutWorkflowId = selection?.workflowId ?? null;
  showOverview();
  nameChat(selection?.name ?? 'Workflow');
  history.replaceChildren(); renderRuns(); controls(); terminalLayout();
  if (selection) {
    const id = selection.workflowId;
    try {
      await Promise.all([loadSource(), loadChats(id)]);
      if (selected?.workflowId !== id) return;
      draft = localStorage.getItem(`talkie.editor.prompt.${chatKey()}`) ?? '';
      attachments = attachmentDrafts.get(chatKey()) ?? [];
      await refreshWorkspace();
    } finally { if (selected?.workflowId === id) { changingChat = false; controls(); } }
  }
}
function renderChatSelector() {
  const signature = JSON.stringify(chats);
  if (chatSelector.dataset.signature !== signature) {
    chatSelector.dataset.signature = signature;
    chatSelector.replaceChildren(...chats.map(item => {
      const option = el('option', item.title); option.value = item.conversationId; return option;
    }));
  }
  chatSelector.value = conversationId ?? '';
  chatToolbar.hidden = chats.length < 2;
}
async function loadChats(workflowId: string) {
  const result = await api<{defaultConversationId:string;chats:Chat[]}>(`/agent/chats?workflowId=${workflowId}`);
  if (selected?.workflowId !== workflowId) return;
  chats = result.chats; defaultConversationId = result.defaultConversationId;
  if (!conversationId) {
    const stored = localStorage.getItem(`talkie.editor.chat.${workflowId}`);
    conversationId = chats.find(item => item.conversationId === stored)?.conversationId ?? defaultConversationId;
  }
  renderChatSelector();
}
async function chooseChat(id: string) {
  if (!selected || changingChat || sending || id === conversationId) return;
  const workflowId = selected.workflowId;
  dictation.cancel();
  persistDraft(); attachmentDrafts.set(chatKey(), attachments);
  conversationId = id; activities = []; history.replaceChildren();
  draft = localStorage.getItem(`talkie.editor.prompt.${chatKey()}`) ?? '';
  attachments = attachmentDrafts.get(chatKey()) ?? [];
  localStorage.setItem(`talkie.editor.chat.${workflowId}`, id);
  changingChat = true; renderChatSelector(); controls();
  try { await refreshWorkspace(); }
  finally { if (selected?.workflowId === workflowId && conversationId === id) { changingChat = false; controls(); } }
}
chatSelector.onchange = () => perform(() => chooseChat(chatSelector.value));
newChatButton.onclick = () => perform(async () => {
  if (!selected || changingChat || creatingChat || sending) return;
  const workflowId = selected.workflowId;
  creatingChat = true; controls();
  try {
    const result = await api<{chat:Chat}>('/agent/chats', {method:'POST',body:JSON.stringify({workflowId})});
    if (selected?.workflowId !== workflowId) return;
    chats.push(result.chat); await chooseChat(result.chat.conversationId);
  } finally { creatingChat = false; controls(); }
});
/* Scout's thread markup (openscout client/screens/chat): a feed of blocks,
   each holding one message card. Your turns are bubbles on the right; the
   agent's replies are plain text with no name, and a chip appears only
   while a reply is still on its way or when it failed. */
function threadMessage(role: 'you' | 'agent', text: string, kind?: string, working = false) {
  const block = el('div', '', `s-thread-feed-block${role === 'you' ? ' s-thread-feed-block--you' : ''}`);
  const message = el('article', '', `s-thread-msg s-thread-msg--${role}${working ? ' s-thread-msg--working' : ''}`);
  const card = el('div', '', 's-thread-msg-card');
  if (kind) {
    const meta = el('div', '', 's-thread-msg-meta');
    if (working) meta.append(el('span', '', 's-thread-turn-snapshot-pulse'));
    meta.append(el('span', kind, 's-thread-msg-kind'));
    card.append(meta);
  }
  const body = el('div', '', 's-thread-msg-body');
  // Fenced blocks become <pre>; the prose between them stays inline markdown.
  text.split(/```[^\n]*\n?/).forEach((part, index) => {
    if (index % 2) body.append(el('pre', part.replace(/\n$/, ''), 's-thread-msg-code'));
    else if (part.trim()) inline(body, part.replace(/^\n+|\n+$/g, ''));
  });
  card.append(body); message.append(card); block.append(message);
  return block;
}
function renderHistory() {
  const atBottom = history.scrollHeight - history.scrollTop - history.clientHeight < 80;
  const signature = JSON.stringify(activities);
  if (history.dataset.signature === signature && history.childElementCount) return;
  history.dataset.signature = signature;
  const turns = activities.flatMap(activity => {
    const working = ['acked', 'working', 'queued', 'running'].includes(activity.state);
    const failed = Boolean(activity.error) && !activity.output;
    const reply = threadMessage('agent', activity.output || activity.error || (activity.state === 'acked' ? 'Queued' : 'Working…'),
      working ? (activity.state === 'acked' ? 'queued' : 'working') : failed ? 'failed' : undefined, working);
    return [
      threadMessage('you', activity.transcript ?? activity.instruction ?? ''),
      ...(activity.steeringMessages ?? []).map(message => threadMessage('you', message.text, 'steering')),
      reply,
    ];
  });
  history.replaceChildren(...turns, ...(runCard.hidden ? [] : [runCard]));
  if (atBottom) history.scrollTop = history.scrollHeight;
}
function renderThreadChrome() {
  threadHeader.hidden = !selected;
  const enabled = selected?.isEnabled !== false;
  enabledPill.textContent = enabled ? 'Enabled' : 'Disabled';
  enabledPill.dataset.state = enabled ? 'enabled' : 'disabled';
  const latest = describeLatestRun(runs);
  runPill.textContent = latest?.busy ? 'Running…' : 'Run';
  runPill.title = recording ? `Run on ${recording.title ?? recording.displayTitle ?? recording.id}` : 'Choose a recording to run on';
  runPill.disabled = !selected || (!enabled && !latest?.busy);
  workspacePill.disabled = !selected;
  const inputs = describeInputs(selected);
  runCard.hidden = !selected || (!latest && !inputs);
  const parts = [latest ? `Last run ${latest.status.toLowerCase()}` : 'No runs yet', latest?.when, inputs].filter(Boolean) as string[];
  const dot = el('span', '', 'run-dot'); dot.dataset.status = latest ? (latest.failed ? 'failed' : latest.busy ? 'running' : 'succeeded') : 'idle';
  const text = el('span', '', 's-thread-step-text');
  text.append(el('b', parts[0]!), document.createTextNode(parts.slice(1).map(part => ` · ${part}`).join('')));
  const action = el('button', latest ? 'View result' : 'Choose recording', 'thread-pill'); action.type = 'button';
  action.onclick = latest ? () => openPanel('test') : () => perform(showRecordings);
  runCard.replaceChildren(dot, text, action);
  if (history.contains(runCard) === runCard.hidden) { history.dataset.signature = ''; renderHistory(); }
}
runPill.onclick = () => {
  if (describeLatestRun(runs)?.busy) openPanel('test');
  else if (recording) { openPanel('test'); $('run').click(); }
  else perform(showRecordings);
};
workspacePill.onclick = () => restoreWorkspace();
/* A workflow returns { content, providerId, providerName, modelId }: the
   content is Markdown the model wrote for a person to read, and the rest is
   the envelope it travelled in. Rendering the whole object as JSON turned
   the one readable part into a single line with literal \n escapes. */
type RunOutput = { content?: unknown; providerName?: unknown; providerId?: unknown; modelId?: unknown };
const runOutput = (value: unknown): RunOutput => (typeof value === 'object' && value !== null ? value as RunOutput : {});
/** `**bold**` and `` `code` `` into real nodes — never innerHTML, the text is model output. */
function inline(target: HTMLElement, text: string) {
  for (const piece of text.split(/(\*\*[^*]+\*\*|`[^`]+`)/g)) {
    if (!piece) continue;
    if (piece.startsWith('**') && piece.endsWith('**')) target.append(el('strong', piece.slice(2, -2)));
    else if (piece.startsWith('`') && piece.endsWith('`')) target.append(el('code', piece.slice(1, -1)));
    else target.append(document.createTextNode(piece));
  }
}
function renderMarkdown(text: string): HTMLElement {
  const body = el('div', '', 'result-body');
  let item: HTMLElement | null = null;
  for (const raw of text.split('\n')) {
    const line = raw.trimEnd();
    if (!line.trim()) { item = null; continue; }
    const heading = /^#{1,4}\s+(.*)$/.exec(line);
    if (heading) { item = null; const node = el('h3'); inline(node, heading[1]!); body.append(node); continue; }
    const numbered = /^(\d+)[.)]\s+(.*)$/.exec(line);
    const bullet = /^[-*•]\s+(.*)$/.exec(line.trim());
    if (numbered || (bullet && !/^\s/.test(raw))) {
      item = el('div', '', 'result-item');
      item.append(el('span', numbered ? numbered[1]!.padStart(2, '0') : '·', 'result-ordinal'));
      const holder = document.createElement('div');
      const paragraph = document.createElement('p');
      inline(paragraph, (numbered ? numbered[2] : bullet![1])!);
      holder.append(paragraph); item.append(holder); body.append(item);
      continue;
    }
    // An indented dash is a note on the entry above it; a quoted one is a
    // pull-quote, which is most of what these workflows emit.
    const target = item?.lastElementChild as HTMLElement | undefined;
    if (bullet && target) {
      const aside = el('p', '', /[“"].+[”"]/.test(bullet[1]!) ? 'result-aside result-quote' : 'result-aside');
      inline(aside, bullet[1]!); target.append(aside); continue;
    }
    item = null;
    const paragraph = document.createElement('p');
    inline(paragraph, line.trim()); body.append(paragraph);
  }
  return body;
}
let showRawResult = false;
function renderResult() {
  const slot = $('result');
  const envelope = document.querySelector<HTMLElement>('.result-envelope')!;
  slot.className = '';
  if (!selectedRun) { envelope.hidden = true; slot.className = 'result-empty'; slot.textContent = 'No runs yet.'; return; }
  const output = runOutput(selectedRun.result);
  const provider = [output.providerName ?? output.providerId, output.modelId].filter(value => typeof value === 'string' && value).join(' · ');
  envelope.hidden = !provider && selectedRun.result == null;
  $('result-provider').textContent = provider;
  $('toggle-raw').hidden = selectedRun.result == null;
  $('toggle-raw').textContent = showRawResult ? 'Rendered ›' : 'Raw JSON ›';
  if (selectedRun.error) { slot.className = 'result-plain'; slot.textContent = selectedRun.error; return; }
  if (showRawResult) { slot.className = 'result-plain'; slot.textContent = JSON.stringify(selectedRun.result, null, 2); return; }
  const content = typeof output.content === 'string' ? output.content : typeof selectedRun.result === 'string' ? selectedRun.result : null;
  if (content) { slot.replaceChildren(renderMarkdown(content)); return; }
  if (selectedRun.result != null) { slot.className = 'result-plain'; slot.textContent = JSON.stringify(selectedRun.result, null, 2); return; }
  slot.className = 'result-empty';
  slot.textContent = ['queued','running'].includes(selectedRun.status) ? 'Running…' : 'This run returned no result.';
}
function renderRuns() {
  $('run-list').replaceChildren(...runs.slice(0, 12).map(run => {
    const when = new Date(run.createdAt ?? run.startedAt ?? '');
    const button = el('button');
    const dot = el('span', '', 'run-dot'); dot.dataset.status = run.status;
    button.append(dot, document.createTextNode(`${Number.isFinite(when.valueOf()) ? when.toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'}) : '—'} ${run.status}`));
    button.setAttribute('aria-pressed', String(selectedRun?.id === run.id));
    button.onclick = () => { selectedRun = run; showRawResult = false; renderRuns(); }; return button;
  }));
  renderResult();
  $('run-metadata').textContent = selectedRun ? JSON.stringify({run:selectedRun.id, revision:selectedRun.workspaceRevision, sourceProvenance:selectedRun.sourceProvenance, recording:selectedRun.recordingId, status:selectedRun.status, logs:selectedRun.logs}, null, 2) : '';
  $('run-details').hidden = !selectedRun;
  detail.update({ workflow: selected, recording, runs });
  renderThreadChrome();
}
async function refreshWorkspace() {
  if (!selected) return;
  const id = selected.workflowId, chatId = conversationId;
  if (!chatId) {
    if (!changingChat) {
      await loadChats(id);
      if (selected?.workflowId === id) {
        draft = localStorage.getItem(`talkie.editor.prompt.${chatKey()}`) ?? '';
        attachments = attachmentDrafts.get(chatKey()) ?? []; controls();
      }
    }
    return;
  }
  const [agentState, runState] = await Promise.all([api(`/agent/status?workflowId=${id}&conversationId=${encodeURIComponent(chatId)}`), api(`/runs?workflowId=${id}`)]);
  if (id !== selected?.workflowId || conversationId !== chatId) return;
  activities = agentState.activities ?? []; runs = runState.runs ?? [];
  for (const [runId, pending] of pendingRuns) {
    if (runs.some(run => run.id === runId)) pendingRuns.delete(runId);
    else if (pending.workflowId === id) runs.unshift(pending);
  }
  if (agentState.agents?.length) updateAgents(agentState.agents);
  // A poll started before POST /runs may return after the new run is selected.
  // Keep that explicit selection until a fresh list includes it.
  selectedRun = runs.find(run => run.id === selectedRun?.id) ?? selectedRun ?? runs[0] ?? null;
  renderHistory(); renderRuns(); controls();
}
function updateAgents(values: Agent[]) {
  agents = values.filter(agent => agent.id !== 'echo');
  const preferred = runtimeValue.runtime || preferences.runtimeId;
  runtimeValue.runtime = agents.some(agent => agent.id === preferred && agent.isAvailable) ? (preferred ?? '') : (agents.find(agent => agent.isAvailable)?.id ?? '');
  controls();
}
async function send(action: AgentComposerAction) {
  if (sending || !draft.trim()) return;
  sending = true; controls(); notice();
  try {
    const text = draft;
    if (!selected || !conversationId || changingChat) throw new Error('Wait for this workflow’s chat to load.');
    const workflowId = selected.workflowId, chatId = conversationId, promptKey = chatKey();
    const payload = JSON.stringify({workflowId, conversationId:chatId, text, action, runtimeId:runtimeValue.runtime, modelId:runtimeValue.model, effort:runtimeValue.effort, recordingId:recording?.id, attachments});
    await saveProject();
    if (new TextEncoder().encode(payload).byteLength > 1024 * 1024) throw new Error('This message and its attachments exceed 1 MiB. Remove an attachment before sending.');
    await api('/agent/invoke', {method:'POST', body:payload});
    localStorage.removeItem(`talkie.editor.prompt.${promptKey}`);
    attachmentDrafts.delete(promptKey);
    if (selected?.workflowId === workflowId && conversationId === chatId) { draft = ''; attachments = []; enterChat(); controls(); await loadChats(workflowId); await refreshWorkspace(); }
  } finally { sending = false; controls(); }
}
async function addFiles(files: File[]) {
  for (const file of files) {
    if (file.size > 700_000) throw new Error('Choose attachments smaller than 700 KB for this request.');
    const data = new Uint8Array(await file.arrayBuffer()); let binary = '';
    for (const byte of data) binary += String.fromCharCode(byte);
    attachments.push({id:crypto.randomUUID(), name:file.name, mediaType:file.type || 'application/octet-stream', dataBase64:btoa(binary)});
  }
  controls();
}
/* The list idiom the rest of Talkie uses: kind as a mono channel on the
   left, the title in the reading face, identity as a right-aligned readout. */
const recordingKind = (type?: string) => ({ dictation: 'DICT', memo: 'MEMO', meeting: 'MEET', note: 'NOTE', capture: 'CAP' } as Record<string, string>)[type ?? ''] ?? (type ?? 'REC').slice(0, 4).toUpperCase();
function renderRecordings() {
  const query = $<HTMLInputElement>('recording-search').value.toLowerCase();
  const matches = recordings.filter(item => (item.title ?? item.displayTitle ?? item.id).toLowerCase().includes(query));
  $('recordings').replaceChildren(...matches.map(item => {
    const button = el('button', '', 'recording');
    button.setAttribute('aria-pressed', String(recording?.id === item.id));
    button.append(el('span', recordingKind(item.type), 'recording-kind'), el('strong', item.title ?? item.displayTitle ?? item.id), el('small', item.id.replace(/-/g, '').slice(0, 8)));
    button.onclick = () => { recording = item; localStorage.setItem(`talkie.editor.recording.${selected?.workflowId ?? 'new'}`, item.id); recordingDialog.close(); controls(); };
    return button;
  }));
  // The count says whether you are looking at all of them or a slice.
  $('recording-count').textContent = matches.length === recordings.length ? `${recordings.length}` : `${matches.length} of ${recordings.length}`;
  if (!matches.length) $('recordings').append(el('p', 'No matching recordings.'));
}
async function showRecordings() { recordings = (await api('/recordings')).recordings; renderRecordings(); recordingDialog.showModal(); }
async function stopAgent() { await api('/agent/stop', {method:'POST', body:JSON.stringify({workflowId:selected?.workflowId,conversationId})}); await refreshWorkspace(); }
saveButton.onclick = () => perform(save);
reloadButton.onclick = () => { if (confirm('Replace your unsaved edits with the current disk version?')) perform(() => loadSource(true)); };
$('run').onclick = () => perform(async () => {
  const workflowId = selected?.workflowId, recordingId = recording?.id;
  if (!workflowId || !recordingId) return;
  await saveProject();
  if (!nativeMessage({action:'executeWorkflow',workflowId,recordingId})) throw new Error('Run this workflow through Talkie’s workflow API or open it in Talkie.');
});
$('choose-run-recording').onclick = () => perform(showRecordings);
$('toggle-raw').onclick = () => { showRawResult = !showRawResult; renderResult(); };
$('cancel-run').onclick = () => perform(async () => {
  const run = runs.find(item => ['queued', 'running'].includes(item.status));
  if (run && !nativeMessage({action:'cancelWorkflow',workflowId:selected?.workflowId,runId:run.id})) throw new Error('Cancel this run through Talkie’s workflow API.');
});
const fileDialog = node('dialog', 'file-dialog');
fileDialog.innerHTML = `<form method="dialog"><h2>New project file</h2><input id="new-file-path" aria-label="File path" placeholder="helpers/summary.ts" required><div class="dialog-actions"><button value="cancel" formnovalidate>Cancel</button><button id="create-file" value="create" class="primary">Create file</button></div></form>`;
document.body.append(fileDialog);
addFileButton.onclick = () => fileDialog.showModal();
fileDialog.addEventListener('close', () => { if (fileDialog.returnValue === 'create') perform(async () => {
  if (!selected) return;
  const path = $<HTMLInputElement>('new-file-path').value.trim();
  if (!path) return;
  const existing = selected.files.map(file => typeof file === 'string' ? file : file.path);
  if (existing.includes(path)) throw new Error('That file already exists. Select it in the file tree.');
  const workflowId = selected.workflowId;
  await api(`/workspaces/${workflowId}/files?path=${encodeURIComponent(path)}`, {method:'PUT',body:JSON.stringify({source:'',expectedRevision:revision})});
  if (selected?.workflowId === workflowId) await openProjectFile(path);
}); });
deleteFileButton.onclick = () => perform(async () => {
  if (!selected || !currentFile || !confirm(`Delete ${currentFile}? Run snapshots will be retained.`)) return;
  const workflowId = selected.workflowId, path = currentFile, key = fileKey();
  await api(`/workspaces/${workflowId}/files?path=${encodeURIComponent(path)}`, {method:'DELETE',body:JSON.stringify({expectedRevision:revision})});
  localStorage.removeItem(`talkie.editor.buffer.${key}`);
  if (selected?.workflowId === workflowId && currentFile === path) await openProjectFile('');
});
window.__talkieWorkflowSelect = selection => perform(() => select(selection));
window.__talkieWorkflowRun = event => {
  if (event.workflowId.toLowerCase() !== selected?.workflowId.toLowerCase()) return;
  if (event.error) notice(event.error);
  const existing = runs.find(run => run.id === event.runId);
  const eventRun: Run = { ...existing, id:event.runId,workflowId:event.workflowId.toLowerCase(),recordingId:existing?.recordingId ?? recording?.id ?? '',status:event.status,workspaceRevision:existing?.workspaceRevision ?? revision,error:event.error,createdAt:existing?.createdAt ?? new Date().toISOString() };
  pendingRuns.set(event.runId,eventRun);
  runs = [eventRun,...runs.filter(run => run.id !== event.runId)]; selectedRun = eventRun; renderRuns(); controls();
  perform(refreshWorkspace);
};
$('close-recordings').onclick = () => recordingDialog.close(); $<HTMLInputElement>('recording-search').oninput = renderRecordings;
window.addEventListener('beforeunload', () => { dictation.cancel(); persistDraft(); });
perform(async () => {
  if (!token) throw new Error('Open Workflows in Talkie to connect to the local editor.');
  // Selection and Overview do not depend on either background catalog.
  perform(async () => {
    recordings = (await api('/recordings')).recordings;
    recording = recordings.find(item => item.id === localStorage.getItem(`talkie.editor.recording.${selected?.workflowId ?? 'new'}`)) ?? null;
    controls();
  });
  perform(async () => { updateAgents((await api('/agent/status')).agents ?? []); });
  if (!nativeMessage({action:'ready'})) {
    const id = new URLSearchParams(location.search).get('workflowId');
    await select(id ? (await api(`/workspaces/${id}`)).workspace : null);
  }
});
setInterval(() => { if (polling || !selected) return; polling = true; Promise.all([refreshWorkspace(), loadSource()]).catch(error => notice(error.message)).finally(() => { polling = false; }); }, 1800);
