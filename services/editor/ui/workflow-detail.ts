import type { WorkflowSelection } from './native-bridge.ts';

export interface WorkflowDetailState {
  workflow: (WorkflowSelection & { files: Array<string | { path: string }>; updatedAt: string }) | null;
  recording: { id: string; title?: string; displayTitle?: string } | null;
  runs: Array<{ id: string; status: string; result?: unknown; error?: string; createdAt?: string; startedAt?: string }>;
}
const element = <K extends keyof HTMLElementTagNameMap>(tag: K, text = '', className = '') => {
  const node = document.createElement(tag); node.textContent = text; node.className = className; return node;
};
const labels: Record<string, string> = {
  memo: 'Memos', dictation: 'Dictations', meeting: 'Meetings', note: 'Notes', capture: 'Captures',
  transcript: 'Transcript', screenshot: 'Screenshot', meetingAudio: 'Meeting audio', audio: 'Audio', text: 'Text', imageSet: 'Images',
};
const label = (value: string) => labels[value] ?? value.replace(/([a-z])([A-Z])/g, '$1 $2');
const date = (value?: string) => value && Number.isFinite(Date.parse(value))
  ? new Date(value).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' }) : '';
/* The run timestamp shares a line with its status, so it drops the year —
   a medium date wrapped mid-phrase into "SEP 6, 2026 / AT 8:48 PM". */
const shortDate = (value?: string) => value && Number.isFinite(Date.parse(value))
  ? new Date(value).toLocaleString([], { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }) : '';

/** The workflow's real identifier, in the 8-character form the recording
    list already uses. This is the eyebrow — it replaces the monogram tile,
    which invented an identity out of the first letter of the name. */
const identifier = (workflowId: string) => `Workflow · ${workflowId.replace(/-/g, '').slice(0, 8) || '—'}`;

/** What the workflow reads and what it needs, on one line: "Memos, Dictations → Transcript". */
export function describeInputs(workflow: WorkflowDetailState['workflow']) {
  if (!workflow?.inputs) return '';
  const accepts = workflow.inputs.acceptedRecordTypes.map(label).join(', ');
  const requires = workflow.inputs.requiredAssets.map(label).join(', ');
  return [accepts, requires].filter(Boolean).join(' → ');
}

/** The newest run as a status word and a short time, or null before the first run. */
export function describeLatestRun(runs: WorkflowDetailState['runs']) {
  const run = runs[0];
  if (!run) return null;
  const failedResult = typeof run.result === 'object' && run.result !== null && ('error' in run.result || ('ok' in run.result && run.result.ok === false));
  const failed = Boolean(run.error || failedResult);
  const status = failed ? 'Returned an error' : run.status === 'succeeded' ? 'Completed' : label(run.status);
  return { status, failed, busy: ['queued', 'running'].includes(run.status), when: shortDate(run.createdAt ?? run.startedAt) };
}

export function workflowPanelActions(embeddedTerminalEnabled = false) {
  return [['ide', 'Code'], ['terminal', 'Terminal'], ['test', 'Test']]
    .filter(([id]) => id !== 'terminal' || embeddedTerminalEnabled);
}

export function createWorkflowDetail(actions: {
  openPanel: (id: string) => void;
  chooseRecording: () => void;
  run: () => void;
  openWorkspace?: () => void;
  embeddedTerminalEnabled?: boolean;
}) {
  const root = element('article', '', 'workflow-detail'); root.id = 'workflow-detail';
  const content = element('div', '', 'detail-content');
  const composerSlot = element('section', '', 'detail-composer');
  const composerHeading = element('div', '', 'detail-composer-heading');
  composerHeading.append(element('h2', 'Chat about this workflow'));
  if (actions.openWorkspace) {
    const open = element('button', 'Open workspace', 'quiet-action detail-open-workspace');
    open.type = 'button'; open.title = 'Restore your saved panel layout';
    open.onclick = () => actions.openWorkspace!();
    composerHeading.append(open);
  }
  composerSlot.append(composerHeading);
  // The spacer is what turns the empty middle of a short workflow into
  // margin: the content stays at the top, the composer holds the floor.
  const spacer = element('div', '', 'detail-spacer'); spacer.setAttribute('aria-hidden', 'true');
  root.append(content, spacer, composerSlot);
  let signature = '';
  function button(text: string, action: () => void, className = '') {
    const node = element('button', text, className); node.type = 'button'; node.dataset.action = text; node.onclick = action; return node;
  }
  function update(state: WorkflowDetailState) {
    const next = JSON.stringify(state); if (next === signature) return; signature = next;
    const expandedParameters = content.querySelector<HTMLDetailsElement>('.detail-parameters')?.open ?? false;
    const active = document.activeElement instanceof HTMLElement && content.contains(document.activeElement) ? document.activeElement : null;
    const activeAction = active?.dataset.action;
    const parametersFocused = active?.tagName === 'SUMMARY';
    const { workflow, recording, runs } = state;
    composerSlot.hidden = !workflow;
    spacer.hidden = !workflow;
    if (!workflow) {
      content.replaceChildren(element('h1', 'Select a workflow'), element('p', 'Choose or create a workflow in the list.', 'detail-description')); return;
    }
    const header = element('header', '', 'detail-hero');
    header.append(element('div', identifier(workflow.workflowId), 'eyebrow'));
    header.append(element('h1', workflow.name));
    if (workflow.description?.trim()) header.append(element('p', workflow.description, 'detail-description'));
    const facts = element('div', '', 'detail-facts');
    if (workflow.isEnabled !== undefined) {
      const enablement = element('span', '', 'detail-state');
      enablement.dataset.state = workflow.isEnabled ? 'enabled' : 'disabled';
      const dot = element('span', '', 'detail-dot'); dot.setAttribute('aria-hidden', 'true');
      enablement.append(dot, document.createTextNode(workflow.isEnabled ? 'Enabled' : 'Disabled'));
      facts.append(enablement);
    }
    if (workflow.autoRun) facts.append(element('span', 'Auto-run'));
    if (workflow.isPinned) facts.append(element('span', 'Pinned'));
    const modified = date(workflow.modifiedAt ?? workflow.updatedAt);
    if (modified) facts.append(element('span', `Updated ${modified}`));
    header.append(facts);
    const glance = element('div', '', 'detail-glance');
    const inputs = element('section', '', 'detail-section'); inputs.append(element('h2', 'Inputs'));
    if (workflow.inputs) {
      const list = element('dl', '', 'detail-properties');
      const row = (name: string, value: string) => list.append(element('dt', name), element('dd', value));
      row('Accepts', workflow.inputs.acceptedRecordTypes.map(label).join(', ') || 'No record types');
      row('Requires', workflow.inputs.requiredAssets.map(label).join(', ') || 'No required assets');
      inputs.append(list);
      if (workflow.inputs.parameters.length) {
        const parameters = element('details', '', 'detail-parameters'); parameters.append(element('summary', 'Parameters'));
        const values = element('dl', '', 'detail-properties');
        for (const parameter of workflow.inputs.parameters) {
          values.append(element('dt', parameter.label || parameter.key), element('dd', [label(parameter.valueType), parameter.required ? 'Required' : 'Optional', parameter.defaultValue ? `Default: ${parameter.defaultValue}` : ''].filter(Boolean).join(' · ')));
        }
        parameters.append(values); parameters.open = expandedParameters; inputs.append(parameters);
      }
    } else inputs.append(element('p', 'Use a saved recording.', 'muted'));
    const latest = element('section', '', 'detail-section detail-latest'); latest.append(element('h2', 'Latest run'));
    const run = runs[0];
    if (run) {
      const failedResult = typeof run.result === 'object' && run.result !== null && ('error' in run.result || ('ok' in run.result && run.result.ok === false));
      const status = run.error || failedResult ? 'Returned an error' : run.status === 'succeeded' ? 'Completed' : label(run.status);
      const when = shortDate(run.createdAt ?? run.startedAt);
      const statusLine = element('p', status, 'detail-run-status');
      if (when) statusLine.append(element('span', when, 'detail-run-when'));
      latest.append(statusLine);
      latest.append(button('View result', () => actions.openPanel('test'), 'quiet-action'));
    } else latest.append(element('p', 'No runs yet', 'muted'));
    glance.append(inputs, latest);
    const runSection = element('section', '', 'detail-run');
    const runHeading = element('div');
    runHeading.append(element('h2', 'Run'), element('p', recording ? recording.title ?? recording.displayTitle ?? recording.id : 'Choose a saved recording to get started.', 'detail-recording'));
    const runActions = element('div', '', 'detail-actions');
    const busy = runs.some(run => ['queued', 'running'].includes(run.status));
    if (recording) {
      runActions.append(button('Change recording', actions.chooseRecording));
      const runButton = button(busy ? 'View running test' : 'Run workflow', busy ? () => actions.openPanel('test') : actions.run, 'primary');
      runButton.disabled = workflow.isEnabled === false && !busy; runActions.append(runButton);
    } else runActions.append(button('Choose recording', actions.chooseRecording));
    runSection.append(runHeading, runActions);
    const tools = element('section', '', 'detail-tools');
    tools.append(element('h2', 'Add to your workspace'));
    const toolActions = element('div', '', 'detail-actions');
    for (const [id, name] of workflowPanelActions(actions.embeddedTerminalEnabled)) {
      toolActions.append(button(`Add ${name}`, () => actions.openPanel(id!)));
    }
    tools.append(toolActions);
    content.replaceChildren(header, glance, runSection, tools);
    if (activeAction) [...content.querySelectorAll<HTMLButtonElement>('button')].find(button => button.dataset.action === activeAction)?.focus({preventScroll:true});
    else if (parametersFocused) content.querySelector<HTMLElement>('.detail-parameters summary')?.focus({preventScroll:true});
  }
  return { element: root, composerSlot, update };
}
