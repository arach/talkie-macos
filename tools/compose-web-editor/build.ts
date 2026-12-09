import { resolve } from "node:path";

// Build uses the tracked frozen runtime. Tests own their pinned dev dependencies
// in this directory; neither build nor tests require an untracked Studio checkout.
export const root = resolve(import.meta.dir, "../..");
export async function buildEditor(outfile = resolve(root, "apps/macos/TalkieKit/Sources/TalkieKit/Resources/ComposeWebEditor/editor.js")) {
  const result = await Bun.build({
    entrypoints: [resolve(import.meta.dir, "editor.js")],
    target: "browser", format: "iife", minify: true,
    plugins: [{ name: "frozen-editor-runtime", setup(build) {
      // Preserve the exact library runtime already shipped, not whatever newer
      // CodeMirror versions happen to be installed in the Studio.
      build.onResolve({ filter: /^(@codemirror|@lezer)\// }, () => ({ path: resolve(import.meta.dir, "vendor/codemirror.js") }));
    }}],
  });
  if (!result.success) throw new AggregateError(result.logs, "Compose editor build failed");
  await Bun.write(outfile, result.outputs[0]);
}
if (import.meta.main) await buildEditor();
