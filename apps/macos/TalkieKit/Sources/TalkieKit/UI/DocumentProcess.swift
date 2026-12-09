import Foundation

/// The synchronous document-history API must not service UI events while a
/// child runs. Process.waitUntilExit() pumps the calling run loop, allowing
/// SwiftUI to re-enter a store initializer (including a static let's once
/// lock). Use the termination callback to signal an ordinary condition instead.
enum DocumentProcess {
    static func run(_ process: Process, captureOutput: Bool = true) -> (status: Int32, out: String) {
        let completion = DocumentProcessCompletion()
        let pipe = captureOutput ? Pipe() : nil
        process.standardOutput = pipe.map { $0 as Any } ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { child in
            completion.finish(status: child.terminationStatus)
        }
        defer { process.terminationHandler = nil }

        do {
            try process.run()
        } catch {
            return (-1, "")
        }

        // Drain before waiting so a full stdout pipe cannot block the child.
        let data = pipe?.fileHandleForReading.readDataToEndOfFile() ?? Data()
        return (completion.wait(), String(data: data, encoding: .utf8) ?? "")
    }
}

/// Every access to status is protected by the condition, including the
/// process callback, which Foundation delivers on a background queue.
private final class DocumentProcessCompletion: @unchecked Sendable {
    private let condition = NSCondition()
    private var status: Int32?

    func finish(status: Int32) {
        condition.lock()
        self.status = status
        condition.signal()
        condition.unlock()
    }

    func wait() -> Int32 {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let status { return status }
            condition.wait()
        }
    }
}
