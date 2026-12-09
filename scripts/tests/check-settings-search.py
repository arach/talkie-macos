"""Run with python3 scripts/tests/check-settings-search.py; does not launch Talkie."""
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
settings = root / "apps/macos/Talkie/Views/Settings"
source = (settings / "SettingsSearch.swift").read_text()
model = source[source.index("struct SettingsSearchEntry"):source.index("@MainActor @Observable")]
# Exercise the production matcher without loading SwiftUI or starting app services.
cases = sorted(set(re.findall(r"section: \.([A-Za-z]+)", model)))
fixture = "import Foundation\nenum SettingsSection { case " + ", ".join(cases) + " }\n"
flags = (root / "apps/macos/Talkie/Services/FeatureFlags.swift").read_text()
capability = flags.split("enum EmbeddedTerminalCapability {", 1)[1].split("\n}\n", 1)[0]
fixture += "enum EmbeddedTerminalCapability {" + capability + "\n}\n"
# Use the destination views' real case declarations so labels cannot drift from
# the raw values used to open a tab. SwiftUI bodies are not needed by this check.
tab_types = [
    ("CameraSettingsView.swift", "CaptureSection", None),
    ("VoiceIOSettings.swift", "VoiceIOSection", "VoiceIOSettingsView"),
    ("SelectionSettingsView.swift", "SelectionTab", "SelectionSettingsView"),
    ("StorageSettings.swift", "StorageSection", "StorageSettingsView"),
    ("ModelsSettings.swift", "ModelCategory", "ModelsSettingsView"),
    ("ContextSettingsView.swift", "ContextTab", None),
]
for filename, enum_name, container in tab_types:
    view = (settings / filename).read_text()
    enum = re.search(r"enum " + enum_name + r": String, CaseIterable \{(.*?)\n\s*(?:var |func |@|\})", view, re.S)
    assert enum, f"Missing tab enum: {enum_name}"
    declarations = re.findall(r'^\s*case [A-Za-z]+(?: = "[^"]+")?\s*$', enum[1], re.M)
    assert declarations, f"Missing cases: {enum_name}"
    definition = f"enum {enum_name}: String {{\n" + "\n".join(declarations) + "\n}\n"
    fixture += f"enum {container} {{\n{definition}}}\n" if container else definition
checks = r'''
assert(SettingsSearchEntry.matching("  ").isEmpty)
assert(SettingsSearchEntry.matching("no-such-setting").isEmpty)
assert(SettingsSearchEntry.matching("selection voice").contains { $0.id == "selection.voice" && $0.tab == "PROCESSING" })
assert(SettingsSearchEntry.matching("cloud speaker").contains { $0.id == "meetings.cloud" && $0.anchor == "meetings.cloud" })
assert(SettingsSearchEntry.matching("retention").contains { $0.id == "storage.retention" && $0.tab == "DATABASE" })
assert(SettingsSearchEntry.matching("SOUNDS").first?.id == "dictation.sounds")
assert(!EmbeddedTerminalCapability.isEnabled)
assert(!SettingsSearchEntry.all.contains { $0.section == .terminal || $0.id == "appearance.terminal" })
assert(SettingsSearchEntry.matching("terminals").contains { $0.id == "selection.rules" })
assert(Set(SettingsSearchEntry.all.map(\.id)).count == SettingsSearchEntry.all.count)
for entry in SettingsSearchEntry.all where !entry.tab.isEmpty {
    switch entry.section {
    case .camera: assert(CaptureSection(rawValue: entry.tab) != nil)
    case .voiceIO: assert(VoiceIOSettingsView.VoiceIOSection(rawValue: entry.tab) != nil)
    case .selection: assert(SelectionSettingsView.SelectionTab(rawValue: entry.tab) != nil)
    case .storage: assert(StorageSettingsView.StorageSection(rawValue: entry.tab) != nil)
    case .models: assert(ModelsSettingsView.ModelCategory(rawValue: entry.tab) != nil)
    case .context: assert(ContextTab(rawValue: entry.tab) != nil)
    default: assertionFailure("Unverified tab destination: \(entry.id)")
    }
}
print("Search matching checks passed")
'''
with tempfile.TemporaryDirectory(prefix="talkie-search-check-") as directory:
    script = Path(directory) / "check.swift"
    script.write_text(fixture + model + checks)
    subprocess.run(["swift", str(script)], check=True)
anchors = re.findall(r'anchor: "([^"]+)"', model)
views = "\n".join(p.read_text() for p in settings.glob("*.swift") if p.name != "SettingsSearch.swift")
missing = [anchor for anchor in anchors if f'.settingsSearchAnchor("{anchor}")' not in views]
assert not missing, f"Missing search anchors: {missing}"
print(f"{len(anchors)} destination anchors verified")
