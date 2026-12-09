# Local library data

The macOS app uses GRDB repositories for its local library. Database migrations
live in `Database/DatabaseManager.swift`; models and repository APIs define the
persisted contract. Files such as audio and captured media are managed alongside
the library.

Preserve migration names and persisted decoding compatibility when removing a
feature. Legacy sync fields and tables may remain in existing libraries; their
presence does not start a sync service. CloudKit adapters and the separate sync
helper are absent from this snapshot.

Use repository APIs for app writes. Agent integrations use the app/gateway APIs;
the CLI and MCP SQLite readers are read-only. Run the legacy recordings boundary
check when changing repository or model dependencies:

```bash
scripts/ci/check-legacy-recordings-boundary.sh
```
