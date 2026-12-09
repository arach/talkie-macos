import assert from 'node:assert/strict';
import test from 'node:test';
import * as runtime from '../index.mjs';

test('public runtime retains every adapter used by the Talkie dispatcher', () => {
  for (const name of ['SessionRegistry', 'createCodexAdapter', 'createClaudeCodeAdapter', 'createOpencodeAdapter', 'createPiAdapter', 'createEchoAdapter']) {
    assert.equal(typeof runtime[name], 'function', name);
  }
});

test('real echo adapter streams a complete turn through the public registry', { timeout: 3000 }, async () => {
  const registry = new runtime.SessionRegistry({ adapters: { echo: runtime.createEchoAdapter } });
  const events = [];
  let complete;
  const completed = new Promise(resolve => { complete = resolve; });
  const unsubscribe = registry.onEvent(({ event }) => {
    events.push(event);
    if (event.event === 'turn:end') complete(event);
  });
  try {
    const session = await registry.createSession('echo', { sessionId: 'talkie-compatibility', options: { stepDelay: 0 } });
    registry.send({ sessionId: session.id, text: 'synthetic compatibility check' });
    assert.equal((await completed).status, 'completed');
    assert.ok(events.some(event => event.event === 'block:delta' && event.text === 'Echo: synthetic compatibility check'));
    const snapshot = registry.getSessionSnapshot(session.id);
    assert.ok(snapshot);
    assert.ok(registry.replay(session.id, 0).length > 0);
  } finally {
    unsubscribe();
    await registry.shutdown();
  }
});
