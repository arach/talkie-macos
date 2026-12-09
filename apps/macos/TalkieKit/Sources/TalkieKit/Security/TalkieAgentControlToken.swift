#if os(macOS)
import Darwin
import Foundation
import Security

/// A local bearer credential shared by Talkie and TalkieAgent for mutating the
/// Agent's loopback-only control surface.
///
/// The token lives below the environment-specific Application Support root,
/// so production and development never share credentials. The containing
/// directory is owner-only and the file is mode 0600. This keeps browser
/// sandboxes and other accounts from turning a loopback request into an
/// implicit meeting-recording command.
public enum TalkieAgentControlToken {
    public enum TokenError: LocalizedError {
        case invalidTokenFile(URL)
        case randomGenerationFailed(OSStatus)
        case lockFailed(URL, Int32)

        public var errorDescription: String? {
            switch self {
            case .invalidTokenFile(let url):
                return "The TalkieAgent control token is invalid at \(url.path)"
            case .randomGenerationFailed(let status):
                return "Could not generate a TalkieAgent control token (\(status))"
            case .lockFailed(let url, let code):
                return "Could not lock the TalkieAgent control token at \(url.path) (errno \(code))"
            }
        }
    }

    public static let byteCount = 32
    public static let filename = "agent-control-token"

    public static func tokenURL(
        environment: TalkieEnvironment = .current,
        applicationSupportDirectory: URL = .applicationSupportDirectory
    ) -> URL {
        environment
            .appSupportDirectory(in: applicationSupportDirectory)
            .appending(path: "Bridge", directoryHint: .isDirectory)
            .appending(path: filename)
    }

    /// Read the credential written by TalkieAgent. Clients must not create it:
    /// only the process that owns the listening socket establishes authority.
    public static func read(
        environment: TalkieEnvironment = .current,
        applicationSupportDirectory: URL = .applicationSupportDirectory
    ) throws -> String {
        let url = tokenURL(
            environment: environment,
            applicationSupportDirectory: applicationSupportDirectory)
        let value = try String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValid(value) else { throw TokenError.invalidTokenFile(url) }
        return value
    }

    /// Load the stable credential or create it once. A sidecar `flock` closes
    /// the first-launch race between duplicate Agent processes; the token is
    /// persisted before the HTTP listener becomes reachable.
    public static func loadOrCreate(
        environment: TalkieEnvironment = .current,
        applicationSupportDirectory: URL = .applicationSupportDirectory
    ) throws -> String {
        let url = tokenURL(
            environment: environment,
            applicationSupportDirectory: applicationSupportDirectory)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o700))],
            ofItemAtPath: directory.path)

        let lockURL = directory.appending(path: ".\(filename).lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw TokenError.lockFailed(lockURL, errno) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else {
            throw TokenError.lockFailed(lockURL, errno)
        }
        defer { _ = flock(descriptor, LOCK_UN) }

        if let existing = try? read(
            environment: environment,
            applicationSupportDirectory: applicationSupportDirectory) {
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o600))],
                ofItemAtPath: url.path)
            return existing
        }

        let token = try generate()
        let temporaryURL = directory.appending(path: ".\(filename).\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try Data(token.utf8).write(to: temporaryURL, options: .withoutOverwriting)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: temporaryURL.path)
        guard rename(temporaryURL.path, url.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return token
    }

    public static func isValid(_ token: String) -> Bool {
        token.utf8.count == byteCount * 2
            && token.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (97...102).contains(byte)
            }
    }

    private static func generate() throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw TokenError.randomGenerationFailed(status) }
        let hexadecimal = Array("0123456789abcdef".utf8)
        var encoded = [UInt8]()
        encoded.reserveCapacity(byteCount * 2)
        for byte in bytes {
            encoded.append(hexadecimal[Int(byte >> 4)])
            encoded.append(hexadecimal[Int(byte & 0x0f)])
        }
        return String(decoding: encoded, as: UTF8.self)
    }
}
#endif
