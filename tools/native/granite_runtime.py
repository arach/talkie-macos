#!/usr/bin/env python3
"""Build the pinned local source and embed a relocatable Granite runtime. No network."""
import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile

REVISION = "4d7c1ccefd39e5a9ea36cca5f8fefc6dcc14b99b"
VERSION = "0.4.1"
MODEL_BYTES = 505663136
MODEL_SHA256 = "fc34cbe71f979a6aeb8bea08bfac88d5c62c1736c0bc845827e37c90f28e336c"
MODEL_FILENAME = "granite-speech-5.0-470m-Q8_0.gguf"
DEFAULT_CACHE = Path.home() / "Library/Caches/codex-builds/talkie-granite" / REVISION / "macos26-arm64"
LIBRARIES = {
    "libtranscribe.0.4.dylib": ("src/libtranscribe.0.4.1.dylib", "libtalkie-granite-transcribe.dylib"),
    "libggml.0.dylib": ("ggml/src/libggml.0.26.0.dylib", "libtalkie-granite-ggml.dylib"),
    "libggml-cpu.0.dylib": ("ggml/src/libggml-cpu.0.26.0.dylib", "libtalkie-granite-ggml-cpu.dylib"),
    "libggml-base.0.dylib": ("ggml/src/libggml-base.0.26.0.dylib", "libtalkie-granite-ggml-base.dylib"),
    "libggml-metal.0.dylib": ("ggml/src/ggml-metal/libggml-metal.0.26.0.dylib", "libtalkie-granite-ggml-metal.dylib"),
}


def run(*args, capture=False):
    result = subprocess.run([str(x) for x in args], check=True, text=True, timeout=1200,
                            stdout=subprocess.PIPE if capture else None)
    return result.stdout.strip() if capture else None


def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def dependencies(path):
    return [line.strip().split(" (", 1)[0] for line in run("otool", "-L", path, capture=True).splitlines()[1:]]


def rpaths(path):
    return re.findall(r"cmd LC_RPATH\s+cmdsize \d+\s+path (.*?) \(offset", run("otool", "-l", path, capture=True))


def verify_library(path):
    if run("lipo", "-archs", path, capture=True) != "arm64":
        raise ValueError(f"Expected arm64 runtime: {path.name}")
    load = run("otool", "-l", path, capture=True)
    minimum = re.findall(r"\bminos (\d+(?:\.\d+)*)", load)
    if minimum != ["26.0"]:
        raise ValueError(f"Expected macOS 26.0 deployment target: {path.name}: {minimum}")
    allowed = {"@loader_path/" + destination for _, destination in LIBRARIES.values()}
    for dependency in dependencies(path):
        if dependency not in allowed and not dependency.startswith(("/System/Library/", "/usr/lib/")):
            raise ValueError(f"Non-relocatable dependency in {path.name}: {dependency}")
    if rpaths(path):
        raise ValueError(f"Unexpected runtime search path in {path.name}")


def verify_runtime(runtime):
    receipt = json.loads((runtime / "runtime.json").read_text())
    if receipt.get("revision") != REVISION or receipt.get("version") != VERSION:
        raise ValueError("Granite runtime receipt identity mismatch")
    expected = {name for _, name in LIBRARIES.values()} | {"LICENSE-transcribe.txt", "LICENSE-ggml.txt"}
    if set(receipt["files"]) != expected:
        raise ValueError("Granite runtime receipt file coverage mismatch")
    for name, identity in receipt["files"].items():
        path = runtime / name
        if path.is_symlink() or digest(path) != identity["sha256"] or path.stat().st_size != identity["size"]:
            raise ValueError(f"Granite runtime file mismatch: {name}")
        if name.endswith(".dylib"):
            verify_library(path)
    return receipt


def build(source, cache):
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise ValueError("Granite runtime build requires Apple Silicon macOS")
    source = source.resolve(strict=True)
    if run("git", "-C", source, "rev-parse", "HEAD", capture=True) != REVISION:
        raise ValueError("Source checkout does not match the pinned revision")
    run("git", "-C", source, "diff", "--quiet", "HEAD", "--")
    if run("git", "-C", source, "status", "--porcelain", "--untracked-files=normal", capture=True):
        raise ValueError("Pinned source checkout contains uncommitted or untracked files")
    repo = Path(__file__).resolve().parents[2]
    bridge_header = repo / "apps/macos/TalkieEngineCore/Sources/TalkieGraniteC/vendor/transcribe.h"
    if digest(bridge_header) != digest(source / "include/transcribe.h"):
        raise ValueError("Vendored C header does not match the pinned source")
    cache.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(cache).free < 512 * 1024 * 1024:
        raise ValueError("At least 512 MiB of free disk is required for the bounded native build")
    build_dir = cache / "build"
    configure = ["cmake", "-S", str(source), "-B", str(build_dir),
                 "-DCMAKE_BUILD_TYPE=Release", "-DCMAKE_OSX_ARCHITECTURES=arm64",
                 "-DCMAKE_OSX_DEPLOYMENT_TARGET=26.0", "-DTRANSCRIBE_BUILD_SHARED=ON",
                 "-DTRANSCRIBE_BUILD_TESTS=OFF", "-DTRANSCRIBE_BUILD_EXAMPLES=OFF",
                 "-DTRANSCRIBE_METAL=ON", "-DGGML_METAL_EMBED_LIBRARY=ON",
                 "-DTRANSCRIBE_GGML_BACKEND_DL=OFF", "-DTRANSCRIBE_USE_OPENMP=OFF",
                 "-DGGML_OPENMP=OFF", "-DGGML_NATIVE=OFF"]
    run(*configure)
    run("cmake", "--build", build_dir, "--target", "transcribe", "--parallel", "2")
    runtime = cache / "runtime"
    runtime.mkdir(exist_ok=True)
    for relative, destination in LIBRARIES.values():
        path = runtime / destination
        shutil.copyfile(build_dir / relative, path)
        run("install_name_tool", "-id", "@loader_path/" + destination, path)
        for dependency in dependencies(path):
            name = Path(dependency).name
            if name in LIBRARIES:
                run("install_name_tool", "-change", dependency, "@loader_path/" + LIBRARIES[name][1], path)
        for search in rpaths(path):
            run("install_name_tool", "-delete_rpath", search, path)
        run("codesign", "--force", "--sign", "-", "--timestamp=none", path)
        verify_library(path)
    shutil.copyfile(source / "LICENSE", runtime / "LICENSE-transcribe.txt")
    shutil.copyfile(source / "ggml/LICENSE", runtime / "LICENSE-ggml.txt")
    names = [destination for _, destination in LIBRARIES.values()] + ["LICENSE-transcribe.txt", "LICENSE-ggml.txt"]
    receipt = {"schema_version": 1, "revision": REVISION, "version": VERSION,
               "source": str(source), "configure": configure, "architecture": "arm64", "minimum_macos": "26.0",
               "metal": "embedded shader sources; no external metallib", "files": {
                   name: {"sha256": digest(runtime / name), "size": (runtime / name).stat().st_size} for name in names}}
    (runtime / "runtime.json").write_text(json.dumps(receipt, indent=2) + "\n")
    verify_runtime(runtime)
    print(runtime)


def embed(runtime, app, identity):
    receipt = verify_runtime(runtime)
    app = app.resolve(strict=True)
    if not (app / "Contents/Info.plist").is_file():
        raise ValueError("Expected an existing macOS app bundle")
    frameworks = app / "Contents/Frameworks"
    frameworks.mkdir(exist_ok=True)
    clear_embedded(app)
    destination = frameworks / "GraniteRuntime"
    destination.mkdir(exist_ok=True)
    resources = app / "Contents/Resources/GraniteRuntime"
    resources.mkdir(parents=True, exist_ok=True)
    for name in receipt["files"]:
        target = (destination if name.endswith(".dylib") else resources) / name
        # New inode, including on repeated builds; never modify a mapped file.
        with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as temporary:
            temporary_path = Path(temporary.name)
        try:
            shutil.copyfile(runtime / name, temporary_path)
            os.replace(temporary_path, target)
        finally:
            temporary_path.unlink(missing_ok=True)
        if name.endswith(".dylib"):
            run("codesign", "--force", "--sign", identity, "--options", "runtime", "--timestamp=none", target)
            run("codesign", "--verify", "--strict", target)
            verify_library(target)
    # App signing may subsequently re-sign nested code; label this snapshot.
    receipt["staged_files_before_final_app_signing"] = {
        name: {"sha256": digest((destination if name.endswith(".dylib") else resources) / name),
               "size": ((destination if name.endswith(".dylib") else resources) / name).stat().st_size}
        for name in receipt["files"]}
    receipt["staging_signing_identity"] = identity
    (resources / "runtime.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print(destination)


def clear_embedded(app):
    """Remove only generated artifacts, never recurse through unexpected content."""
    if not (app / "Contents/Info.plist").is_file():
        raise ValueError("Expected an existing macOS app bundle")
    names = {name for _, name in LIBRARIES.values()} | {"LICENSE-transcribe.txt", "LICENSE-ggml.txt", "runtime.json"}
    directories = [app / "Contents/Frameworks/GraniteRuntime", app / "Contents/Resources/GraniteRuntime"]
    # Validate both before deleting either, including the previous metadata location.
    for directory in directories:
        if directory.is_symlink():
            raise ValueError(f"Refusing to clear a symlink: {directory}")
        if directory.exists() and any(path.name not in names or not path.is_file() or path.is_symlink() for path in directory.iterdir()):
            raise ValueError(f"Unexpected content in generated runtime directory: {directory}")
    for directory in directories:
        if directory.exists():
            for path in directory.iterdir():
                path.unlink()
            directory.rmdir()


def install_model(source, destination):
    source = source.expanduser().resolve(strict=True)
    destination = destination.expanduser().absolute()
    if source.stat().st_size != MODEL_BYTES or digest(source) != MODEL_SHA256:
        raise ValueError("Source is not the benchmarked Granite Q8 model")
    if destination.exists():
        if destination.is_symlink() or destination.stat().st_size != MODEL_BYTES or digest(destination) != MODEL_SHA256:
            raise ValueError("Model destination exists with different content; choose an empty destination")
        print(destination)
        return
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as temporary:
        staging = Path(temporary.name)
    staging.unlink()
    try:
        cloned = False
        if platform.system() == "Darwin":
            system = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
            system.clonefile.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint32]
            system.clonefile.restype = ctypes.c_int
            cloned = system.clonefile(os.fsencode(source), os.fsencode(staging), 0) == 0
        if not cloned:
            if shutil.disk_usage(destination.parent).free < MODEL_BYTES + 64 * 1024 * 1024:
                raise ValueError("Insufficient free disk for a model copy; APFS cloning was unavailable")
            shutil.copyfile(source, staging)
        if staging.stat().st_size != MODEL_BYTES or digest(staging) != MODEL_SHA256:
            raise ValueError("Copied model failed SHA-256 verification")
        # Hard-link a complete verified inode without overwriting a concurrent import.
        os.link(staging, destination)
    finally:
        staging.unlink(missing_ok=True)
    print(destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    build_parser = commands.add_parser("build")
    build_parser.add_argument("--source", type=Path, required=True)
    build_parser.add_argument("--cache", type=Path, default=DEFAULT_CACHE)
    embed_parser = commands.add_parser("embed")
    embed_parser.add_argument("--runtime", type=Path, default=DEFAULT_CACHE / "runtime")
    embed_parser.add_argument("--app", type=Path, required=True)
    embed_parser.add_argument("--identity", default="-")
    check = commands.add_parser("verify")
    check.add_argument("--runtime", type=Path, default=DEFAULT_CACHE / "runtime")
    clear = commands.add_parser("clear-embedded")
    clear.add_argument("--app", type=Path, required=True)
    model = commands.add_parser("install-model")
    model.add_argument("--source", type=Path, required=True)
    model.add_argument("--environment", choices=("dev", "production"), default="dev",
                       help="Target app environment (default: dev; production requires explicit selection)")
    args = parser.parse_args()
    if args.command == "build": build(args.source, args.cache)
    elif args.command == "embed": embed(args.runtime, args.app, args.identity)
    elif args.command == "clear-embedded": clear_embedded(args.app)
    elif args.command == "install-model":
        support = Path.home() / "Library/Application Support"
        if args.environment == "dev": support /= "Talkie.dev"
        install_model(args.source, support / "TalkieEngine/Models/GraniteSpeech5" / MODEL_FILENAME)
    else: verify_runtime(args.runtime)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Granite runtime: {error}", file=sys.stderr)
        sys.exit(1)
