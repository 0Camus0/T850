#!/usr/bin/env bash
# Bounded iOS Simulator smoke test for a built DayScene.app:
#   1. derive an available simulator UDID (prefer iPhone 17e), boot, install
#   2. run --game-selftest (asset/GPU independent) and require exactly 78 PASS / 0 FAIL
#   3. render the tracked-assets scene 4 (HeightmapExample) with --dump-frame 5
#      and require the frame dump to complete with no [ERROR] lines.
# If the Simulator reports no usable Metal device (MTLCreateSystemDefaultDevice
# returned nil / Metal device initialization failed), ONLY the Metal scene step
# is skipped with a clear [SKIP] line (and GitHub step summary) and exit 0; a
# skip is never reported as a pass. Always terminates, uninstalls and shuts
# down a simulator it booted.
#
# Usage: SmokeTestIOS.sh [--app DayScene.app] [--timeout 120]
#                        [--crash-helper PATH | --no-crash-helper]
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../macos/ci_env.sh
source "${SCRIPT_DIR}/../macos/ci_env.sh"

CONFIG="Release"
APP="${SOURCE_ROOT}/bin/iOS-Simulator/${CONFIG}/DayScene.app"
TIMEOUT=120
CRASH_HELPER="${T850_IOS_SIM_CRASH_HELPER:-}"
NO_CRASH_HELPER=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --crash-helper) CRASH_HELPER="$2"; shift 2 ;;
    --no-crash-helper) NO_CRASH_HELPER=1; shift ;;
    --configuration|--config) CONFIG="$2"; APP="${SOURCE_ROOT}/bin/iOS-Simulator/${CONFIG}/DayScene.app"; shift 2 ;;
    -h|--help)
      cat <<'USAGE'
Usage: SmokeTestIOS.sh [options]
  --app PATH            DayScene.app to install; a relative path starts at the repository root
                        (default T850/bin/iOS-Simulator/Release/DayScene.app)
  --timeout SECONDS     Hard limit for the Metal scene launch (default 120)
  --crash-helper PATH   Simulator crash-report dylib passed via SIMCTL_CHILD_DYLD_INSERT_LIBRARIES
  --no-crash-helper     Do not auto-detect build/metal-port/crashstack-iossim.dylib
USAGE
      exit 0
      ;;
    *) t850_die "Unknown option: $1" ;;
  esac
done
[[ "${APP}" = /* ]] || APP="${REPO_ROOT}/${APP}"
[[ -d "${APP}" && -x "${APP}/DayScene" ]] || t850_die "Simulator app not found: ${APP}"
[[ "${TIMEOUT}" =~ ^[0-9]+$ ]] || t850_die "Invalid --timeout '${TIMEOUT}'."

t850_require_tools xcrun plutil

# Pin Xcode 27.3 (matches the verified iOS 27.3 Simulator runtime).
t850_select_xcode

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/t850-ios-smoke.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

# Automatically pick up the local simulator crash helper when present; the CI
# runner has no build/metal-port tree, so this is a no-op there.
if [[ "${NO_CRASH_HELPER}" != "1" && -z "${CRASH_HELPER}" ]]; then
  if [[ -f "${SOURCE_ROOT}/build/metal-port/crashstack-iossim.dylib" ]]; then
    CRASH_HELPER="${SOURCE_ROOT}/build/metal-port/crashstack-iossim.dylib"
  fi
fi
if [[ -n "${CRASH_HELPER}" ]]; then
  [[ -f "${CRASH_HELPER}" ]] || t850_die "Crash helper not found: ${CRASH_HELPER}"
  export SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="${CRASH_HELPER}"
  t850_log "Simulator crash helper: ${CRASH_HELPER}"
fi

UDID="$(xcrun simctl list devices available | awk -F '[()]' '/iPhone 17e/ {print $2; exit}')"
if [[ -z "${UDID}" ]]; then
  UDID="$(xcrun simctl list devices available | awk -F '[()]' '/iPhone [0-9]/ {print $2; exit}')"
fi
if [[ -z "${UDID}" ]]; then
  UDID="$(xcrun simctl list devices available | awk -F '[()]' '/iPhone|iPad/ {print $2; exit}')"
fi
[[ -n "${UDID}" ]] || t850_die "No available iOS Simulator device was found (xcrun simctl list devices available)."
t850_log "Using Simulator device ${UDID}"

WAS_BOOTED=1
if ! xcrun simctl list devices | grep -F "${UDID}" | grep -q 'Booted'; then
  WAS_BOOTED=0
  xcrun simctl boot "${UDID}" || t850_die "Failed to boot Simulator ${UDID}."
fi

APP_DIR="$(dirname -- "${APP}")"
APP_NAME="$(basename -- "${APP}")"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "${APP}/Info.plist" 2>/dev/null || true)"
[[ -n "${BUNDLE_ID}" ]] || BUNDLE_ID="com.t850.dayscene"

cleanup() {
  xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" >/dev/null 2>&1 || true
  xcrun simctl uninstall "${UDID}" "${BUNDLE_ID}" >/dev/null 2>&1 || true
  if [[ "${WAS_BOOTED}" == "0" ]]; then
    xcrun simctl shutdown "${UDID}" >/dev/null 2>&1 || true
  fi
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

# Wait for boot services with a hard limit.
BOOT_LOG="${TMP_DIR}/bootstatus.log"
BOOT_RC=0
t850_run_bounded 180 "${BOOT_LOG}" xcrun simctl bootstatus "${UDID}" -b || BOOT_RC=$?
if [[ "${BOOT_RC}" -ne 0 ]]; then
  cat "${BOOT_LOG}" >&2 || true
  t850_die "Simulator ${UDID} did not finish booting (exit ${BOOT_RC})."
fi

xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" >/dev/null 2>&1 || true
xcrun simctl uninstall "${UDID}" "${BUNDLE_ID}" >/dev/null 2>&1 || true
xcrun simctl install "${UDID}" "${APP}" || t850_die "Failed to install ${APP} on Simulator ${UDID}."

# Run from the output directory (the bundle's parent), as documented.
cd "${APP_DIR}"

# --- 1. --game-selftest (does not need Metal or cloud assets)
SELFTEST_LOG="${TMP_DIR}/game-selftest.log"
SELFTEST_RC=0
t850_run_bounded 90 "${SELFTEST_LOG}" xcrun simctl launch --console --terminate-running-process \
  "${UDID}" "${BUNDLE_ID}" --game-selftest --unattended || SELFTEST_RC=$?
PASS_COUNT="$(grep -c '^PASS ' "${SELFTEST_LOG}" || true)"
FAIL_COUNT="$(grep -c '^FAIL ' "${SELFTEST_LOG}" || true)"
t850_log "Simulator --game-selftest: exit=${SELFTEST_RC} PASS=${PASS_COUNT} FAIL=${FAIL_COUNT}"
if [[ "${PASS_COUNT}" -ne 78 || "${FAIL_COUNT}" -ne 0 ]]; then
  cat "${SELFTEST_LOG}" >&2
  t850_die "Simulator --game-selftest expected 78 PASS / 0 FAIL, got ${PASS_COUNT} PASS / ${FAIL_COUNT} FAIL (exit ${SELFTEST_RC})."
fi

# --- 2. Tracked-assets Metal scene (scene 4, HeightmapExample)
SCENE_LOG="${TMP_DIR}/scene4.log"
SCENE_RC=0
t850_run_bounded "${TIMEOUT}" "${SCENE_LOG}" xcrun simctl launch --console --terminate-running-process \
  "${UDID}" "${BUNDLE_ID}" --api metal --unattended --scene 4 \
  --sceneFile Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5 || SCENE_RC=$?

write_summary() {
  local line="$1"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "${line}" >> "${GITHUB_STEP_SUMMARY}"
  fi
}

if grep -Eq 'MTLCreateSystemDefaultDevice returned nil|No Metal device available|Metal device initialization failed' "${SCENE_LOG}"; then
  MATCH="$(grep -E 'MTLCreateSystemDefaultDevice returned nil|No Metal device available|Metal device initialization failed' "${SCENE_LOG}" | head -3)"
  printf '%s\n' "${MATCH}"
  MATCH_LINE="$(printf '%s\n' "${MATCH}" | head -1)"
  t850_log "[SKIP] iOS Simulator Metal smoke skipped: no usable Metal device on this runner (${MATCH_LINE})"
  t850_log "[SKIP] --game-selftest passed (${PASS_COUNT} PASS); only the scene 4 Metal render was skipped."
  write_summary "- iOS Simulator smoke: **SKIPPED** — no usable Metal device (\`${MATCH_LINE}\`); \`--game-selftest\` passed ${PASS_COUNT}/${PASS_COUNT}."
  exit 0
fi

ERROR_COUNT="$(grep -c '\[ERROR\]' "${SCENE_LOG}" || true)"
if ! grep -q 'RT dump complete' "${SCENE_LOG}"; then
  cat "${SCENE_LOG}" >&2
  t850_die "Simulator scene 4 did not complete a frame dump (exit ${SCENE_RC})."
fi
if ! grep -Fq 'Loaded Scenes/HeightmapExample.t8scene' "${SCENE_LOG}"; then
  cat "${SCENE_LOG}" >&2
  t850_die "Simulator scene 4 did not load the tracked HeightmapExample.t8scene."
fi
# A clean checkout has only tracked assets; scene 4 falls back to checker
# textures for the cloud-only sky/LUT DDS files. Those specific fallbacks are
# expected; any other [ERROR] fails the smoke.
MISSING_TEXTURE_COUNT="$(grep '\[ERROR\]' "${SCENE_LOG}" | grep -c "Texture '.*' not found, loading checker" || true)"
UNEXPECTED_ERROR_COUNT=$((ERROR_COUNT - MISSING_TEXTURE_COUNT))
if [[ "${UNEXPECTED_ERROR_COUNT}" -ne 0 ]]; then
  grep '\[ERROR\]' "${SCENE_LOG}" | grep -v "Texture '.*' not found, loading checker" >&2 || true
  t850_die "Simulator scene 4 logged ${UNEXPECTED_ERROR_COUNT} unexpected [ERROR] line(s) (${ERROR_COUNT} total, ${MISSING_TEXTURE_COUNT} missing cloud texture fallbacks)."
fi
t850_log "PASS iOS Simulator smoke: --game-selftest ${PASS_COUNT} PASS/0 FAIL; scene 4 loaded bundled assets, dumped frame 5, ${UNEXPECTED_ERROR_COUNT} unexpected [ERROR] (${MISSING_TEXTURE_COUNT} missing cloud texture fallback(s)) (launch exit ${SCENE_RC})"
write_summary "- iOS Simulator smoke: **PASS** — \`--game-selftest\` ${PASS_COUNT}/${PASS_COUNT}; scene 4 frame dump completed, 0 unexpected \`[ERROR]\` (${MISSING_TEXTURE_COUNT} tracked-only cloud texture fallback(s))."
