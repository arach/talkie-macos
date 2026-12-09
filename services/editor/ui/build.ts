import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { mkdir, rm, copyFile, readFile, writeFile } from 'node:fs/promises';
const directory = fileURLToPath(new URL('.', import.meta.url));
const output = join(directory, 'dist');
await rm(output, { recursive: true, force: true });
await mkdir(output, { recursive: true });
// Keep the WEB model list aligned with TalkieAgent's existing native catalog.
const nativeCatalog = await readFile(new URL('../../../apps/macos/TalkieAgent/TalkieAgent/Views/Home/AgentHomeRuntimePicker.swift', import.meta.url), 'utf8');
const models: Record<string, {value:string;label:string}[]> = {};
for (const harness of ['codex','claude-code']) {
  const block = nativeCatalog.split(`case "${harness}":`)[1]?.split(']')[0] ?? '';
  models[harness] = [...block.matchAll(/\.init\(value: "([^"]+)", label: "([^"]+)"/g)].map(match => ({value:match[1]!,label:match[2]!}));
}
// Astra was verified through the live runtime during this integration.
if (!models.codex!.some(model => model.value === 'gpt-6-astra')) models.codex!.unshift({value:'gpt-6-astra',label:'GPT-6 Astra'});
await writeFile(join(directory,'runtime-models.json'), JSON.stringify(models,null,2)+'\n');
for (const entry of ['main.ts', 'node_modules/monaco-editor/esm/vs/editor/editor.worker.js', 'node_modules/monaco-editor/esm/vs/language/typescript/ts.worker.js']) {
  const result = await Bun.build({ entrypoints: [join(directory,entry)], outdir: output, target: 'browser', format: 'esm', splitting: entry === 'main.ts', minify: true, naming: '[name].[ext]' });
  if (!result.success) throw new AggregateError(result.logs, `Build failed: ${entry}`);
}
await copyFile(join(directory,'index.html'), join(output,'index.html'));
await copyFile(join(directory,'style.css'), join(output,'style.css'));
// Cormorant and JetBrains are bundled in the app, but ATSApplicationFontsPath
// registers them per-process and WKWebView renders out of process — so the web
// surface has to serve its own copies or silently fall back to Georgia and SF Mono.
const fontSource = new URL('../../../apps/macos/TalkieKit/Sources/TalkieKit/Resources/Fonts/', import.meta.url);
await mkdir(join(output,'fonts'), { recursive: true });
for (const face of ['CormorantGaramond-Regular.ttf', 'CormorantGaramond-Medium.ttf', 'JetBrainsMono-Regular.ttf', 'JetBrainsMono-SemiBold.ttf', 'JetBrainsMono-Medium.ttf']) {
  await copyFile(fileURLToPath(new URL(face, fontSource)), join(output,'fonts',face));
}
