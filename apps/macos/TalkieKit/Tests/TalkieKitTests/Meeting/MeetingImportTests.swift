import Foundation
import Testing
@testable import TalkieKit

@Suite("Normalized meeting import contract")
struct MeetingImportTests {
    private let source = MeetingImportPackage.Source(
        kind: .file,
        adapterID: "example.export.v1",
        originalFilename: "meeting-export.zip",
        importedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )

    @Test("recording-only packages preserve independent media tracks")
    func recordingOnlyPackage() throws {
        let package = MeetingImportPackage(
            source: source,
            meeting: .init(title: "Design review"),
            media: [
                .init(
                    id: "screen",
                    kind: .video,
                    role: .screen,
                    path: "media/screen.mp4",
                    mimeType: "video/mp4",
                    durationSeconds: 900
                ),
                .init(
                    id: "camera",
                    kind: .video,
                    role: .camera,
                    path: "media/camera.mp4",
                    mimeType: "video/mp4",
                    durationSeconds: 899.5,
                    sha256: String(repeating: "a", count: 64)
                )
            ]
        )

        try package.validate()

        #expect(package.media.map(\.role) == [.screen, .camera])
        #expect(package.inferredDurationSeconds == 900)
        #expect(package.canonicalTranscriptText == nil)
    }

    @Test("transcript-only packages do not require invented media or timing")
    func transcriptOnlyPackage() throws {
        let package = MeetingImportPackage(
            source: source,
            meeting: .init(participants: [
                .init(id: "alice", displayName: "Alice")
            ]),
            transcript: .init(
                speakers: [.init(id: "alice", displayName: "Alice")],
                segments: [
                    .init(speakerID: "alice", text: "First topic."),
                    .init(speakerID: "alice", text: "Second topic.")
                ]
            )
        )

        try package.validate()

        #expect(package.media.isEmpty)
        #expect(package.canonicalTranscriptText == "First topic.\nSecond topic.")
        #expect(package.inferredDurationSeconds == nil)
    }

    @Test("normalized JSON round-trips mixed meeting data")
    func normalizedJSONRoundTrip() throws {
        let package = MeetingImportPackage(
            source: source,
            meeting: .init(
                title: "Roadmap",
                startedAt: Date(timeIntervalSince1970: 1_800_000_100),
                endedAt: Date(timeIntervalSince1970: 1_800_000_700),
                durationSeconds: 600
            ),
            media: [
                .init(id: "audio", kind: .audio, path: "media/audio.m4a")
            ],
            transcript: .init(languageCode: "en", text: "A complete transcript."),
            notes: [.init(kind: .summary, markdown: "## Summary\n\nA decision.")]
        )
        let adapter = MeetingImportJSONAdapter()

        let encoded = try adapter.encode(package)
        let decoded = try adapter.normalize(encoded)

        #expect(decoded == package)
        #expect(String(decoding: encoded, as: UTF8.self).contains(#""schemaVersion":1"#))
    }

    @Test("unknown fields do not break a version-one package")
    func unknownFieldsRemainForwardCompatible() throws {
        let json = #"""
        {
          "schemaVersion": 1,
          "source": {
            "kind": "provider",
            "adapterID": "personal.granola-export.v1",
            "provider": "Granola",
            "importedAt": "2027-01-15T08:00:00Z",
            "futureSourceField": true
          },
          "meeting": { "participants": [], "futureMeetingField": "ignored" },
          "media": [],
          "transcript": {
            "text": "A converted transcript.",
            "speakers": [],
            "segments": [],
            "futureTranscriptField": { "value": 1 }
          },
          "notes": [],
          "futureTopLevelField": [1, 2, 3]
        }
        """#

        let package = try MeetingImportJSONAdapter().normalize(Data(json.utf8))

        #expect(package.source.provider == "Granola")
        #expect(package.canonicalTranscriptText == "A converted transcript.")
    }

    @Test("unsupported schemas and content-free packages are rejected")
    func schemaAndContentValidation() {
        let future = MeetingImportPackage(schemaVersion: 2, source: source)
        #expect(throws: MeetingImportPackage.ValidationError.unsupportedSchema(2)) {
            try future.validate()
        }

        let empty = MeetingImportPackage(
            source: source,
            notes: [.init(kind: .raw, markdown: "Notes alone are supplementary.")]
        )
        #expect(throws: MeetingImportPackage.ValidationError.emptyMeeting) {
            try empty.validate()
        }
    }

    @Test("media paths and finite durations are enforced at the boundary")
    func mediaBoundaryValidation() {
        for path in ["/outside/audio.m4a", "../audio.m4a", "media//audio.m4a"] {
            let package = MeetingImportPackage(
                source: source,
                media: [.init(id: "audio", kind: .audio, path: path)]
            )
            #expect(throws: MeetingImportPackage.ValidationError.invalidMediaPath(path)) {
                try package.validate()
            }
        }

        let infinite = MeetingImportPackage(
            source: source,
            media: [
                .init(
                    id: "audio",
                    kind: .audio,
                    path: "media/audio.m4a",
                    durationSeconds: .infinity
                )
            ]
        )
        #expect(throws: MeetingImportPackage.ValidationError.invalidMediaDuration("audio")) {
            try infinite.validate()
        }
    }

    @Test("segment timing is optional but cannot be partial or reference unknown speakers")
    func transcriptSegmentValidation() {
        let partialTiming = MeetingImportPackage(
            source: source,
            transcript: .init(segments: [
                .init(startSeconds: 0, text: "Missing an end time.")
            ])
        )
        #expect(throws: MeetingImportPackage.ValidationError.incompleteSegmentTiming(0)) {
            try partialTiming.validate()
        }

        let unknownSpeaker = MeetingImportPackage(
            source: source,
            transcript: .init(segments: [
                .init(speakerID: "unknown", text: "No matching speaker declaration.")
            ])
        )
        #expect(throws: MeetingImportPackage.ValidationError.unknownSpeakerID("unknown")) {
            try unknownSpeaker.validate()
        }
    }
}
