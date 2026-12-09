// Talkie Meeting Recorder: records exactly one meeting session, then exits.
// Spawned by TalkieAgent with `--session-root <dir>` where session.json
// already describes what to record; survives its spawner by design and is
// controlled through the session's unix socket (see MeetingRecorderHandshake).

import Foundation
import TalkieMeetingCore

setbuf(stdout, nil)

guard let flagIndex = CommandLine.arguments.firstIndex(of: "--session-root"),
      CommandLine.arguments.indices.contains(flagIndex + 1) else {
    FileHandle.standardError.write(Data("usage: TalkieMeetingRecorder --session-root <dir>\n".utf8))
    exit(64)
}
let sessionRoot = URL(fileURLWithPath: CommandLine.arguments[flagIndex + 1], isDirectory: true)

let runtime: RecorderRuntime
do {
    runtime = try RecorderRuntime(sessionRoot: sessionRoot)
    try runtime.start()
} catch {
    RecorderRuntime.writeFailure(sessionRoot: sessionRoot, error: error)
    FileHandle.standardError.write(Data("start failed: \(error)\n".utf8))
    exit(70)
}

// The runtime exits the process from its own shutdown paths.
RunLoop.main.run()
