export type DictationState = 'idle' | 'preparing' | 'recording' | 'transcribing' | 'error';
export interface DictationEvent {
  requestId: string;
  workflowId: string;
  conversationId: string;
  state: DictationState;
  text?: string;
  error?: string;
}

/** A capture belongs to one draft. Leaving that draft invalidates late results. */
export function createDictationSession(options: {
  send(message: Record<string, unknown>): boolean;
  update(state: DictationState): void;
  append(text: string): void;
  error(message: string): void;
}) {
  let request: Pick<DictationEvent, 'requestId' | 'workflowId' | 'conversationId'> | null = null;
  let state: DictationState = 'idle';
  const update = (next: DictationState) => { state = next; options.update(next); };
  return {
    start(workflowId: string, conversationId: string) {
      if (request) return;
      request = { requestId: crypto.randomUUID(), workflowId, conversationId };
      update('preparing');
      if (!options.send({ action: 'dictationStart', ...request })) {
        request = null; update('error'); options.error('Open this workflow in Talkie to dictate.');
      }
    },
    stop() {
      if (!request || state !== 'recording') return;
      update('transcribing'); options.send({ action: 'dictationStop', ...request });
    },
    cancel() {
      const previous = request; request = null;
      if (previous) options.send({ action: 'dictationCancel', ...previous });
      update('idle');
    },
    receive(event: DictationEvent) {
      if (!request || event.requestId !== request.requestId || event.workflowId !== request.workflowId || event.conversationId !== request.conversationId) return;
      if (event.state === 'idle' || event.state === 'error') request = null;
      if (event.text?.trim()) options.append(event.text.trim());
      if (event.error) options.error(event.error);
      update(event.state);
    },
  };
}
