import Foundation
import TalkieKit

/// Type filter for the title toggle (All/Memos/Dictations)
enum RecordingTypeFilter: String, CaseIterable, Hashable {
    case all, memos, meetings, dictations, captures, notes

    var label: String {
        switch self {
        case .all: return "All"
        case .memos: return "Memos"
        case .meetings: return "Meetings"
        case .dictations: return "Dictations"
        case .captures: return "Captures"
        case .notes: return "Notes"
        }
    }

    var semanticFilter: SemanticFilter {
        switch self {
        case .all: return .all
        case .memos: return .memos
        case .meetings: return .meetings
        case .dictations: return .dictations
        case .captures: return .captures
        case .notes: return .notes
        }
    }
}
