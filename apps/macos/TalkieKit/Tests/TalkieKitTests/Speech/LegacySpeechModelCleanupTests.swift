import Foundation
import Testing
@testable import TalkieKit

struct LegacySpeechModelCleanupTests {
    @Test func requiresReadyDaemonAndIdleRecording() throws {
        try withFixture { support in
            let directory = try marker("v3", in: support)
            #expect(LegacySpeechModelCleanup.removeObsoleteMarkers(talkieSupportDirectory: support, voxIsReady: false, recordingIsActive: false).removed.isEmpty)
            #expect(LegacySpeechModelCleanup.removeObsoleteMarkers(talkieSupportDirectory: support, voxIsReady: true, recordingIsActive: true).removed.isEmpty)
            #expect(FileManager.default.fileExists(atPath: directory.path))
        }
    }

    @Test func deletesOnlyKnownMarkerAndIsIdempotent() throws {
        try withFixture { support in
            let directory = try marker("v3", in: support)
            let unknown = try marker("unknown", in: support)
            let result = LegacySpeechModelCleanup.removeObsoleteMarkers(talkieSupportDirectory: support, voxIsReady: true, recordingIsActive: false)
            #expect(result.removed == [directory])
            #expect(FileManager.default.fileExists(atPath: unknown.path))
            #expect(!FileManager.default.fileExists(atPath: directory.path))
            #expect(LegacySpeechModelCleanup.removeObsoleteMarkers(talkieSupportDirectory: support, voxIsReady: true, recordingIsActive: false).removed.isEmpty)
        }
    }

    @Test func preservesUnknownPayloadAndSharedFluidAudioCache() throws {
        try withFixture { support in
            let directory = try marker("v2", in: support)
            let payload = directory.appending(path: "keep.txt")
            try Data([1]).write(to: payload)
            let shared = support.appending(path: "FluidAudio/Models/parakeet")
            try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
            let result = LegacySpeechModelCleanup.removeObsoleteMarkers(talkieSupportDirectory: support, voxIsReady: true, recordingIsActive: false)
            #expect(result.retained == [directory])
            #expect(FileManager.default.fileExists(atPath: payload.path))
            #expect(FileManager.default.fileExists(atPath: shared.path))
        }
    }

    @Test func refusesSymlinkRootAndMarker() throws {
        try withFixture { support in
            let outside = support.appending(path: "outside")
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            let markerData = outside.appending(path: "original")
            try "downloaded".write(to: markerData, atomically: true, encoding: .utf8)
            let directory = support.appending(path: "ParakeetModels/v3")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: directory.appending(path: ".marker"), withDestinationURL: markerData)
            #expect(LegacySpeechModelCleanup.removeObsoleteMarkers(talkieSupportDirectory: support, voxIsReady: true, recordingIsActive: false).retained.map(\.path) == [directory.path])
            try FileManager.default.removeItem(at: support.appending(path: "ParakeetModels"))
            try FileManager.default.createSymbolicLink(at: support.appending(path: "ParakeetModels"), withDestinationURL: outside)
            #expect(LegacySpeechModelCleanup.removeObsoleteMarkers(talkieSupportDirectory: support, voxIsReady: true, recordingIsActive: false).retained == [support.appending(path: "ParakeetModels", directoryHint: .isDirectory)])
            #expect(try String(contentsOf: markerData, encoding: .utf8) == "downloaded")
        }
    }

    private func withFixture(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Caches/codex-builds/talkie-speech-test-fixtures/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    @discardableResult
    private func marker(_ id: String, in root: URL) throws -> URL {
        let directory = root.appending(path: "ParakeetModels/\(id)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "downloaded".write(to: directory.appending(path: ".marker"), atomically: true, encoding: .utf8)
        return directory
    }
}
