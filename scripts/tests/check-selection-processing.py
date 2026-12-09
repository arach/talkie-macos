"""Exercise production Selection planning without building or launching either app.

Run: python3 scripts/tests/check-selection-processing.py
Only AppKit identity and file-rule resolution are stubbed; planning, app matching,
mode conversion, preference decoding, and shared Selection types come from source.
"""
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
source = (root / 'apps/macos/TalkieAgent/TalkieAgent/App/AppDelegate.swift').read_text()
shared = (root / 'apps/macos/TalkieKit/Sources/TalkieKit/SharedSettings.swift').read_text()
selection_types = shared[shared.index('public enum SelectionMode:'):shared.index('@available(*, deprecated, renamed: "AgentSettingsKey")')]
constants = source[source.index('    private let browserBundleIDs:'):source.index('    private let fileBasedResolver =')]
plan_start = re.search(r'    private func plan\(\s*for text:', source)
assert plan_start, 'Selection planning entry point was not found'
planning = source[plan_start.start():source.index('    private func planFromFileRules')]
conversion = source[source.index('    private func mode(for mode: SelectionMode)'):source.index('    private func generate(prompt:')]
plan_type = source[source.index('    private struct SelectionPlan {'):source.index('\n}\n\nprivate enum ElevenLabsSpeechService')]
voice_purpose = source[source.index('    enum SpeechPurpose {'):source.index('    func speakSelection(')]
voice_normalization = source[source.index('    private func normalizeSelectionVoiceId'):source.index('    private struct SpeechSynthesisResult')]
voice_candidates = source[source.index('    private func candidateVoiceIDs'):source.index('    private func synthesizeSelection(text:')]
voice_checks = r'''
    func check() {
        let store = TalkieSharedSettings
        store.set("openai:agent", forKey: AgentSettingsKey.agentVoiceTTSVoiceId)
        store.set("openai:selection", forKey: AgentSettingsKey.selectionTTSVoiceId)
        store.set("openai:global", forKey: AgentSettingsKey.selectedTTSVoiceId)
        assert(candidateVoiceIDs(for: .selection) == ["openai:selection", "openai:global", "system"])
        assert(candidateVoiceIDs(for: .selection, forcedVoiceId: "openai:global") == ["openai:global", "openai:selection", "system"])
        assert(candidateVoiceIDs(for: .selection, forcedVoiceId: "kokoro:legacy") == ["system", "openai:selection", "openai:global"])
        assert(candidateVoiceIDs(for: .selection, forcedVoiceId: nil) == candidateVoiceIDs(for: .selection))
        assert(candidateVoiceIDs(for: .agentReply) == ["openai:agent", "openai:selection", "openai:global", "system"])
        store.removeObject(forKey: AgentSettingsKey.agentVoiceTTSVoiceId)
        assert(candidateVoiceIDs(for: .agentReply) == candidateVoiceIDs(for: .selection))
        store.set("", forKey: AgentSettingsKey.agentVoiceTTSVoiceId)
        assert(candidateVoiceIDs(for: .agentReply).first == "openai:selection")
        store.set("openai:selection", forKey: AgentSettingsKey.agentVoiceTTSVoiceId)
        assert(candidateVoiceIDs(for: .agentReply).filter { $0 == "openai:selection" }.count == 1)
        store.removeObject(forKey: AgentSettingsKey.selectionTTSVoiceId)
        assert(candidateVoiceIDs(for: .selection).first == "openai:global")
        store.removeObject(forKey: AgentSettingsKey.selectedTTSVoiceId)
        assert(candidateVoiceIDs(for: .selection) == ["system"])
        print("Voice precedence checks passed: Selection excludes Agent override; Agent defaults to Selection; deduplication and fallback")
    }
'''
fixture = r'''
import Foundation
let suite = "talkie-selection-test-\(UUID().uuidString)"
let TalkieSharedSettings = UserDefaults(suiteName: suite)!
defer { TalkieSharedSettings.removePersistentDomain(forName: suite) }
enum TalkieProviderCredentials {
    static func hasAPIKey(providerID: String) -> Bool { false }
}
enum AgentSettingsKey {
    static let agentVoiceTTSVoiceId = "agentVoiceTTSVoiceId"
    static let selectionTTSVoiceId = "selectionTTSVoiceId"
    static let selectedTTSVoiceId = "selectedTTSVoiceId"
    static let selectionDefaultMode = "selectionDefaultMode"
    static let selectionShortTextThreshold = "selectionShortTextThreshold"
    static let selectionAppOverrides = "selectionAppOverrides"
    static let selectionLLMTimeout = "selectionLLMTimeout"
}
struct NSRunningApplication {
    var bundleIdentifier: String?
    var localizedName: String?
}
struct SelectionQuickResult {
    enum Mode { case verbatim, summary, explanation }
}
'''
harness = r'''
    var fileRule: SelectionPlan?
    private func planFromFileRules(for text: String, sourceApp: NSRunningApplication?) -> SelectionPlan? {
        fileRule
    }
    func check() throws {
        let terminal = NSRunningApplication(bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal")
        let code = NSRunningApplication(bundleIdentifier: "com.microsoft.VSCode", localizedName: "Code")
        let browser = NSRunningApplication(bundleIdentifier: "com.apple.Safari", localizedName: "Safari")
        let unknown = NSRunningApplication(bundleIdentifier: "test.unknown", localizedName: "Unknown")
        let long = Array(repeating: "word", count: 46).joined(separator: " ")
        let store = TalkieSharedSettings
        assert(plan(for: long, sourceApp: terminal).mode == .explanation)
        assert(plan(for: long, sourceApp: code).mode == .explanation)
        assert(plan(for: long, sourceApp: browser).mode == .summary)
        assert(plan(for: long, sourceApp: unknown).mode == .summary)
        assert(plan(for: long, sourceApp: nil).mode == .summary)
        assert(plan(for: long, sourceApp: nil).timeout == .seconds(6))
        for explicit in [SelectionMode.verbatim, .summary, .explanation] {
            store.set(explicit.rawValue, forKey: AgentSettingsKey.selectionDefaultMode)
            assert(plan(for: "short", sourceApp: terminal).mode == mode(for: explicit))
            assert(plan(for: long, sourceApp: unknown).mode == mode(for: explicit))
        }
        store.set("auto", forKey: AgentSettingsKey.selectionDefaultMode)
        store.set(2, forKey: AgentSettingsKey.selectionShortTextThreshold)
        assert(plan(for: "one two", sourceApp: terminal).mode == .verbatim)
        assert(plan(for: "one two three", sourceApp: terminal).mode == .explanation)
        assert(plan(for: String(repeating: "x", count: 300), sourceApp: terminal).mode == .verbatim)
        var overrides = [SelectionAppCategoryOverride(id: "terminals", label: "Terminals", mode: .verbatim)]
        store.set(try JSONEncoder().encode(overrides), forKey: AgentSettingsKey.selectionAppOverrides)
        assert(plan(for: long, sourceApp: terminal).mode == .verbatim)
        overrides[0].enabled = false
        store.set(try JSONEncoder().encode(overrides), forKey: AgentSettingsKey.selectionAppOverrides)
        assert(plan(for: long, sourceApp: terminal).mode == .summary)
        overrides[0].enabled = true
        overrides[0].mode = .auto
        store.set(try JSONEncoder().encode(overrides), forKey: AgentSettingsKey.selectionAppOverrides)
        assert(plan(for: long, sourceApp: terminal).mode == .summary)
        store.set(Data("invalid".utf8), forKey: AgentSettingsKey.selectionAppOverrides)
        assert(plan(for: long, sourceApp: terminal).mode == .explanation)
        store.set(11.0, forKey: AgentSettingsKey.selectionLLMTimeout)
        assert(plan(for: long, sourceApp: terminal).timeout == .seconds(11))
        store.set(-1.0, forKey: AgentSettingsKey.selectionLLMTimeout)
        assert(plan(for: long, sourceApp: terminal).timeout == .seconds(6))
        store.set("verbatim", forKey: AgentSettingsKey.selectionDefaultMode)
        let forcedSummary = plan(for: "short", sourceApp: terminal, forcedMode: .summary)
        assert(forcedSummary.mode == .summary && forcedSummary.prompt != nil)
        assert(forcedSummary.timeout == .seconds(6) && !forcedSummary.shouldPersist)
        fileRule = SelectionPlan(mode: .explanation, prompt: "rule", timeout: .seconds(12), contextRuleName: "priority", shouldPersist: true)
        let result = plan(for: "short", sourceApp: terminal)
        assert(result.mode == .explanation && result.prompt == "rule")
        assert(result.timeout == .seconds(12) && result.contextRuleName == "priority" && result.shouldPersist)
        let unchangedRule = plan(for: "short", sourceApp: terminal, forcedMode: .explanation)
        assert(unchangedRule.prompt == "rule")
        let forcedRule = plan(for: "short", sourceApp: terminal, forcedMode: .summary)
        assert(forcedRule.mode == .summary && forcedRule.prompt == standardPrompt(for: .summary, text: "short", category: "terminals"))
        assert(forcedRule.timeout == .seconds(12) && forcedRule.contextRuleName == "priority" && forcedRule.shouldPersist)
        let forcedVerbatim = plan(for: "short", sourceApp: terminal, forcedMode: .verbatim)
        assert(forcedVerbatim.mode == .verbatim && forcedVerbatim.prompt == nil)
        assert(forcedVerbatim.timeout == .seconds(12) && forcedVerbatim.shouldPersist)
        print("Selection planning checks passed: precedence, explicit and forced modes, threshold, categories, live shared preferences, timeout")
    }
'''
# Keep private production declarations intact; expose checks from inside the type.
# fileRule must be private because its production plan type is private.
harness = harness.replace('    var fileRule:', '    private var fileRule:')
with tempfile.TemporaryDirectory(prefix='talkie-selection-check-') as directory:
    script = Path(directory) / 'check.swift'
    script.write_text(fixture + selection_types + '\nfinal class Processor {\n' + constants + planning + conversion + plan_type + harness + '\n}\ntry Processor().check()\n' + '\nfinal class VoiceResolver {\n' + voice_purpose + voice_normalization + voice_candidates + voice_checks + '\n}\nVoiceResolver().check()\n')
    subprocess.run(['swift', str(script)], check=True)
