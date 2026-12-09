import { log } from "../../log";
import { readProviderAPIKey } from "../../talkie/settings";
import type { Provider, InferenceRequest, InferenceResponse } from "./types";

const OPENROUTER_API_URL = "https://openrouter.ai/api/v1";

interface OpenRouterChatResponse {
  choices: Array<{
    message?: {
      content?: string;
    };
    finish_reason?: string;
  }>;
  usage?: {
    prompt_tokens?: number;
    completion_tokens?: number;
  };
}

interface OpenRouterModelsResponse {
  data: Array<{
    id: string;
    name?: string;
  }>;
}

export class OpenRouterProvider implements Provider {
  name = "openrouter";
  private cachedModels: string[] = [];
  private lastFetchTime = 0;

  async inference(request: InferenceRequest): Promise<InferenceResponse> {
    const apiKey = this.apiKey;

    const payload = {
      model: request.model,
      messages: request.messages,
      temperature: request.temperature ?? 0.7,
      max_tokens: request.maxTokens ?? 2048,
      stream: false,
    };

    log.info(`OpenRouter: ${request.model} (${request.messages.length} messages)`);

    const headers: Record<string, string> = {
      "Content-Type": "application/json",
      "HTTP-Referer": "https://talkie.to",
      "X-Title": "Talkie",
    };

    if (apiKey) {
      headers["Authorization"] = `Bearer ${apiKey}`;
    }

    const response = await fetch(`${OPENROUTER_API_URL}/chat/completions`, {
      method: "POST",
      headers,
      body: JSON.stringify(payload),
    });

    if (!response.ok) {
      const errorText = await response.text();
      log.error(`OpenRouter error: ${response.status} ${errorText}`);
      throw new Error(`OpenRouter API error: ${response.status}`);
    }

    const data = (await response.json()) as OpenRouterChatResponse;
    const content = data.choices?.[0]?.message?.content?.trim() || "";
    if (!content) {
      throw new Error("OpenRouter returned no text");
    }

    return {
      provider: this.name,
      model: request.model,
      content,
      usage: data.usage
        ? {
            inputTokens: data.usage.prompt_tokens ?? 0,
            outputTokens: data.usage.completion_tokens ?? 0,
          }
        : undefined,
      finishReason: data.choices?.[0]?.finish_reason,
    };
  }

  async listModels(): Promise<string[]> {
    const now = Date.now();
    if (this.cachedModels.length > 0 && now - this.lastFetchTime < 24 * 60 * 60 * 1000) {
      return this.cachedModels;
    }

    try {
      const headers: Record<string, string> = {
        "HTTP-Referer": "https://talkie.to",
        "X-Title": "Talkie",
      };
      if (this.apiKey) {
        headers["Authorization"] = `Bearer ${this.apiKey}`;
      }

      const res = await fetch(`${OPENROUTER_API_URL}/models`, { headers });
      if (res.ok) {
        const body = (await res.json()) as OpenRouterModelsResponse;
        this.cachedModels = body.data.map((m) => m.id);
        this.lastFetchTime = now;
        return this.cachedModels;
      }
    } catch (err) {
      log.warn(`Failed to dynamically fetch OpenRouter models: ${err}`);
    }

    return [
      "deepseek/deepseek-v4",
      "google/gemini-3.8-flash",
      "zhipu/glm-5",
      "x-ai/grok-4",
      "meta-llama/llama-4-70b-instruct",
      "openai/gpt-5.6-sol",
      "openai/gpt-5.6-terra",
      "openai/gpt-5.6-luna",
      "anthropic/claude-fable-5-1",
      "anthropic/claude-sonnet-5",
      "google/gemini-2.5-flash",
      "meta-llama/llama-3.3-70b-instruct",
    ];
  }

  private get apiKey(): string {
    const key = process.env.OPENROUTER_API_KEY || readProviderAPIKey("openrouter") || "";
    if (!key) {
      log.warn("OpenRouter API key not configured for TalkieServer");
    }
    return key;
  }
}
