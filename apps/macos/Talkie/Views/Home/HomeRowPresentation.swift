import AppKit
import SwiftUI
import TalkieKit

/// How the kind column draws its mark. DEBUG builds read
/// `TALKIE_DEBUG_HOME_KIND` (glyph, glyphMeeting, tint, compact) so the
/// options can be compared in the real app; release draws `.square`.
enum HomeRowPresentation: String {
    /// A 6 pt square: filled for spoken kinds, hollow for the rest.
    case square
    /// The Library's kind glyph beside the kind word.
    case glyph
    /// `glyph`, and a meeting's app column shows how many people spoke.
    case glyphMeeting
    /// The square, tinted per kind.
    case tint
    /// The glyph alone in a narrow column, with the meeting detail.
    case compact

    static let current: HomeRowPresentation = {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["TALKIE_DEBUG_HOME_KIND"],
           let style = HomeRowPresentation(rawValue: raw) {
            return style
        }
        #endif
        return .square
    }()

    var drawsGlyph: Bool { self == .glyph || self == .glyphMeeting || self == .compact }
    var showsKindWord: Bool { self != .compact }
    var showsMeetingSpeakerCount: Bool { self == .glyphMeeting || self == .compact }
    var kindColumnWidth: CGFloat { self == .compact ? 28 : 92 }
}

extension HomeActivityItem.Kind {
    /// The Library's source glyph for each kind (LibraryList `sourceGlyph`),
    /// so a meeting carries the same mark in both tables.
    var systemImageName: String {
        switch self {
        case .dictation: "waveform"
        case .meeting: "person.2"
        case .note: "doc.text"
        case .memo: "mic"
        case .capture: "viewfinder"
        }
    }
}
