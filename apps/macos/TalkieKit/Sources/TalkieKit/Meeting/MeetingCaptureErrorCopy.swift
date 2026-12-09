//
//  MeetingCaptureErrorCopy.swift
//  TalkieKit
//
//  User-facing sentences for meeting capture failures. Recorders and
//  Core Audio often surface Swift case names (`resumeRequiresFreshUserAction`);
//  those must never reach an alert.
//

import Foundation
import TalkieMeetingCore

public enum MeetingCaptureErrorCopy {
    public static let fallbackStart =
        "Could not start capturing this meeting."

    /// macOS 26 process-tap restore: the helper was launched, but Core Audio
    /// still wants the start to sit on a user click. A second Start from the
    /// menu is the recovery; Screen & System Audio Recording may also prompt.
    public static let needsFreshClick =
        "macOS needs another click to capture meeting audio. Use Start Meeting Recording again, and allow Screen & System Audio Recording if asked."

    public static func userFacingMessage(from error: Error) -> String {
        if let mapped = map(error.localizedDescription) { return mapped }
        let dumped = String(describing: error)
        if dumped != error.localizedDescription, let mapped = map(dumped) {
            return mapped
        }
        if looksLikeIdentifier(error.localizedDescription) { return fallbackStart }
        return error.localizedDescription
    }

    public static func userFacingMessage(from raw: String) -> String {
        if let mapped = map(raw) { return mapped }
        if looksLikeIdentifier(raw) { return fallbackStart }
        return raw
    }

    // MARK: - Private

    private static func map(_ raw: String) -> String? {
        // A finalize that ran out of room reaches here either as the typed
        // error's own sentence or, across the recorder's control socket, as the
        // `String(describing:)` dump of its case. Both must read the same.
        if let shortfall = MeetingDiskSpaceShortfall.parse(raw) {
            return MeetingDiskSpaceShortfall.message(
                requiredBytes: shortfall.requiredBytes,
                availableBytes: shortfall.availableBytes)
        }
        let haystack = raw.replacing(" ", with: "")
        if haystack.localizedStandardContains("resumeRequiresFreshUserAction")
            || haystack.localizedStandardContains("requiresFreshUserAction") {
            return needsFreshClick
        }
        return nil
    }

    /// A single camelCase or PascalCase token with no spaces — the dump of a
    /// Swift error case that never got a LocalizedError string.
    static func looksLikeIdentifier(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return false }
        guard trimmed.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        let letters = trimmed.filter(\.isLetter)
        guard letters.count >= 4 else { return false }
        let hasLower = letters.contains(where: \.isLowercase)
        let hasUpper = letters.contains(where: \.isUppercase)
        return hasLower && hasUpper
    }
}
