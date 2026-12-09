//
//  TalkieObjectMeeting.swift
//  TalkieKit
//
//  TLK-039: display-timeline assembly for `.meeting` TalkieObjects.
//  Pure logic, shared so the UI layer stays declarative and the merge
//  ordering is testable without rendering.
//

import Foundation

/// One row in the meeting conversation view: either a speaker turn or an
/// inline pause marker ("paused 4:12–4:50"), so a user-initiated pause gap
/// is never mistaken for a transcription failure.
public enum MeetingTimelineEntry: Equatable, Sendable {
    case turn(MeetingSpeakerTurn)
    case pause(MeetingPauseRange)
}

public enum MeetingTimeline {
    /// Merge speaker turns and pause ranges into display order.
    ///
    /// Both inputs may arrive unordered; entries sort by start time on the
    /// session timeline. A pause sorts before a turn that starts at the same
    /// instant (capture resumed into the next turn). Open-ended pauses
    /// (`end == nil`, still paused at finalize) keep their position by
    /// `start`.
    public static func entries(
        turns: [MeetingSpeakerTurn],
        pauses: [MeetingPauseRange]
    ) -> [MeetingTimelineEntry] {
        var merged: [(start: TimeInterval, entry: MeetingTimelineEntry)] = []
        merged.reserveCapacity(turns.count + pauses.count)
        for turn in turns {
            merged.append((turn.start, .turn(turn)))
        }
        for pause in pauses {
            merged.append((pause.start, .pause(pause)))
        }
        // Stable sort keeps same-speaker input order; pauses win ties so the
        // marker lands before the turn that follows the resume.
        return merged
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                if case .pause = lhs.entry, case .turn = rhs.entry { return true }
                return false
            }
            .map(\.entry)
    }

    /// Format a session-timeline offset as m:ss (h:mm:ss past one hour) for
    /// turn timestamps and pause markers.
    public static func timestampLabel(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours):\(String(format: "%02d:%02d", minutes, secs))"
        }
        return "\(minutes):\(String(format: "%02d", secs))"
    }

    /// "paused 4:12–4:50" — open-ended pauses read "paused from 4:12".
    public static func pauseLabel(_ pause: MeetingPauseRange) -> String {
        if let end = pause.end {
            return "paused \(timestampLabel(pause.start))–\(timestampLabel(end))"
        }
        return "paused from \(timestampLabel(pause.start))"
    }
}
