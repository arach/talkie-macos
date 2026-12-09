#!/usr/bin/env bash
# Parse the maintained shell and Python helpers without executing them.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
shell_count=0

# `bash -n file1 file2` checks only file1. Invoke it once per file.
for script in \
  "$repo_root"/scripts/*.sh \
  "$repo_root"/scripts/ci/*.sh \
  "$repo_root/apps/macos/run.sh" \
  "$repo_root/apps/macos/Talkie/run.sh" \
  "$repo_root/apps/macos/TalkieAgent/run.sh"; do
  bash -n "$script"
  shell_count=$((shell_count + 1))
done
printf 'Shell syntax: %s scripts passed\n' "$shell_count"

python3 - "$repo_root/scripts" <<'PY'
import ast
from pathlib import Path
import sys

scripts = sorted(Path(sys.argv[1]).rglob("*.py"))
for script in scripts:
    ast.parse(script.read_text(), filename=str(script))
print(f"Python syntax: {len(scripts)} scripts passed")
PY
