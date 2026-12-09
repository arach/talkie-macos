import AppKit
import Testing
@testable import TalkieKit

@Test("Internal drag marker tags item providers")
func internalDragMarkerTagsItemProviders() {
    let provider = NSItemProvider()

    #expect(!TalkieInternalDrag.isInternal([provider]))

    TalkieInternalDrag.mark(provider)

    #expect(TalkieInternalDrag.isInternal([provider]))
}

@Test("Internal drag pasteboard item carries file URL and marker")
func internalDragPasteboardItemCarriesFileURLAndMarker() throws {
    let url = URL(fileURLWithPath: "/Users/example/Desktop/capture.png")
    let item = TalkieInternalDrag.pasteboardItem(for: url)

    #expect(item.string(forType: TalkieInternalDrag.pasteboardType) == "1")
    #expect(item.string(forType: NSPasteboard.PasteboardType("public.file-url")) == url.absoluteString)
    #expect(item.string(forType: NSPasteboard.PasteboardType("public.url")) == url.absoluteString)
}

@Test("Capture export drags copy outward and reject same-app drops")
func internalDragExportOperations() {
    #expect(TalkieInternalDrag.exportOperation(for: .withinApplication).isEmpty)
    #expect(TalkieInternalDrag.exportOperation(for: .outsideApplication) == .copy)
}

@Test("Stored file identity resolves aliases without deduplicating external copies")
func internalDragStoredFileIdentity() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appending(path: "Attachments")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let stored = root.appending(path: "capture.png")
    let external = directory.appending(path: "capture.png")
    let alias = directory.appending(path: "alias.png")
    try Data([1, 2, 3]).write(to: stored)
    try FileManager.default.copyItem(at: stored, to: external)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: stored)
    #expect(TalkieInternalDrag.isStoredFile(stored, roots: [root]))
    #expect(TalkieInternalDrag.isStoredFile(alias, roots: [root]))
    #expect(!TalkieInternalDrag.isStoredFile(external, roots: [root]))
    #expect(!TalkieInternalDrag.isStoredFile(root.appending(path: "missing.png"), roots: [root]))
    let sibling = directory.appending(path: "Attachments-copy")
    try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
    let siblingFile = sibling.appending(path: "capture.png")
    try FileManager.default.copyItem(at: stored, to: siblingFile)
    #expect(!TalkieInternalDrag.isStoredFile(siblingFile, roots: [root]))
}

@Test("Detail drag keeps its original URL alongside image representations")
func internalDragPreservesSourceURL() {
    let source = URL(fileURLWithPath: "/example/capture.png")
    let provider = TalkieInternalDrag.mark(NSItemProvider(), sourceURL: source)
    #expect(provider.hasItemConformingToTypeIdentifier("public.file-url"))
    #expect(TalkieInternalDrag.isInternal([provider]))
}
