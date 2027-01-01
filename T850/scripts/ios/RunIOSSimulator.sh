#!/usr/bin/env bash
# Install and launch a built DayScene.app on an iOS Simulator for interactive
# use (T850Launcher source mode and manual runs).
#
# Device rule (same as SmokeTestIOS.sh): use one Simulator that is already
# booted (first booted iPhone, otherwise first booted device; or the --device
# choice), and only when none is booted boot one (iPhone 17e first). Never boot
# a second Simulator: with --device pointing at a shutdown device while another
# Simulator is booted, stop and say so. A Simulator started here stays booted
# after the script exits, and the app stays installed.
#
# Every simctl call that acts on a device has a time limit (t850_run_bounded).
#
# Usage: RunIOSSimulator.sh [--app PATH] [--configuration Release]
#                           [--device NAME_OR_UDID] [--setup-timeout SECONDS]
#                           [--no-open] [-- DayScene arguments...]
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../macos/ci_env.sh
source "${SCRIPT_DIR}/../macos/ci_env.sh"

CONFIG="Release"
APP="${SOURCE_ROOT}/bin/iOS-Simulator/${CONFIG}/DayScene.app"
DEVICE_SELECTOR=""
SETUP_TIMEOUT=300
OPEN_SIMULATOR=1
APP_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      [[ -n "${2:-}" ]] || t850_die "--app must not be empty."
      APP="$2"; shift 2 ;;
    --configuration|--config) CONFIG="$2"; APP="${SOURCE_ROOT}/bin/iOS-Simulator/${CONFIG}/DayScene.app"; shift 2 ;;
    --device)
      [[ $# -ge 2 ]] || t850_die "--device requires a simulator name or UDID."
      [[ -n "${2:-}" ]] || t850_die "--device requires a non-empty simulator name or UDID."
      DEVICE_SELECTOR="$2"; shift 2 ;;
    --setup-timeout) SETUP_TIMEOUT="$2"; shift 2 ;;
    --no-open) OPEN_SIMULATOR=0; shift ;;
    --) shift; APP_ARGS+=("$@"); break ;;
    -h|--help)
      cat <<'USAGE'
Usage: RunIOSSimulator.sh [options] [-- DayScene arguments...]
  --app PATH            DayScene.app to install; a relative path starts at the repository root
                        (default T850/bin/iOS-Simulator/Release/DayScene.app)
  --configuration NAME  Selects T850/bin/iOS-Simulator/<NAME>/DayScene.app (default Release)
  --device NAME_OR_UDID Use this Simulator when booted; boot it only when none is booted.
                        Without --device, use the first booted Simulator (iPhones first),
                        or boot iPhone 17e (or the first available iPhone) when none is booted.
  --setup-timeout SEC   Hard limit for each simctl boot/bootstatus/install call (default 300)
  --no-open             Do not open Simulator.app; only install and launch via simctl
USAGE
      exit 0
      ;;
    *) t850_die "Unknown option: $1 (pass DayScene arguments after --)" ;;
  esac
done
[[ "${APP}" = /* ]] || APP="${REPO_ROOT}/${APP}"
[[ -d "${APP}" && -x "${APP}/DayScene" ]] || t850_die "Simulator app not found: ${APP}"
[[ "${SETUP_TIMEOUT}" =~ ^[1-9][0-9]*$ ]] || t850_die "Invalid --setup-timeout '${SETUP_TIMEOUT}'; expected whole seconds."

t850_require_tools xcrun plutil
t850_select_xcode

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/t850-ios-run.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

simctl_step() {
  local name="$1" limit="$2"
  shift 2
  local log="${TMP_DIR}/step.log" start="${SECONDS}" rc=0
  t850_run_bounded "${limit}" "${log}" xcrun simctl "$@" || rc=$?
  t850_log "Simulator ${name}: exit=${rc}, $((SECONDS - start)) s (limit ${limit} s)"
  [[ "${rc}" -eq 0 ]] || cat "${log}" >&2 || true
  return "${rc}"
}

DEV_NAMES=()
DEV_UDIDS=()
DEV_STATES=()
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
NEED_BOOT=0
if [[ -n "${DEVICE_SELECTOR}" ]]; then
  UDID="$(first_device_matching "udid:${DEVICE_SELECTOR}" "*" 2>/dev/null || true)"
  [[ -z "${UDID}" ]] && UDID="$(first_device_matching "name:${DEVICE_SELECTOR}" "Booted" 2>/dev/null || true)"
  [[ -z "${UDID}" ]] && UDID="$(first_device_matching "name:${DEVICE_SELECTOR}" "*" 2>/dev/null || true)"
  [[ -n "${UDID}" ]] || t850_die "No available iOS Simulator device matches --device '${DEVICE_SELECTOR}' (name or UDID)."
  _selected_name="$(device_name_for_udid "${UDID}")"
  _selected_state=""
  for _entry in "${!DEV_UDIDS[@]}"; do
    [[ "$(_upper "${DEV_UDIDS[${_entry}]}")" == "$(_upper "${UDID}")" ]] && _selected_state="${DEV_STATES[${_entry}]}"
  done
  if [[ "${_selected_state}" == "Booted" ]]; then
    t850_log "Using already booted Simulator device '${_selected_name}' (${UDID}) selected with --device; no Simulator will be booted."
  else
    _other_booted="$(first_booted_device || true)"
    if [[ -n "${_other_booted}" ]]; then
      t850_die "Simulator '${_selected_name}' (${UDID}) selected with --device is not booted, but '$(device_name_for_udid "${_other_booted}")' (${_other_booted}) is already booted; not booting a second Simulator. Boot it or shut the other Simulator down first."
    fi
    t850_log "Simulator '${_selected_name}' (${UDID}) selected with --device is not booted and none is booted; booting it."
    NEED_BOOT=1
  fi
elif _already_booted="$(first_booted_device)"; then
  UDID="${_already_booted}"
  t850_log "Using already booted Simulator device '$(device_name_for_udid "${UDID}")' (${UDID}) (first booted device in the device list, booted iPhones preferred); no Simulator will be booted."
else
  UDID="$(select_fresh_device)" || t850_die "No available iOS Simulator device was found (xcrun simctl list devices available)."
  t850_log "Using Simulator device '$(device_name_for_udid "${UDID}")' (${UDID}) (none was booted; booting it and leaving it booted)."
  NEED_BOOT=1
fi
[[ -n "${UDID}" ]] || t850_die "No iOS Simulator device could be selected."

BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "${APP}/Info.plist" 2>/dev/null || true)"
[[ -n "${BUNDLE_ID}" ]] || BUNDLE_ID="com.t850.dayscene"

if [[ "${NEED_BOOT}" == "1" ]]; then
  simctl_step "boot" "${SETUP_TIMEOUT}" boot "${UDID}" || t850_die "Failed to boot Simulator ${UDID}."
  simctl_step "boot wait" "${SETUP_TIMEOUT}" bootstatus "${UDID}" -b || \
    t850_die "Simulator ${UDID} did not finish booting."
fi
t850_run_bounded 30 /dev/null xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" || true
simctl_step "install" "${SETUP_TIMEOUT}" install "${UDID}" "${APP}" || \
  t850_die "Failed to install ${APP} on Simulator ${UDID}."

if [[ "${OPEN_SIMULATOR}" == "1" ]] && command -v open >/dev/null 2>&1; then
  open -a Simulator --args -CurrentDeviceUDID "${UDID}" >/dev/null 2>&1 || \
    t850_warn "Could not open Simulator.app; the app is still launched in the booted Simulator."
fi

LAUNCH_LOG="${TMP_DIR}/launch.log"
RC=0
t850_run_bounded 60 "${LAUNCH_LOG}" xcrun simctl launch --terminate-running-process \
  "${UDID}" "${BUNDLE_ID}" ${APP_ARGS[@]+"${APP_ARGS[@]}"} || RC=$?
if [[ "${RC}" -ne 0 ]]; then
  cat "${LAUNCH_LOG}" >&2 || true
  t850_die "simctl launch failed (exit ${RC}) on Simulator $(device_name_for_udid "${UDID}") (${UDID})."
fi
t850_log "Launched ${BUNDLE_ID} on Simulator '$(device_name_for_udid "${UDID}")' (${UDID}); it stays booted."
cat "${LAUNCH_LOG}"
