import type { AgentWorkspacePanelLayoutState } from 'hudsonkit/agent-workspace';

/** Starting points only: applying one never changes workflow content or runs it. */
export const workspacePresets: ReadonlyArray<{
  id: string;
  name: string;
  description: string;
  layout: AgentWorkspacePanelLayoutState;
}> = [
  {
    id: 'write', name: 'Write with an agent',
    description: 'Code and Chat side by side, with more room for code.',
    layout: {
      arrangement: 'columns', order: ['ide', 'chat', 'details', 'test', 'terminal'],
      hiddenPanelIds: ['details', 'test', 'terminal'], focusedPanelId: 'ide',
      columnSizes: [3, 2],
    },
  },
  {
    id: 'review', name: 'Review a result',
    description: 'Overview beside Test: compare the intent with the latest output.',
    layout: {
      arrangement: 'columns', order: ['details', 'test', 'ide', 'chat', 'terminal'],
      hiddenPanelIds: ['ide', 'chat', 'terminal'], focusedPanelId: 'test',
      columnSizes: [2, 3],
    },
  },
  {
    id: 'debug', name: 'Debug a workflow',
    description: 'Code and Chat above Test and Terminal in a four-panel grid.',
    layout: {
      arrangement: 'grid', order: ['ide', 'chat', 'test', 'terminal', 'details'],
      hiddenPanelIds: ['details'], focusedPanelId: 'ide',
      columnSizes: [3, 2], rowSizes: [3, 2],
    },
  },
];

/** Adapt the view without rewriting a saved layout from a terminal-enabled build. */
export function availableWorkspaceLayout(
  layout: AgentWorkspacePanelLayoutState,
  embeddedTerminalEnabled: boolean,
): AgentWorkspacePanelLayoutState {
  if (embeddedTerminalEnabled) return layout;
  const order = layout.order.filter(id => id !== 'terminal');
  const hiddenPanelIds = layout.hiddenPanelIds.filter(id => id !== 'terminal');
  const focusedPanelId = layout.focusedPanelId === 'terminal'
    ? order.find(id => !hiddenPanelIds.includes(id)) ?? order[0] ?? 'details'
    : layout.focusedPanelId;
  return {
    ...layout, order, focusedPanelId,
    hiddenPanelIds: layout.focusedPanelId === 'terminal'
      ? hiddenPanelIds.filter(id => id !== focusedPanelId)
      : hiddenPanelIds,
  };
}

export function availableWorkspacePresets(embeddedTerminalEnabled: boolean) {
  return workspacePresets.map(preset => ({
    ...preset,
    description: !embeddedTerminalEnabled && preset.id === 'debug'
      ? 'Code, Chat, and Test together in a grid.'
      : preset.description,
    layout: availableWorkspaceLayout(preset.layout, embeddedTerminalEnabled),
  }));
}
