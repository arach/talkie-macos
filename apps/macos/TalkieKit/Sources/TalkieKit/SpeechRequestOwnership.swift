import Foundation

/// A cancelled or replaced recording cannot publish late inference, clear a
/// new recording, or paste into the next capture's target.
public enum SpeechRequestOwnership {
    public static func canCancelProcessing(audioIsDurable: Bool) -> Bool { audioIsDurable }
    public static func mayPublish(owner: UUID?, current: UUID?, taskCancelled: Bool) -> Bool {
        guard let owner, let current else { return false }
        return owner == current && !taskCancelled
    }
}
