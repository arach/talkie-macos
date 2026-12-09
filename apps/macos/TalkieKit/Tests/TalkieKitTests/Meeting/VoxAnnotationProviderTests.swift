import Darwin
import Foundation
import Testing
@testable import TalkieKit

struct VoxAnnotationProviderTests {
    @Test func canonicalVoxRoutesPreserveTalkieIDsAndCapabilities() {
        for kind in AnnotationProviderKind.allCases {
            let provider = VoxAnnotationProvider(kind: kind, apiKey: "synthetic")
            #expect(provider.id == kind.runProviderID)
            #expect(provider.capabilities.supportsDiarization)
            #expect(provider.capabilities.supportsAudioEvents == (kind == .elevenlabs))
            #expect(provider.capabilities.maxFileBytes == 2_000_000_000)
            #expect(!provider.capabilities.supportsIdempotencyKey)
        }
        #expect(AnnotationProviderKind.elevenlabs.voxModelID == "elevenlabs:scribe_v2")
        #expect(AnnotationProviderKind.deepgram.voxModelID == "deepgram:nova-3")
        #expect(AnnotationProviderKind.elevenlabs.modelID == "scribe_v2")
        #expect(AnnotationProviderKind.deepgram.modelID == "nova-3")
    }

    @Test func scribeForwardsOptionsAndPreservesUncalibratedScores() async throws {
        try await withDaemon { client in
            let provider = VoxAnnotationProvider(kind: .elevenlabs, apiKey: "fixture-key-a", client: client)
            let job = try await provider.submit(.init(trackURL: fixtureURL("options"), feed: .remoteMix, diarize: true,
                languageHint: "eng", speakerCountHint: 2, tagAudioEvents: true))
            #expect(job.providerRequestID == "request-a")
            let result = try #require(try await provider.result(for: job))
            #expect(result.words.count == 2)
            let word = try #require(result.words.first)
            #expect(word.text == "Hello")
            #expect(word.start == 0.1 && word.end == 0.5)
            #expect(word.speaker == "speaker_0" && word.feed == .remoteMix)
            #expect(word.confidence == nil)
            #expect(word.logProbability == -0.1)
            #expect(word.speakerConfidence == nil)
            #expect(result.words.last?.kind == .audioEvent)
            #expect(result.languageCode == "eng")
            #expect(result.billedDuration == nil)
            #expect(result.audioDuration == 1.2 && result.durationSource == "media-file")
            #expect(result.rawProviderJSON == nil)
            let evidence = try #require(result.voxEvidenceJSON)
            #expect(String(decoding: evidence, as: UTF8.self).contains("unavailableFields"))
            #expect(!String(decoding: evidence, as: UTF8.self).contains("fixture-key-a"))
            #expect(try await provider.result(for: job) == nil)
        }
    }

    @Test func deepgramPreservesDecimalSpeakerAndNullableLanguageEvidence() async throws {
        try await withDaemon { client in
            let provider = VoxAnnotationProvider(kind: .deepgram, apiKey: "fixture-key-b", client: client)
            let job = try await provider.submit(.init(trackURL: fixtureURL("deepgram"), feed: .remoteMix,
                                                       diarize: true, tagAudioEvents: false))
            #expect(job.providerRequestID == "request-b")
            let result = try #require(try await provider.result(for: job))
            let word = try #require(result.words.first)
            #expect(word.speaker == "0")
            #expect(word.confidence == 0.91 && word.speakerConfidence == 0.8)
            #expect(word.logProbability == nil && word.language == "es")
            #expect(result.languageCode == nil) // Multilingual list is not detected language.
            #expect(result.words.allSatisfy { $0.kind == .word })
            #expect(result.billedDuration == nil)
        }
    }

    @Test func missingVendorIDStaysMissingAndLocalLookupStillWorks() async throws {
        try await withDaemon { client in
            let provider = VoxAnnotationProvider(kind: .elevenlabs, apiKey: "fixture-key-a", client: client)
            let job = try await provider.submit(.init(trackURL: fixtureURL("missing-id"), feed: .localMic, diarize: false))
            #expect(job.providerRequestID == nil)
            #expect(job.localID != nil)
            let result = try #require(try await provider.result(for: job))
            #expect(result.words.allSatisfy { $0.speaker == nil && $0.feed == .localMic })
            let data = try JSONEncoder().encode(job)
            #expect(try JSONDecoder().decode(AnnotationJob.self, from: data).providerRequestID == nil)
        }
    }

    @Test func accountsAreScopedAndMissingKeyNeverBorrows() async throws {
        try await withDaemon { client in
            for account in ["a", "b"] {
                let provider = AnnotationProviderFactory.make(kind: .elevenlabs, apiKey: "fixture-key-\(account)", client: client)
                let job = try await provider.submit(.init(trackURL: fixtureURL("account"), feed: .localMic, diarize: false))
                #expect(job.providerRequestID == "request-\(account)")
                #expect(try await provider.result(for: job) != nil)
            }
            let keyless = VoxAnnotationProvider(kind: .elevenlabs, apiKey: " ", client: client)
            await #expect(throws: VoxAnnotationProvider.Failure.self) {
                try await keyless.submit(.init(trackURL: fixtureURL("account"), feed: .localMic, diarize: false))
            }
        }
    }

    @Test func invalidEvidenceFailsRatherThanInventingTimesOrModelIdentity() async throws {
        try await withDaemon { client in
            let provider = VoxAnnotationProvider(kind: .elevenlabs, apiKey: "fixture-key-a", client: client)
            for scenario in ["invalid-timing", "missing-timing", "wrong-model"] {
                await #expect(throws: (any Error).self) {
                    try await provider.submit(.init(trackURL: fixtureURL(scenario), feed: .remoteMix, diarize: true))
                }
            }
        }
    }

    @Test func unsupportedDeepgramOptionsFailBeforeContactingHost() async throws {
        let client = VoxSpeechClient(clientId: "unreachable", endpoint: .init(socketPath: fixtureURL("absent.sock").path, token: String(repeating: "x", count: 40)))
        let provider = VoxAnnotationProvider(kind: .deepgram, apiKey: "fixture-key-a", client: client)
        await #expect(throws: VoxAnnotationProvider.Failure.self) {
            try await provider.submit(.init(trackURL: fixtureURL("events"), feed: .remoteMix, diarize: true, tagAudioEvents: true))
        }
        await #expect(throws: VoxAnnotationProvider.Failure.self) {
            try await provider.submit(.init(trackURL: fixtureURL("speakers"), feed: .remoteMix, diarize: true,
                                               speakerCountHint: 2, tagAudioEvents: false))
        }
    }

    @Test func statusOnlyErrorsKeepAuthenticationDormantAndRateLimitRetry() async throws {
        try await withDaemon { client in
            let policy = RetryBackoffPolicy(initialDelay: 1, maximumDelay: 60)
            let provider = VoxAnnotationProvider(kind: .elevenlabs, apiKey: "fixture-key-a", client: client)
            for status in [401, 429] {
                do {
                    _ = try await provider.submit(.init(trackURL: fixtureURL("status-\(status)"), feed: .localMic, diarize: false))
                    Issue.record("Expected annotation HTTP failure")
                } catch let error as HTTPResponseFailure {
                    #expect(error.statusCode == status)
                    #expect(error.responseBody == nil && error.retryAfter == nil)
                    let disposition = policy.disposition(statusCode: status, responseBody: error.responseBody)
                    #expect(disposition == (status == 401 ? .dormant(.authentication) : .retry(minimumDelay: nil)))
                }
            }
        }
    }

    @Test func remoteErrorsCannotReflectTheLoanedKey() async throws {
        try await withDaemon { client in
            let key = "reflect-annotation-key"
            let provider = VoxAnnotationProvider(kind: .elevenlabs, apiKey: key, client: client)
            do {
                _ = try await provider.submit(.init(trackURL: fixtureURL("error"), feed: .remoteMix, diarize: true))
                Issue.record("Expected reflected-error rejection")
            } catch { #expect(!error.localizedDescription.contains(key)) }
        }
    }

    @Test func cancellationIsBoundedAndDoesNotPublishAResult() async throws {
        try await withDaemon { client in
            let provider = VoxAnnotationProvider(kind: .elevenlabs, apiKey: "fixture-key-a", client: client)
            let pending = Task { try await provider.submit(.init(trackURL: fixtureURL("hold-annotation"), feed: .remoteMix, diarize: true)) }
            try await Task.sleep(for: .milliseconds(40))
            let start = ContinuousClock.now
            pending.cancel()
            await #expect(throws: CancellationError.self) { try await pending.value }
            #expect(start.duration(to: .now) < .seconds(1))
        }
    }

    @Test func legacyPersistedWordsResultsAndJobsStillDecode() throws {
        let wordJSON = Data(#"{"kind":"word","text":"old","start":0,"end":1,"speaker":"speaker_0","feed":"remoteMix"}"#.utf8)
        // Feed raw values are a storage contract; generate it from the existing enum.
        var word = try #require(JSONSerialization.jsonObject(with: wordJSON) as? [String: Any])
        word["feed"] = MeetingFeedRole.remoteMix.rawValue
        let oldWordData = try JSONSerialization.data(withJSONObject: word)
        let decoded = try JSONDecoder().decode(MeetingAnnotatedWord.self, from: oldWordData)
        #expect(decoded.logProbability == nil && decoded.speakerConfidence == nil && decoded.language == nil)
        let resultData = try JSONSerialization.data(withJSONObject: ["words": [word]])
        let result = try JSONDecoder().decode(AnnotationResult.self, from: resultData)
        #expect(result.voxEvidenceJSON == nil && result.audioDuration == nil)
        let jobData = Data(#"{"providerRequestID":"legacy-vendor-id","feed":"\#(MeetingFeedRole.remoteMix.rawValue)","submittedAt":0}"#.utf8)
        let job = try JSONDecoder().decode(AnnotationJob.self, from: jobData)
        #expect(job.providerRequestID == "legacy-vendor-id" && job.localID == nil)
        let roundTrip = try JSONDecoder().decode(MeetingAnnotatedWord.self, from: JSONEncoder().encode(decoded))
        #expect(roundTrip == decoded)
    }

    private func fixtureURL(_ name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "synthetic-annotation-\(name).wav")
    }

    private func withDaemon(_ body: (VoxSpeechClient) async throws -> Void) async throws {
        let root = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".vox-test-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        var repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: repo.appending(path: "scripts/tests/vox-private-fixture.py").path), repo.path != "/" { repo.deleteLastPathComponent() }
        let socketPath = root.appending(path: "v.sock").path
        let token = String(repeating: "t", count: 40)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", repo.appending(path: "scripts/tests/vox-private-fixture.py").path, socketPath, token]
        try process.run()
        defer { if process.isRunning { process.terminate() }; process.waitUntilExit() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !FileManager.default.fileExists(atPath: socketPath + ".ready"), ContinuousClock.now < deadline, process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        try #require(FileManager.default.fileExists(atPath: socketPath + ".ready"))
        try await body(VoxSpeechClient(clientId: "talkie-annotation-tests", endpoint: .init(socketPath: socketPath, token: token)))
    }
}
