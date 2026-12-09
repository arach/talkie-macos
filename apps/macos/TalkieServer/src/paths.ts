/**
 * Central path configuration for TalkieBridge
 *
 * Uses ~/Library/Application Support/Talkie/Bridge/ for runtime data
 * Follows Talkie's convention of storing under the Talkie app support folder
 * Sensitive files (keys, configs) are hidden with dot prefix
 */

type PathEnvironment = Record<string, string | undefined>;
export type TalkiePathEnvironment = "production" | "staging" | "dev";

export function resolveTalkiePathEnvironment(
  environment: PathEnvironment = process.env,
): TalkiePathEnvironment {
  const requestedEnvironment = environment.TALKIE_ENV?.trim().toLowerCase();
  if (requestedEnvironment === "production") return "production";
  if (requestedEnvironment === "staging") return "staging";
  return "dev";
}

export function resolveTalkieAppSupportPath(
  environment: PathEnvironment = process.env,
): string {
  const configuredPath = environment.TALKIE_APP_SUPPORT_PATH?.trim();
  if (configuredPath) return configuredPath;

  const home = environment.HOME || "";
  const requestedEnvironment = resolveTalkiePathEnvironment(environment);
  const directoryName = requestedEnvironment === "production"
    ? "Talkie"
    : requestedEnvironment === "staging"
      ? "Talkie.staging"
      : "Talkie.dev";
  return `${home}/Library/Application Support/${directoryName}`;
}

export function resolveTalkieDocumentsPath(
  environment: PathEnvironment = process.env,
): string {
  const configuredPath = environment.TALKIE_DOCUMENTS_PATH?.trim();
  if (configuredPath) return configuredPath;

  const home = environment.HOME || "";
  const requestedEnvironment = resolveTalkiePathEnvironment(environment);
  const directoryName = requestedEnvironment === "production"
    ? "Talkie"
    : requestedEnvironment === "staging"
      ? "Talkie.staging"
      : "Talkie.dev";
  return `${home}/Documents/${directoryName}`;
}

export function resolveSessionCachePath(
  environment: PathEnvironment = process.env,
): string {
  const home = environment.HOME || "";
  if (resolveTalkiePathEnvironment(environment) === "production") {
    return `${home}/.talkie/cache`;
  }

  return `${resolveTalkieAppSupportPath(environment)}/Bridge/SessionCache`;
}

// Base directories - nested under Talkie's app support
export const TALKIE_ENVIRONMENT = resolveTalkiePathEnvironment();
export const TALKIE_APP_SUPPORT = resolveTalkieAppSupportPath();
export const TALKIE_DOCUMENTS = resolveTalkieDocumentsPath();
export const SESSION_CACHE_DIR = resolveSessionCachePath();
export const BRIDGE_DATA_DIR = `${TALKIE_APP_SUPPORT}/Bridge`;
export const TALKIE_SETTINGS_FILE = `${TALKIE_APP_SUPPORT}/settings/config.json`;
export const COMPANION_RUNTIME_SIGNAL_FILE = `${BRIDGE_DATA_DIR}/.config/companion-runtime.signal`;
export const LOCAL_BRIDGE_CLIENT_KEY_FILE = `${TALKIE_APP_SUPPORT}/LocalBridge/talkie-local-bridge-p256.json`;
export const MEMO_ATTACHMENTS_DIR = `${BRIDGE_DATA_DIR}/MemoAttachments`;
export const HYPER_SCAN_DIR = `${BRIDGE_DATA_DIR}/HyperScan`;
/// Transient subdirectory under HYPER_SCAN_DIR for ephemeral (non-retained) captures.
export const HYPER_SCAN_TRANSIENT_DIR = `${HYPER_SCAN_DIR}/.transient`;

// Hidden directories for sensitive data
export const KEYS_DIR = `${BRIDGE_DATA_DIR}/.keys`;
export const CONFIG_DIR = `${BRIDGE_DATA_DIR}/.config`;

// Files (sensitive ones hidden)
export const PID_FILE = `${BRIDGE_DATA_DIR}/bridge.pid`;
export const LOG_FILE = `${BRIDGE_DATA_DIR}/bridge.log`;
export const DEV_LOG_FILE = `${BRIDGE_DATA_DIR}/bridge.dev.log`;
export const DEVICES_FILE = `${CONFIG_DIR}/devices.json`;
export const MAPPINGS_FILE = `${CONFIG_DIR}/mappings.json`;
export const LOCAL_AUTH_TOKEN_FILE = `${CONFIG_DIR}/.local-auth-token`;
export const BRIDGE_SERVICE_MANIFEST_FILE = `${CONFIG_DIR}/bridge-service.json`;
export const SECURITY_EVENTS_FILE = `${CONFIG_DIR}/security-events.json`;
export const CODEX_TURN_JOBS_FILE = `${CONFIG_DIR}/.codex-turn-jobs.json`;
export const CODEX_TASK_CREATIONS_FILE = `${CONFIG_DIR}/.codex-task-creations.json`;
export const CODEX_APPROVAL_DECISIONS_DIR = `${CONFIG_DIR}/.codex-approval-decisions`;
export const CODEX_TURN_ATTACHMENTS_DIR = `${CONFIG_DIR}/.codex-turn-attachments`;

// Ensure directories exist
export async function ensureDirectories(): Promise<void> {
  const { chmod, mkdir } = await import("node:fs/promises");
  await mkdir(BRIDGE_DATA_DIR, { recursive: true, mode: 0o700 });
  await mkdir(MEMO_ATTACHMENTS_DIR, { recursive: true, mode: 0o700 });
  await mkdir(HYPER_SCAN_DIR, { recursive: true, mode: 0o700 });
  await mkdir(HYPER_SCAN_TRANSIENT_DIR, { recursive: true, mode: 0o700 });
  await mkdir(KEYS_DIR, { recursive: true, mode: 0o700 });
  await mkdir(CONFIG_DIR, { recursive: true, mode: 0o700 });
  await mkdir(CODEX_APPROVAL_DECISIONS_DIR, { recursive: true, mode: 0o700 });
  await mkdir(CODEX_TURN_ATTACHMENTS_DIR, { recursive: true, mode: 0o700 });
  await Promise.all([
    chmod(BRIDGE_DATA_DIR, 0o700),
    chmod(MEMO_ATTACHMENTS_DIR, 0o700),
    chmod(HYPER_SCAN_DIR, 0o700),
    chmod(HYPER_SCAN_TRANSIENT_DIR, 0o700),
    chmod(KEYS_DIR, 0o700),
    chmod(CONFIG_DIR, 0o700),
    chmod(CODEX_APPROVAL_DECISIONS_DIR, 0o700),
    chmod(CODEX_TURN_ATTACHMENTS_DIR, 0o700),
  ]);
}
