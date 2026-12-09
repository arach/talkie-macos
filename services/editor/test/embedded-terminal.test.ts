import { afterEach, expect, test } from 'bun:test';
import { embeddedTerminalEnabled, nativeMessage, trackTerminalSlot } from '../ui/native-bridge.ts';
import { availableWorkspaceLayout, availableWorkspacePresets, workspacePresets } from '../ui/workspace-presets.ts';
import { workflowPanelActions } from '../ui/workflow-detail.ts';

const globals = globalThis as unknown as { window?: unknown };
const originalWindow = globals.window;
afterEach(() => {
  if (originalWindow === undefined) delete globals.window;
  else globals.window = originalWindow;
});

test('terminal bridge defaults off and preserves nonterminal agent messages', () => {
  const messages: unknown[] = [];
  globals.window = { webkit: { messageHandlers: { talkieWorkflow: { postMessage: (message: unknown) => messages.push(message) } } } };
  expect(embeddedTerminalEnabled()).toBe(false);
  expect(nativeMessage({ action: 'terminalLayout', visible: true })).toBe(false);
  expect(nativeMessage({ action: 'executeWorkflow', workflowId: 'workflow' })).toBe(true);
  expect(messages).toEqual([{ action: 'executeWorkflow', workflowId: 'workflow' }]);
  // A disabled slot must not install observers or even inspect layout.
  const slot = { getBoundingClientRect() { throw new Error('Unexpected terminal layout'); } } as unknown as HTMLElement;
  expect(() => trackTerminalSlot(slot, () => 'workflow')()).not.toThrow();
});

test('terminal bridge requires both native opt-in and a native handler', () => {
  globals.window = { __talkieEmbeddedTerminalEnabled: true };
  expect(embeddedTerminalEnabled()).toBe(false);
  const messages: unknown[] = [];
  globals.window = {
    __talkieEmbeddedTerminalEnabled: true,
    webkit: { messageHandlers: { talkieWorkflow: { postMessage: (message: unknown) => messages.push(message) } } },
  };
  expect(embeddedTerminalEnabled()).toBe(true);
  expect(nativeMessage({ action: 'terminalLayout', visible: true })).toBe(true);
  expect(messages).toHaveLength(1);
});

test('companion actions and presets omit terminal while opt-in retains it', () => {
  expect(workflowPanelActions().map(([id]) => id)).toEqual(['ide', 'test']);
  expect(workflowPanelActions(true).map(([id]) => id)).toContain('terminal');
  for (const preset of availableWorkspacePresets(false)) {
    expect(preset.layout.order).not.toContain('terminal');
    expect(preset.layout.hiddenPanelIds).not.toContain('terminal');
    expect(preset.description).not.toContain('Terminal');
  }
  expect(availableWorkspacePresets(true).find(preset => preset.id === 'debug')?.layout.order).toContain('terminal');
});

test('adapting an old terminal layout preserves its saved source and chooses a visible panel', () => {
  const source = { ...structuredClone(workspacePresets[2]!.layout), focusedPanelId: 'terminal' };
  const saved = JSON.stringify(source);
  const adapted = availableWorkspaceLayout(source, false);
  expect(adapted.focusedPanelId).toBe('ide');
  expect(adapted.order).not.toContain('terminal');
  expect(JSON.stringify(source)).toBe(saved);
  expect(availableWorkspaceLayout(source, true)).toEqual(source);
  const terminalOnly = availableWorkspaceLayout({
    ...source, arrangement: 'single', hiddenPanelIds: source.order.filter(id => id !== 'terminal'),
  }, false);
  expect(terminalOnly.focusedPanelId).toBe('ide');
  expect(terminalOnly.hiddenPanelIds).not.toContain('ide');
});
