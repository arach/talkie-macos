//
//  TimeFormat.swift
//  TalkieKit
//
//  One way to write a time of day and one way to write a duration.
//
//    clock     9:03 AM          (the user's locale, never 24-hour "09:03")
//    length    0:07, 17:17      (m:ss in table columns, under an hour)
//              1h 02m           (an hour or more)
//    spelled   17m 17s, 1h 2m   (stat tiles and sentences, where m:ss
//                                would read as a clock time)
//

import Foundation

public enum TimeFormat {
    /// Time of day: "9:03 AM".
    public static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// A duration in a table column: m:ss under an hour, "1h 02m" above.
    public static func length(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3600 {
            return String(format: "%dh %02dm", total / 3600, total / 60 % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// A duration in a stat tile or a sentence: "17m 17s", "1h 2m", "42s".
    public static func spelled(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        if m > 0 { return s > 0 ? "\(m)m \(s)s" : "\(m)m" }
        return "\(s)s"
    }
}
