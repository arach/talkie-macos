#!/usr/bin/env python3
"""Run real navigation state and route adapters without launching Talkie.

The app's navigation, presentation, filter, and section declarations are copied
unchanged apart from the TalkieKit import. Unrelated app services and the record
data object are synthetic fixtures. Swift Testing exercises the actual routing,
history, legacy payload consumption, and active-window ownership code.
"""

from pathlib import Path
import os
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "apps/macos/Talkie"
CACHE = Path(os.environ.get(
    "TALKIE_NAVIGATION_TEST_BUILD_PATH",
    Path.home() / "Library/Caches/codex-builds/talkie-navigation-tests",
))


def declaration(path, name):
    source = path.read_text()
    return name + source.split(name, 1)[1].split("\n}\n", 1)[0] + "\n}\n"


with tempfile.TemporaryDirectory(prefix="talkie-navigation-tests-") as temporary:
    fixture = Path(temporary)
    tests = fixture / "Tests/NavigationStateTests"
    tests.mkdir(parents=True)
    (fixture / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "TalkieNavigationTests",
    platforms: [.macOS(.v26)],
    targets: [.testTarget(name: "NavigationStateTests")]
)
''')
    for relative in [
        "Services/NavigationState.swift",
        "Services/WindowPresentationState.swift",
        "Views/RecordingTypeFilter.swift",
    ]:
        path = APP / relative
        (tests / path.name).write_text(path.read_text().replace("import TalkieKit\n", ""))

    (tests / "SectionDeclarations.swift").write_text(
        declaration(APP / "Views/AppNavigation.swift", "enum NavigationSection: Hashable {")
        + declaration(APP / "Views/Settings/SettingsColumns.swift", "enum SettingsSection: String, Hashable {")
        + declaration(APP / "Services/FeatureFlags.swift", "enum EmbeddedTerminalCapability {")
    )
    shutil.copy(ROOT / "scripts/tests/NavigationStateTests.swift", tests)
    subprocess.run([
        "swift", "test", "--package-path", str(fixture),
        "--scratch-path", str(CACHE),
    ], check=True)
