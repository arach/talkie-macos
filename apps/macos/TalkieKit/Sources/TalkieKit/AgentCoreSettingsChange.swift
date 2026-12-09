import Foundation

/// Invalidates cached model/context choices. Values remain in the existing shared defaults.
public enum AgentCoreSettingsChange {
    public static var notification: Notification.Name {
        Notification.Name("\(TalkieEnvironment.current.sharedSettingsSuite).coreSettingsChanged")
    }

    public static var sender: String { String(ProcessInfo.processInfo.processIdentifier) }

    public static func post() {
        // Flush shared preference changes before the other process reloads them.
        TalkieSharedSettings.synchronize()
        DistributedNotificationCenter.default().postNotificationName(
            notification, object: sender, userInfo: nil, deliverImmediately: true
        )
    }
}
