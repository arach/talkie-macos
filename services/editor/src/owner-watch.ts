export interface OwnerWatch {
  stop(): void;
}

interface OwnerWatchOptions {
  ownerPid: number;
  ownerStartedAt: string;
  onOwnerLost: () => void | Promise<void>;
  intervalMs?: number;
  readStartedAt?: (pid: number) => Promise<string | null>;
}

export function createOwnerWatch(options: OwnerWatchOptions): OwnerWatch {
  const expected = normalizeStartTime(options.ownerStartedAt);
  if (!Number.isSafeInteger(options.ownerPid) || options.ownerPid <= 1 || !expected) {
    throw new Error("TALKIE_EDITOR_OWNER_PID and TALKIE_EDITOR_OWNER_STARTED_AT must identify the supervising process");
  }
  let stopped = false;
  let checking = false;
  const check = async () => {
    if (stopped || checking) return;
    checking = true;
    try {
      const actual = process.ppid === options.ownerPid
        ? await (options.readStartedAt ?? readProcessStartedAt)(options.ownerPid)
        : null;
      if (!actual || normalizeStartTime(actual) !== expected) {
        stopped = true;
        clearInterval(timer);
        await options.onOwnerLost();
      }
    } finally {
      checking = false;
    }
  };
  const timer = setInterval(() => void check(), options.intervalMs ?? 500);
  void check();
  return { stop() { stopped = true; clearInterval(timer); } };
}

async function readProcessStartedAt(pid: number): Promise<string | null> {
  try {
    const child = Bun.spawn(["ps", "-p", String(pid), "-o", "lstart="], {
      stdout: "pipe",
      stderr: "ignore",
    });
    const output = await new Response(child.stdout).text();
    return await child.exited === 0 ? output.trim() || null : null;
  } catch { return null; }
}

function normalizeStartTime(value: string): string {
  return value.trim().replace(/\s+/g, " ");
}
