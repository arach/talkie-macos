export interface WorkflowSelection {
  workflowId: string;
  name: string;
  entryPoint: string;
  description?: string;
  isEnabled?: boolean;
  isPinned?: boolean;
  autoRun?: boolean;
  modifiedAt?: string;
  inputs?: {
    acceptedRecordTypes: string[];
    requiredAssets: string[];
    parameters: Array<{ key: string; label: string; valueType: string; required: boolean; defaultValue?: string }>;
  };
}
export interface WorkflowRunEvent { workflowId: string; runId: string; status: string; error?: string }

declare global {
  interface Window {
    __talkieEmbeddedTerminalEnabled?: boolean;
    __talkieWorkflowSelect?: (workflow: WorkflowSelection | null) => void;
    __talkieWorkflowDictation?: (event: import('./dictation').DictationEvent) => void;
    __talkieWorkflowRun?: (run: WorkflowRunEvent) => void;
    webkit?: { messageHandlers?: { talkieWorkflow?: { postMessage(value: unknown): void } } };
  }
}

export function embeddedTerminalEnabled(): boolean {
  return typeof window !== 'undefined' && window.__talkieEmbeddedTerminalEnabled === true
    && Boolean(window.webkit?.messageHandlers?.talkieWorkflow);
}

export function nativeMessage(message: Record<string, unknown>): boolean {
  if (message.action === 'terminalLayout' && !embeddedTerminalEnabled()) return false;
  const handler = window.webkit?.messageHandlers?.talkieWorkflow;
  if (!handler) return false;
  handler.postMessage(message);
  return true;
}

/** The native terminal occupies this DOM slot; Hudson still owns pane layout. */
export function trackTerminalSlot(slot: HTMLElement, workflowId: () => string | null) {
  if (!embeddedTerminalEnabled()) return () => {};
  let previous = '';
  const update = () => {
    const rect = slot.getBoundingClientRect();
    const visible = !document.querySelector('dialog[open], .hk-agent-workspace__peer-layout[data-dragging-panel], .hk-agent-workspace__panel-visibility[open], .hk-agent-workspace__panel-actions[open]') && slot.checkVisibility() && rect.width > 0 && rect.height > 0;
    const message = { action: 'terminalLayout', workflowId: workflowId(), visible,
      rect: { x: rect.x, y: rect.y, width: rect.width, height: rect.height } };
    const signature = JSON.stringify(message);
    if (signature !== previous) { previous = signature; nativeMessage(message); }
  };
  new ResizeObserver(update).observe(slot);
  new MutationObserver(update).observe(document.body, { subtree: true, attributes: true, attributeFilter: ['open', 'data-dragging-panel'] });
  window.addEventListener('resize', update);
  window.addEventListener('pagehide', () => nativeMessage({ action: 'terminalLayout', workflowId: workflowId(), visible: false }));
  return () => requestAnimationFrame(update);
}
