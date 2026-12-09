import { randomUUID } from "node:crypto";
import { unlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Command } from "../gunshi-command";
import { getFormatOptions, output } from "../format";
import { serviceRequest, TalkieServiceError } from "../services";

export type TtsResponse = {
  ok: boolean;
  audioBase64?: string;
  durationHint?: number;
  voice?: string;
  error?: string;
};

export type SpeakResult = {
  ok: true;
  voice: string;
  bytes: number;
  played: boolean;
};

/**
 * Synthesize speech via TalkieServer POST /tts (OpenAI), optionally play through afplay.
 */
export async function speakText(opts: {
  text: string;
  voice?: string;
  play?: boolean;
  appSupportPath?: string;
}): Promise<SpeakResult> {
  const payload = await serviceRequest<TtsResponse>("gateway", "/tts", {
    method: "POST",
    appSupportPath: opts.appSupportPath,
    body: {
      text: opts.text,
      voice: opts.voice,
      provider: "openai",
    },
    timeoutMs: 60_000,
  });

  if (!payload.ok || !payload.audioBase64) {
    throw new Error(payload.error ?? "Talkie TTS did not return audio");
  }

  const audio = Buffer.from(payload.audioBase64, "base64");
  const played = opts.play !== false;
  if (played) {
    const path = join(tmpdir(), `talkie-tts-${randomUUID()}.mp3`);
    try {
      await writeFile(path, audio);
      const child = Bun.spawn(["/usr/bin/afplay", path], { stdout: "ignore", stderr: "pipe" });
      const exitCode = await child.exited;
      if (exitCode !== 0) throw new Error("Audio playback failed (afplay)");
    } finally {
      await unlink(path).catch(() => {});
    }
  }

  return {
    ok: true,
    voice: payload.voice ?? opts.voice ?? "echo",
    bytes: audio.byteLength,
    played,
  };
}

export function registerSpeakCommand(program: Command): void {
  program
    .command("speak <text>")
    .description("Speak text aloud via Talkie gateway TTS (OpenAI)")
    .option("--voice <id>", "OpenAI voice (alloy, echo, fable, onyx, nova, shimmer)")
    .action(async (text: string, opts: { voice?: string }, command: Command) => {
      const fmt = getFormatOptions(command.optsWithGlobals());
      try {
        const result = await speakText({ text, voice: opts.voice, play: true });
        if (fmt.json) {
          output(result, fmt);
        } else {
          console.log(`Spoke ${result.bytes} bytes (${result.voice})`);
        }
      } catch (error) {
        if (error instanceof TalkieServiceError) {
          if (fmt.json) output(error.toPayload(), fmt);
          else console.error(error.message);
          process.exitCode = 1;
          return;
        }
        throw error;
      }
    });
}
