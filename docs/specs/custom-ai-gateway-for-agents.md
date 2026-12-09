# Defining a Custom AI Gateway for Talkie Agents

## Overview

Talkie allows users and autonomous agents to define and route inference requests through a **Custom AI Gateway**. Rather than binding directly to a single upstream provider (such as direct OpenAI, Anthropic, or Google APIs), an agent can configure a centralized gateway (e.g., [LiteLLM](https://github.com/BerriAI/litellm), [Cloudflare AI Gateway](https://developers.cloudflare.com/ai-gateway/), [OpenRouter](https://openrouter.ai), [Portkey](https://portkey.ai), or a custom internal proxy).

Using a custom AI gateway provides:
- **Unified routing & failover:** Automatically fallback from frontier models to cheaper or local models.
- **Dynamic model catalogs:** Allow agents to expose new or fine-tuned models without rebuilding the client apps.
- **Cost control & budget tiers:** Enforce spend limits, caching, and rate limiting per agent session.
- **Privacy & observability:** Intercept requests for audit logs, telemetry, or routing to local on-device models.

---

## Gateway Architecture in Talkie

Talkie interfaces with LLM gateways at three levels:

```
┌────────────────────────────────────────────────────────┐
│               Talkie Client Applications               │
│   (macOS App / iOS App / Workflow Engine / Bridge)     │
└──────────────────────────┬─────────────────────────────┘
                           │
                           ▼
┌────────────────────────────────────────────────────────┐
│           TalkieServer Unified Gateway Module          │
│   (apps/macos/TalkieServer/src/gateway/providers/)     │
│   - Handles protocol translation & streaming SSE       │
│   - Dispatches to OpenAI, Anthropic, Gemini, Groq,     │
│     and OpenRouter                                     │
└──────────────────────────┬─────────────────────────────┘
                           │
                           ▼
┌────────────────────────────────────────────────────────┐
│             Agent-Defined AI Gateway                   │
│   (e.g., LiteLLM, Cloudflare AI Gateway, Portkey)      │
│   - Standard OpenAI-compatible: /v1/chat/completions   │
│   - Model discovery: /v1/models                        │
└────────────────────────────────────────────────────────┘
```

---

## How Agents Define and Configure a Custom AI Gateway

### 1. Declarative Settings via `config.json`

Autonomous agents configuring Talkie on macOS can write declaratively to the user's settings file without touching the GUI:

- **Canonical File:** `~/Library/Application Support/Talkie/settings/config.json`
- **Managed Store:** `apps/macos/Talkie/Services/TalkieSettingsConfigurationStore.swift`

To set or update the AI Gateway endpoint and credentials:

```json
{
  "bridge": {
    "enabled": true,
    "aiGateway": {
      "enabled": true,
      "baseURL": "http://127.0.0.1:4000/v1",
      "apiKey": "sk-gateway-secret-token",
      "providerStyle": "openAICompatible",
      "defaultModel": "gpt-5.6-sol",
      "headers": {
        "X-Agent-ID": "talkie-autonomous-worker",
        "X-Gateway-Route": "primary-pool"
      }
    }
  }
}
```

When updated, Talkie reloads the configuration automatically.

---

### 2. Registering Custom Models in `LLMConfig.json`

To expose custom models or cost-tiered aliases through the Talkie UI model picker and workflow builder, edit:

- **Config Path:** `apps/macos/Talkie/Resources/LLMConfig.json`

```json
{
  "providers": {
    "custom_gateway": {
      "id": "custom_gateway",
      "name": "Internal AI Gateway",
      "defaultModel": "custom/gpt-5.6-sol",
      "models": [
        {
          "id": "custom/gpt-5.6-sol",
          "displayName": "GPT-5.6 Sol (Routed)",
          "description": "Primary high-capability reasoning model",
          "recommended": true,
          "workflowCostTier": "capable"
        },
        {
          "id": "custom/fast-worker",
          "displayName": "Fast Worker (Local vLLM)",
          "description": "Zero-cost local worker for high-volume summarization",
          "recommended": true,
          "workflowCostTier": "budget"
        }
      ]
    }
  },
  "preferredProviderOrder": ["custom_gateway", "openai", "anthropic", "gemini", "groq", "openrouter"]
}
```

---

### 3. Setting Up an Agent-Managed Local Gateway (LiteLLM Example)

Agents running automated environments can launch a self-hosted LiteLLM instance acting as the gateway for Talkie.

#### Step 1: Create a `gateway-config.yaml`

```yaml
model_list:
  - model_name: gpt-5.6-sol
    litellm_params:
      model: openai/gpt-5.6-sol
      api_key: os.environ/OPENAI_API_KEY
  - model_name: claude-fable-5-1
    litellm_params:
      model: anthropic/claude-fable-5-1
      api_key: os.environ/ANTHROPIC_API_KEY
  - model_name: local-llama
    litellm_params:
      model: openai/llama-3.3-70b-versatile
      api_base: https://api.groq.com/openai/v1
      api_key: os.environ/GROQ_API_KEY

litellm_settings:
  drop_params: true
  set_verbose: false
```

#### Step 2: Run the Gateway

```bash
pip install litellm
litellm --config gateway-config.yaml --port 4000 --host 127.0.0.1
```

#### Step 3: Direct Talkie to the Local Gateway

Store the gateway key in macOS Keychain or Talkie Settings:
```bash
defaults write to.talkie.Talkie openrouter_api_key "sk-gateway-secret"
```
Or point `ServerProvider` / `OpenRouterProvider` baseURL to `http://127.0.0.1:4000/v1`.

---

### 4. Dynamic Model Discovery via OpenRouter & Gateway Protocols

Talkie supports dynamic model discovery:
1. When configuring an OpenAI-compatible gateway (or OpenRouter), Talkie queries:
   ```http
   GET {baseURL}/models
   Authorization: Bearer {apiKey}
   ```
2. The response returns the live inventory of supported models:
   ```json
   {
     "data": [
       {
         "id": "openai/gpt-5.6-sol",
         "name": "OpenAI: GPT-5.6 Sol",
         "context_length": 1050000
       }
     ]
   }
   ```
3. Models are cached locally for 24 hours (`UserDefaults` key `TalkieKit_OpenRouter_CachedModels` on macOS, `Talkie_OpenRouter_CachedModels` on iOS) and auto-refreshed, enabling agents to dynamically provision new endpoints without code changes.

---

## Security & Best Practices

- **Loopback Binding:** Self-hosted gateways running locally should bind exclusively to `127.0.0.1` rather than `0.0.0.0`.
- **Credential Storage:** Gateway API keys are resolved via `TalkieProviderCredentials`, preferring the secure macOS Keychain account with plaintext fallback pruned automatically.
- **Attribution Headers:** Pass `HTTP-Referer: https://talkie.to` and `X-Title: Talkie` so upstream gateways (like OpenRouter or Cloudflare) maintain correct app attribution and routing profiles.
