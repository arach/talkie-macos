import Foundation

/// One recoverable Compose attempt. Text is Apple's provisional preview, never
/// the selected model's final output. Audio and metadata survive app relaunch.
public struct DictationRecovery: Codable, Sendable {
    public let preview: String
    public let createdAt: Date
    public let duration: TimeInterval

    public init(preview: String, createdAt: Date = Date(), duration: TimeInterval) {
        self.preview = preview
        self.createdAt = createdAt
        self.duration = duration
    }
}

public struct DictationRecoveryStore: Sendable {
    public let directory: URL
    public var audioURL: URL { directory.appending(path: "audio.m4a") }
    private var metadataURL: URL { directory.appending(path: "preview.json") }

    public init(directory: URL) { self.directory = directory }

    /// Reading is non-destructive, including incomplete/corrupt checkpoints.
    /// Orphan audio remains retryable even if its provisional text is unavailable.
    public func load() -> DictationRecovery? {
        if let data = try? Data(contentsOf: metadataURL),
           let recovery = try? JSONDecoder().decode(DictationRecovery.self, from: data) {
            return recovery
        }
        guard FileManager.default.fileExists(atPath: audioURL.path)
            || FileManager.default.fileExists(atPath: metadataURL.path) else { return nil }
        return DictationRecovery(preview: "", duration: 0)
    }

    /// Checkpoint before decoding. Never consume the source or replace unresolved
    /// artifacts; a partial write must remain available for explicit recovery.
    public func save(audio: URL, preview: String, duration: TimeInterval) throws -> DictationRecovery {
        guard load() == nil else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let recovery = DictationRecovery(preview: preview, createdAt: Date(), duration: duration)
        try FileManager.default.copyItem(at: audio, to: audioURL)
        try JSONEncoder().encode(recovery).write(to: metadataURL, options: .atomic)
        return recovery
    }

    public func discard() { try? FileManager.default.removeItem(at: directory) }
}

/// Publish library audio without consuming the capture/checkpoint on copy or DB
/// failure. The caller resolves its recovery slot only after this succeeds.
public enum DictationAudioPersistence {
    @MainActor
    public static func persist(source: URL, destination: URL,
                               commit: () async throws -> Void) async throws {
        try FileManager.default.copyItem(at: source, to: destination)
        do {
            try await commit()
        } catch {
            // This attempt created the destination. A failed DB commit must not
            // orphan it or remove a pre-existing library asset.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        try? FileManager.default.removeItem(at: source)
    }
}
