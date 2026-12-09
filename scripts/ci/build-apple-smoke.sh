#!/usr/bin/env bash
set -euo pipefail

# Talkie provides its own voice engine and does not link HudsonVoice/Vox.
export HUDSONKIT_WITH_VOICE=0
export HUDSONKIT_WITH_TERMINAL=0
export TALKIE_SKIP_LAUNCH_SERVICES_REGISTRATION=1

scope="${1:-macos}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
derived_root="${TALKIE_SMOKE_DERIVED_DATA_DIR:-$HOME/Library/Caches/codex-builds/talkie-apple-smoke}"

cd "$repo_root"

case "$scope" in
  all|macos) ;;
  *)
    echo "Usage: $0 [macos]" >&2
    exit 64
    ;;
esac

xcode_common=(
  -skipPackagePluginValidation
  -skipMacroValidation
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=
)

run_group() {
  local title="$1"
  shift

  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    echo "::group::$title"
  else
    printf '\n==> %s\n' "$title"
  fi

  "$@"

  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    echo "::endgroup::"
  fi
}

build_macos_project() {
  local label="$1"
  local project="$2"
  local scheme="$3"
  shift 3

  local variant_args=("${xcode_common[@]}")
  if [ "${TALKIE_VOX_TEST_BUILD:-0}" = "1" ]; then
    local url_scheme=talkie-vox-dev
    [ "$label" != "TalkieAgent" ] || url_scheme=talkieagent-vox-dev
    variant_args+=(
      "TALKIE_DISPLAY_NAME=$label Vox Test"
      "INFOPLIST_KEY_CFBundleDisplayName=$label Vox Test"
      TALKIE_MAC_CORE_BUNDLE_ID_DEBUG=to.talkie.app.mac.vox.dev
      TALKIE_MAC_AGENT_BUNDLE_ID_DEBUG=to.talkie.agent.vox.dev
      TALKIE_MAC_RECORDER_BUNDLE_ID_DEBUG=to.talkie.recorder.vox.dev
      "URL_SCHEME=$url_scheme"
    )
    if [ "$label" = "TalkieHeadless" ]; then
      variant_args+=(PRODUCT_BUNDLE_IDENTIFIER=to.talkie.app.headless.vox.dev)
    fi
  fi
  run_group "Build $label" \
    xcodebuild \
      -project "$project" \
      -scheme "$scheme" \
      -configuration Debug \
      -destination 'platform=macOS' \
      -derivedDataPath "$derived_root/$label" \
      "${variant_args[@]}" \
      "$@" \
      build
}

build_macos_project "Talkie" "apps/macos/Talkie/Talkie.xcodeproj" "Talkie" \
  -onlyUsePackageVersionsFromResolvedFile -scmProvider system
# Public native packages come from the committed pins.
build_macos_project "TalkieAgent" "apps/macos/TalkieAgent/TalkieAgent.xcodeproj" "TalkieAgent" \
  -onlyUsePackageVersionsFromResolvedFile -scmProvider system
build_macos_project "TalkieMeetingRecorder" "apps/macos/TalkieMeetingRecorder/TalkieMeetingRecorder.xcodeproj" "TalkieMeetingRecorder"
build_macos_project "TalkieHeadless" "apps/macos/TalkieHeadless/TalkieHeadless.xcodeproj" "TalkieHeadless"
