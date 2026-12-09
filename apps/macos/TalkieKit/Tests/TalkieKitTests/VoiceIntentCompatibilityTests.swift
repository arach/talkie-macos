import Foundation
import Testing
@testable import TalkieKit

@Suite("Voice intent compatibility")
struct VoiceIntentCompatibilityTests {
    @Test("Legacy sync intent results still decode", arguments: ["settingsSync", "syncNow"])
    func legacySyncIntentResultsDecode(rawValue: String) throws {
        let data = try JSONEncoder().encode(rawValue)
        let intent = try JSONDecoder().decode(VoiceIntent.self, from: data)
        #expect(intent.rawValue == rawValue)
        #expect(try JSONEncoder().encode(intent) == data)
    }

    @Test("Sync phrases do not dispatch removed actions", arguments: [
        "sync now", "sync data", "synchronize", "sync settings", "icloud settings"
    ])
    @MainActor
    func removedSyncActionsAreNotRecognized(phrase: String) async {
        let result = await VoiceIntentRecognizer.shared.recognize(phrase)
        #expect(result.intent != .syncNow)
        #expect(result.intent != .settingsSync)
    }

    @Test("Local dictation commands still match exactly")
    @MainActor
    func localDictationCommandsStillMatch() async {
        let start = await VoiceIntentRecognizer.shared.recognize("start dictation")
        let stop = await VoiceIntentRecognizer.shared.recognize("stop dictation")
        #expect(start.intent == .startDictation)
        #expect(stop.intent == .stopDictation)
    }
}
