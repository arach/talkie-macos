// Run: python3 scripts/tests/test-embedded-terminal-capability.py
// Compiles the real registry, parser, tab model, PTY process, and capability.
// These stubs isolate app dependencies and force every configuration path into
// the fixture passed by the runner. No actual shell or user settings are used.
import Foundation

struct Log {
    enum Category { case system }
    init(_ category: Category) {}
    func info(_ message: String, detail: String? = nil) {}
    func warning(_ message: String, detail: String? = nil) {}
    func error(_ message: String, error: Error) {}
}

enum TalkieEnvironment {
    case production, dev
    static let current = Self.dev
    static var fixtureRoot: URL { URL(fileURLWithPath: CommandLine.arguments[1]) }
    func consoleConfigurationDirectory(in unusedHome: URL) -> URL { Self.fixtureRoot }
    func consoleGlobalConfigurationURL(in unusedHome: URL) -> URL {
        Self.fixtureRoot.appending(path: ".talkierc.dev")
    }
    var appSupportDirectory: URL { Self.fixtureRoot.appending(path: "AppSupport") }
    func componentAppSupportDirectory(named component: String) -> URL {
        appSupportDirectory.appending(path: component)
    }
}

enum AgentHarnessProfile {
    case claude, openCode
    var isAvailable: Bool { false }
    struct LaunchSpec {
        let executableURL: URL
        let arguments: [String]
        let workingDirectoryURL: URL
        let environment: [String: String]
    }
}

enum ExecutableResolver {
    static func resolve(_ name: String) -> URL? { nil }
}

enum TabPresets {
    static let bundled: [TabDefinition] = []
    static let legacyClaudeAuthBridgeEnv = ["LEGACY_AUTH": "fixture"]
}

enum TabEnvResolver {
    struct ResolutionResult { let resolved: [String: String]; let errors: [String] }
    static func resolve(tabEnv: [String: String], globalEnv: [String: String], secretsFiles: [String]) -> ResolutionResult {
        preconditionFailure("The disabled console must not resolve environment or secrets")
    }
}

@main
struct EmbeddedTerminalCapabilityTests {
    @MainActor
    static func main() throws {
        let root = TalkieEnvironment.fixtureRoot
        let files = FileManager.default
        let enabled = CommandLine.arguments[2] == "enabled"
        precondition(EmbeddedTerminalCapability.isEnabled == enabled)
        let registry = TabDefinitionRegistry.shared

        if enabled {
            // Positive control: this exact registry can seed its scripts when
            // explicitly compiled in. It never starts a shell in this test.
            registry.prepareForAppLaunch()
            for name in ["talkie-shell.init.zsh", "bridge-logs.init.zsh"] {
                precondition(files.fileExists(atPath: root.appending(path: "tabs/\(name)").path))
            }
            print("PASS: explicit developer opt-in enables isolated registry seeding")
            return
        }

        registry.prepareForAppLaunch()
        registry.bootstrap()
        registry.reload()
        let freshContents = try files.contentsOfDirectory(atPath: root.path)
        precondition(freshContents.isEmpty,
                     "Disabled launch seeded console files")

        let tab = try TalkieRCParser.parseTabDefinition(from: """
        id = "claude"
        label = "Existing tab"
        harness = "claude-code"
        [env]
        LEGACY_AUTH = "fixture"
        """)
        let tabs = root.appending(path: "tabs")
        try files.createDirectory(at: tabs, withIntermediateDirectories: true)
        let existingFiles = [
            root.appending(path: ".talkierc.dev"): "# Existing global config\n",
            root.appending(path: ".zshrc"): "# Existing user shell config\n",
            tabs.appending(path: "claude.talkierc"): TalkieRCParser.serialize(tab),
            tabs.appending(path: "talkie-shell.init.zsh"): "# Existing shell script\n",
        ]
        for (url, contents) in existingFiles { try contents.write(to: url, atomically: true, encoding: .utf8) }

        registry.prepareForAppLaunch()
        registry.bootstrap()
        registry.reload()
        registry.create(tab)
        registry.update(tab.id, tab)
        registry.delete(tab.id)
        precondition(registry.duplicate(tab.id) == nil)
        precondition(registry.tabs.isEmpty && registry.revision == 0,
                     "Disabled registry read or watched saved tab definitions")
        for (url, contents) in existingFiles {
            let currentContents = try String(contentsOf: url, encoding: .utf8)
            precondition(currentContents == contents,
                         "Disabled registry changed an existing file")
        }
        let savedContents = try files.contentsOfDirectory(atPath: tabs.path)
        precondition(savedContents.count == 2,
                     "Disabled registry added support scripts")

        let marker = root.appending(path: "unexpected-pty-child")
        let process = ManagedAgentPTYProcess()
        do {
            // A regression would only touch a marker in this fixture, never
            // execute an interactive shell or source the user's dotfiles.
            try process.start(spec: .init(executableURL: URL(fileURLWithPath: "/usr/bin/touch"),
                                          arguments: [marker.path], workingDirectoryURL: root, environment: [:]))
            preconditionFailure("Disabled build started a PTY")
        } catch ManagedAgentPTYProcess.PTYError.unableToLaunch(let message) {
            precondition(message == EmbeddedTerminalCapability.unavailableMessage)
        }
        precondition(!files.fileExists(atPath: marker.path))
        print("PASS: disabled bootstrap leaves fresh/existing files untouched and PTY start is rejected")
    }
}
