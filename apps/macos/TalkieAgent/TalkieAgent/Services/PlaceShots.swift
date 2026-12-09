//
//  PlaceShots.swift
//  TalkieAgent
//
//  The window a dictation starts in, seen live: its CGWindowID (so we can
//  come back to exactly that window) and, with Screen Recording granted, a
//  screenshot. Held briefly until the dictation is stored and folded into
//  its place, then written beside the places ledger.
//

import AppKit
import CryptoKit
import TalkieKit

private let logger = Log(.system)

/// A window captured at the start of a dictation, waiting for its place.
struct PendingPlaceShot: Sendable {
    let bundleID: String
    let windowID: UInt32
    let windowTitle: String?
    let at: Date
    var jpeg: Data?
}

@MainActor
final class PlaceShots {
    static let shared = PlaceShots()

    /// Dictations are stored within minutes of starting; older shots are stale.
    private static let claimWindow: TimeInterval = 15 * 60
    private static let pendingLimit = 8
    private static let maxDimension: CGFloat = 960
    private static let jpegQuality: CGFloat = 0.7

    private var pending: [PendingPlaceShot] = []

    nonisolated static var directory: URL {
        PlaceStore.defaultFileURL.deletingLastPathComponent().appending(path: "Shots", directoryHint: .isDirectory)
    }

    nonisolated static func fileURL(for placeID: String) -> URL {
        let digest = SHA256.hash(data: Data(placeID.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(digest).jpg")
    }

    /// Note the frontmost window as a dictation starts. Never prompts for
    /// Screen Recording; without it only the window id is kept.
    func begin() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bundleID = app.bundleIdentifier,
              !PlaceResolver.isOwnApp(bundleID),
              let window = Self.frontWindow(pid: app.processIdentifier) else { return }

        let shot = PendingPlaceShot(bundleID: bundleID, windowID: window.id, windowTitle: window.title, at: Date())
        pending.append(shot)
        if pending.count > Self.pendingLimit { pending.removeFirst(pending.count - Self.pendingLimit) }

        guard CGPreflightScreenCaptureAccess() else {
            logger.debug("Places: no Screen Recording access; keeping window id only")
            return
        }
        Task {
            guard let image = await ScreenshotService.shared.captureWindow(windowID: window.id),
                  let jpeg = await ScreenshotService.shared.encodeAsJPEG(image, quality: Self.jpegQuality, maxDimension: Self.maxDimension) else { return }
            if let index = pending.firstIndex(where: { $0.windowID == shot.windowID && $0.at == shot.at }) {
                pending[index].jpeg = jpeg
            }
        }
    }

    /// Hand the newest shot taken in `bundleID` around `at` to its place, and
    /// write its image. Returns the window id and shot date to record.
    func claim(bundleID: String, at: Date, placeID: String) -> (windowID: UInt32, shotAt: Date?)? {
        let range = at.addingTimeInterval(-Self.claimWindow)...at.addingTimeInterval(60)
        guard let index = pending.lastIndex(where: { $0.bundleID == bundleID && range.contains($0.at) }) else { return nil }
        let shot = pending.remove(at: index)
        guard let jpeg = shot.jpeg else { return (shot.windowID, nil) }
        // Written before returning: the place advertises its shot as soon
        // as this returns. A ~100KB JPEG write is a few milliseconds.
        let url = Self.fileURL(for: placeID)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: url, options: .atomic)
        } catch {
            logger.error("Places: failed to write shot \(url.lastPathComponent): \(error.localizedDescription)")
            return (shot.windowID, nil)
        }
        return (shot.windowID, shot.at)
    }

    nonisolated static func remove(placeIDs: [String]) {
        for id in placeIDs {
            try? FileManager.default.removeItem(at: fileURL(for: id))
        }
    }

    /// The pid's frontmost normal window. The window list is ordered front
    /// to back, so the first layer-0 window it owns is the one in front.
    nonisolated static func frontWindow(pid: pid_t) -> (id: UInt32, title: String?)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? UInt32 else { continue }
            return (number, info[kCGWindowName as String] as? String)
        }
        return nil
    }

    /// The window's owner pid, when the window still exists.
    nonisolated static func ownerPID(of windowID: UInt32) -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID)) as? [[String: Any]],
              let info = list.first else { return nil }
        return info[kCGWindowOwnerPID as String] as? pid_t
    }
}
