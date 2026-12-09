#!/usr/bin/env python3
"""Exercise real Bash3.2 command construction without compiling or launching apps."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "ci/build-apple-smoke.sh"

class SmokeCommandTests(unittest.TestCase):
    def run_variant(self, enabled):
        with tempfile.TemporaryDirectory(prefix="vox-smoke-command-") as value:
            root = Path(value)
            capture = root / "calls.jsonl"
            fake = root / "xcodebuild"
            fake.write_text("#!" + sys.executable + "\nimport json,os,sys\nwith open(os.environ['VOX_SMOKE_CAPTURE'],'a') as f: f.write(json.dumps(sys.argv[1:])+'\\n')\n")
            fake.chmod(0o700)
            env = os.environ.copy()
            env.update(PATH=str(root) + os.pathsep + env["PATH"], VOX_SMOKE_CAPTURE=str(capture), TALKIE_VOX_TEST_BUILD="1" if enabled else "0")
            subprocess.run(["/bin/bash", str(SCRIPT), "macos"], check=True, env=env, capture_output=True)
            return [json.loads(line) for line in capture.read_text().splitlines()]
    def test_ordinary_build_under_nounset_has_no_empty_array_failure(self):
        calls = self.run_variant(False)
        self.assertEqual(len(calls), 4)
        self.assertTrue(all("CODE_SIGNING_ALLOWED=NO" in call for call in calls))
        self.assertTrue(all(not any(".vox.dev" in arg for arg in call) for call in calls))
    def test_operator_build_passes_only_the_dedicated_identity_overrides(self):
        calls = self.run_variant(True)
        self.assertEqual(len(calls), 4)
        for call in calls:
            self.assertNotIn("REGISTER_APP=NO", call)
            self.assertIn("TALKIE_MAC_AGENT_BUNDLE_ID_DEBUG=to.talkie.agent.vox.dev", call)
            self.assertIn("TALKIE_MAC_CORE_BUNDLE_ID_DEBUG=to.talkie.app.mac.vox.dev", call)
            self.assertIn("-derivedDataPath", call)
            self.assertIn("CODE_SIGNING_ALLOWED=NO", call)
        self.assertIn("URL_SCHEME=talkieagent-vox-dev", calls[1])
        self.assertIn("URL_SCHEME=talkie-vox-dev", calls[0])
        self.assertIn("INFOPLIST_KEY_CFBundleDisplayName=Talkie Vox Test", calls[0])
        self.assertIn("INFOPLIST_KEY_CFBundleDisplayName=TalkieAgent Vox Test", calls[1])
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER=to.talkie.app.headless.vox.dev", calls[3])

if __name__ == "__main__": unittest.main()
