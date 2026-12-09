//
//  TalkieInternalDrag.swift
//  TalkieKit
//
//  Private pasteboard marker for drags that originate inside Talkie surfaces.
//

import AppKit
import UniformTypeIdentifiers

public enum TalkieInternalDrag {
    public static let typeIdentifier = "to.talkie.app.internal-drag"
    public static let utType = UTType(exportedAs: typeIdentifier)
    public static let pasteboardType = NSPasteboard.PasteboardType(typeIdentifier)

    /// Export gestures must never become an import in another Talkie surface.
    public static func exportOperation(for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    /// Compare canonical file locations before a provider representation is copied.
    /// A different file with identical contents is intentionally still importable.
    public static func isStoredFile(_ url: URL, roots: [URL]? = nil) -> Bool {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return false }
        let file = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let directories = roots ?? [AttachmentStorage.attachmentsDirectory, ScreenshotStorage.screenshotsDirectory]
        return directories.contains { root in
            let components = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            return file.count > components.count && file.starts(with: components)
        }
    }

    public static func isInternal(_ providers: [NSItemProvider]) -> Bool {
        providers.contains { provider in
            provider.registeredTypeIdentifiers.contains(typeIdentifier)
                || provider.hasItemConformingToTypeIdentifier(typeIdentifier)
        }
    }

    @discardableResult
    public static func mark(_ provider: NSItemProvider, sourceURL: URL? = nil) -> NSItemProvider {
        if let sourceURL {
            provider.registerObject(sourceURL as NSURL, visibility: .all)
        }
        provider.registerDataRepresentation(
            forTypeIdentifier: typeIdentifier,
            visibility: .all
        ) { completion in
            completion(Data("talkie-internal-drag".utf8), nil)
            return nil
        }
        return provider
    }

    public static func pasteboardItem(for url: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: NSPasteboard.PasteboardType(UTType.fileURL.identifier))
        item.setString(url.absoluteString, forType: NSPasteboard.PasteboardType(UTType.url.identifier))
        item.setString("1", forType: pasteboardType)
        return item
    }
}
