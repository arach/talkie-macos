//
//  MeetingNotes.swift
//  TalkieKit
//
//  TLK-039 M5: structured notes produced from a meeting's diarized speaker
//  turns. Notes are runs, like annotation runs: each generation is a new run,
//  selection is a single pointer, and a run remembers which annotation
//  revision it consumed so the re-emit rule can tell stale notes from current.
//

import Foundation

/// One generated set of meeting notes.
/// One subject the meeting spent a stretch of time on.
///
/// A theme is the notes run's opinion about STRUCTURE, kept separate from the
/// prose fields for the reason the digest keeps passages separate from notes:
/// the tape is a control, and a control cannot wait on a provider. Passages
/// are derived from the audio and always exist; themes decorate them when a
/// run has said what the meeting was about, and are matched onto passages by
/// time overlap rather than by index, so a run written against an earlier
/// segmentation still lands on the right spans.
public struct MeetingNotesTheme: Codable, Sendable, Equatable {
    public var title: String
    public var summary: String?
    public var startSeconds: TimeInterval
    public var endSeconds: TimeInterval

    public init(
        title: String,
        summary: String? = nil,
        startSeconds: TimeInterval,
        endSeconds: TimeInterval
    ) {
        self.title = title
        self.summary = summary
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

public struct MeetingNotesRun: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var createdAt: Date
    /// The annotation run whose speaker turns this run consumed.
    public var sourceAnnotationRunID: String?
    /// Revision of the merge output consumed; the re-emit rule regenerates
    /// notes when the selected annotation's revision moves past this.
    public var sourceRevision: Int
    public var provider: String
    public var model: String?
    /// Full rendered notes document (markdown).
    public var markdown: String
    /// Structured extraction, mirrored in the markdown.
    public var summary: String?
    public var decisions: [String]?
    public var actionItems: [MeetingActionItem]?
    /// Subjects this run split the meeting into, in time order. Absent on
    /// older runs and on failures; the digest simply carries no themes then.
    public var themes: [MeetingNotesTheme]?
    public var status: String   // "success" | "failed"
    public var error: String?

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        sourceAnnotationRunID: String? = nil,
        sourceRevision: Int = 1,
        provider: String,
        model: String? = nil,
        markdown: String,
        summary: String? = nil,
        decisions: [String]? = nil,
        actionItems: [MeetingActionItem]? = nil,
        themes: [MeetingNotesTheme]? = nil,
        status: String = "success",
        error: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.sourceAnnotationRunID = sourceAnnotationRunID
        self.sourceRevision = sourceRevision
        self.provider = provider
        self.model = model
        self.markdown = markdown
        self.summary = summary
        self.decisions = decisions
        self.actionItems = actionItems
        self.themes = themes
        self.status = status
        self.error = error
    }
}

public struct MeetingActionItem: Codable, Sendable, Equatable {
    public var text: String
    /// Speaker label of the owner when the model attributed one ("You", "Speaker 1").
    public var owner: String?

    public init(text: String, owner: String? = nil) {
        self.text = text
        self.owner = owner
    }
}
