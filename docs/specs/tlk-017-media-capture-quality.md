# TLK-017 — Media Capture Quality and Long-Form Video

**Status**: Draft
**Owner**: TBD
**Studio**: /eng/tlk-017

## Summary

Talkie supports two screen-recording intents:

- **Agent**: H.264, 2 Mbps, 12 fps, capped at 1080p
- **Publish**: H.264, 20 Mbps, 60 fps, native capture dimensions

Camera capture supports:

- **Standard**: 720p at 2 Mbps
- **High**: 1080p at 4 Mbps
- H.264 or HEVC

Video recording has no time limit by default. A user may opt into a 10-minute,
30-minute, or 1-hour safety limit. Camera overlays include a 320-point
**Presenter** size for cases where the face camera is part of the primary story.

## Long-form recording contract

### Duration

A zero duration-limit value means “record until I stop.” This is the default for
both camera clips and screen recordings. The optional limit is a safety control,
not a product-level recording maximum.

The service must still finish the asset writer when ScreenCaptureKit interrupts
the stream, preserving a partial recording where possible.

### Camera and screen sources

When the camera overlay is enabled, Talkie records two synchronized video
sources:

1. the screen recording, including the visible camera overlay for immediate
   playback compatibility;
2. the original camera feed at the selected camera quality.

Both writers start from the same host-clock timestamp. The camera source is not
listed as a second Library clip. It belongs to the same capture and is declared
in the visual-context manifest as a camera video track.

The manifest uses schema 2 when multiple video sources are present. Each track
contains one or more timed segments with a role, dimensions, filename, source
path, start offset, and duration. Existing single-source manifests remain schema
1 and continue to decode without a `videoTracks` field.

This representation keeps the package ready for later non-destructive camera
repositioning, dual-source export, and segmented cloud upload. It does not make
cloud upload part of the capture critical path.

## Storage profile

Approximate local or object-storage use is bitrate multiplied by elapsed time.
Container overhead is small compared with the video streams.

| Capture | Approximate size per hour | 8 hours | 24 hours |
|---|---:|---:|---:|
| Agent screen + 720p camera + two 128 kbps audio sources | 1.9 GB | 15.3 GB | 46 GB |
| Agent screen + 1080p camera + two 128 kbps audio sources | 2.8 GB | 22.5 GB | 67.6 GB |
| Publish screen + 1080p camera + two 128 kbps audio sources | 10.9 GB | 87.3 GB | 262 GB |

Long recordings should eventually be written and uploaded as synchronized,
restartable segments rather than one large file. Fifteen-minute segments at the
Agent + 1080p profile are about 700 MB across both video sources and audio.

## Cloud Recording

Cloud Recording is a Talkie account feature, not a bring-your-own-storage
integration. A person signs into Talkie once and turns **Cloud Recording** on or
off in Agent settings. Talkie does not ask for a Cloudflare account, bucket,
endpoint, access key, or secret.

The first rollout may be allowlisted to one Talkie account. The protocol and
metering boundary must still be account-scoped so enabling plans or paid usage
later does not require replacing the client architecture.

### Ownership boundary

The Talkie Agent owns:

- synchronized screen and camera capture;
- approximately 15-minute objects exported on one session timeline after the
  local capture closes;
- a small persistent retry queue;
- direct upload using short-lived, object-specific grants from Talkie;
- local deletion only after Talkie reports that the remote object is verified.

The authenticated Talkie control plane owns:

- enrollment and entitlement;
- the private R2 account, bucket, endpoint, and least-privilege credentials;
- opaque object keys and short-lived upload grants;
- server-side object verification;
- the authoritative verified-byte ledger;
- cap enforcement and oldest-first remote deletion.

No R2 credential or deployment-specific R2 endpoint may be compiled into the
app or persisted in shared defaults, settings, or a local manifest. The Agent
may hold an expiring object-specific signed upload URL only for the duration of
an upload attempt. The visual-context manifest may contain only
provider-neutral linkage: the local session ID, an opaque Talkie service
session ID, the segment duration, and the cap reported by the service.

### Account and enrollment

The Agent calls the existing `api.talkie.to` control plane with a Talkie account
token. Cloud Recording must not add a second sign-in flow. Until Talkie and
Talkie Agent ship a common signed Keychain access group, token handoff is an
explicit acceptance gap: enabling Cloud Recording must fail closed and direct
the person to sign in to Talkie rather than repeatedly requesting credentials.

The product control has three independent facts:

1. **Entitled** — the Talkie account may use Cloud Recording.
2. **Enabled** — the person has turned uploads on for this Agent.
3. **Available** — the control plane and storage provider are configured and
   reachable.

The toggle is editable only when all required account and service conditions
are true. Turning it off stops creating new remote sessions. It does not cancel
the active local capture, delete already uploaded media, or discard pending
local retry files.

### Upload protocol

All control requests are authenticated and account-scoped:

- `GET /api/recording-storage` returns entitlement, enabled state, verified
  usage, cap, pending count, last successful upload, last error, and freshness.
- `POST /api/recording-sessions` creates an opaque service session.
- `POST /api/recording-sessions/:id/segments` declares the expected source
  roles, byte lengths, content types, and timeline offsets for one completed
  segment. It returns short-lived signed `PUT` grants.
- `POST /api/recording-sessions/:id/segments/:index/complete` asks Talkie to
  verify the uploaded objects. The service performs `HEAD` requests and commits
  the segment only when every declared object has the exact expected length.
- `POST /api/recording-sessions/:id/finish` closes the session and makes its
  complete verified segments eligible for retention.

The first release uses one signed `PUT` per completed source file. At the target
profile each file is comfortably below R2's single-object limit, and the
15-minute boundary limits the cost of a whole-file retry. Multipart upload is a
later reliability optimization if observed retry rates justify its additional
state.

This first control-plane slice segments and uploads in the background after the
local recording closes. It does not rotate the screen and camera writers during
an active recording. Live writer rollover and upload of closed segments during
an otherwise continuing capture is a follow-on resilience slice; local capture
remains the source of truth until then.

Every mutation is idempotent over the account, service session ID, segment
index, and source role. Signed URLs are bearer credentials, expire quickly, and
authorize only one opaque object key. Client-supplied strings never become raw
storage paths.

### Metering and retention

The initial remote cap is 200,000,000,000 bytes. At the Agent + 1080p profile,
this is approximately 71 recording hours. Local recording duration remains
unlimited; the cap bounds remote retention only.

Talkie meters verified media bytes, not client-reported progress. Partial and
orphaned objects never become retention-eligible recordings. Production
enablement additionally requires a provider reconciliation job so uncommitted
remote bytes are visible and cannot escape the cap; this first slice records
the verification state but does not yet run that periodic inventory.

After a successful commit causes verified remote usage to exceed the cap, the
service deletes the oldest complete verified segments until usage is at or
below the cap. It never automatically deletes:

- any segment from an active capture session;
- a partially uploaded or partially verified segment;
- the only local retry copy of an object;
- a remote object before its ledger entry and deletion result are reconciled.

If deleting every eligible segment cannot satisfy the cap because active,
partial, or orphaned bytes remain, new upload grants pause and settings show the
truthful error. Reconciliation cleans orphaned uploads separately from recording
retention.

### Settings truth

Agent settings display one **Cloud Recording** toggle plus:

- verified remote usage and cap;
- local segments waiting to upload;
- last successful verified upload;
- retry or service error;
- the time the remote status was refreshed.

Remote values come from Talkie. Cached values are labeled by freshness and are
not presented as live after the service becomes unreachable.

## Screenshots

Screenshots remain full-resolution PNG assets. A future AI-oriented screenshot
preset may add dimension caps and JPEG or HEIC encoding, but that work is
separate from long-form video.

## Acceptance criteria

- New installs and migrated settings record video until manually stopped.
- Optional duration limits stop both screen and camera writers together.
- Presenter appears in the camera size picker and produces a 320-point bubble.
- A camera-enabled screen recording persists one Library capture with a screen
  track and a synchronized original camera track.
- Deleting that capture removes both permanent video files.
- A camera failure does not prevent screen recording; the manifest remains a
  valid single-source package.
- Older visual-context manifests still decode.
- A signed-in, entitled account can enable or disable Cloud Recording without
  seeing Cloudflare configuration.
- The client contains no R2 credential, R2 endpoint, bucket name, or broad
  storage capability.
- Retention ordering, cap enforcement, partial uploads, failed verification,
  active sessions, and legacy local-only manifests have focused tests.
- A local segment remains available until Talkie verifies every expected remote
  object.
- Settings distinguish entitlement, preference, availability, pending local
  work, and freshness.

## Follow-up

- Add a non-destructive player/editor that can resize or hide the preserved
  camera source.
- Add flattened export from the original screen and camera sources.
- Add multipart upload only if production retry evidence shows that whole-file
  retries at the 15-minute boundary are insufficient.
- Rotate synchronized writers at the 15-minute boundary so closed segments can
  upload while a long local capture is still running.
- Add provider reconciliation for orphaned and uncommitted remote objects before
  production enablement.
- Add a non-destructive remote-session browser after upload, verification, and
  retention behavior have device acceptance.

## References

- Companion media surface direction: TLK-018 (`docs/specs/tlk-018-media-surface-roundup.md`)
- Cloudflare R2 presigned URLs: https://developers.cloudflare.com/r2/api/s3/presigned-urls/
- Cloudflare R2 object upload limits: https://developers.cloudflare.com/r2/objects/upload-objects/
- Cloudflare R2 pricing: https://developers.cloudflare.com/r2/pricing/
