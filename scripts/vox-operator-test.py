#!/usr/bin/env python3
"""Build/install/control only the .vox.dev apps. Never manages production jobs."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import signal
import shutil
import subprocess
import sys
import time

REPO = Path(__file__).resolve().parent.parent
HOME = Path.home()
APPS = HOME / "Applications/dev/TalkieVox"
DATA = HOME / "Library/Application Support/Talkie.vox.dev"
BUILD = HOME / "Library/Caches/codex-builds/talkie-vox-operator-native"
LABEL = "to.talkie.agent.vox.dev"
PLIST = HOME / "Library/LaunchAgents" / (LABEL + ".plist")
CAPABILITY = HOME / ".vox-dev/talkie/runtime.json"
IDS = {"Talkie": "to.talkie.app.mac.vox.dev", "TalkieAgent": LABEL, "TalkieMeetingRecorder": "to.talkie.recorder.vox.dev"}

def run(args, **kwargs):
    return subprocess.run([str(a) for a in args], check=True, **kwargs)

def info(app):
    with (app / "Contents/Info.plist").open("rb") as f:
        return plistlib.load(f)

def running(bundle_ids):
    # Ask LaunchServices for exact bundle IDs, never match a display/process name.
    source = 'import AppKit\nlet ids = Set(CommandLine.arguments.dropFirst())\nfor app in NSWorkspace.shared.runningApplications where ids.contains(app.bundleIdentifier ?? "") { print("\\(app.processIdentifier) \\(app.bundleIdentifier ?? "")") }'
    result = run(["xcrun", "swift", "-e", source, *bundle_ids], capture_output=True, text=True)
    return result.stdout.strip()

def require_stopped():
    active = running(IDS.values())
    if active:
        raise RuntimeError("Vox test apps are running; stop them first. No app was replaced:\n" + active)

def validate_app(app, expected, require_test_name=False):
    if app.is_symlink() or not app.is_dir() or info(app).get("CFBundleIdentifier") != expected:
        raise RuntimeError("Not the expected isolated app: " + str(app))
    if require_test_name and info(app).get("CFBundleDisplayName") != app.stem + " Vox Test":
        raise RuntimeError("Build is missing its distinct Vox Test display name: " + str(app))
    run(["codesign", "--verify", "--deep", "--strict", app])

def build():
    env = os.environ.copy()
    env.update(TALKIE_VOX_TEST_BUILD="1", TALKIE_MACOS_BUILD_BASE=str(BUILD),
               TALKIE_DEV_APPS_DIR=str(APPS), TALKIE_SKIP_LAUNCH_SERVICES_REGISTRATION="1",
               HUDSONKIT_WITH_VOICE="0", HUDSONKIT_WITH_TERMINAL="0")
    env.setdefault("TALKIE_SOURCE_PACKAGES_DIR", str(HOME / "Library/Caches/codex-builds/talkie-native-dependencies/SourcePackages"))
    run([REPO / "apps/macos/run.sh", "TalkieMeetingRecorder", "TalkieAgent", "Talkie", "--no-launch"], cwd=REPO, env=env)

def install():
    require_stopped()
    if APPS.exists() or PLIST.exists():
        raise RuntimeError("An isolated install already exists; remove it first. Nothing overwritten.")
    candidates = {}
    for product, bundle_id in IDS.items():
        source = BUILD / "Unified/Build/Products/Debug" / (product + ".app")
        validate_app(source, bundle_id, require_test_name=True)
        candidates[product] = source
    # Each source is fully validated before making any installed app visible.
    APPS.parent.mkdir(parents=True, exist_ok=True)
    stage = APPS.with_name(".TalkieVox.install-" + str(os.getpid()))
    if stage.exists():
        raise RuntimeError("Unexpected staging path exists")
    stage.mkdir(mode=0o700)
    try:
        for product, source in candidates.items():
            run(["ditto", source, stage / (product + ".app")])
        manifest = {"schema": 1, "ids": IDS, "sourceRevision": run(["git", "rev-parse", "HEAD"], cwd=REPO, capture_output=True, text=True).stdout.strip()}
        (stage / ".vox-operator-install.json").write_text(json.dumps(manifest, indent=2) + "\n")
        # Refuse races; rename cannot replace a nonempty install directory.
        if APPS.exists():
            raise RuntimeError("Install destination appeared; nothing overwritten")
        stage.rename(APPS)
    finally:
        if stage.exists():
            shutil.rmtree(stage)
    DATA.joinpath("Logs").mkdir(parents=True, exist_ok=True, mode=0o700)
    executable = APPS / "TalkieAgent.app/Contents/MacOS/TalkieAgent"
    payload = {"Label": LABEL, "ProgramArguments": [str(executable)],
               "AssociatedBundleIdentifiers": [IDS["Talkie"], IDS["TalkieAgent"]],
               "MachServices": {"to.talkie.agent.xpc.vox.dev": True},
               "RunAtLoad": True, "KeepAlive": True, "LimitLoadToSessionType": "Aqua",
               "EnvironmentVariables": {"VOX_RUNTIME_PATH": str(CAPABILITY)},
               "TalkieVoxOperatorInstall": True,
               "StandardOutPath": str(DATA / "Logs/agent.stdout.log"),
               "StandardErrorPath": str(DATA / "Logs/agent.stderr.log")}
    PLIST.parent.mkdir(parents=True, exist_ok=True)
    with PLIST.open("xb") as f:
        plistlib.dump(payload, f)
    PLIST.chmod(0o600)
    print("Installed isolated apps; not started. Installed Talkie/Vox unchanged.")

def require_owned_install():
    manifest = APPS / ".vox-operator-install.json"
    if APPS.is_symlink() or not manifest.is_file() or json.loads(manifest.read_text()).get("ids") != IDS:
        raise RuntimeError("Refusing to manage an unrecognized install")
    for product, bundle_id in IDS.items():
        validate_app(APPS / (product + ".app"), bundle_id)
    if PLIST.exists():
        with PLIST.open("rb") as f:
            p = plistlib.load(f)
        if p.get("Label") != LABEL or p.get("ProgramArguments") != [str(APPS / "TalkieAgent.app/Contents/MacOS/TalkieAgent")]:
            raise RuntimeError("Refusing to manage a foreign LaunchAgent")

def start():
    require_owned_install()
    if not CAPABILITY.is_file():
        raise RuntimeError("Start the isolated dev voxd first; no installed-host fallback: " + str(CAPABILITY))
    run(["launchctl", "bootstrap", "gui/" + str(os.getuid()), PLIST])
    run(["open", APPS / "Talkie.app"])
    print("Started .vox.dev only. Allow its own Microphone and Accessibility prompts.")

def bridge_process(pid):
    """Read identity only; never print argv, environment or unrelated processes."""
    result = subprocess.run(["/bin/ps", "-ww", "-p", str(pid), "-o", "uid=,lstart=,comm="], capture_output=True, text=True)
    if result.returncode or not result.stdout.strip():
        return None
    fields = result.stdout.strip().split(maxsplit=6)
    if len(fields) != 7 or fields[0] != str(os.getuid()):
        return None
    cwd = subprocess.run(["/usr/sbin/lsof", "-a", "-p", str(pid), "-d", "cwd", "-Fn"], capture_output=True, text=True)
    directories = [line[1:] for line in cwd.stdout.splitlines() if line.startswith("n")]
    listener = subprocess.run(["/usr/sbin/lsof", "-a", "-p", str(pid), "-iTCP:20825", "-sTCP:LISTEN", "-Fp"], capture_output=True, text=True)
    if directories not in [[str(DATA)], [str(REPO / "apps/macos/TalkieServer")]] or "p" + str(pid) not in listener.stdout.splitlines():
        return None
    executable = fields[6]
    bundled = APPS / "TalkieAgent.app/Contents/Helpers/TalkieServer"
    if executable != str(bundled) and not (Path(executable).name == "bun" and directories == [str(REPO / "apps/macos/TalkieServer")]):
        return None
    return (pid, result.stdout.strip(), directories[0])

def owned_bridge():
    path = DATA / "Bridge/bridge.pid"
    if not path.exists():
        return None
    if path.is_symlink() or path.stat().st_uid != os.getuid() or path.stat().st_size > 32:
        raise RuntimeError("Refusing an unsafe test bridge PID file")
    value = path.read_text().strip()
    # TalkieServer's graceful shutdown intentionally leaves an empty PID file.
    # It is a stopped tombstone, not authority to signal any process.
    if not value:
        return None
    if not value.isdecimal() or int(value) <= 1:
        raise RuntimeError("Refusing an invalid test bridge PID")
    return bridge_process(int(value))

def stop_bridge(identity):
    if identity is None or bridge_process(identity[0]) != identity:
        return
    os.kill(identity[0], signal.SIGTERM)
    deadline = time.monotonic() + 5
    while bridge_process(identity[0]) == identity:
        if time.monotonic() > deadline:
            raise RuntimeError("Owned test bridge did not stop; retain evidence, do not signal another process")
        time.sleep(0.1)

def stop():
    require_owned_install()
    # Snapshot while the Agent is alive. launchd owns the Agent, not its Bun
    # child; bootout alone can leave that child and its Bonjour advertiser alive.
    bridge = owned_bridge()
    # Remove KeepAlive first. NSRunningApplication never launches an app just
    # to quit it, unlike a bare AppleScript `tell application` expression.
    subprocess.run(["launchctl", "bootout", "gui/" + str(os.getuid()) + "/" + LABEL], capture_output=True)
    source = 'import AppKit\nlet ids = Set(CommandLine.arguments.dropFirst())\nfor app in NSWorkspace.shared.runningApplications where ids.contains(app.bundleIdentifier ?? "") { app.terminate() }'
    run(["xcrun", "swift", "-e", source, IDS["Talkie"], IDS["TalkieAgent"]], capture_output=True)
    stop_bridge(bridge)
    print("Stopped only the Vox test apps; data and installed apps retained.")

def remove():
    require_owned_install()
    require_stopped()
    if owned_bridge() is not None:
        raise RuntimeError("Owned test bridge is still running; run stop first")
    result = subprocess.run(["launchctl", "print", "gui/" + str(os.getuid()) + "/" + LABEL], capture_output=True)
    if result.returncode == 0:
        raise RuntimeError("Test launch job is still registered; run stop first")
    PLIST.unlink(missing_ok=True)
    shutil.rmtree(APPS)
    print("Removed only the verified test apps/plist. Recordings, test data, Vox host and shared models retained.")

def status():
    result = {"installDirectory": str(APPS), "installed": APPS.exists(),
              "running": running(IDS.values()).splitlines(), "privateVoxCapabilityExists": CAPABILITY.is_file(),
              "dataDirectory": str(DATA), "agentHTTPPort": 20827,
              "hotkey": "Control-Shift-Command-Space (fresh defaults; check Agent Shortcuts)",
              "bundleIDs": IDS}
    bridge = owned_bridge()
    result["verifiedBridgePID"] = bridge[0] if bridge else None
    print(json.dumps(result, indent=2))

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["build", "install", "start", "stop", "status", "remove"])
    args = parser.parse_args()
    try:
        globals()[args.command]()
    except (RuntimeError, subprocess.CalledProcessError, OSError, ValueError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
