//
//  MeetingParticipantNameExtractor.swift
//  TalkieKit
//
//  Conservative, local-only parsing for post-meeting participant suggestions.
//

import Foundation

public enum MeetingParticipantNameExtractor {

    /// Finds explicit self-introductions and keeps the diarized speaker that
    /// said each name. Conversational contractions such as "I'm good" are
    /// rejected unless the candidate starts like a proper name; the explicit
    /// "my name is" form is accepted regardless of transcription casing.
    public static func transcriptCandidates(
        from turns: [MeetingSpeakerTurn]
    ) -> [(name: String, speakerID: String)] {
        let pattern = #"(?i)\b(i['’]m|i am|this is|my name is)\s+([^,.!?;:\n]{1,60})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var result: [(name: String, speakerID: String)] = []
        var seen: Set<String> = []

        for turn in turns {
            let range = NSRange(turn.text.startIndex..., in: turn.text)
            for match in regex.matches(in: turn.text, range: range) {
                guard match.numberOfRanges > 2,
                      let prefixRange = Range(match.range(at: 1), in: turn.text),
                      let candidateRange = Range(match.range(at: 2), in: turn.text) else { continue }

                let prefix = String(turn.text[prefixRange]).localizedLowercase
                let candidate = String(turn.text[candidateRange])
                guard let name = normalizedName(from: candidate) else { continue }
                guard prefix == "my name is" || startsWithUppercase(candidate) else { continue }

                let key = "\(turn.speakerID)|\(name.localizedLowercase)"
                guard seen.insert(key).inserted else { continue }
                result.append((name, turn.speakerID))
            }
        }

        return result
    }

    /// Calendar attendee fields already carry person semantics, so a valid
    /// one-to-four-word name is enough. Email addresses and control-like text
    /// are still rejected.
    public static func calendarName(from rawValue: String) -> String? {
        normalizedName(from: rawValue)
    }

    /// Accessibility trees contain a great deal of chrome. Accept strings
    /// with participant-specific affordance language, or direct multi-word
    /// values whose words have name-like capitalization. This intentionally
    /// rejects an unqualified single word rather than flooding the editor.
    public static func accessibilityName(from rawValue: String) -> String? {
        let lowered = rawValue.localizedLowercase
        let participantPrefixes = [
            "more options for ", "remove ", "unpin ", "pin ", "spotlight ",
            "microphone on for ", "microphone off for ",
            "camera on for ", "camera off for ",
        ]
        let participantSuffixes = [" (you)", " (me)", " (host)", " (co-host)"]
        let hasParticipantMarker = participantPrefixes.contains { lowered.contains($0) }
            || participantSuffixes.contains { lowered.hasSuffix($0) }
            || lowered.contains(", participant")
            || lowered.contains(", attendee")

        guard let name = normalizedName(from: rawValue) else { return nil }
        if hasParticipantMarker { return name }

        let words = name.split(whereSeparator: \.isWhitespace)
        guard 2...4 ~= words.count else { return nil }
        let lowercaseParticles: Set<String> = ["al", "bin", "da", "de", "del", "di", "la", "van", "von"]
        guard words.allSatisfy({ word in
            lowercaseParticles.contains(word.localizedLowercase)
                || startsWithUppercase(String(word))
        }) else { return nil }
        return name
    }

    private static func normalizedName(from rawValue: String) -> String? {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        let prefixes = [
            "More options for ", "Remove ", "Unpin ", "Pin ", "Spotlight ",
            "Microphone on for ", "Microphone off for ",
            "Camera on for ", "Camera off for ",
        ]
        for prefix in prefixes where value.localizedCaseInsensitiveContains(prefix) {
            if let range = value.range(of: prefix, options: .caseInsensitive) {
                value = String(value[range.upperBound...])
                break
            }
        }

        if let comma = value.firstIndex(of: ",") {
            value = String(value[..<comma])
        }
        for suffix in [" (you)", " (me)", " (host)", " (co-host)"] {
            if value.localizedLowercase.hasSuffix(suffix) {
                value.removeLast(suffix.count)
            }
        }

        let stopWords: Set<String> = [
            "and", "but", "from", "with", "calling", "here", "today", "the", "a", "an",
        ]
        var words: [Substring] = []
        for word in value.split(whereSeparator: \.isWhitespace) {
            if stopWords.contains(word.localizedLowercase) { break }
            words.append(word)
            if words.count == 4 { break }
        }

        guard 1...4 ~= words.count else { return nil }
        value = words.joined(separator: " ")
        guard value.count >= 2,
              !value.contains(where: { $0.isNumber }),
              !value.contains("@"),
              !value.contains(":"),
              !value.contains("/") else { return nil }

        let blocked: Set<String> = [
            "add people", "ask to join", "camera", "captions", "chat", "close", "copy", "details",
            "end meeting", "everyone", "find names", "google meet", "join audio", "leave",
            "lower hand", "meeting", "meeting details", "microphone", "more options", "mute",
            "name speakers", "open chat", "original sound", "participants", "people", "present",
            "raise hand", "recording", "save names", "screen share", "share screen", "speaker",
            "start meeting", "talkie", "turn on captions", "unmute", "video", "you", "zoom",
        ]
        guard !blocked.contains(value.localizedLowercase) else { return nil }

        let allowed = CharacterSet.letters
            .union(CharacterSet(charactersIn: "-'’. "))
        guard value.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return value
    }

    private static func startsWithUppercase(_ value: String) -> Bool {
        guard let scalar = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .unicodeScalars.first else { return false }
        return CharacterSet.uppercaseLetters.contains(scalar)
    }
}
