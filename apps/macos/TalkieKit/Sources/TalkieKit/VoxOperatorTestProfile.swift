import Foundation

/// An opt-in app identity, not a third deployment backend. Production and the
/// ordinary developer apps keep their deployed identifiers and data unchanged.
public enum VoxOperatorTestProfile {
    public static func isEnabled(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return bundleIdentifier.hasPrefix("to.talkie.") && bundleIdentifier.hasSuffix(".vox.dev")
    }
    public static var isEnabled: Bool { isEnabled(bundleIdentifier: Bundle.main.bundleIdentifier) }
    public static var devSuffix: String { isEnabled ? ".vox.dev" : ".dev" }
    public static func port(_ normal: Int, enabled: Bool = isEnabled) -> Int { normal + (enabled ? 1_000 : 0) }
    public static func capabilityURL(in home: URL = .homeDirectory) -> URL {
        home.appending(path: ".vox-dev/talkie", directoryHint: .isDirectory).appending(path: "runtime.json")
    }
    public static func applicationsDirectory(in home: URL = .homeDirectory) -> URL {
        home.appending(path: "Applications/dev/TalkieVox", directoryHint: .isDirectory)
    }

    /// Discovery must never silently fall through to the installed Vox host.
    /// A .vox.dev executable always chooses its own private capability file;
    /// ambient socket/token overrides cannot redirect it to a different host.
    public static func speechEnvironment(_ environment: [String: String], enabled: Bool,
                                         home: URL = .homeDirectory) -> [String: String] {
        guard enabled else { return environment }
        var selected = environment
        selected.removeValue(forKey: "VOX_SOCKET_PATH")
        selected.removeValue(forKey: "VOX_AUTH_TOKEN")
        selected["VOX_RUNTIME_PATH"] = capabilityURL(in: home).path
        return selected
    }
}
