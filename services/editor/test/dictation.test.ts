import { expect, test } from 'bun:test';
import { createDictationSession, type DictationEvent } from '../ui/dictation';

test('dictation accepts its draft only, appends once, and drops cancelled late transcription', () => {
  const messages: any[] = [], text: string[] = [];
  const session = createDictationSession({send: message => { messages.push(message); return true; }, update() {}, append: value => text.push(value), error() {}});
  session.start('workflow', 'chat');
  const event = {...messages[0], state:'recording'} as DictationEvent;
  session.receive({...event, conversationId:'other', state:'idle', text:'wrong'});
  expect(text).toEqual([]);
  session.receive(event); session.stop();
  expect(messages[1].action).toBe('dictationStop');
  session.cancel(); session.receive({...event,state:'idle',text:'late'});
  expect(text).toEqual([]);
  session.start('workflow', 'chat');
  const result = {...messages.at(-1),state:'idle',text:'  hello  '} as DictationEvent;
  session.receive(result); session.receive(result);
  expect(text).toEqual(['hello']);
});
