import { afterEach, expect, test } from 'bun:test';
import { chmod, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { sendHeadless } from './message';

const originalExecutable = process.env.TALKIE_CLAUDE_BIN;
const temporaryDirectories: string[] = [];
afterEach(async () => {
  if (originalExecutable === undefined) delete process.env.TALKIE_CLAUDE_BIN;
  else process.env.TALKIE_CLAUDE_BIN = originalExecutable;
  await Promise.all(temporaryDirectories.splice(0).map(path => rm(path, { recursive: true, force: true })));
});

test('missing configured Claude CLI returns setup guidance without downloading a package', async () => {
  process.env.TALKIE_CLAUDE_BIN = '/nonexistent/talkie-test-claude';
  const result = await sendHeadless('synthetic-session', 'synthetic prompt');
  expect(result.success).toBe(false);
  expect(result.error).toContain('Install and authenticate it separately');
});

test('headless route uses the configured executable and preserves resume arguments', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'talkie-claude-test-'));
  temporaryDirectories.push(directory);
  const executable = join(directory, 'claude-fixture');
  const argsFile = join(directory, 'args.json');
  await writeFile(executable, `#!${process.execPath}\nawait Bun.write(${JSON.stringify(argsFile)}, JSON.stringify(process.argv.slice(2)));\nconsole.log(JSON.stringify({type:'assistant',message:{content:[{type:'text',text:'fixture reply'}]}}));\n`);
  await chmod(executable, 0o755);
  process.env.TALKIE_CLAUDE_BIN = executable;
  const result = await sendHeadless('synthetic-session', 'literal $prompt; no shell', directory);
  expect(result).toEqual({ success: true, response: 'fixture reply' });
  expect(await Bun.file(argsFile).json()).toEqual(['--resume', 'synthetic-session', '--print', '--output-format', 'stream-json', '--verbose', 'literal $prompt; no shell']);
});
