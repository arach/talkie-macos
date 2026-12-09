import AppKit
import SwiftUI
import TalkieKit

/// Screenshot stream for Home: still-in-tray shots, saved `.capture`
/// objects, and loose files in the screenshots folder, newest first.
struct HomeCapture: Identifiable, Equatable, Sendable {
    let id: UUID
    let line: String
    let meta: String
    let date: Date
    let fileURL: URL?
}


@MainActor
enum HomeCaptureBuilder {
    static func captures(
        snapshot: TalkieHomeSnapshot,
        trayItems: [TrayScreenshot],
        media: [UUID: TalkieObjectMediaSnapshot],
        screenshotFiles: [ScreenshotFileSnapshot],
        isSandboxed: Bool
    ) -> [HomeCapture] {
        var out: [HomeCapture] = []
        var seen = Set<String>()
        for shot in trayItems where !isSandboxed {
            seen.insert(shot.tempURL.lastPathComponent)
            out.append(HomeCapture(
                id: shot.id,
                line: shot.appName ?? shot.windowTitle ?? shot.displayName ?? "Screenshot",
                meta: Self.dimensions(shot.width, shot.height),
                date: shot.capturedAt,
                fileURL: shot.tempURL
            ))
        }
        for recording in snapshot.captures where recording.type == .capture && recording.deletedAt == nil {
            guard let shots = media[recording.id]?.assets?.screenshots else { continue }
            for shot in shots {
                let url = ScreenshotStorage.screenshotsDirectory.appending(path: shot.filename, directoryHint: .notDirectory)
                seen.insert(url.lastPathComponent)
                out.append(HomeCapture(
                    id: Self.stableUUID(from: "rec-\(shot.filename)"),
                    line: shot.windowTitle ?? shot.appName ?? recording.title ?? "Screenshot",
                    meta: Self.dimensions(shot.width, shot.height),
                    date: recording.createdAt,
                    fileURL: url
                ))
            }
        }
        for file in screenshotFiles where !isSandboxed && !seen.contains(file.url.lastPathComponent) {
            out.append(HomeCapture(
                id: Self.stableUUID(from: "file-\(file.url.lastPathComponent)"),
                line: Self.standaloneCaptureLine(for: file.url),
                meta: file.dimensions ?? "",
                date: file.date,
                fileURL: file.url
            ))
        }

        let updated = out.sorted { $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date }
        return updated
    }

    /// Stable identity for rows built from filenames, so they never collide
    /// with tray item UUIDs and survive rerenders.
    private static func stableUUID(from string: String) -> UUID {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return UUID(uuidString: String(format: "00000000-0000-4000-8000-%012llX", hash & 0x0000_FFFF_FFFF_FFFF)) ?? UUID()
    }

    /// "2026-10-05 - 10.14.03 - Window Safari.png" → "Safari".
    private static func standaloneCaptureLine(for url: URL) -> String {
        let parts = url.deletingPathExtension().lastPathComponent.components(separatedBy: " - ")
        guard parts.count >= 3 else { return "Screenshot" }
        let context = parts[2]
        if context.hasPrefix("Window ") {
            let label = String(context.dropFirst("Window ".count))
            return label.isEmpty ? "Window capture" : label
        }
        if context == "Region" { return "Region capture" }
        if context.hasPrefix("Fullscreen") { return "Full screen capture" }
        return context.isEmpty ? "Screenshot" : context
    }

    private static func dimensions(_ width: Int?, _ height: Int?) -> String {
        guard let width, let height else { return "" }
        return "\(width)×\(height)"
    }

}
