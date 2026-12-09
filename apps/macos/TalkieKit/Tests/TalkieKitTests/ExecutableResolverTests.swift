import Foundation
import XCTest
@testable import TalkieKit

final class ExecutableResolverTests: XCTestCase {
    func testKnownCandidatesIncludeCodexAppBundle() {
        let candidates = ExecutableResolver.knownCandidates["codex"] ?? []
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        // Legacy standalone Codex.app.
        XCTAssertTrue(candidates.contains("/Applications/Codex.app/Contents/Resources/codex"))
        XCTAssertTrue(candidates.contains("\(home)/Applications/Codex.app/Contents/Resources/codex"))
    }

    func testKnownCandidatesIncludeChatGPTAppBundle() {
        // Codex now ships bundled inside the ChatGPT desktop app. Without these
        // candidates, resolvePath("codex") returns nil on machines that only have
        // ChatGPT.app, so OPENSCOUT_CODEX_BIN/CODEX_BIN never get exported and the
        // agent runtime falls through to a bare `codex` spawn ("Executable not
        // found in $PATH: codex").
        let candidates = ExecutableResolver.knownCandidates["codex"] ?? []
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        XCTAssertTrue(candidates.contains("/Applications/ChatGPT.app/Contents/Resources/codex"))
        XCTAssertTrue(candidates.contains("\(home)/Applications/ChatGPT.app/Contents/Resources/codex"))
    }

    func testChatGPTAppBundleIsProbedBeforeLegacyCodexApp() {
        // ChatGPT.app is the actively-maintained bundle; when both exist we want
        // the ChatGPT.app codex to win, so it must appear earlier in the list.
        let candidates = ExecutableResolver.knownCandidates["codex"] ?? []
        guard
            let chatGPTIndex = candidates.firstIndex(of: "/Applications/ChatGPT.app/Contents/Resources/codex"),
            let codexAppIndex = candidates.firstIndex(of: "/Applications/Codex.app/Contents/Resources/codex")
        else {
            return XCTFail("Expected both ChatGPT.app and Codex.app codex candidates")
        }
        XCTAssertLessThan(chatGPTIndex, codexAppIndex)
    }

    func testEnrichedPATHDirectoriesKeepsOnlyActiveFNMMultishellPath() throws {
        let fileManager = FileManager.default
        let homeURL = fileManager.temporaryDirectory
            .appending(path: "ExecutableResolverTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: homeURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: homeURL) }

        let activeMultishellRoot = homeURL
            .appending(path: ".local/state/fnm_multishells/current-shell", directoryHint: .isDirectory)
        try fileManager.createDirectory(
            at: activeMultishellRoot.appending(path: "bin", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )

        let staleMultishellRoot = homeURL
            .appending(path: ".local/state/fnm_multishells/stale-shell", directoryHint: .isDirectory)
        try fileManager.createDirectory(
            at: staleMultishellRoot.appending(path: "bin", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )

        let aliasBinURL = homeURL
            .appending(path: ".local/share/fnm/aliases/default/bin", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: aliasBinURL, withIntermediateDirectories: true)

        let nodeVersionBinURL = homeURL
            .appending(path: ".local/share/fnm/node-versions/v22.21.1/installation/bin", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: nodeVersionBinURL, withIntermediateDirectories: true)

        let directories = ExecutableResolver.enrichedPATHDirectories(
            environment: ["FNM_MULTISHELL_PATH": activeMultishellRoot.path],
            homeDirectory: homeURL.path
        )

        XCTAssertTrue(directories.contains(activeMultishellRoot.appending(path: "bin").path))
        XCTAssertTrue(directories.contains(aliasBinURL.path))
        XCTAssertTrue(directories.contains(nodeVersionBinURL.path))
        XCTAssertFalse(directories.contains(staleMultishellRoot.appending(path: "bin").path))
    }
}
