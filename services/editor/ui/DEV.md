# Browser iteration

Run `bun run dev` from `services/editor/ui` while TalkieAgent is running. Open http://127.0.0.1:43129 with `?workflowId=<workspace UUID>`.

The preview serves repository UI assets and forwards authenticated API requests to the local editor service. For initial connection use the existing editor session token in the URL fragment (`#token=...`); the UI removes it from the address and retains it in session storage. Never commit or share token-bearing URLs. The proxy does not supply credentials.

CSS changes appear on refresh. TypeScript and HTML changes rebuild automatically; refresh after the terminal says the UI is ready. Assets receive a new URL per build to avoid stale browser caches. Restart after editing dev.ts. Override the preview port with TALKIE_UI_PORT and the local upstream with TALKIE_EDITOR_URL.

Chat, source editing, recording selection, and saved results use real local data. Native execution controls, terminals, dictation, and native window layout still require Talkie verification.
