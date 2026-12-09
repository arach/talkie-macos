import { lstat, mkdir, realpath, rename, rm, writeFile } from "node:fs/promises";
import { dirname, isAbsolute, relative, resolve, sep } from "node:path";
import { HttpError } from "./errors.ts";

function isInside(root: string, candidate: string): boolean {
  const rel = relative(root, candidate);
  return rel === "" || (!rel.startsWith(`..${sep}`) && rel !== ".." && !isAbsolute(rel));
}

/** Resolve a relative path and reject lexical escapes and symlink traversal. */
export async function containedPath(root: string, relativePath: string): Promise<string> {
  if (!relativePath || relativePath.includes("\0") || isAbsolute(relativePath)) {
    throw new HttpError("invalid path", 400);
  }
  await mkdir(root, { recursive: true });
  const absoluteRoot = resolve(root);
  const target = resolve(absoluteRoot, relativePath);
  if (!isInside(absoluteRoot, target)) throw new HttpError("path escapes data root", 403);

  const realRoot = await realpath(absoluteRoot);
  const parts = relative(absoluteRoot, target).split(sep).filter(Boolean);
  let cursor = absoluteRoot;
  for (const part of parts) {
    cursor = resolve(cursor, part);
    const info = await lstat(cursor).catch((error: NodeJS.ErrnoException) => {
      if (error.code === "ENOENT") return null;
      throw error;
    });
    if (!info) break;
    if (info.isSymbolicLink()) throw new HttpError("symlinks are not allowed in data paths", 403);
    const resolved = await realpath(cursor);
    if (!isInside(realRoot, resolved)) throw new HttpError("path escapes data root", 403);
  }
  return target;
}

export async function atomicWrite(root: string, relativePath: string, content: string): Promise<void> {
  const target = await containedPath(root, relativePath);
  const parent = dirname(target);
  await mkdir(parent, { recursive: true });
  // Recheck after mkdir so a concurrent symlink swap cannot redirect the write.
  await containedPath(root, relativePath);
  const temporary = `${target}.${crypto.randomUUID()}.tmp`;
  try {
    await writeFile(temporary, content, { encoding: "utf8", mode: 0o600, flag: "wx" });
    await rename(temporary, target);
  } catch (error) {
    await rm(temporary, { force: true }).catch(() => {});
    throw error;
  }
}

export async function atomicJson(root: string, relativePath: string, value: unknown): Promise<void> {
  await atomicWrite(root, relativePath, `${JSON.stringify(value, null, 2)}\n`);
}
