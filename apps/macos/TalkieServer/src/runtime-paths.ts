import path from "node:path";

/**
 * `bun build --compile` serves the bundled sources from a virtual filesystem,
 * so `import.meta.dir` becomes `/$bunfs/root`. That path is readable only by
 * this process: anything handed to a spawned subprocess must resolve to a real
 * file on disk.
 */
export const isCompiledExecutable = import.meta.dir.startsWith("/$bunfs");

/**
 * Resolve a vendored script that a subprocess opens by path.
 *
 * A shipped build is told where its resources are, because the answer is a
 * property of the app bundle rather than of this process: loose scripts cannot
 * sit beside the executable in `Contents/Helpers`, which codesign treats as
 * nested code objects and refuses to seal. `sourceDir` is where the script
 * lives in a checkout.
 */
export function vendoredScriptPath(filename: string, sourceDir: string): string {
  const resourceDir = process.env.TALKIE_SERVER_RESOURCE_DIR?.trim();
  if (resourceDir) {
    return path.join(resourceDir, filename);
  }
  return isCompiledExecutable
    ? path.join(path.dirname(process.execPath), filename)
    : path.join(sourceDir, filename);
}
