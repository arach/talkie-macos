#!/usr/bin/env bash
# Type ratchet: raw `.system(size:` calls in the Mac app may only go down.
#
# The ladder is TextRole (apps/macos/TalkieKit/Sources/TalkieKit/UI/TextRole.swift).
# New UI picks a role with `.textRole(...)` or a Theme.type* alias. Existing raw
# sizes are recorded per file in type-ratchet-baseline.tsv; a file fails when
# its count rises above its baseline, and a new file fails with any raw size.
#
#   scripts/ci/check-type-ratchet.sh            check
#   scripts/ci/check-type-ratchet.sh --update   lower the baseline after a migration
#
# --update refuses to raise any file's count.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BASELINE="$ROOT/scripts/ci/type-ratchet-baseline.tsv"
cd "$ROOT"

# Ladder definitions and tests are allowed to name sizes.
count_now() {
  git ls-files 'apps/macos/*.swift' \
    | grep -vE '/Tests/|Tests?\.swift$|/UI/TextRole\.swift$' \
    | while IFS= read -r f; do
        n=$( (grep -o '\.system(size:' "$f" || true) | wc -l | tr -d ' ')
        if [ "$n" -gt 0 ]; then printf '%s\t%s\n' "$n" "$f"; fi
      done \
    | sort -k2
}

now="$(mktemp)"; trap 'rm -f "$now"' EXIT
count_now > "$now"

if [ "${1:-}" = "--update" ]; then
  if [ -f "$BASELINE" ]; then
    raised=$(awk -F'\t' 'NR==FNR { base[$2]=$1; next } ($2 in base) ? $1 > base[$2] : 1' "$BASELINE" "$now")
    if [ -n "$raised" ]; then
      echo "type-ratchet: refusing to raise the baseline for:" >&2
      echo "$raised" >&2
      exit 1
    fi
  fi
  cp "$now" "$BASELINE"
  echo "type-ratchet: baseline updated ($(awk -F'\t' '{ s += $1 } END { print s+0 }' "$BASELINE") raw sizes)"
  exit 0
fi

[ -f "$BASELINE" ] || { echo "type-ratchet: no baseline; run with --update" >&2; exit 1; }

fail=$(awk -F'\t' '
  NR==FNR { base[$2]=$1; next }
  { b = ($2 in base) ? base[$2] : 0; if ($1 > b) printf "  %s: %d raw sizes (baseline %d)\n", $2, $1, b }
' "$BASELINE" "$now")

total=$(awk -F'\t' '{ s += $1 } END { print s+0 }' "$now")
base_total=$(awk -F'\t' '{ s += $1 } END { print s+0 }' "$BASELINE")

if [ -n "$fail" ]; then
  echo "type-ratchet: new raw .system(size:) calls. Use .textRole(...) or a Theme.type* role:" >&2
  echo "$fail" >&2
  exit 1
fi

echo "type-ratchet: ok ($total raw sizes, baseline $base_total)"
if [ "$total" -lt "$base_total" ]; then
  echo "type-ratchet: count went down; run with --update to lock it in"
fi
