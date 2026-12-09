import AppKit
import SwiftUI
import Testing
@testable import TalkieAgent

/// Renders the AppShot panel to PNGs so its styling can be reviewed without
/// arming a live capture target. Artifacts land in
/// `$TALKIE_RENDER_DIR` (default `/tmp/talkie-render`).
@MainActor
struct CaptureTargetOptionsRenderTests {
    private static var outputDirectory: URL {
        let path = ProcessInfo.processInfo.environment["TALKIE_RENDER_DIR"] ?? "/tmp/talkie-render"
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func render(_ state: CaptureTargetOptionsPopover.Snapshot, named name: String) throws -> URL {
        let renderer = ImageRenderer(content: CaptureTargetOptionsPopover(fixedState: state))
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let url = Self.outputDirectory.appendingPathComponent("\(name).png")
        let data = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: data))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)
        return url
    }

    @Test("Armed panel with a queue renders")
    func armedWithQueue() throws {
        let url = try render(
            .init(
                isLocked: true,
                appName: "ChatGPT",
                windowTitle: "AppShot Pill Responsiveness",
                inputRole: "AXTextArea",
                captureCount: 2,
                appIcon: NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app")
            ),
            named: "appshot-armed-queue"
        )
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Armed panel with an empty queue renders")
    func armedEmpty() throws {
        let url = try render(
            .init(
                isLocked: true,
                appName: "ChatGPT",
                windowTitle: "AppShot Pill Responsiveness",
                inputRole: "AXTextField",
                captureCount: 0,
                appIcon: NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app")
            ),
            named: "appshot-armed-empty"
        )
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Idle panel renders")
    func idle() throws {
        let url = try render(
            .init(isLocked: false, appName: nil),
            named: "appshot-idle"
        )
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
