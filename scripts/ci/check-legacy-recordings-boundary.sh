#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source_root="$repo_root/apps/macos/Talkie"

# Memo writes still originate in `voice_memos`; `recordings` is the unified
# browse/API mirror during the migration. These ceilings stop new readers from
# spreading the legacy model while consumers are retired incrementally. Lower a
# ceiling whenever a migration removes references; never raise one just to make
# a new dependency pass.
check_ceiling() {
  local symbol="$1"
  local ceiling="$2"
  local count

  count="$({ rg --glob '*.swift' --only-matching "$symbol" "$source_root" || true; } | wc -l | tr -d ' ')"

  if (( count > ceiling )); then
    echo "Legacy recordings boundary grew: $symbol has $count references (ceiling: $ceiling)." >&2
    echo "Route new read/API work through TalkieObjectRepository and the recordings table." >&2
    return 1
  fi

  printf '%-20s %4d / %4d\n' "$symbol" "$count" "$ceiling"
}

# Current main includes the two long-standing TranscriptFileManager references.
# Freeze that reconciled baseline here; new references still fail the check.
check_ceiling LocalRepository 79
check_ceiling MemoModel 211
check_ceiling voice_memos 90
