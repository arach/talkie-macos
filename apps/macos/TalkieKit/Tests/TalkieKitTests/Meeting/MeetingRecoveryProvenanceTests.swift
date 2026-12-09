import Foundation
import Testing
@testable import TalkieKit

@Suite("Meeting recovery provenance")
struct MeetingRecoveryProvenanceTests {
    @Test("Legacy recovery retains interruption provenance without a false lost feed")
    func legacyMarker() throws {
        let original = manifest()
        let decoded = try JSONDecoder().decode(MeetingManifest.self,
                                               from: JSONEncoder().encode(original))
        let info = MeetingCapturedObject.captureInfo(from: decoded)
        #expect(info.outcome == "interrupted")
        #expect(info.recovered == true)
        #expect(info.lostFeeds == nil)
        #expect(info.feedNotes == nil)
        #expect(decoded.events == original.events)
    }

    @Test("Real losses survive the legacy marker and later recovery clears only its feed")
    func realLosses() {
        var value = manifest()
        let marker = value.events[0]
        value.events = [event(.feedLost, .localMic), marker, event(.feedLost, .remoteMix)]
        #expect(value.lostFeeds == [.localMic, .remoteMix])
        value.events.append(event(.feedRecovered, .localMic))
        #expect(value.lostFeeds == [.remoteMix])
        let info = MeetingCapturedObject.captureInfo(from: value)
        #expect(info.lostFeeds == [MeetingFeedRole.remoteMix.rawValue])
        #expect(info.feedNotes?.contains("feedLost (mic)") == true)
        #expect(info.feedNotes?.contains("feedLost (mic) ×2") == false)
    }

    @Test("Only the exact old microphone marker is excluded")
    func exactMarker() {
        let detail = MeetingFeedEvent.legacyGuardedRecoveryDetail
        #expect(!event(.feedLost, .remoteMix, detail: detail).isLegacyGuardedRecoveryMarker)
        #expect(!event(.feedRecovered, .localMic, detail: detail).isLegacyGuardedRecoveryMarker)
        #expect(!event(.feedLost, .localMic, detail: detail + " extra").isLegacyGuardedRecoveryMarker)
    }

    @Test("Repair updates existing rows once and retains unrelated metadata and content")
    func backfill() throws {
        let value = manifest()
        var object = try MeetingCapturedObject.make(from: value)
        let context = AppContext(bundleId: "com.example.call", name: "Call", windowTitle: "Planning")
        object.metadataJSON = try #require(RecordingMetadata(
            app: context,
            meeting: MeetingCaptureInfo(outcome: "interrupted", recovered: true,
                                        feedNotes: ["feedLost (mic)"], lostFeeds: ["mic"])
        ).toJSON())
        object.text = "Existing transcript"
        object.notes = "Existing notes"
        let assetsJSON = object.assetsJSON
        let audioFilename = object.audioFilename

        #expect(try MeetingCapturedObject.copyCaptureInfo(from: value, to: &object))
        #expect(object.metadata?.meeting == MeetingCapturedObject.captureInfo(from: value))
        #expect(object.metadata?.app == context)
        #expect(object.text == "Existing transcript")
        #expect(object.notes == "Existing notes")
        #expect(object.assetsJSON == assetsJSON)
        #expect(object.audioFilename == audioFilename)
        let repairedJSON = object.metadataJSON
        #expect(try !MeetingCapturedObject.copyCaptureInfo(from: value, to: &object))
        #expect(object.metadataJSON == repairedJSON)
    }

    @Test("Invalid metadata is preserved and a different session cannot be repaired")
    func invalidInput() throws {
        let value = manifest()
        var object = try MeetingCapturedObject.make(from: value)
        object.metadataJSON = "invalid metadata"
        #expect(throws: MeetingCapturedObject.IngestError.invalidMetadata) {
            try MeetingCapturedObject.copyCaptureInfo(from: value, to: &object)
        }
        #expect(object.metadataJSON == "invalid metadata")
        #expect(throws: MeetingCapturedObject.IngestError.sessionMismatch) {
            try MeetingCapturedObject.copyCaptureInfo(from: manifest(), to: &object)
        }
    }

    @Test("An existing recording without the legacy marker is not rewritten")
    func unrelatedRecording() throws {
        var value = manifest()
        var object = try MeetingCapturedObject.make(from: value)
        let before = object.metadataJSON
        value.events = [event(.feedLost, .remoteMix)]
        #expect(try !MeetingCapturedObject.copyCaptureInfo(from: value, to: &object))
        #expect(object.metadataJSON == before)
    }

    private func manifest() -> MeetingManifest {
        var value = makeMeetingTestManifest(sessionID: UUID())
        value.state = .finalized
        value.captureOutcome = .interrupted
        value.recovered = true
        value.events = [event(.feedLost, .localMic,
                              detail: MeetingFeedEvent.legacyGuardedRecoveryDetail)]
        return value
    }

    private func event(_ kind: MeetingFeedEvent.Kind, _ feed: MeetingFeedRole,
                       detail: String = "capture event") -> MeetingFeedEvent {
        MeetingFeedEvent(kind: kind, feed: feed, atHostSeconds: 120, detail: detail)
    }
}
