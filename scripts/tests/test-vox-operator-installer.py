#!/usr/bin/env python3
"""Disposable fixture tests; no real launchd, apps, signing or services touched."""
import importlib.util
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "vox-operator-test.py"
spec = importlib.util.spec_from_file_location("vox_operator_installer", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

class InstallerSafetyTests(unittest.TestCase):
    def test_empty_bridge_pid_after_graceful_shutdown_means_stopped(self):
        path = module.DATA / "Bridge/bridge.pid"
        path.parent.mkdir(parents=True)
        path.write_text("")
        with patch.object(module, "bridge_process") as identify:
            self.assertIsNone(module.owned_bridge())
            identify.assert_not_called()

    def test_nonempty_invalid_bridge_pid_is_rejected(self):
        path = module.DATA / "Bridge/bridge.pid"
        path.parent.mkdir(parents=True)
        path.write_text("not a PID")
        with self.assertRaisesRegex(RuntimeError, "invalid test bridge PID"):
            module.owned_bridge()

    def test_wallpaper_sampling_never_requests_pixels_without_permission(self):
        source = (SCRIPT.parent.parent / "apps/macos/TalkieAgent/TalkieAgent/Services/Capture/WallpaperLuminanceSampler.swift").read_text()
        body = source.split("static func sampleBrightness(", 1)[1]
        self.assertLess(body.index("guard await ScreenshotCaptureService.shared.hasScreenRecordingPermission()"),
                        body.index("ScreenshotCaptureService.shared.captureScreenRegion("))

    def test_changed_bridge_process_identity_is_never_signalled(self):
        with patch.object(module, "bridge_process", return_value=(123, "reused", "other")), patch.object(module.os, "kill") as kill:
            module.stop_bridge((123, "original", "owned"))
            kill.assert_not_called()

    def test_only_same_verified_bridge_identity_is_signalled(self):
        identity = (123, "original", "owned")
        with patch.object(module, "bridge_process", side_effect=[identity, None]), patch.object(module.os, "kill") as kill:
            module.stop_bridge(identity)
            kill.assert_called_once_with(123, module.signal.SIGTERM)

    def test_server_requires_private_port_and_known_runtime_directory(self):
        pid = 123
        ps = subprocess.CompletedProcess([], 0, f"{module.os.getuid()} Sat Oct 31 12:00:00 2026 /usr/local/bin/bun\n")
        cwd = subprocess.CompletedProcess([], 0, "p123\nfcwd\nn" + str(module.REPO / "apps/macos/TalkieServer") + "\n")
        listening = subprocess.CompletedProcess([], 0, "p123\n")
        with patch.object(module.subprocess, "run", side_effect=[ps, cwd, listening]):
            self.assertIsNotNone(module.bridge_process(pid))
        with patch.object(module.subprocess, "run", side_effect=[ps, cwd, subprocess.CompletedProcess([], 1, "")]):
            self.assertIsNone(module.bridge_process(pid))
        foreign = subprocess.CompletedProcess([], 0, "p123\nfcwd\nn/foreign/production\n")
        with patch.object(module.subprocess, "run", side_effect=[ps, foreign, listening]):
            self.assertIsNone(module.bridge_process(pid))
    def test_side_by_side_boot_registers_only_the_test_dictation_chord(self):
        source = (SCRIPT.parent.parent / "apps/macos/TalkieAgent/TalkieAgent/App/AppDelegate.swift").read_text()
        for method in ["registerCaptureHotkeys", "registerMarkupSafetyHotkey", "registerActionHotkeys",
                       "registerSelectionQuickHotkey", "registerGestureHotkeys"]:
            body = source.split("private func " + method + "() {", 1)[1]
            self.assertTrue(body.lstrip().startswith("guard !VoxOperatorTestProfile.isEnabled else { return }"), method)
        body = source.split("private func registerHotkeys() {", 1)[1]
        self.assertLess(body.index("if VoxOperatorTestProfile.isEnabled {"), body.index("registerPushToTalk()"))
        for relative in ["TalkieAgent/TalkieAgent/Models/LiveSettings.swift", "Talkie/Models/TalkieAgentSettings.swift"]:
            settings = (SCRIPT.parent.parent / "apps/macos" / relative).read_text()
            self.assertIn("keyCode: VoxOperatorTestProfile.isEnabled ? 49 : 17", settings)

    def test_normal_main_app_boot_skips_cross_environment_legacy_cleanup(self):
        # This startup entry point previously bypassed HelperLaunchManager's
        # profile fence and could delete an installed legacy engine job.
        source = (SCRIPT.parent.parent / "apps/macos/Talkie/Services/ServiceManager.swift").read_text()
        body = source.split("private func cleanupLegacyEngineLaunchAgents() {", 1)[1].split("\n    }", 1)[0]
        self.assertLess(body.index("guard !VoxOperatorTestProfile.isEnabled else { return }"),
                        body.index("for env in TalkieEnvironment.allCases"))

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="vox-operator-installer-test-")
        self.root = Path(self.temp.name)
        self.patches = [patch.object(module, "APPS", self.root / "apps"),
                        patch.object(module, "PLIST", self.root / "agent.plist"),
                        patch.object(module, "DATA", self.root / "data"),
                        patch.object(module, "BUILD", self.root / "build"),
                        patch.object(module, "CAPABILITY", self.root / "private/runtime.json")]
        for item in self.patches: item.start()
    def tearDown(self):
        for item in reversed(self.patches): item.stop()
        self.temp.cleanup()
    def owned_fixture(self):
        module.APPS.mkdir()
        (module.APPS / ".vox-operator-install.json").write_text(json.dumps({"ids": module.IDS}))
        for name, bundle in module.IDS.items():
            path = module.APPS / (name + ".app/Contents")
            path.mkdir(parents=True)
            with (path / "Info.plist").open("wb") as f:
                plistlib.dump({"CFBundleIdentifier": bundle}, f)
    def test_running_apps_are_never_overwritten(self):
        with patch.object(module, "running", return_value="123 to.talkie.agent.vox.dev"):
            with self.assertRaisesRegex(RuntimeError, "running"):
                module.install()
        self.assertFalse(module.APPS.exists())
    def test_existing_install_is_not_overwritten(self):
        module.APPS.mkdir()
        sentinel = module.APPS / "keep"
        sentinel.write_text("unchanged")
        with patch.object(module, "running", return_value=""):
            with self.assertRaisesRegex(RuntimeError, "already exists"):
                module.install()
        self.assertEqual(sentinel.read_text(), "unchanged")
    def test_foreign_manifest_cannot_authorize_removal(self):
        module.APPS.mkdir()
        (module.APPS / ".vox-operator-install.json").write_text(json.dumps({"ids": {"Talkie": "production"}}))
        with self.assertRaisesRegex(RuntimeError, "unrecognized"):
            module.remove()
        self.assertTrue(module.APPS.exists())
    def test_wrong_app_identity_is_rejected_before_signing_or_launch(self):
        self.owned_fixture()
        with (module.APPS / "Talkie.app/Contents/Info.plist").open("wb") as f:
            plistlib.dump({"CFBundleIdentifier": "to.talkie.app.mac"}, f)
        with patch.object(module, "run") as command:
            with self.assertRaisesRegex(RuntimeError, "expected isolated app"):
                module.require_owned_install()
            command.assert_not_called()
    def test_new_installs_require_distinct_permission_prompt_names(self):
        self.owned_fixture()
        app = module.APPS / "Talkie.app"
        with patch.object(module, "run") as command:
            with self.assertRaisesRegex(RuntimeError, "distinct Vox Test display name"):
                module.validate_app(app, module.IDS["Talkie"], require_test_name=True)
            command.assert_not_called()
            # Earlier positively owned test installs can still be stopped and
            # removed safely; do not strand them behind a new display-name rule.
            module.validate_app(app, module.IDS["Talkie"])
    def test_missing_private_host_does_not_fall_back_or_launch(self):
        self.owned_fixture()
        with patch.object(module, "run") as command:
            with self.assertRaisesRegex(RuntimeError, "no installed-host fallback"):
                module.start()
            self.assertTrue(all(str(c.args[0][0]) == "codesign" for c in command.call_args_list))
    def test_foreign_launchagent_is_never_managed(self):
        self.owned_fixture()
        with module.PLIST.open("wb") as f:
            plistlib.dump({"Label": "installed.vox", "ProgramArguments": ["/foreign/service"]}, f)
        with patch.object(module, "run"):
            with self.assertRaisesRegex(RuntimeError, "foreign LaunchAgent"):
                module.stop()
        self.assertTrue(module.PLIST.exists())
    def test_loaded_test_job_prevents_removal(self):
        self.owned_fixture()
        with patch.object(module, "run"), patch.object(module, "running", return_value=""), patch.object(module.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)):
            with self.assertRaisesRegex(RuntimeError, "still registered"):
                module.remove()
        self.assertTrue(module.APPS.exists())
    def test_stop_addresses_only_isolated_job_and_does_not_launch_apps(self):
        self.owned_fixture()
        with patch.object(module, "run") as command, patch.object(module.subprocess, "run") as native:
            module.stop()
            self.assertEqual(native.call_args.args[0][-1], "gui/" + str(module.os.getuid()) + "/to.talkie.agent.vox.dev")
            quit_call = command.call_args.args[0]
            self.assertEqual(quit_call[-2:], [module.IDS["Talkie"], module.IDS["TalkieAgent"]])
            self.assertNotIn("osascript", quit_call)

if __name__ == "__main__":
    unittest.main()
