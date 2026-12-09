import Foundation

/// Cross-app invalidation only; dictionary contents stay in their canonical local files.
public enum DictionaryStoreChange {
    public static var notification: Notification.Name {
        Notification.Name("\(TalkieEnvironment.current.sharedSettingsSuite).dictionaryChanged")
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
