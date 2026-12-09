import { existsSync } from "node:fs";
import { resolveTalkieAppSupportPath } from "../paths";

const DEFAULT_COMPOSE_PROMPT =
  "You are helping edit transcribed speech. Apply the user's instruction to transform the text.\n" +
  "Return only the transformed text, nothing else. Preserve the original meaning unless asked otherwise.";

type ComposeSettingsFile = {
  compose?: {
    providerId?: string | null;
    modelId?: string | null;
    assistantPrompt?: string | null;
  };
};

export type TalkieComposeProviderId =
  | "openai"
  | "anthropic"
  | "gemini"
  | "groq"
  | "openrouter"
  | "apple-local";

export type InferenceProviderId =
  | "openai"
  | "anthropic"
  | "google"
  | "groq"
  | "openrouter";

export interface ComposeSettingsSnapshot {
  configPath: string | null;
  providerId?: string;
  modelId?: string;
  assistantPrompt: string;
}

export function talkieProviderToInferenceProvider(
  providerId: string | null | undefined
): InferenceProviderId | null {
  switch ((providerId || "").trim()) {
    case "openai":
      return "openai";
    case "anthropic":
      return "anthropic";
    case "gemini":
      return "google";
    case "groq":
      return "groq";
    case "openrouter":
      return "openrouter";
    default:
      return null;
  }
}

export function inferenceProviderToTalkieProvider(
  providerId: InferenceProviderId
): Exclude<TalkieComposeProviderId, "apple-local"> {
  switch (providerId) {
    case "google":
      return "gemini";
    case "openai":
    case "anthropic":
    case "groq":
    case "openrouter":
      return providerId;
  }
}

export function providerDisplayName(
  providerId: TalkieComposeProviderId | "google"
): string {
  switch (providerId) {
    case "openai":
      return "OpenAI";
    case "anthropic":
      return "Anthropic";
    case "gemini":
    case "google":
      return "Google Gemini";
    case "groq":
      return "Groq";
    case "openrouter":
      return "OpenRouter";
    case "apple-local":
      return "Apple Intelligence";
  }
}

export function defaultModelForProvider(
  providerId: InferenceProviderId
): string {
  switch (providerId) {
    case "openai":
      return "gpt-5.6-sol";
    case "anthropic":
      return "claude-sonnet-5";
    case "google":
      return "gemini-3.8-flash";
    case "groq":
      return "llama-4-70b-versatile";
    case "openrouter":
      return "deepseek/deepseek-v4";
  }
}

export async function loadComposeSettings(): Promise<ComposeSettingsSnapshot> {
  const configPath = resolveSettingsConfigPath();
  if (!configPath) {
    return {
      configPath: null,
      assistantPrompt: DEFAULT_COMPOSE_PROMPT,
    };
  }

  try {
    const raw = await Bun.file(configPath).text();
    const parsed = JSON.parse(raw) as ComposeSettingsFile;
    const assistantPrompt = parsed.compose?.assistantPrompt?.trim();
    const providerId = parsed.compose?.providerId?.trim() || undefined;
    const modelId = parsed.compose?.modelId?.trim() || undefined;

    return {
      configPath,
      providerId,
      modelId,
      assistantPrompt:
        assistantPrompt && assistantPrompt.length > 0
          ? assistantPrompt
          : DEFAULT_COMPOSE_PROMPT,
    };
  } catch {
    return {
      configPath,
      assistantPrompt: DEFAULT_COMPOSE_PROMPT,
    };
  }
}

/**
 * TLK-039 B9: shared Keychain first, plaintext mirror second, env last.
 *
 * The `to.talkie.app.shared*` UserDefaults suite is plaintext and the spec
 * excludes cloud credentials from it. Talkie now writes provider keys only to
 * the shared Keychain item (service `to.talkie.shared`, account
 * `<provider>_api_key`) and removes the mirrored plaintext entry once that item
 * is verified. The `defaults` read stays as a transitional fallback so a machine
 * that has not yet been through a Talkie launch keeps working — same ordering as
 * `TalkieProviderCredentials` on the Swift side.
 */
export function readProviderAPIKey(
  providerId: InferenceProviderId
): string | null {
  const settingsKey = providerSettingsKey(providerId);
  const suite = resolveSharedSettingsSuite();
  return (
    readSharedKeychainValue(settingsKey) ??
    readDefaultsValue(suite, settingsKey) ??
    readProviderEnvValue(providerId)
  );
}

type SettingsEnvironment = Record<string, string | undefined>;

export function resolveSharedSettingsSuite(
  environment: SettingsEnvironment = process.env,
): string {
  const explicitSuite = environment.TALKIE_SHARED_SETTINGS_SUITE?.trim();
  if (explicitSuite) return explicitSuite;

  switch (environment.TALKIE_ENV?.trim().toLowerCase()) {
    case "production":
      return "to.talkie.app.shared";
    case "staging":
      return "to.talkie.app.shared.staging";
    default:
      return "to.talkie.app.shared.dev";
  }
}

export function resolveSettingsConfigPath(
  environment: SettingsEnvironment = process.env,
  fileExists: (path: string) => boolean = existsSync,
): string | null {
  const explicitPath = environment.TALKIE_SETTINGS_CONFIG_PATH?.trim();
  if (explicitPath) return fileExists(explicitPath) ? explicitPath : null;

  const defaultPath = `${resolveTalkieAppSupportPath(environment)}/settings/config.json`;
  return fileExists(defaultPath) ? defaultPath : null;
}

function providerSettingsKey(
  providerId: InferenceProviderId
): string {
  switch (providerId) {
    case "openai":
      return "openai_api_key";
    case "anthropic":
      return "anthropic_api_key";
    case "google":
      return "gemini_api_key";
    case "groq":
      return "groq_api_key";
    case "openrouter":
      return "openrouter_api_key";
  }
}

/**
 * Service name of the shared Keychain item Talkie writes provider credentials
 * to (`TalkieSharedKeychain`). Mirrors `TalkieEnvironment.keychainServiceName`,
 * which only distinguishes production from dev.
 */
export function resolveSharedKeychainService(
  environment: SettingsEnvironment = process.env,
): string {
  const explicit = environment.TALKIE_SHARED_KEYCHAIN_SERVICE?.trim();
  if (explicit) return explicit;
  return environment.TALKIE_ENV?.trim().toLowerCase() === "production"
    ? "to.talkie.shared"
    : "to.talkie.shared.dev";
}

/**
 * Read one credential out of the shared Keychain item.
 *
 * Bounded by a timeout: the item is created by Talkie.app, so a first read from
 * another process can raise the macOS keychain ACL prompt. Timing out returns
 * null and the caller falls through to the transitional plaintext mirror rather
 * than hanging a background server.
 */
/**
 * The shared-Keychain credential TalkieAgent's supervisor handed this process
 * at spawn, if any.
 *
 * The supervisor resolves the shared Keychain in process (it reads the item
 * silently) and injects each present credential as TALKIE_KEYCHAIN_<ACCOUNT>.
 * Preferring the handoff keeps the keychain-first ordering — it is the same
 * value — while skipping the `security` CLI, whose fresh process would raise
 * the login-keychain ACL prompt on every server restart.
 */
export function handedOverKeychainValue(
  account: string,
  environment: SettingsEnvironment = process.env,
): string | null {
  const value = environment[`TALKIE_KEYCHAIN_${account.toUpperCase()}`]?.trim();
  return value ? value : null;
}

function readSharedKeychainValue(
  account: string,
  environment: SettingsEnvironment = process.env,
): string | null {
  const handedOver = handedOverKeychainValue(account, environment);
  if (handedOver) return handedOver;

  const service = resolveSharedKeychainService(environment);
  const result = Bun.spawnSync(
    ["security", "find-generic-password", "-s", service, "-a", account, "-w"],
    { stdout: "pipe", stderr: "pipe", timeout: 5_000 },
  );

  if (result.exitCode !== 0) {
    return null;
  }

  const value = result.stdout.toString().trim();
  return value.length > 0 ? value : null;
}

function readDefaultsValue(suite: string, key: string): string | null {
  const result = Bun.spawnSync(["defaults", "read", suite, key], {
    stdout: "pipe",
    stderr: "pipe",
  });

  if (result.exitCode !== 0) {
    return null;
  }

  const value = result.stdout.toString().trim();
  return value.length > 0 ? value : null;
}

function readProviderEnvValue(
  providerId: InferenceProviderId
): string | null {
  const keys = providerEnvKeys(providerId);

  for (const key of keys) {
    const value = process.env[key]?.trim();
    if (value) {
      return value;
    }
  }

  return null;
}

function providerEnvKeys(
  providerId: InferenceProviderId
): string[] {
  switch (providerId) {
    case "openai":
      return ["OPENAI_API_KEY", "OPENAI_KEY"];
    case "anthropic":
      return ["ANTHROPIC_API_KEY", "ANTHROPIC_KEY"];
    case "google":
      return ["GEMINI_API_KEY", "GOOGLE_API_KEY", "GEMINI_KEY", "GOOGLE_KEY"];
    case "groq":
      return ["GROQ_API_KEY", "GROQ_KEY"];
    case "openrouter":
      return ["OPENROUTER_API_KEY", "OPENROUTER_KEY"];
  }
}
