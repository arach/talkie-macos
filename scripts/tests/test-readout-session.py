#!/usr/bin/env python3
"""Exercise the real readout session with controllable, offline dependencies."""

from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "apps/macos/TalkieAgent/TalkieAgent/Services/Readout/ReadoutSession.swift"

KIT = '''
@_exported import Combine
public struct Log {
    public enum Category { case system }
    public init(_ category: Category) {}
    public func error(_ message: String, detail: String, error: Error) {}
}
'''

FIXTURE = '''
import AppKit

struct SelectionQuickResult {
    enum Mode { case verbatim, summary, explanation }
    let text: String
    let mode: Mode
}
struct SelectionFeedbackMessage {
    enum Tone { case active, failure }
}
struct PlaybackResult { let voiceId: String }

@MainActor final class Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

@MainActor final class SelectionQuickProcessor {
    static let shared = SelectionQuickProcessor()
    var started = Gate()
    var release = Gate()
    var returned = Gate()
    func process(text: String, sourceApp: NSRunningApplication?,
                 forcedMode: SelectionQuickResult.Mode) async throws -> SelectionQuickResult {
        started.open()
        // Model a provider which ignores task cancellation and still returns.
        await release.wait()
        returned.open()
        return SelectionQuickResult(text: "late summary", mode: forcedMode)
    }
    func reset() { started = Gate(); release = Gate(); returned = Gate() }
}

@MainActor final class SelectionSpeechPlaybackController {
    static let shared = SelectionSpeechPlaybackController()
    var spoken: [String] = []
    func stop() {}
    func voiceLadder() -> [String] { ["system", "second"] }
    func speakSelection(_ text: String, forcedVoiceId: String?) async throws -> PlaybackResult {
        spoken.append(text)
        return PlaybackResult(voiceId: forcedVoiceId ?? "system")
    }
}

@main struct Regression {
    @MainActor static func main() async {
        let session = ReadoutSession.shared
        let processor = SelectionQuickProcessor.shared
        let player = SelectionSpeechPlaybackController.shared

        // Dismissal must cancel preparation even before a playback session exists.
        let started = Gate(), release = Gate(), finished = Gate()
        var wasCancelled = false
        session.prepare {
            started.open()
            await release.wait()
            wasCancelled = Task.isCancelled
            finished.open()
        }
        await started.wait()
        session.end()
        release.open()
        await finished.wait()
        precondition(wasCancelled, "Dismissal left preparation alive")
        print("PASS: dismissal cancels initial preparation")

        // A replacement owns the next preparation; the prior result is stale.
        let oldStarted = Gate(), oldRelease = Gate(), oldFinished = Gate()
        let newFinished = Gate()
        var oldCancelled = false, newCancelled = true
        session.prepare {
            oldStarted.open()
            await oldRelease.wait()
            oldCancelled = Task.isCancelled
            oldFinished.open()
        }
        await oldStarted.wait()
        session.prepare {
            newCancelled = Task.isCancelled
            newFinished.open()
        }
        oldRelease.open()
        await oldFinished.wait()
        await newFinished.wait()
        precondition(oldCancelled && !newCancelled, "Preparation ownership crossed sessions")
        session.end()
        print("PASS: replacement cancels only the previous preparation")

        // Late provider results must neither start speech nor restore ended state.
        session.begin(sourceText: "original", sourceApp: nil, spokenText: "original",
                      mode: .verbatim, voiceId: "system")
        session.setMode(.summary)
        await processor.started.wait()
        session.end()
        processor.release.open()
        await processor.returned.wait()
        for _ in 0..<20 { await Task.yield() }
        precondition(player.spoken.isEmpty, "Cancelled rework started speech")
        precondition(!session.isActive && session.mode == nil && !session.isReworking,
                     "Cancelled rework restored ended state")
        print("PASS: late processing result cannot revive an ended readout")

        // The same late result must not overwrite a replacement readout's text/mode.
        processor.reset()
        session.begin(sourceText: "old", sourceApp: nil, spokenText: "old",
                      mode: .verbatim, voiceId: "system")
        session.setMode(.summary)
        await processor.started.wait()
        session.begin(sourceText: "replacement", sourceApp: nil, spokenText: "replacement",
                      mode: .explanation, voiceId: "second")
        processor.release.open()
        await processor.returned.wait()
        for _ in 0..<20 { await Task.yield() }
        precondition(player.spoken.isEmpty, "Old rework interrupted replacement playback")
        precondition(session.sourceTextForDisplay == "replacement" && session.mode == .explanation
                     && session.voiceId == "second" && !session.isReworking,
                     "Old rework overwrote replacement state")
        session.end()
        print("PASS: late processing result cannot overwrite a replacement readout")
    }
}
'''


def main():
    with tempfile.TemporaryDirectory(prefix="talkie-readout-tests-") as directory:
        scratch = Path(directory)
        kit = scratch / "TalkieKit.swift"
        fixture = scratch / "Regression.swift"
        kit.write_text(KIT)
        fixture.write_text(FIXTURE)
        subprocess.run([
            "xcrun", "swiftc", "-emit-library", "-emit-module", "-module-name", "TalkieKit",
            str(kit), "-o", str(scratch / "libTalkieKit.dylib"),
            "-emit-module-path", str(scratch / "TalkieKit.swiftmodule"),
        ], check=True)
        subprocess.run([
            "xcrun", "swiftc", "-parse-as-library", "-I", directory, "-L", directory,
            "-lTalkieKit", str(SOURCE), str(fixture), "-o", str(scratch / "regression"),
        ], check=True)
        environment = dict(os.environ, DYLD_LIBRARY_PATH=directory)
        subprocess.run([str(scratch / "regression")], env=environment, check=True, timeout=15)


if __name__ == "__main__":
    main()
