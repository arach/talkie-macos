import { join } from "path";
import { getProjectRoot, type TalkieService } from "./services";

export type CanonicalServiceEntryPoint =
  | "build"
  | "build-restart"
  | "rebuild"
  | "rebuild-skip-build"
  | "start"
  | "restart"
  | "sync"
  | "bridge";

type CanonicalRunnerMode = "build-only" | "build-and-launch" | "launch-only";

const ENTRY_POINT_MODES: Record<CanonicalServiceEntryPoint, CanonicalRunnerMode> = {
  build: "build-only",
  "build-restart": "build-and-launch",
  rebuild: "build-and-launch",
  "rebuild-skip-build": "launch-only",
  start: "launch-only",
  restart: "launch-only",
  sync: "build-and-launch",
  bridge: "launch-only",
};

export interface CanonicalRunnerOptions {
  clean?: boolean;
  projectRoot?: string;
}

export interface CanonicalRunnerResult {
  success: boolean;
  duration: number;
  command: string[];
  error?: string;
}

export function usesCanonicalMacRunner(service: TalkieService): boolean {
  return service.canonicalMacRunnerProduct !== null;
}

/**
 * Resolve the one supported build/launch path for services with staged
 * companions. A null result means the service keeps the CLI's direct path.
 */
export function canonicalMacRunnerCommand(
  service: TalkieService,
  projectRoot: string,
  entryPoint: CanonicalServiceEntryPoint,
  options: Pick<CanonicalRunnerOptions, "clean"> = {}
): string[] | null {
  const product = service.canonicalMacRunnerProduct;
  if (!product) return null;

  const command = [join(projectRoot, "apps", "macos", "run.sh"), product];
  const mode = ENTRY_POINT_MODES[entryPoint];

  if (options.clean && mode !== "launch-only") {
    command.push("--clean");
  }

  if (mode === "build-only") {
    command.push("--no-launch");
  } else if (mode === "launch-only") {
    command.push("-e");
  }

  return command;
}

/**
 * Delegate a service operation to apps/macos/run.sh. That script owns stable
 * capture signatures, Recorder staging, active-recording preservation, and
 * launchd registration. Direct callers must use this before xcodebuild/open.
 */
export function runCanonicalServiceEntryPoint(
  service: TalkieService,
  entryPoint: CanonicalServiceEntryPoint,
  options: CanonicalRunnerOptions = {}
): CanonicalRunnerResult | null {
  const projectRoot = options.projectRoot ?? getProjectRoot();
  const command = canonicalMacRunnerCommand(
    service,
    projectRoot,
    entryPoint,
    options
  );
  if (!command) return null;

  const start = Date.now();

  try {
    const result = Bun.spawnSync(command, {
      cwd: projectRoot,
      stdout: "pipe",
      stderr: "pipe",
      timeout: 900_000,
    });
    const duration = Date.now() - start;

    if (result.exitCode === 0) {
      return { success: true, duration, command };
    }

    const combined = [result.stdout.toString(), result.stderr.toString()]
      .filter(Boolean)
      .join("\n")
      .trim();
    const summary = combined.split("\n").slice(-8).join("\n");
    return {
      success: false,
      duration,
      command,
      error: summary || `Canonical macOS runner exited with status ${result.exitCode}`,
    };
  } catch (error) {
    return {
      success: false,
      duration: Date.now() - start,
      command,
      error: error instanceof Error ? error.message : String(error),
    };
  }
}
