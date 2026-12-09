#if os(macOS)
import Foundation
import Testing
@testable import TalkieKit

@Suite("Document history process execution")
struct DocumentProcessTests {
    @Test("A child wait does not re-enter the main run loop")
    @MainActor
    func doesNotReenterInitialization() {
        let callback = CallbackState()
        let timer = Timer(timeInterval: 0.01, repeats: false) { _ in
            MainActor.assumeIsolated { callback.didRun = true }
        }
        RunLoop.main.add(timer, forMode: .default)
        defer { timer.invalidate() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["0.15"]
        let result = DocumentProcess.run(process, captureOutput: false)

        #expect(result.status == 0)
        #expect(!callback.didRun)
    }

    @Test("Output is drained and a failing child preserves its exit status")
    func drainsOutput() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "dd if=/dev/zero bs=1024 count=256 2>/dev/null; exit 7"]
        let result = DocumentProcess.run(process)
        #expect(result.status == 7)
        #expect(result.out.utf8.count == 256 * 1024)
    }

    @Test("Launch failure returns without waiting for a termination callback")
    func handlesLaunchFailure() {
        let process = Process()
        process.executableURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString)
        let result = DocumentProcess.run(process)
        #expect(result.status == -1)
        #expect(result.out.isEmpty)
    }

    @Test("Git history still saves and reads document versions")
    func gitHistoryRoundTrip() throws {
        guard GitDocumentRepo.isAvailable else { return }
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "talkie-history-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = GitDocumentRepo(dir: folder)
        repo.initialize()
        let document = folder.appending(path: "document.md")
        try "First version".write(to: document, atomically: true, encoding: .utf8)
        #expect(repo.commitAll(subject: "First", kind: "created"))
        try "Second version".write(to: document, atomically: true, encoding: .utf8)
        #expect(repo.commitAll(subject: "Second", kind: "manual"))
        #expect(!repo.commitAll(subject: "Unchanged", kind: "manual"))
        let commits = repo.log()
        #expect(commits.map(\.subject) == ["Second", "First"])
        let first = try #require(commits.last)
        #expect(repo.blob(first.hash, path: "document.md") == "First version")
    }
}

@MainActor
private final class CallbackState {
    var didRun = false
}
#endif
