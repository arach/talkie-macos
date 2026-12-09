#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."

# FluidAudio/WhisperKit must not return to Talkie's inference targets. Migration
# metadata for old installation folders is allowed, never model compilation.
if rg -n 'import (FluidAudio|WhisperKit)|AsrModels\.|AsrManager\(|SlidingWindowAsrManager\(|SFSpeechRecognizer\(|AVSpeechSynthesizer\(|AVSpeechSynthesisVoice[.(]' \
  apps/macos --glob '*.swift'; then
  echo 'Talkie must delegate speech inference/generation to Vox.' >&2
  exit 1
fi
if rg -n 'FluidAudio|WhisperKit' apps/macos/TalkieEngineCore/Package.swift; then
  echo 'TalkieEngineCore must use Vox for native ASR.' >&2
  exit 1
fi
if rg -n 'name: "(VoxEngine|HudsonSpeechEngine)"' apps/macos/TalkieKit/Package.swift; then
  echo 'TalkieKit must use the model-free VoxClient. VoxEngine belongs in TalkieEngineCore.' >&2
  exit 1
fi
if rg -n 'api\.openai\.com/v1/audio/speech|api\.elevenlabs\.io/v1/text-to-speech' \
  apps/macos/Talkie/Services apps/macos/TalkieAgent/TalkieAgent --glob '*.swift'; then
  echo 'TTS provider calls belong to Vox, not the app.' >&2
  exit 1
fi
# Meeting diarization must use the same shared host, not a second vendor stack.
if rg -n 'URLSession|URLRequest|api\.elevenlabs\.io|api\.deepgram\.com' \
  apps/macos/TalkieKit/Sources/TalkieKit/Meeting/Annotation --glob '*.swift'; then
  echo 'Meeting speech annotation uploads and vendor parsing belong to Vox.' >&2
  exit 1
fi
printf 'Vox speech boundary: embedded Vox ASR in TalkieEngineCore, shared client for TTS and annotation.\n'
