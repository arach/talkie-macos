#!/usr/bin/env python3
"""Exercise real console bootstrap/PTY boundaries without launching Talkie.

Only unrelated dependencies (logging, environment paths, harness discovery) are
stubbed. Registry, parser, tab model, PTY process, and the capability declaration
come from production sources. All files and any regression-created child output
are confined to a temporary fixture directory. User shell configuration is never
read or modified, and HOME is never replaced.
"""

from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "apps/macos/Talkie"


def run(*args):
    subprocess.run(args, check=True)


with tempfile.TemporaryDirectory(prefix="talkie-terminal-capability-") as temporary:
    fixture = Path(temporary)
    sources = fixture / "sources"
    sources.mkdir()
    flags = (APP / "Services/FeatureFlags.swift").read_text()
    declaration = flags.split("enum EmbeddedTerminalCapability {", 1)[1].split("\n}\n", 1)[0]
    (sources / "EmbeddedTerminalCapability.swift").write_text(
        "enum EmbeddedTerminalCapability {" + declaration + "\n}\n"
    )
    for name in ["TabDefinitionRegistry", "TalkieRCParser", "TabDefinition", "ManagedAgentPTYProcess"]:
        source = (APP / f"Services/Agents/{name}.swift").read_text()
        source = source.replace("import TalkieKit", "import CoreServices")
        (sources / f"{name}.swift").write_text(source)

    # An empty module proves the opt-in requires both the build flag and Termini.
    module = fixture / "module"
    module.mkdir()
    (module / "Termini.swift").write_text("enum TerminalDependencyFixture {}\n")
    run("xcrun", "swiftc", "-emit-module", "-module-name", "Termini",
        str(module / "Termini.swift"), "-emit-module-path", str(module / "Termini.swiftmodule"))

    for name, options, expected in [
        ("default", ["-I", str(module)], "disabled"),
        ("flag-without-dependency", ["-D", "TALKIE_WITH_EMBEDDED_TERMINAL"], "disabled"),
        ("developer-opt-in", ["-D", "TALKIE_WITH_EMBEDDED_TERMINAL", "-I", str(module)], "enabled"),
    ]:
        executable = fixture / name
        home = fixture / (name + "-fixture")
        home.mkdir()
        run("xcrun", "swiftc", "-swift-version", "5", *options,
            *map(str, sorted(sources.glob("*.swift"))),
            str(ROOT / "scripts/tests/EmbeddedTerminalCapabilityTests.swift"),
            "-o", str(executable))
        run(str(executable), str(home), expected)
