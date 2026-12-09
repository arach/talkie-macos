import './file-tree.css';

/** Persistent folder expansion; callers retain ownership of files and editor buffers. */
export function createFileTree(onSelect: (path: string) => void) {
  const element = document.createElement('div');
  element.className = 'workflow-file-tree';
  element.setAttribute('role', 'tree');
  element.setAttribute('aria-label', 'Project files');
  const collapsed = new Set<string>();
  let paths: string[] = [], current = '', disabled = false, focused = '';
  type Entry = { path: string; folder: boolean; depth: number; parent: string };
  let visible: Entry[] = [];

  function render(restoreFocus = false) {
    const entries = new Map<string, Entry>();
    for (const path of paths) {
      const parts = path.split('/');
      parts.forEach((_, index) => {
        const key = parts.slice(0, index + 1).join('/');
        entries.set(key, { path: key, folder: index < parts.length - 1, depth: index, parent: parts.slice(0, index).join('/') });
      });
    }
    visible = [];
    function visit(parent: string) {
      const children = [...entries.values()].filter(entry => entry.parent === parent)
        .sort((a, b) => Number(b.folder) - Number(a.folder) || a.path.localeCompare(b.path, undefined, { numeric: true }));
      for (const entry of children) {
        visible.push(entry);
        if (entry.folder && !collapsed.has(entry.path)) visit(entry.path);
      }
    }
    visit('');
    if (!visible.some(entry => entry.path === focused)) focused = visible.find(entry => entry.path === current)?.path ?? visible[0]?.path ?? '';
    element.setAttribute('aria-disabled', String(disabled));
    element.replaceChildren(...visible.map(entry => {
      const row = document.createElement('div');
      row.className = 'workflow-file-tree__row';
      row.setAttribute('role', 'treeitem');
      row.setAttribute('aria-level', String(entry.depth + 1));
      const siblings = visible.filter(item => item.parent === entry.parent);
      row.setAttribute('aria-posinset', String(siblings.indexOf(entry) + 1));
      row.setAttribute('aria-setsize', String(siblings.length));
      row.setAttribute('aria-disabled', String(disabled));
      row.setAttribute('aria-selected', String(!entry.folder && entry.path === current));
      if (entry.folder) row.setAttribute('aria-expanded', String(!collapsed.has(entry.path)));
      row.tabIndex = !disabled && entry.path === focused ? 0 : -1;
      row.dataset.path = entry.path;
      row.style.setProperty('--file-depth', String(entry.depth));
      row.title = entry.path;
      const icon = document.createElement('span');
      icon.className = 'workflow-file-tree__icon';
      icon.setAttribute('aria-hidden', 'true');
      const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
      svg.setAttribute('viewBox', '0 0 16 16');
      svg.setAttribute('width', '14'); svg.setAttribute('height', '14');
      svg.setAttribute('fill', 'none'); svg.setAttribute('stroke', 'currentColor');
      svg.setAttribute('stroke-width', '1.25'); svg.setAttribute('stroke-linecap', 'round');
      svg.setAttribute('stroke-linejoin', 'round');
      const shape = document.createElementNS('http://www.w3.org/2000/svg', 'path');
      shape.setAttribute('d', entry.folder
        ? collapsed.has(entry.path) ? 'M6 4.5 9.5 8 6 11.5' : 'M4.5 6 8 9.5 11.5 6'
        : 'M9.5 2.5H4v11h8V5L9.5 2.5ZM9 2.5V6h3');
      svg.append(shape); icon.append(svg);
      const label = document.createElement('span');
      label.className = 'workflow-file-tree__label';
      label.textContent = entry.path.split('/').at(-1) ?? entry.path;
      row.append(icon, label);
      row.onfocus = () => { focused = entry.path; for (const item of element.querySelectorAll<HTMLElement>('[role=treeitem]')) item.tabIndex = item === row ? 0 : -1; };
      row.onclick = () => { if (disabled) return; focused = entry.path; row.focus(); activate(entry); };
      return row;
    }));
    if (restoreFocus) focus(focused);
  }
  function focus(path: string) {
    focused = path;
    const row = [...element.querySelectorAll<HTMLElement>('[role=treeitem]')].find(item => item.dataset.path === path);
    row?.focus();
  }
  function activate(entry: Entry) {
    if (entry.folder) { if (collapsed.has(entry.path)) collapsed.delete(entry.path); else collapsed.add(entry.path); render(true); }
    else onSelect(entry.path);
  }
  element.addEventListener('keydown', event => {
    if (disabled) return;
    const index = visible.findIndex(entry => entry.path === focused), entry = visible[index];
    if (!entry) return;
    switch (event.key) {
      case 'ArrowDown': focus(visible[Math.min(index + 1, visible.length - 1)].path); break;
      case 'ArrowUp': focus(visible[Math.max(index - 1, 0)].path); break;
      case 'Home': focus(visible[0].path); break;
      case 'End': focus(visible.at(-1)!.path); break;
      case 'ArrowRight':
        if (entry.folder && collapsed.has(entry.path)) { collapsed.delete(entry.path); render(true); }
        else if (entry.folder && visible[index + 1]?.parent === entry.path) focus(visible[index + 1].path);
        break;
      case 'ArrowLeft':
        if (entry.folder && !collapsed.has(entry.path)) { collapsed.add(entry.path); render(true); }
        else if (entry.parent) focus(entry.parent);
        break;
      case 'Enter': case ' ': activate(entry); break;
      default: return;
    }
    event.preventDefault();
  });
  return { element, update(nextPaths: Array<string | { path: string }>, currentFile: string, isDisabled = false) {
    const next = [...new Set(nextPaths.map(item => typeof item === 'string' ? item : item.path))].sort();
    if (currentFile !== current) {
      focused = currentFile;
      const parts = currentFile.split('/');
      for (let index = 1; index < parts.length; index++) collapsed.delete(parts.slice(0, index).join('/'));
    }
    if (JSON.stringify(next) === JSON.stringify(paths) && current === currentFile && disabled === isDisabled) return;
    const hadFocus = element.contains(document.activeElement);
    paths = next; current = currentFile; disabled = isDisabled;
    render(hadFocus && !disabled);
  } };
}
