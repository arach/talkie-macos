import Foundation
import TalkieKit

/// Exercises the production factory/adapter with a real private daemon and
/// opt-in loopback vendor fixtures. No live credentials or paid calls.
@MainActor
struct AnnotationSpeechProbe {
    static func run(path: String) async throws -> [String: Any] {
        let env = ProcessInfo.processInfo.environment
        guard env["TALKIE_VOX_ANNOTATION_FIXTURE"] == "1",
              let expectedPID = env["TALKIE_ANNOTATION_DAEMON_PID"].flatMap(Int.init),
              let scribe = env["VOX_ANNOTATION_ELEVENLABS_URL"].flatMap(URL.init(string:)),
              let deepgram = env["VOX_ANNOTATION_DEEPGRAM_URL"].flatMap(URL.init(string:)),
              scribe.scheme == "http", scribe.host == "127.0.0.1", scribe.port != nil,
              deepgram.scheme == scribe.scheme, deepgram.host == scribe.host, deepgram.port == scribe.port,
              let first = env["TALKIE_ANNOTATION_KEY_A"], let second = env["TALKIE_ANNOTATION_KEY_B"],
              let rejected = env["TALKIE_ANNOTATION_KEY_INVALID"], let slow = env["TALKIE_ANNOTATION_KEY_SLOW"] else {
            throw ProbeError.message("Annotation verification requires the isolated loopback vendor harness.")
        }
        let client = VoxSpeechClient(clientId: "talkie-annotation-verification")
        let health = try JSONSerialization.jsonObject(with: await client.request("health")) as? [String: Any]
        guard health?["pid"] as? Int == expectedPID, health?["port"] as? Int == 0 else {
            throw ProbeError.message("Refusing annotation against an unexpected daemon.")
        }
        let url = URL(fileURLWithPath: path)
        var report: [String: Any] = ["daemonPID": expectedPID, "paidVendorCalls": false]
        for kind in AnnotationProviderKind.allCases {
            for (account, key) in [("A", first), ("B", second)] {
                let provider = AnnotationProviderFactory.make(kind: kind, apiKey: key, client: client)
                let job = try await provider.submit(.init(trackURL: url, feed: .remoteMix, diarize: true,
                    languageHint: kind == .elevenlabs ? "eng" : nil,
                    speakerCountHint: kind == .elevenlabs ? 2 : nil, tagAudioEvents: provider.capabilities.supportsAudioEvents))
                let result = try await result(provider, job)
                let words = result.words.filter { $0.kind == .word }
                guard job.providerRequestID == (kind == .elevenlabs ? "scribe-" : "deepgram-") + account.lowercased(),
                      words.count == 2, result.billedDuration == nil, result.audioDuration == 2,
                      result.rawProviderJSON == nil, result.voxEvidenceJSON != nil else {
                    throw ProbeError.message("Annotation identity/duration/evidence mismatch.")
                }
                if kind == .elevenlabs {
                    guard words.map(\.speaker) == ["speaker_2", "speaker_7"], words[0].confidence == nil,
                          words[0].logProbability == -0.2, result.words.filter({ $0.kind == .audioEvent }).count == 1,
                          result.languageCode == "eng", result.durationSource == "media-file" else {
                        throw ProbeError.message("Scribe score/event/provenance mismatch.")
                    }
                } else {
                    guard words.map(\.speaker) == ["0", "1"], abs((words[0].confidence ?? -1) - 0.97) < 0.000001,
                          words[1].confidence == nil, words[0].language == "en", result.languageCode == nil,
                          result.words.allSatisfy({ $0.kind == .word }), result.durationSource == "vendor" else {
                        throw ProbeError.message("Deepgram nullable score/language/provenance mismatch.")
                    }
                }
                let merged = MeetingMerger().merge(MeetingMergeInput(sessionID: UUID(), duration: 2,
                    wordsByFeed: [.remoteMix: result.words], pauses: [], warnings: [], status: .diarized))
                guard merged.turns.count == 2,
                      merged.words.filter({ $0.kind == .audioEvent }).count == result.words.filter({ $0.kind == .audioEvent }).count else {
                    throw ProbeError.message("Annotation did not preserve meeting turn/event semantics.")
                }
                report[kind.rawValue + "Account" + account] = ["words": words.count,
                    "events": result.words.filter { $0.kind == .audioEvent }.count,
                    "turns": merged.turns.count, "vendorIdentityPreserved": true, "billedDurationAbsent": true]
            }
        }
        for kind in AnnotationProviderKind.allCases {
            let invalid = AnnotationProviderFactory.make(kind: kind, apiKey: rejected, client: client)
            do {
                _ = try await invalid.submit(.init(trackURL: url, feed: .remoteMix, diarize: true, tagAudioEvents: invalid.capabilities.supportsAudioEvents))
                throw ProbeError.message("Invalid annotation credential unexpectedly succeeded.")
            } catch let error as HTTPResponseFailure {
                guard error.statusCode == 401, error.responseBody == nil else { throw ProbeError.message("Annotation error privacy/status mismatch.") }
            }
        }
        let slowProvider = AnnotationProviderFactory.make(kind: .elevenlabs, apiKey: slow, client: client)
        let pending = Task { try await slowProvider.submit(.init(trackURL: url, feed: .remoteMix, diarize: true)) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        let stateURL = scribe.deletingLastPathComponent().appending(path: "__fixture/state")
        do {
            var started = false
            while ContinuousClock.now < deadline {
                let (data, _) = try await URLSession.shared.data(from: stateURL)
                if (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["slowStarted"] as? Bool == true { started = true; break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard started else { throw ProbeError.message("Slow annotation fixture did not start.") }
            let began = ContinuousClock.now
            pending.cancel()
            do { _ = try await pending.value; throw ProbeError.message("Annotation cancellation unexpectedly succeeded.") }
            catch is CancellationError { }
            let elapsed = began.duration(to: .now)
            guard elapsed < .seconds(1) else { throw ProbeError.message("Annotation cancellation was not bounded.") }
            report["clientCancellationMs"] = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        } catch { pending.cancel(); throw error }
        let survivor = AnnotationProviderFactory.make(kind: .deepgram, apiKey: first, client: client)
        let survivingJob = try await survivor.submit(.init(trackURL: url, feed: .localMic, diarize: false, tagAudioEvents: false))
        guard try await result(survivor, survivingJob).words.allSatisfy({ $0.speaker == nil }) else {
            throw ProbeError.message("Independent annotation client failed after cancellation.")
        }
        report["independentClientAfterCancellation"] = true
        report["statusOnlyErrors"] = true
        return report
    }

    private static func result(_ provider: any TranscriptAnnotationProvider, _ job: AnnotationJob) async throws -> AnnotationResult {
        guard let result = try await provider.result(for: job) else { throw ProbeError.message("Synchronous annotation result was absent.") }
        return result
    }
}
