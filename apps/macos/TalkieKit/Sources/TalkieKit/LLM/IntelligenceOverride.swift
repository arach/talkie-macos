//
//  IntelligenceOverride.swift
//  TalkieKit
//
//  A debug switch for the fallback chain: pretend no harness and no key are
//  set up, so Apple's on-device model answers.
//

import Foundation

// MARK: - Debug override

/// Forces the "no harness, no key" state so the on-device fallback can be
/// tested without deleting a key or logging out of a harness. Set any of:
///   - `TALKIE_DEBUG_NO_HARNESS_NO_KEY=1` in the process environment,
///   - the shared setting `debug.intelligence.noHarnessNoKey` (dev builds),
///   - `IntelligenceOverride.forceNoHarnessNoKey` in-process (verification).
public enum IntelligenceOverride {
    public static let settingsKey = "debug.intelligence.noHarnessNoKey"

    nonisolated(unsafe) public static var forceNoHarnessNoKey = false

    public static var noHarnessNoKey: Bool {
        if forceNoHarnessNoKey { return true }
        if ProcessInfo.processInfo.environment["TALKIE_DEBUG_NO_HARNESS_NO_KEY"] == "1" { return true }
        return TalkieEnvironment.current == .dev && TalkieSharedSettings.bool(forKey: settingsKey)
    }
}
