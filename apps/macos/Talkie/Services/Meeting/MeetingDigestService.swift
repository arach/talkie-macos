//
//  MeetingDigestService.swift
//  Talkie macOS
//
//  The digest stage of post-meeting processing: after `merge` finalizes a
//  meeting's turns, this pre-cooks the `talkie.meeting.digest/3` document —
//  the derived structure (passages, voices, energy) behind the tape.
//
//  Derivation itself lives in TalkieServer (src/talkie/meeting-digest.ts),
//  the single implementation shared by the app, the studio, and the user's
//  own tooling; this service is the app-side caller. The result lands in TWO
//  places, deliberately:
//
//    1. `assets.meetingDigestJSON` on the object — the tape draws from this
//       cache instantly and OFFLINE. The viewer must never need the bun
//       server to be up; the server is a compute dependency of THIS stage,
//       exactly as the annotation provider is a dependency of the turns
//       themselves, and this stage retries until it succeeds.
//    2. A sibling .json next to the meeting's .md in the user's transcripts
//       folder — a user-facing artifact ("your data, your files"), written
//       through TranscriptFileManager so naming and settings stay aligned
//       with the transcript writer.
//
//  Idempotent and revision-guarded: a digest is recomputed when it is
//  missing, when its schema is not the one this build consumes, or when the
//  meeting's annotation revision has moved past the one it was computed from.
//

import Foundation
import TalkieKit

private let log = Log(.audio)

final class MeetingDigestService: @unchecked Sendable {

    static let shared = MeetingDigestService()

    private let repository = TalkieObjectRepository()

    private var serverURL: URL {
        TalkieNetworkEndpoints.loopbackHTTP(port: TalkieNetworkPorts.gateway, path: "/v1/meeting/digest")
    }

    private var gatewayTokenURL: URL {
        TalkieEnvironment.current.appSupportDirectory
            .appending(path: "Bridge", directoryHint: .isDirectory)
            .appending(path: ".config", directoryHint: .isDirectory)
            .appending(path: ".local-auth-token")
    }

    // MARK: - Reconcile

    /// Bring every meeting's digest (cache + folder file) up to date.
    ///
    /// Called from the ingest sweep, so a digest that could not be computed —
    /// server down, transient failure — is retried on the next pass rather
    /// than lost. Also backfills meetings enriched before this stage existed.
    func reconcile() async {
        let meetings: [TalkieObject]
        do {
            meetings = try await repository.fetchRecordings(
                limit: 100000,
                filters: [.type(.meeting)]
            )
        } catch {
            log.error("Digest reconcile could not fetch meetings", detail: "\(error)")
            return
        }

        for object in meetings {
            guard let assets = object.assets,
                  let turns = assets.speakerTurns, !turns.isEmpty else { continue }

            if MeetingDigestEnvelope.isCurrent(in: assets) {
                // Cache is good; make sure the user-facing file is too.
                if let digest = assets.meetingDigestJSON {
                    await writeDigestFile(for: object, digestJSON: digest)
                }
                continue
            }

            await refreshDigest(for: object)
        }
    }

    /// Compute and persist the digest for one meeting. Returns whether the
    /// digest was refreshed. Failures log and leave state untouched — the
    /// next reconcile retries.
    @discardableResult
    func refreshDigest(for object: TalkieObject) async -> Bool {
        guard let assets = object.assets,
              let turns = assets.speakerTurns, !turns.isEmpty else { return false }

        let digestJSON: String
        do {
            digestJSON = try await requestDigest(for: object, assets: assets, turns: turns)
        } catch {
            log.warning("Meeting digest compute failed (will retry on next sweep)",
                        detail: "\(object.id.uuidString): \(error.localizedDescription)")
            return false
        }

        // Trust content, not transport: the digest is only stored once its
        // parsed schema and revision say it describes this object's state.
        guard let envelope = MeetingDigestEnvelope.from(json: digestJSON),
              envelope.schema == MeetingDigestEnvelope.expectedSchema else {
            log.error("Meeting digest response failed validation",
                      detail: "\(object.id.uuidString): schema missing or unexpected")
            return false
        }
        // Storing a digest this build would immediately call stale buys a
        // recompute on every sweep, forever. A server running an older
        // segmentation is a deployment problem — say so once per attempt
        // rather than quietly spinning on it.
        guard envelope.generator.algo == MeetingDigestEnvelope.expectedAlgo else {
            log.error("Meeting digest response came from an older segmentation",
                      detail: "\(object.id.uuidString): got \(envelope.generator.algo ?? "nil"), "
                          + "expected \(MeetingDigestEnvelope.expectedAlgo) — is TalkieServer up to date?")
            return false
        }
        let expectedRevision = MeetingAudioRevision.current(for: assets)
        guard envelope.generator.audioRevision == expectedRevision else {
            log.error("Meeting digest response revision mismatch",
                      detail: "\(object.id.uuidString): got \(envelope.generator.audioRevision.map(String.init) ?? "nil"), expected \(expectedRevision)")
            return false
        }

        do {
            // Re-fetch inside the save so a concurrent enrichment is not
            // clobbered; if the revision moved, this digest is already stale
            // and the next reconcile recomputes it.
            guard var fresh = try await repository.fetchRecording(id: object.id) else { return false }
            guard MeetingAudioRevision.current(for: fresh.assets) == expectedRevision else {
                log.info("Meeting digest superseded before save; skipping",
                         detail: object.id.uuidString)
                return false
            }
            var freshAssets = fresh.assets ?? TalkieObjectAssets()
            freshAssets.meetingDigestJSON = digestJSON
            fresh.assetsJSON = freshAssets.toJSON()
            fresh.lastModified = Date()
            try await repository.saveRecording(fresh)

            log.info("Meeting digest cached",
                     detail: "\(object.id.uuidString) passages=\(envelope.passages.count) revision=\(expectedRevision)")

            await writeDigestFile(for: fresh, digestJSON: digestJSON)
            return true
        } catch {
            log.error("Meeting digest save failed", detail: "\(object.id.uuidString): \(error)")
            return false
        }
    }

    // MARK: - Server call

    private struct DigestRouteError: Decodable {
        var error: String
    }

    private enum DigestError: LocalizedError {
        case noToken
        case http(Int)
        case route(String)
        case notUTF8

        var errorDescription: String? {
            switch self {
            case .noToken: return "no TalkieServer bearer token on disk"
            case .http(let code): return "TalkieServer answered HTTP \(code)"
            case .route(let message): return "digest route: \(message)"
            case .notUTF8: return "digest response was not UTF-8"
            }
        }
    }

    private func requestDigest(
        for object: TalkieObject,
        assets: TalkieObjectAssets,
        turns: [MeetingSpeakerTurn]
    ) async throws -> String {
        guard let token = try? String(contentsOf: gatewayTokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            throw DigestError.noToken
        }

        var body: [String: Any] = [
            "meetingId": object.id.uuidString,
            "audioRevision": MeetingAudioRevision.current(for: assets),
            "turns": turns.map { turn in
                [
                    "speakerID": turn.speakerID,
                    "speakerLabel": turn.speakerLabel,
                    "start": turn.start,
                    "end": turn.end,
                    "text": turn.text,
                ] as [String: Any]
            },
            "pauses": (assets.pauses ?? []).map { pause -> [String: Any] in
                var encoded: [String: Any] = ["start": pause.start]
                if let end = pause.end { encoded["end"] = end }
                return encoded
            },
            "createdAt": TalkieDate.iso8601Simple(object.createdAt),
        ]
        if let title = object.title { body["title"] = title }
        if object.duration > 0 { body["duration"] = object.duration }

        // Decoration from the selected notes run, when there is one. The
        // server derives passages from the turns either way; these only title
        // and group them, so a meeting with no notes yet still gets a tape.
        if let themes = MeetingNotesSelection.selectedRun(in: assets)?.themes, !themes.isEmpty {
            body["themes"] = themes.map { theme -> [String: Any] in
                var block: [String: Any] = [
                    "start": theme.startSeconds,
                    "end": theme.endSeconds,
                    "title": theme.title,
                ]
                if let summary = theme.summary { block["summary"] = summary }
                return block
            }
        }

        var request = URLRequest(url: serverURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw DigestError.http(http.statusCode)
        }
        if let routeError = try? JSONDecoder().decode(DigestRouteError.self, from: data) {
            throw DigestError.route(routeError.error)
        }
        guard let json = String(data: data, encoding: .utf8) else {
            throw DigestError.notUTF8
        }
        return json
    }

    // MARK: - The user-facing file

    /// Write the digest as a pretty-printed sibling .json next to the
    /// meeting's .md transcript, through TranscriptFileManager so naming and
    /// the local-files setting stay one authority.
    private func writeDigestFile(for object: TalkieObject, digestJSON: String) async {
        let pretty = Self.prettyPrinted(digestJSON) ?? digestJSON
        let memo = object.toMemoModel()
        await MainActor.run {
            _ = TranscriptFileManager.shared.writeDigestFile(for: memo, digestJSON: pretty)
        }
    }

    /// Stable pretty-printing (sorted keys) so unchanged digests produce
    /// byte-identical files and the writer can skip rewrites.
    private static func prettyPrinted(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else { return nil }
        return String(data: pretty, encoding: .utf8)
    }
}
