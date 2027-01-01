#!/usr/bin/env bash
# Bounded iOS Simulator smoke test for a built DayScene.app:
#   1. use a Simulator that is already booted (the first booted iPhone, or the
#      --device choice), or, when none is booted, derive an available simulator
#      UDID (prefer iPhone 17e), boot it, install and shut it down again
#   2. run --game-selftest (asset/GPU independent) and require exactly 78 PASS / 0 FAIL
#   3. render the tracked-assets scene 4 (HeightmapExample) with --dump-frame 5
#      and require the frame dump to complete with no [ERROR] lines.
# If the Simulator reports no usable Metal device (MTLCreateSystemDefaultDevice
# returned nil / Metal device initialization failed), ONLY the Metal scene step
# is skipped with a clear [SKIP] line (and GitHub step summary) and exit 0; a
# skip is never reported as a pass. Always terminates, uninstalls and shuts
# down a simulator it booted. Every simctl call has a time limit and logs its
# duration, because a CI machine can need many minutes for a first boot. The
# self-test launch is repeated once only if the app printed no test line at all.
# The Simulator crash helper (build/metal-port/crashstack-iossim.dylib) is built
# by scripts/macos/BuildCrashStack.sh from scripts/macos/crashstack.c and is
# auto-detected when present.
#
# Usage: SmokeTestIOS.sh [--app DayScene.app] [--timeout 120]
#                        [--launch-timeout 90] [--setup-timeout 300]
#                        [--device NAME_OR_UDID]
#                        [--crash-helper PATH | --no-crash-helper]
# Without --device, an already booted Simulator is used (first booted iPhone);
# only when none is booted is one chosen and booted, exactly as a fresh CI
# machine needs. With --device, that device is used when booted; when it is
# not booted but another Simulator is, the script stops instead of booting a
# second one, and when none is booted it boots the chosen device. Only a
# Simulator this script booted is shut down at the end.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../macos/ci_env.sh
source "${SCRIPT_DIR}/../macos/ci_env.sh"

CONFIG="Release"
APP="${SOURCE_ROOT}/bin/iOS-Simulator/${CONFIG}/DayScene.app"
TIMEOUT=120
LAUNCH_TIMEOUT=90
SETUP_TIMEOUT=300
DEVICE_SELECTOR=""
CRASH_HELPER="${T850_IOS_SIM_CRASH_HELPER:-}"
NO_CRASH_HELPER=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --launch-timeout) LAUNCH_TIMEOUT="$2"; shift 2 ;;
    --setup-timeout) SETUP_TIMEOUT="$2"; shift 2 ;;
    --device)
      [[ $# -ge 2 ]] || t850_die "--device requires a simulator name or UDID."
      [[ -n "${2:-}" ]] || t850_die "--device requires a non-empty simulator name or UDID."
      DEVICE_SELECTOR="$2"; shift 2 ;;
    --crash-helper) CRASH_HELPER="$2"; shift 2 ;;
    --no-crash-helper) NO_CRASH_HELPER=1; shift ;;
    --configuration|--config) CONFIG="$2"; APP="${SOURCE_ROOT}/bin/iOS-Simulator/${CONFIG}/DayScene.app"; shift 2 ;;
    -h|--help)
      cat <<'USAGE'
Usage: SmokeTestIOS.sh [options]
  --app PATH            DayScene.app to install; a relative path starts at the repository root
                        (default T850/bin/iOS-Simulator/Release/DayScene.app)
  --device NAME_OR_UDID Use this Simulator (name, e.g. "iPhone 17", or UDID).
                        If it is not booted but another Simulator is, stop
                        instead of booting a second one; if none is booted,
                        boot this device. Without --device, use the first
                        already booted iPhone, or boot a preferred device
                        (iPhone 17e first) when none is booted.
  --timeout SECONDS     Hard limit for the Metal scene launch (default 120)
  --launch-timeout SECONDS
                        Hard limit for one --game-selftest launch (default 90)
  --setup-timeout SECONDS
                        Hard limit for each of: cache preparation, boot, boot wait, install (default 300)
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
for value in "${TIMEOUT}" "${LAUNCH_TIMEOUT}" "${SETUP_TIMEOUT}"; do
  [[ "${value}" =~ ^[1-9][0-9]*$ ]] || t850_die "Invalid time limit '${value}'; expected whole seconds."
done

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

# Run one simctl step with a hard limit, log its duration and show its output on failure.
simctl_step() {
  local name="$1" limit="$2"
  shift 2
  local log="${TMP_DIR}/step.log" start="${SECONDS}" rc=0
  t850_run_bounded "${limit}" "${log}" xcrun simctl "$@" || rc=$?
  t850_log "Simulator ${name}: exit=${rc}, $((SECONDS - start)) s (limit ${limit} s)"
  [[ "${rc}" -eq 0 ]] || cat "${log}" >&2 || true
  return "${rc}"
}

# A fresh CI machine builds the runtime's shared cache during the first boot,
# which slows everything after it. Build it first; a failure only costs time.
if [[ -n "${CI:-}" ]]; then
  simctl_step "shared cache" "${SETUP_TIMEOUT}" runtime dyld_shared_cache update --all || \
    t850_warn "The Simulator shared cache was not prepared; continuing."
fi

# Parse `simctl list devices available` once (booted devices are included)
# into parallel name/UDID/state arrays, so selection below never needs a
# second list call and names are logged as well as UDIDs.
DEV_NAMES=()
DEV_UDIDS=()
DEV_STATES=()
# Greedy name capture anchored to the trailing ` (UDID) (State)` groups:
# device names may themselves contain parentheses (e.g. "iPad (A16)",
# "iPad Pro 13-inch (M5)"), so the name is everything before the last two
# parenthesised groups, the UDID is the penultimate group and the state is
# the final one.
DEVICE_LINE_RE='^[[:space:]]+(.+) \(([0-9A-Fa-f-]+)\) \(([^)]*)\)'
while IFS= read -r _device_line; do
  [[ "${_device_line}" =~ ${DEVICE_LINE_RE} ]] || continue
  _device_name="${BASH_REMATCH[1]}"
  _device_name="${_device_name#"${_device_name%%[![:space:]]*}"}"
  _device_name="${_device_name%"${_device_name##*[![:space:]]}"}"
  DEV_NAMES+=("${_device_name}")
  DEV_UDIDS+=("${BASH_REMATCH[2]}")
  DEV_STATES+=("${BASH_REMATCH[3]}")
done < <(xcrun simctl list devices available)

# Bash 3.2 (stock macOS) has no ${var^^} / ${var,,}; fold case with tr.
_upper() { printf '%s' "$1" | tr '[:lower:]' '[:upper:]'; }
_lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

device_name_for_udid() {
  local _want _entry
  _want="$(_upper "$1")"
  for _entry in "${!DEV_UDIDS[@]}"; do
    [[ "$(_upper "${DEV_UDIDS[${_entry}]}")" == "${_want}" ]] && { printf '%s' "${DEV_NAMES[${_entry}]}"; return 0; }
  done
  return 1
}

first_device_matching() {
  # $1: "udid:<value>" (case-insensitive) or "name:<value>" (exact, then
  # case-insensitive exact); $2: state, or "*" for any state.
  local _kind="${1%%:*}" _value="${1#*:}" _state="${2:-*}" _entry
  for _entry in "${!DEV_UDIDS[@]}"; do
    [[ "${_state}" == "*" || "${DEV_STATES[${_entry}]}" == "${_state}" ]] || continue
    if [[ "${_kind}" == "udid" ]]; then
      [[ "$(_upper "${DEV_UDIDS[${_entry}]}")" == "$(_upper "${_value}")" ]] && { printf '%s' "${DEV_UDIDS[${_entry}]}"; return 0; }
    elif [[ "${_kind}" == "name" ]]; then
      [[ "${DEV_NAMES[${_entry}]}" == "${_value}" ]] && { printf '%s' "${DEV_UDIDS[${_entry}]}"; return 0; }
    fi
  done
  if [[ "${_kind}" == "name" ]]; then
    local _lowered
    _lowered="$(_lower "${_value}")"
    for _entry in "${!DEV_UDIDS[@]}"; do
      [[ "${_state}" == "*" || "${DEV_STATES[${_entry}]}" == "${_state}" ]] || continue
      [[ "$(_lower "${DEV_NAMES[${_entry}]}")" == "${_lowered}" ]] && { printf '%s' "${DEV_UDIDS[${_entry}]}"; return 0; }
    done
  fi
  return 1
}

first_booted_device() {
  # First booted iPhone in list order, else the first booted device of any
  # kind: a run must not boot a second Simulator when one is already up.
  local _entry
  for _entry in "${!DEV_UDIDS[@]}"; do
    [[ "${DEV_STATES[${_entry}]}" == "Booted" && "${DEV_NAMES[${_entry}]}" == iPhone* ]] && {
      printf '%s' "${DEV_UDIDS[${_entry}]}"; return 0; }
  done
  for _entry in "${!DEV_UDIDS[@]}"; do
    [[ "${DEV_STATES[${_entry}]}" == "Booted" ]] && {
      printf '%s' "${DEV_UDIDS[${_entry}]}"; return 0; }
  done
  return 1
}

select_fresh_device() {
  # Fresh-machine fallback, unchanged: iPhone 17e first, then the first
  # iPhone with a number, then the first iPhone or iPad.
  local _entry
  for _entry in "${!DEV_UDIDS[@]}"; do
    [[ "${DEV_NAMES[${_entry}]}" == "iPhone 17e" ]] && { printf '%s' "${DEV_UDIDS[${_entry}]}"; return 0; }
  done
  for _entry in "${!DEV_UDIDS[@]}"; do
    [[ "${DEV_NAMES[${_entry}]}" =~ ^iPhone\ [0-9] ]] && { printf '%s' "${DEV_UDIDS[${_entry}]}"; return 0; }
  done
  for _entry in "${!DEV_UDIDS[@]}"; do
    [[ "${DEV_NAMES[${_entry}]}" == iPhone* || "${DEV_NAMES[${_entry}]}" == iPad* ]] && {
      printf '%s' "${DEV_UDIDS[${_entry}]}"; return 0; }
  done
  return 1
}

UDID=""
WAS_BOOTED=0
if [[ -n "${DEVICE_SELECTOR}" ]]; then
  UDID="$(first_device_matching "udid:${DEVICE_SELECTOR}" "*" 2>/dev/null || true)"
  # Prefer a booted device when duplicate names exist, so a shutdown twin
  # does not make --device report the device as "not booted" while another
  # copy of the same name is already booted.
  [[ -z "${UDID}" ]] && UDID="$(first_device_matching "name:${DEVICE_SELECTOR}" "Booted" 2>/dev/null || true)"
  [[ -z "${UDID}" ]] && UDID="$(first_device_matching "name:${DEVICE_SELECTOR}" "*" 2>/dev/null || true)"
  [[ -n "${UDID}" ]] || t850_die "No available iOS Simulator device matches --device '${DEVICE_SELECTOR}' (name or UDID)."
  _selected_name="$(device_name_for_udid "${UDID}")"
  _selected_state=""
  for _entry in "${!DEV_UDIDS[@]}"; do
    [[ "$(_upper "${DEV_UDIDS[${_entry}]}")" == "$(_upper "${UDID}")" ]] && _selected_state="${DEV_STATES[${_entry}]}"
  done
  if [[ "${_selected_state}" == "Booted" ]]; then
    WAS_BOOTED=1
    t850_log "Using already booted Simulator device '${_selected_name}' (${UDID}) selected with --device; no Simulator will be booted or shut down."
  else
    _other_booted="$(first_booted_device || true)"
    if [[ -n "${_other_booted}" ]]; then
      t850_die "Simulator '${_selected_name}' (${UDID}) selected with --device is not booted, but '$(device_name_for_udid "${_other_booted}")' (${_other_booted}) is already booted; not booting a second Simulator. Re-run once it is booted, or shut the booted Simulator down first."
    fi
    t850_log "Simulator '${_selected_name}' (${UDID}) selected with --device is not booted and none is booted; booting it for this run."
  fi
elif _already_booted="$(first_booted_device)"; then
  UDID="${_already_booted}"
  WAS_BOOTED=1
  t850_log "Using already booted Simulator device '$(device_name_for_udid "${UDID}")' (${UDID}) (first booted device in the device list, booted iPhones preferred); no Simulator will be booted or shut down."
else
  UDID="$(select_fresh_device)" || t850_die "No available iOS Simulator device was found (xcrun simctl list devices available)."
  t850_log "Using Simulator device '$(device_name_for_udid "${UDID}")' (${UDID})"
fi
[[ -n "${UDID}" ]] || t850_die "No iOS Simulator device could be selected."

APP_DIR="$(dirname -- "${APP}")"
APP_NAME="$(basename -- "${APP}")"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "${APP}/Info.plist" 2>/dev/null || true)"
[[ -n "${BUNDLE_ID}" ]] || BUNDLE_ID="com.t850.dayscene"

remove_app() {
  t850_run_bounded 30 /dev/null xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" || true
  t850_run_bounded 60 /dev/null xcrun simctl uninstall "${UDID}" "${BUNDLE_ID}" || true
}

cleanup() {
  remove_app
  if [[ "${WAS_BOOTED}" == "0" ]]; then
    t850_run_bounded 60 /dev/null xcrun simctl shutdown "${UDID}" || true
  fi
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

if [[ "${WAS_BOOTED}" == "0" ]]; then
  simctl_step "boot" "${SETUP_TIMEOUT}" boot "${UDID}" || t850_die "Failed to boot Simulator ${UDID}."
fi
simctl_step "boot wait" "${SETUP_TIMEOUT}" bootstatus "${UDID}" -b || \
  t850_die "Simulator ${UDID} did not finish booting."
remove_app
simctl_step "install" "${SETUP_TIMEOUT}" install "${UDID}" "${APP}" || \
  t850_die "Failed to install ${APP} on Simulator ${UDID}."

# Run from the output directory (the bundle's parent), as documented.
cd "${APP_DIR}"

# --- 1. --game-selftest (does not need Metal or cloud assets)
SELFTEST_LOG="${TMP_DIR}/game-selftest.log"
for attempt in 1 2; do
  SELFTEST_RC=0
  LAUNCH_START="${SECONDS}"
  t850_run_bounded "${LAUNCH_TIMEOUT}" "${SELFTEST_LOG}" xcrun simctl launch --console --terminate-running-process \
    "${UDID}" "${BUNDLE_ID}" --game-selftest --unattended || SELFTEST_RC=$?
  PASS_COUNT="$(grep -c '^PASS ' "${SELFTEST_LOG}" || true)"
  FAIL_COUNT="$(grep -c '^FAIL ' "${SELFTEST_LOG}" || true)"
  t850_log "Simulator --game-selftest attempt ${attempt}: exit=${SELFTEST_RC} PASS=${PASS_COUNT} FAIL=${FAIL_COUNT}, $((SECONDS - LAUNCH_START)) s (limit ${LAUNCH_TIMEOUT} s)"
  # 142 is the time limit. Repeat only when the app never got as far as a test.
  [[ "${SELFTEST_RC}" -eq 142 && "${PASS_COUNT}" -eq 0 && "${FAIL_COUNT}" -eq 0 ]] || break
done
if [[ "${PASS_COUNT}" -ne 78 || "${FAIL_COUNT}" -ne 0 ]]; then
  cat "${SELFTEST_LOG}" >&2
  t850_die "Simulator --game-selftest expected 78 PASS / 0 FAIL, got ${PASS_COUNT} PASS / ${FAIL_COUNT} FAIL (exit ${SELFTEST_RC})."
fi

# --- 2. Tracked-assets Metal scene (scene 4, HeightmapExample)
SCENE_LOG="${TMP_DIR}/scene4.log"
SCENE_RC=0
LAUNCH_START="${SECONDS}"
t850_run_bounded "${TIMEOUT}" "${SCENE_LOG}" xcrun simctl launch --console --terminate-running-process \
  "${UDID}" "${BUNDLE_ID}" --api metal --unattended --scene 4 \
  --sceneFile Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5 || SCENE_RC=$?
t850_log "Simulator scene 4: exit=${SCENE_RC}, $((SECONDS - LAUNCH_START)) s (limit ${TIMEOUT} s)"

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
