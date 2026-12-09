//
//  MarkdownStudioDocumentTests.swift
//  TalkieKitTests
//
//  Drafts are the studio's unnamed buffers: they must round-trip through tab
//  persistence, title themselves from their text, and suggest a sane file
//  name the moment the user reaches for Save As….
//

#if os(macOS)
import Foundation
import Testing
@testable import TalkieKit

@Suite("MarkdownStudioDocument")
struct MarkdownStudioDocumentTests {
    @Test("draft identity survives persistence")
    func draftPersistedIDRoundTrip() {
        let draft = MarkdownStudioDocument.newDraft()
        #expect(draft.isDraft)
        #expect(!draft.isOnDisk)
        #expect(draft.id.hasPrefix("draft:"))
        #expect(MarkdownStudioDocument(persistedID: draft.id) == draft)
        #expect(MarkdownStudioDocument(persistedID: "draft:") == nil)
    }

    @Test("two drafts never collide")
    func draftsAreDistinct() {
        #expect(MarkdownStudioDocument.newDraft() != MarkdownStudioDocument.newDraft())
    }

    @Test("a draft's file lives in its own scratch folder")
    func draftStorageShape() {
        let draft = MarkdownStudioDocument.draft(id: "abc")
        let folder = try! #require(draft.studioFolder)
        #expect(folder.lastPathComponent == "abc")
        #expect(folder.deletingLastPathComponent().lastPathComponent == "drafts")
        #expect(draft.fileURL.lastPathComponent == "document.md")
        #expect(MarkdownStudioDocument.external(url: URL(fileURLWithPath: "/tmp/a.md")).studioFolder == nil)
    }

    @Test("title comes from the first heading, else the first real line")
    func derivedTitle() {
        #expect(MarkdownStudioDocument.derivedTitle(from: "") == nil)
        #expect(MarkdownStudioDocument.derivedTitle(from: "\n\n   \n---\n") == nil)
        #expect(MarkdownStudioDocument.derivedTitle(from: "# Launch plan\n\nbody") == "Launch plan")
        #expect(MarkdownStudioDocument.derivedTitle(from: "\n\njust a thought\n# later heading") == "just a thought")
        #expect(MarkdownStudioDocument.derivedTitle(from: "> quoted opener") == "quoted opener")
        #expect(MarkdownStudioDocument.derivedTitle(from: "- first bullet") == "first bullet")
    }

    @Test("long titles cut at a word boundary")
    func derivedTitleTruncates() {
        let long = "one two three four five six seven eight nine ten eleven twelve thirteen"
        let title = try! #require(MarkdownStudioDocument.derivedTitle(from: long, maxLength: 30))
        #expect(title.hasSuffix("…"))
        #expect(title.count <= 31)
        #expect(!title.dropLast().hasSuffix(" "))
    }

    @Test("suggested file name is safe and ends in .md")
    func suggestedFileName() {
        #expect(MarkdownStudioDocument.suggestedFileName(forTitle: nil) == "Untitled.md")
        #expect(MarkdownStudioDocument.suggestedFileName(forTitle: "Launch plan") == "Launch plan.md")
        #expect(MarkdownStudioDocument.suggestedFileName(forTitle: "a/b: c") == "a-b- c.md")
        #expect(MarkdownStudioDocument.suggestedFileName(forTitle: "long title cut…") == "long title cut.md")
        #expect(MarkdownStudioDocument.suggestedFileName(forTitle: "   ") == "Untitled.md")
    }
}
#endif
