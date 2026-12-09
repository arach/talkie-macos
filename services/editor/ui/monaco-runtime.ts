import * as monaco from 'monaco-editor';
import { typescript as ts } from 'monaco-editor';
self.MonacoEnvironment = { getWorker: (_: string, label: string) => new Worker(
  label === 'typescript' || label === 'javascript' ? '/ts.worker.js' : '/editor.worker.js', { type: 'module' }) };
ts.typescriptDefaults.setCompilerOptions({ target: ts.ScriptTarget.ESNext, module: ts.ModuleKind.ESNext, strict: true, allowNonTsExtensions: true });
ts.typescriptDefaults.addExtraLib(`interface Recording { id: string; title?: string; text?: string; transcription?: string; [key: string]: unknown }
interface AnalysisAPI { analyze(instruction: string): Promise<{ content: string; providerId: string; providerName: string; modelId: string }>; recording: Recording; log(...values: unknown[]): void; talkie: { getRecording(id?: string): Promise<Recording>; callTool(name: string, input: Record<string, unknown>): Promise<unknown> } }`, 'file:///analysis-api.d.ts');

export { monaco };
