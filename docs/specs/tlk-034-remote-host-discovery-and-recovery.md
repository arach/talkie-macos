# TLK-034: Remote Host Discovery and Recovery

**Status**: Implemented
**Owner**: Talkie
**Date**: 2026-07-26
**Studio**: /eng/tlk-034
**Surface**: /remote-hosts

## Problem

The iOS app persisted a Mac hostname and port at pairing time and treated that
endpoint as permanent. A stale launchd process or a changed service port could
therefore turn a healthy pairing into an opaque “Could not connect to Mac”
error. Settings also split saved hosts, nearby discovery, connection state, and
recovery actions across several surfaces.

## Port Family

Talkie reserves a contiguous family of stable fallback ports. Discovery remains
the source of truth; these values are startup defaults and migration candidates.

| Port | Service |
|---:|---|
| 19820 | Sync WebSocket |
| 19821 | Engine WebSocket |
| 19822 | Inference WebSocket |
| 19823 | Agent service WebSocket |
| 19824 | Microphone WebSocket |
| 19825 | iOS/LAN Bridge |
| 19826 | Talkie.app HTTP |
| 19827 | TalkieAgent HTTP |
| 19828 | Headless Talkie |
| 19829 | Local development Bridge |

The previous Bridge ports `8765`, `8766`, and `8767` are migration-only values.
New processes must not claim them.

## Discovery Contract

1. TalkieAgent starts the Bridge using the stable fallback unless
   `TALKIE_BRIDGE_PORT` overrides it.
2. The Bridge publishes its actual bound port through Bonjour and writes a
   process-owned runtime manifest at
   `~/Library/Application Support/Talkie/Bridge/.config/bridge-service.json`.
3. Local Mac clients and the CLI read the manifest, validate its service marker,
   and fall back to the stable port.
4. Pairing payloads and Bonjour records carry the actual endpoint. iOS stores
   the endpoint as a cache, not as the Mac's identity.
5. The server public key is the durable identity used to match a newly
   discovered service to an existing pairing.

## iOS Recovery Sequence

For a saved pairing, iOS attempts:

1. The stable Bridge port first when migrating a saved `8765` endpoint.
2. The saved endpoint.
3. Bonjour discovery for `_talkie-bridge._tcp`.
4. An unauthenticated `/pair/info` read to match the discovered public key to
   the saved pairing.
5. An authenticated connection to the matching endpoint.
6. Persistence of the new hostname and port only after the authenticated
   connection succeeds.

Authentication rejection and encryption downgrade errors are terminal. Talkie
does not search for alternate endpoints to bypass an identity or security
failure.

## Diagnostics Contract

Connection failures retain:

- current stage;
- attempted endpoint and route;
- failure family (offline, DNS, timeout, service unavailable, authentication,
  credentials, security, response, or unknown);
- a user-facing explanation;
- a concrete recovery action;
- technical error detail for a copyable support report;
- Bonjour result count and discovery error.

Sensitive pairing keys and response bodies must never appear in the report.

## Remote Hosts Surface

Settings exposes one “Remote hosts” destination with this hierarchy:

1. Active host card: identity, endpoint, route, last contact, discovery state,
   and the primary recovery action.
2. Saved hosts: visible active selection and safe switching.
3. Add a host: nearby Talkie Macs and QR pairing.
4. Connection diagnostics: current stage, cause, recommended action, copyable
   report, and a shortcut to iOS network permissions.
5. Lifecycle actions: reconnect/disconnect, re-pair, and confirmed removal.

Sessions are intentionally not the primary information architecture for this
surface; the user first needs to understand and recover host reachability.

### Visual computer type

Bonjour advertisements include a compact `type` TXT value so clients can show
an appropriate host silhouette without inspecting model-specific hardware
identifiers. The initial vocabulary is deliberately coarse and extensible:

`macbook_air`, `macbook_pro`, `laptop`, `gaming_laptop`, `mini_pc`,
`mac_studio`, `desktop_tower`, `gaming_tower`, `all_in_one`, `cloud`, and
`unknown`.

Advertisers use `unknown` when they cannot infer a type confidently. Clients
may apply conservative name-based inference for older advertisers that do not
yet include the field. `cloud` is reserved for a non-hardware remote execution
host and is represented as a remote compute appliance rather than a literal
cloud. `unknown` uses the neutral default computer artwork rather than warning
or question-mark imagery.

## Rollout Notes

- An iOS build that predates this migration still targets its saved legacy port
  until it is updated or paired again.
- Legacy `com.talkie.bridge` and `com.talkie.bridge-dev` launch agents can collide
  with the app-owned supervisor and should remain unloaded.
- A future refinement can generate Swift and TypeScript port constants from a
  single checked-in registry. The current values are mirrored in narrowly
  scoped platform registries and documented here.
