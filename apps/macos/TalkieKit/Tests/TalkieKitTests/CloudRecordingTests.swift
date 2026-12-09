import Foundation
import Testing
@testable import TalkieKit

@Test("Cloud recording status normalizes impossible counters")
func cloudRecordingStatusNormalizesCounters() {
    let status = CloudRecordingStatus(
        availability: .available,
        enabled: true,
        verifiedUsageBytes: -1,
        capBytes: -2,
        pendingSegmentCount: -3
    )

    #expect(status.verifiedUsageBytes == 0)
    #expect(status.capBytes == 0)
    #expect(status.pendingSegmentCount == 0)
}

@Test("Legacy local-only visual manifests decode without cloud metadata")
func legacyVisualManifestDecodesWithoutCloudMetadata() throws {
    let recordingID = UUID()
    let visualContextID = UUID()
    let json = """
    {
      "schema": 1,
      "recordingId": "\(recordingID.uuidString)",
      "visualContextId": "\(visualContextID.uuidString)",
      "sourceClip": "source.mp4",
      "durationSeconds": 1,
      "capture": { "mode": "fullscreen" },
      "frames": [],
      "metadataEvents": [],
      "processors": []
    }
    """

    let manifest = try JSONDecoder().decode(
        RecordingVisualContextManifest.self,
        from: Data(json.utf8)
    )

    #expect(manifest.recordingId == recordingID)
    #expect(manifest.cloudRecording == nil)
    #expect(manifest.videoTracks == nil)
}

@Test("Cloud manifest metadata contains no provider configuration")
func cloudManifestMetadataContainsOnlyServiceLinkage() throws {
    let metadata = CloudRecordingMetadata(
        localSessionID: UUID(),
        serviceSessionID: "recording-session-1"
    )
    let object = try #require(
        JSONSerialization.jsonObject(with: JSONEncoder().encode(metadata)) as? [String: Any]
    )

    #expect(object["serviceSessionID"] as? String == "recording-session-1")
    #expect(object["accountID"] == nil)
    #expect(object["bucket"] == nil)
    #expect(object["endpoint"] == nil)
    #expect(object["accessKey"] == nil)
    #expect(object["secretKey"] == nil)
}
