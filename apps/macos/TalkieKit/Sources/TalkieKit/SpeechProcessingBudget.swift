import Foundation

/// Separate cold preparation from inference in the Agent's safety watchdog.
public enum SpeechProcessingBudget {
    public static let transcriptionSeconds: TimeInterval = 120
    public static let preparationSeconds: TimeInterval = 600
    /// Outer RPC includes both preparation and inference, not only inference.
    public static var requestSeconds: TimeInterval { preparationSeconds + transcriptionSeconds }

    public static func watchdogThreshold(preparingSeconds: TimeInterval) -> TimeInterval {
        guard preparingSeconds.isFinite, preparingSeconds >= 0 else { return transcriptionSeconds }
        // An uncompleted preparation has its own hard ceiling. Completed work
        // still receives the original inference budget, never an infinite wait.
        guard preparingSeconds <= preparationSeconds else { return preparationSeconds }
        return transcriptionSeconds + preparingSeconds
    }
}
