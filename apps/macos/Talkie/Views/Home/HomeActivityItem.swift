import AppKit
import SwiftUI
import TalkieKit

enum HomeFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case dictations = "Dictations"
    case meetings = "Meetings"
    case memos = "Memos"
    case notes = "Notes"
    case captures = "Captures"

    var id: Self { self }

    func admits(_ kind: HomeActivityItem.Kind) -> Bool {
        switch self {
        case .all: true
        case .dictations: kind == .dictation
        case .meetings: kind == .meeting
        case .memos: kind == .memo
        case .notes: kind == .note
        case .captures: kind == .capture
        }
    }
}

struct HomeMenuItem: Identifiable {
    let id = UUID()
    let label: String
    let systemImage: String
    var isDestructive = false
    let action: () -> Void

    init(_ label: String, _ systemImage: String, isDestructive: Bool = false, action: @escaping () -> Void) {
        self.label = label
        self.systemImage = systemImage
        self.isDestructive = isDestructive
        self.action = action
    }
}

struct HomeActivityItem: Identifiable {
    enum Kind: String {
        case dictation, meeting, memo, note, capture
    }

    let id: UUID
    let kind: Kind
    let title: String
    /// Faint text after the title: a capture's dimensions.
    var detail: String?
    var app: AppContext?
    /// A meeting's speaker count, shown where a dictation shows its app.
    var speakerCount: Int?
    var thumbnail: URL?
    var wordCount: Int?
    var duration: Double?
    let date: Date
    var shortcut: Int?
    let open: () -> Void
    var menu: [HomeMenuItem] = []
}

struct HomeStarter: Identifiable {
    var id: String { label }
    let kind: HomeActivityItem.Kind
    let label: String
    let keys: String
    let action: () -> Void
}


/// Converts the bounded Home snapshot into rows and their actions.
@MainActor
struct HomeActivityBuilder {
    let actions: HomeActions
    let presentation: HomeRowPresentation
    let openCapture: (HomeCapture) -> Void

    func items(snapshot: TalkieHomeSnapshot, meetings: [TalkieObject], captures: [HomeCapture], filter: HomeFilter) -> [HomeActivityItem] {
        var items: [HomeActivityItem] = []
        if filter.admits(.dictation) { items += snapshot.dictations.map(dictationItem) }
        if filter.admits(.meeting) { items += meetings.map(meetingItem) }
        if filter.admits(.memo) { items += snapshot.memos.map(memoItem) }
        if filter.admits(.note) { items += snapshot.notes.map(noteItem) }
        if filter.admits(.capture) { items += captures.prefix(TalkieHomeSnapshot.recentLimits["capture", default: 12]).map(captureItem) }
        items.sort { $0.date > $1.date }
        for index in items.indices.prefix(9) { items[index].shortcut = index + 1 }
        return items
    }

    private func memoItem(_ recording: TalkieObject) -> HomeActivityItem {
        HomeActivityItem(
            id: recording.id,
            kind: .memo,
            title: rowLine(for: recording),
            wordCount: recording.wordCount,
            duration: recording.duration,
            date: recording.createdAt,
            open: { actions.open(recording, in: .recordings) },
            menu: [
                .init("Open", "arrow.up.right.square") { actions.open(recording, in: .recordings) },
                .init("Copy text", "doc.on.doc") { HomeActions.copyToPasteboard(recording.text) },
                .init("Share…", "square.and.arrow.up") { HomeActions.share(string: recording.text) },
                .init("Delete", "trash", isDestructive: true) {
                    actions.delete(recording)
                },
            ]
        )
    }

    private func dictationItem(_ recording: TalkieObject) -> HomeActivityItem {
        HomeActivityItem(
            id: recording.id,
            kind: .dictation,
            title: rowLine(for: recording),
            app: recording.appContext,
            wordCount: recording.wordCount,
            duration: recording.duration,
            date: recording.createdAt,
            open: { actions.open(recording, in: .dictations) },
            menu: [
                .init("Open", "arrow.up.right.square") { actions.open(recording, in: .dictations) },
                .init("Copy text", "doc.on.doc") { HomeActions.copyToPasteboard(recording.text) },
                .init("Promote to memo", "arrow.up.doc") {
                    actions.promoteToMemo(recording)
                },
                .init("Share…", "square.and.arrow.up") { HomeActions.share(string: recording.text) },
                .init("Delete", "trash", isDestructive: true) {
                    actions.delete(recording)
                },
            ]
        )
    }

    private func meetingItem(_ recording: TalkieObject) -> HomeActivityItem {
        let open = { actions.openMeeting(recording.id) }
        return HomeActivityItem(
            id: recording.id,
            kind: .meeting,
            title: Self.meetingTitle(recording),
            app: recording.appContext,
            speakerCount: presentation.showsMeetingSpeakerCount ? Self.speakerCount(recording) : nil,
            wordCount: nil,
            duration: recording.duration,
            date: recording.createdAt,
            open: open,
            menu: [.init("Open", "arrow.up.right.square", action: open)]
        )
    }

    private func noteItem(_ recording: TalkieObject) -> HomeActivityItem {
        HomeActivityItem(
            id: recording.id,
            kind: .note,
            title: noteTitle(for: recording),
            wordCount: recording.wordCount,
            date: recording.createdAt,
            // Via the Library, so the note inspector mounts.
            open: { actions.open(recording, in: .recordings) },
            menu: [
                .init("Open", "arrow.up.right.square") { actions.open(recording, in: .recordings) },
                .init("Copy text", "doc.on.doc") { HomeActions.copyToPasteboard(recording.text) },
                .init("Delete", "trash", isDestructive: true) {
                    actions.delete(recording)
                },
            ]
        )
    }

    private func captureItem(_ item: HomeCapture) -> HomeActivityItem {
        var menu: [HomeMenuItem] = []
        if let url = item.fileURL {
            menu = [
                .init("Open", "photo.on.rectangle") { openCapture(item) },
                .init("Preview", "eye") { NSWorkspace.shared.open(url) },
                .init("Quick copy", "doc.on.doc") { HomeActions.copyImage(at: url) },
            ]
        }
        return HomeActivityItem(
            id: item.id,
            kind: .capture,
            title: item.line,
            detail: item.meta.isEmpty ? nil : item.meta,
            thumbnail: item.fileURL,
            date: item.date,
            open: { openCapture(item) },
            menu: menu
        )
    }

    /// People who spoke, from the speaker turns already on the row's object.
    private static func speakerCount(_ meeting: TalkieObject) -> Int? {
        let count = MeetingSpeakerPalette.speakerCount(in: meeting.assets?.speakerTurns ?? [])
        return count > 0 ? count : nil
    }

    private static func meetingTitle(_ meeting: TalkieObject) -> String {
        if MeetingCaptureDisplay.isPlaceholderTitle(meeting.title) {
            return MeetingCaptureDisplay.placeholderHeadline(duration: meeting.duration)
        }
        return meeting.title ?? MeetingCaptureDisplay.placeholderHeadline(duration: meeting.duration)
    }

    private func rowLine(for recording: TalkieObject) -> String {
        let text = (recording.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? (recording.title ?? "Untitled") : text
    }

    private func noteTitle(for recording: TalkieObject) -> String {
        if let title = recording.title, !title.isEmpty { return title }
        let text = (recording.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let first = text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        return first.isEmpty ? "Untitled note" : first
    }

}
