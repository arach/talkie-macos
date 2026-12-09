#!/usr/bin/env bash
# Verify Hudson's reviewed public revision agrees across projects and lockfiles.
# To update it, edit both Xcode projects and Talkie's project.yml, run
# scripts/prepare-local-package-checkouts.sh, then review and commit the pins.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${1:---check}" != "--check" ]]; then
    echo "Usage: $0 [--check]" >&2
    exit 64
fi
python3 - "$ROOT_DIR" <<'PY'
import json
import pathlib
import re
import sys
root = pathlib.Path(sys.argv[1])
revisions = set()
manifest = (root / "apps/macos/TalkieKit/Package.swift").read_text()
vox_match = re.search(r'package\(url: "https://github.com/hudsonkit/vox.git", revision: "([0-9a-f]{40})"\)', manifest)
if not vox_match:
    sys.exit("TalkieKit must pin the reviewed model-free VoxClient revision")
vox_revision = vox_match[1]
for app in ("Talkie", "TalkieAgent"):
    project = root / "apps/macos" / app / (app + ".xcodeproj")
    text = (project / "project.pbxproj").read_text()
    match = re.search(r'repositoryURL = "https://github.com/hudsonkit/hudson.git";\s*requirement = \{\s*kind = revision;\s*revision = ([0-9a-f]{40});', text)
    if not match:
        sys.exit(f"{app}: expected an exact public Hudson revision")
    revision = match[1]
    revisions.add(revision)
    pins = json.loads((project / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved").read_text())["pins"]
    hudson = next((p for p in pins if p["identity"] == "hudson"), None)
    if not hudson or hudson["location"] != "https://github.com/hudsonkit/hudson.git" or hudson["state"].get("revision") != revision:
        sys.exit(f"{app}: resolve packages to refresh the Hudson pin")
    if any(p["identity"] == "openscout" for p in pins):
        sys.exit(f"{app}: unused OpenScout dependency remains in the lockfile")
    vox = next((p for p in pins if p["identity"] == "vox"), None)
    if not vox or vox["location"] != "https://github.com/hudsonkit/vox.git" or vox["state"].get("revision") != vox_revision:
        sys.exit(f"{app}: resolve packages to refresh the model-free VoxClient pin")
    print(f"{app}: Hudson {revision}; VoxClient {vox_revision}")
if len(revisions) != 1:
    sys.exit("Talkie and TalkieAgent must use the same Hudson revision")
if f"revision: {next(iter(revisions))}" not in (root / "apps/macos/Talkie/project.yml").read_text():
    sys.exit("Talkie project.yml must match its Xcode project")
PY
