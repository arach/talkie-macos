import Foundation

/// Removes only Talkie's obsolete installation markers after Vox has taken over.
/// FluidAudio's global payload cache is shared and is never treated as owned here.
public enum LegacySpeechModelCleanup {
    public struct Report: Sendable, Equatable {
        public var removed: [URL] = []
        public var retained: [URL] = []
        public var failed: [URL] = []

        public init() {}
    }

    /// Call only after a successful daemon preload, with no Talkie recording active.
    /// No persisted "done" flag: failures and in-use files are retried next time.
    public static func removeObsoleteMarkers(
        talkieSupportDirectory: URL,
        voxIsReady: Bool,
        recordingIsActive: Bool,
        fileManager: FileManager = .default
    ) -> Report {
        var report = Report()
        guard voxIsReady, !recordingIsActive else { return report }
        let root = talkieSupportDirectory.appending(path: "ParakeetModels", directoryHint: .isDirectory)
        // An ancestor symlink can redirect even a non-symlink leaf outside Talkie.
        guard hasNoSymlinkAncestors(root, fileManager: fileManager) else {
            report.retained.append(root)
            return report
        }
        for modelId in ParakeetModelInstallation.knownModelIds {
            let directory = root.appending(path: modelId, directoryHint: .isDirectory)
            guard fileManager.fileExists(atPath: directory.path) else { continue }
            do {
                let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else {
                    report.retained.append(directory)
                    continue
                }
                let children = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                // Unknown payloads are not disposable markers. In particular, do
                // not recursively erase a directory merely because it has .marker.
                guard children.count == 1, let marker = children.first, marker.lastPathComponent == ".marker" else {
                    report.retained.append(directory)
                    continue
                }
                let markerValues = try marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard markerValues.isRegularFile == true, markerValues.isSymbolicLink != true,
                      try String(contentsOf: marker, encoding: .utf8) == "downloaded" else {
                    report.retained.append(directory)
                    continue
                }
                // Delete the positively identified file, then the now-empty
                // directory. removeItem(directory) would recursively erase a file
                // another process created after the inventory above.
                try fileManager.removeItem(at: marker)
                if rmdir(directory.path) != 0 {
                    report.retained.append(directory)
                } else {
                    report.removed.append(directory)
                }
            } catch {
                report.failed.append(directory)
            }
        }
        return report
    }

    private static func hasNoSymlinkAncestors(_ url: URL, fileManager: FileManager) -> Bool {
        var ancestor = url.standardizedFileURL
        while ancestor.path != "/" {
            if fileManager.fileExists(atPath: ancestor.path),
               (try? ancestor.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != false {
                return false
            }
            ancestor.deleteLastPathComponent()
        }
        return true
    }
}
