import Foundation
import Testing
@testable import TalkieKit

struct DictationRecoveryTests {
    @Test func failedFinalRetainsPreviewAndAudioAcrossReloadUntilExplicitResolution() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "compose-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appending(path: "synthetic.m4a")
        let bytes = Data([1, 2, 3, 4])
        try bytes.write(to: source)
        let store = DictationRecoveryStore(directory: root.appending(path: "recovery"))
        _ = try store.save(audio: source, preview: "synthetic provisional final phrase", duration: 107.7)
        let reloaded = DictationRecoveryStore(directory: store.directory)
        #expect(reloaded.load()?.preview == "synthetic provisional final phrase")
        #expect(reloaded.load()?.duration == 107.7)
        #expect(try Data(contentsOf: reloaded.audioURL) == bytes)
        // Failed retries can read repeatedly without consuming the recovery.
        #expect(reloaded.load() != nil)
        #expect(throws: (any Error).self) { try reloaded.save(audio: source, preview: "replacement", duration: 1) }
        #expect(reloaded.load()?.preview == "synthetic provisional final phrase")
        reloaded.discard()
        #expect(reloaded.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: reloaded.audioURL.path))
    }

    @Test func oldRecoveryNeverExpires() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "compose-old-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = DictationRecoveryStore(directory: root)
        try Data([1]).write(to: store.audioURL)
        let old = DictationRecovery(preview: "old provisional", createdAt: Date(timeIntervalSince1970: 0), duration: 1)
        try JSONEncoder().encode(old).write(to: root.appending(path: "preview.json"))
        #expect(store.load()?.preview == "old provisional")
        #expect(FileManager.default.fileExists(atPath: store.audioURL.path))
    }
    @Test func missingAudioPreservesMetadataAndWriteFailurePreservesOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "compose-invalid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appending(path: "synthetic.m4a")
        try Data([1, 2]).write(to: source)
        let store = DictationRecoveryStore(directory: root.appending(path: "recovery"))
        _ = try store.save(audio: source, preview: "provisional", duration: 1)
        try FileManager.default.removeItem(at: store.audioURL)
        #expect(store.load()?.preview == "provisional")
        #expect(FileManager.default.fileExists(atPath: store.directory.path))
        try Data([1, 2]).write(to: source)
        // An existing regular file cannot be a parent recovery directory.
        let invalid = DictationRecoveryStore(directory: source.appending(path: "impossible"))
        #expect(throws: (any Error).self) { try invalid.save(audio: source, preview: "provisional", duration: 1) }
        #expect(try Data(contentsOf: source) == Data([1, 2]))
    }

    @Test func corruptOrMissingMetadataNeverDeletesAudioOrAllowsOverwrite() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "compose-orphan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = DictationRecoveryStore(directory: root)
        let bytes = Data([3, 4, 5])
        try bytes.write(to: store.audioURL)
        #expect(store.load()?.preview == "")
        try Data("corrupt".utf8).write(to: root.appending(path: "preview.json"))
        #expect(store.load()?.preview == "")
        #expect(try Data(contentsOf: store.audioURL) == bytes)
        #expect(throws: (any Error).self) { try store.save(audio: store.audioURL, preview: "replacement", duration: 1) }
        #expect(try Data(contentsOf: store.audioURL) == bytes)
    }

    @Test @MainActor func checkpointSurvivesCopyAndDatabaseFailuresUntilDurableSuccess() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "compose-persist-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appending(path: "capture.m4a")
        let bytes = Data([6, 7, 8])
        try bytes.write(to: source)
        let store = DictationRecoveryStore(directory: root.appending(path: "recovery"))
        // Production checkpoints before entering final inference. Simulate its
        // failure/restart by reloading without consuming either source.
        _ = try store.save(audio: source, preview: "checkpointed preview", duration: 120)
        #expect(try Data(contentsOf: source) == bytes)
        let reloaded = DictationRecoveryStore(directory: store.directory)
        #expect(reloaded.load()?.preview == "checkpointed preview")
        let blocked = root.appending(path: "blocked.m4a")
        try Data([9]).write(to: blocked)
        var committed = false
        await #expect(throws: (any Error).self) {
            try await DictationAudioPersistence.persist(source: store.audioURL, destination: blocked) { committed = true }
        }
        #expect(!committed)
        #expect(try Data(contentsOf: blocked) == Data([9]))
        #expect(try Data(contentsOf: store.audioURL) == bytes)
        let destination = root.appending(path: "library.m4a")
        await #expect(throws: (any Error).self) {
            try await DictationAudioPersistence.persist(source: store.audioURL, destination: destination) {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(reloaded.load()?.preview == "checkpointed preview")
        #expect(try Data(contentsOf: store.audioURL) == bytes)
        try await DictationAudioPersistence.persist(source: store.audioURL, destination: destination) { committed = true }
        #expect(committed)
        #expect(try Data(contentsOf: destination) == bytes)
        // Explicit resolution, not reading metadata, removes the checkpoint.
        store.discard()
        #expect(store.load() == nil)
    }

}
