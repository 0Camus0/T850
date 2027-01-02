#!/usr/bin/env bash
# Bounded iOS Simulator smoke test for a built DayScene.app:
#   1. use a Simulator that is already booted (the first booted iPhone, or the
#      --device choice), or, when none is booted, derive an available simulator
#      UDID (prefer iPhone 17e), boot it, install and shut it down again
#   2. run --game-selftest (asset/GPU independent) and require exactly 78 PASS / 0 FAIL
#   3. render the tracked-assets scene 4 (HeightmapExample) with --dump-frame 5
#      and require the frame dump to complete with no [ERROR] lines.
# The app's own file log in its container (Library/Application Support/T850/DayScene/
# logs/T850.log, flushed after every line) and the dump files are the truth for PASS/FAIL;
# the console text and the exit code of `simctl launch` are not trusted because the
# Simulator console FIFO can lose its last block and `simctl launch` returns 0 even when
# the app dies. A new DayScene crash report in ~/Library/Logs/DiagnosticReports within
# 20 s, an own log that ends earlier, or missing/incomplete dump files fail the step.
# If `simctl launch` itself fails before the app starts with the FIFO error 17
# ("Unable to establish FIFO ... Error 17, File exists"), the launch is repeated once.
# If a launch reaches its time limit and nothing shows that the app ever started (own
# log unchanged, no console line of the app, no crash line or report), the machine or
# the Simulator was stuck: the launch is repeated once per script run, after a restart
# of the Simulator when it does not answer and this script booted it. See retry_stuck_launch.
# If the Simulator reports no usable Metal device (MTLCreateSystemDefaultDevice
# returned nil / Metal device initialization failed), ONLY the Metal scene step
# is skipped with a clear [SKIP] line (and GitHub step summary) and exit 0; a
# skip is never reported as a pass. Always terminates, uninstalls and shuts
# down a simulator it booted. Every simctl call has a time limit and logs its
# duration, because a CI machine can need many minutes for a first boot. The
# Simulator crash helper (build/metal-port/crashstack-iossim.dylib) is built
# by scripts/macos/BuildCrashStack.sh from scripts/macos/crashstack.c and is
# auto-detected when present.
#
# Usage: SmokeTestIOS.sh [--app DayScene.app] [--timeout 120]
#                        [--launch-timeout 90] [--setup-timeout 300]
#                        [--total-timeout 5700] [--device NAME_OR_UDID]
#                        [--crash-helper PATH | --no-crash-helper]
# Without --device, an already booted Simulator is used (first booted iPhone);
# only when none is booted is one chosen and booted, exactly as a fresh CI
# machine needs. With --device, that device is used when booted; when it is
# not booted but another Simulator is, the script stops instead of booting a
# second one, and when none is booted it boots the chosen device. Only a
# Simulator this script booted is shut down at the end.
# Environment:
#   T850_IOS_SIM_CRASH_HELPER  Simulator crash-helper dylib path (same as --crash-helper)
#   T850_IOS_SIM_CRASH_WAIT    Seconds to wait for a new DayScene crash report (default 20)
#   T850_IOS_SIM_CRASH_DIR     Crash report directory (default ~/Library/Logs/DiagnosticReports)
#   T850_IOS_SMOKE_ARTIFACTS   Failure artifact directory for the own log, console logs and
#                              new crash reports (default <repo>/T850/artifacts/ios-smoke-failure)
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../macos/ci_env.sh
source "${SCRIPT_DIR}/../macos/ci_env.sh"

CONFIG="Release"
APP="${SOURCE_ROOT}/bin/iOS-Simulator/${CONFIG}/DayScene.app"
TIMEOUT=120
LAUNCH_TIMEOUT=90
SETUP_TIMEOUT=300
TOTAL_TIMEOUT=5700  # timeout-minutes (95) of the ios_smoke step in build.yml
DEVICE_SELECTOR=""
CRASH_HELPER="${T850_IOS_SIM_CRASH_HELPER:-}"
NO_CRASH_HELPER=0
CRASH_WAIT="${T850_IOS_SIM_CRASH_WAIT:-20}"
CRASH_DIR="${T850_IOS_SIM_CRASH_DIR:-${HOME}/Library/Logs/DiagnosticReports}"
FAILURE_DIR="${T850_IOS_SMOKE_ARTIFACTS:-${REPO_ROOT}/T850/artifacts/ios-smoke-failure}"
FAILURE_COLLECTED=0
SMOKE_FAILED=0
RETRY_NOTE=""
DATA_DIR=""
APP_SUPPORT=""
OWN_LOG=""
SELFTEST_LOG=""
SCENE_LOG=""
FOUND_CRASH_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      [[ -n "${2:-}" ]] || t850_die "--app must not be empty."
      APP="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --launch-timeout) LAUNCH_TIMEOUT="$2"; shift 2 ;;
    --setup-timeout) SETUP_TIMEOUT="$2"; shift 2 ;;
    --total-timeout) TOTAL_TIMEOUT="$2"; shift 2 ;;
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
  --total-timeout SECONDS
                        A launch that never started the app is only repeated when the whole
                        run can still end within this time (default 5700, the 95 minutes of
                        the GitHub step)
  --crash-helper PATH   Simulator crash-report dylib passed via SIMCTL_CHILD_DYLD_INSERT_LIBRARIES
  --no-crash-helper     Do not auto-detect build/metal-port/crashstack-iossim.dylib
Environment:
  T850_IOS_SIM_CRASH_WAIT    Seconds to wait for a new DayScene crash report (default 20)
  T850_IOS_SIM_CRASH_DIR     Crash report directory (default ~/Library/Logs/DiagnosticReports)
  T850_IOS_SMOKE_ARTIFACTS   Failure artifact directory (default T850/artifacts/ios-smoke-failure)
USAGE
      exit 0
      ;;
    *) t850_die "Unknown option: $1" ;;
  esac
done
[[ "${APP}" = /* ]] || APP="${REPO_ROOT}/${APP}"
[[ -d "${APP}" && -x "${APP}/DayScene" ]] || t850_die "Simulator app not found: ${APP}"
for value in "${TIMEOUT}" "${LAUNCH_TIMEOUT}" "${SETUP_TIMEOUT}" "${TOTAL_TIMEOUT}"; do
  [[ "${value}" =~ ^[1-9][0-9]*$ ]] || t850_die "Invalid time limit '${value}'; expected whole seconds."
done
[[ "${CRASH_WAIT}" =~ ^[0-9]+$ ]] || t850_die "Invalid T850_IOS_SIM_CRASH_WAIT '${CRASH_WAIT}'; expected whole seconds."

# Limits around the retry of a stuck launch. They are shorter than the setup limit,
# because the runtime is prepared by then and a stuck Simulator uses them up in full.
at_most_setup() { printf '%s' "$(($1 < SETUP_TIMEOUT ? $1 : SETUP_TIMEOUT))"; }
STUCK_CALL_TIMEOUT="$(at_most_setup 60)"
STUCK_SHUTDOWN_TIMEOUT="$(at_most_setup 120)"
STUCK_BOOT_TIMEOUT="$(at_most_setup 300)"
STUCK_BOOT_WAIT_TIMEOUT="$(at_most_setup 600)"
TEARDOWN_TIMEOUT="${SETUP_TIMEOUT}"

t850_require_tools xcrun plutil python3

# Pin Xcode 27.3 (matches the verified iOS 27.3 Simulator runtime).
t850_select_xcode

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/t850-ios-smoke.XXXXXX")"
FOUND_CRASH_FILE="${TMP_DIR}/found-crash-reports.txt"
: > "${FOUND_CRASH_FILE}"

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

# ── Own-log, crash-report and failure helpers ────────────────────────────
# The app's own file log is the truth for PASS/FAIL; simctl console output can be
# cut at a stdio block boundary and its exit code is 0 even when the app dies.
prepare_own_log_before() {
  local copy="$1"
  if [[ -n "${OWN_LOG}" && -f "${OWN_LOG}" ]]; then
    cp "${OWN_LOG}" "${copy}"
  else
    rm -f "${copy}"
  fi
}

# Copies only the lines written by this launch into $2. A fresh/overwritten log
# (or one that does not start with the saved prefix) is used whole; an appended
# log is sliced after the saved size.
extract_new_own_log() {
  local before="$1" out="$2"
  : > "${out}"
  [[ -n "${OWN_LOG}" && -f "${OWN_LOG}" ]] || return 1
  if [[ -f "${before}" ]]; then
    local old_size prefix
    old_size="$(wc -c < "${before}" | tr -d '[:space:]')"
    if [[ "${old_size}" -gt 0 ]]; then
      prefix="${TMP_DIR}/own-log-prefix.tmp"
      head -c "${old_size}" "${OWN_LOG}" > "${prefix}" 2>/dev/null || true
      if cmp -s "${prefix}" "${before}"; then
        tail -c "+$((old_size + 1))" "${OWN_LOG}" > "${out}"
        rm -f "${prefix}"
        return 0
      fi
      rm -f "${prefix}"
    fi
  fi
  cp "${OWN_LOG}" "${out}"
  return 0
}

# Waits up to CRASH_WAIT seconds for a DayScene-*.ips report newer than $1.
# Writes all matching report paths to $2 and returns 0 when at least one exists.
wait_for_new_crash_report() {
  local marker="$1" list="$2" waited=0
  while :; do
    find "${CRASH_DIR}" -maxdepth 1 -type f -name 'DayScene-*.ips' -newer "${marker}" 2>/dev/null | sort > "${list}"
    if [[ -s "${list}" ]]; then
      cat "${list}" >> "${FOUND_CRASH_FILE}"
      return 0
    fi
    if [[ "${waited}" -ge "${CRASH_WAIT}" ]]; then
      t850_log "No new DayScene crash report appeared within ${CRASH_WAIT} s."
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
}

print_crash_report() {
  local report="$1"
  python3 - "${report}" <<'PY_CRASH'
import json
import sys

path = sys.argv[1]
try:
    text = open(path, errors="replace").read()
    first, sep, rest = text.partition("\n")
    try:
        header = json.loads(first)
        body = json.loads(rest) if sep and rest.strip() else {}
    except Exception:
        header = {}
        body = json.loads(text)
    exc = body.get("exception", header.get("exception"))
    if isinstance(exc, dict):
        parts = []
        for key in ("type", "signal", "subtype", "codes"):
            if exc.get(key) not in (None, ""):
                parts.append(f"{key}={exc[key]}")
        print("Exception: " + (" ".join(parts) if parts else json.dumps(exc, sort_keys=True)))
    elif exc:
        print("Exception: " + str(exc))
    else:
        print("Exception: unknown (no exception field in report)")
    threads = body.get("threads") or []
    idx = body.get("faultingThread")
    if idx is None:
        idx = body.get("crashedThread")
    if isinstance(idx, dict):
        idx = idx.get("index")
    if idx is None:
        for i, thread in enumerate(threads):
            if thread.get("triggered"):
                idx = i
                break
    if not isinstance(idx, int) or idx < 0 or idx >= len(threads):
        idx = 0 if threads else None
    if idx is None:
        print("Crashed thread: unknown (report has no threads)")
    else:
        thread = threads[idx]
        queue = thread.get("queue") or thread.get("name") or "unknown"
        tid = thread.get("id", "unknown")
        triggered = " triggered" if thread.get("triggered") else ""
        print(f"Crashed thread: index {idx} (queue={queue}, id={tid}{triggered})")
        frames = thread.get("frames") or []
        if not frames:
            print("  (no frames)")
        for frame_index, frame in enumerate(frames[:12]):
            symbol = frame.get("symbol")
            if not symbol:
                symbol = f"imageIndex={frame.get('imageIndex', '?')}+{frame.get('imageOffset', '?')}"
            print(f"  frame {frame_index}: {symbol}")
except Exception as exc:
    print(f"Exception: unavailable (could not parse crash report: {exc})")
    try:
        for line in open(path, errors="replace").read().splitlines()[:5]:
            print("  " + line)
    except Exception:
        pass
PY_CRASH
}

print_own_log_tail() {
  if [[ -n "${OWN_LOG}" && -f "${OWN_LOG}" ]]; then
    t850_log "Last 40 lines of the app's own log (${OWN_LOG}):"
    tail -n 40 "${OWN_LOG}"
  else
    t850_log "The app's own log is missing: ${OWN_LOG:-<container not resolved>}"
  fi
}

collect_failure_artifacts() {
  [[ "${FAILURE_COLLECTED}" == "1" ]] && return 0
  FAILURE_COLLECTED=1
  # Delete only the files this script writes, so pointing T850_IOS_SMOKE_ARTIFACTS
  # at an existing folder of the user does not remove foreign files.
  mkdir -p "${FAILURE_DIR}" || return 0
  rm -f "${FAILURE_DIR}/T850.log" "${FAILURE_DIR}/game-selftest-console.log" \
    "${FAILURE_DIR}/scene4-console.log" "${FAILURE_DIR}/failure-reason.txt"
  for _known_report in "${FAILURE_DIR}"/DayScene-*.ips; do
    [[ -f "${_known_report}" ]] && rm -f "${_known_report}"
  done
  [[ -n "${SELFTEST_LOG}" && -f "${SELFTEST_LOG}" ]] && cp "${SELFTEST_LOG}" "${FAILURE_DIR}/game-selftest-console.log" || true
  [[ -n "${SCENE_LOG}" && -f "${SCENE_LOG}" ]] && cp "${SCENE_LOG}" "${FAILURE_DIR}/scene4-console.log" || true
  [[ -n "${OWN_LOG}" && -f "${OWN_LOG}" ]] && cp "${OWN_LOG}" "${FAILURE_DIR}/T850.log" || true
  if [[ -s "${FOUND_CRASH_FILE}" ]]; then
    while IFS= read -r report; do
      [[ -n "${report}" && -f "${report}" ]] && cp "${report}" "${FAILURE_DIR}/$(basename -- "${report}")" || true
    done < "${FOUND_CRASH_FILE}"
  fi
  [[ -f "${TMP_DIR}/failure-reason.txt" ]] && cp "${TMP_DIR}/failure-reason.txt" "${FAILURE_DIR}/failure-reason.txt" || true
  t850_log "Failure logs and crash reports copied to ${FAILURE_DIR}"
  return 0
}

fail_smoke() {
  local message="$1" report="${2:-}"
  printf '[T850 ci] ERROR: %s\n' "${message}" >&2
  printf '%s\n' "${message}" > "${TMP_DIR}/failure-reason.txt"
  if [[ -n "${report}" && -f "${report}" ]]; then
    t850_log "New DayScene crash report: ${report}"
    print_crash_report "${report}" >&2 || true
  else
    printf '[T850 ci] No new DayScene crash report was found.\n' >&2
  fi
  print_own_log_tail >&2
  SMOKE_FAILED=1
  exit 1
}

# True when the own log is byte for byte the copy saved before the launch (or still
# missing). The app opens its log for appending and flushes every line, so lines of an
# earlier launch do not count and every line of this launch does.
own_log_unchanged() {
  local before="$1"
  if [[ -f "${before}" ]]; then cmp -s "${before}" "${OWN_LOG}"; else [[ ! -e "${OWN_LOG}" ]]; fi
}

# True when nothing shows that the app of this launch ever ran: own log unchanged, no
# [CRASH] line and no line of the app (engine log, self-test result, system message of
# the DayScene process, dyld) in the console text, no new crash report.
app_never_started() {
  local before="$1" marker="$2" console="$3"
  own_log_unchanged "${before}" || return 1
  if grep -Eq '\[CRASH\]|^(PASS|FAIL) |(DayScene|dyld)\[[0-9]+|\[[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}\] \[[0-9]+:[0-9]+\]' "${console}"; then
    return 1
  fi
  ! wait_for_new_crash_report "${marker}" "${TMP_DIR}/stuck-crash.list"
}

fail_never_started() {
  local message="Simulator $1: the app never started; the machine or Simulator was stuck ($2)."
  write_summary "- iOS Simulator smoke: **FAIL** — ${message}"
  fail_smoke "${message}"
}

# Prepares the one retry of a launch that reached its limit before the app started.
# Returns 0 to launch again and 1 when the app started late; every other case fails
# the run here. A Simulator that this script did not boot is never shut down.
retry_stuck_launch() {
  local step="$1" limit="$2" before="$3" console="$4" rc=0 action="" needed
  local why="no line from the app within ${limit} s"
  # simctl prints "<bundle id>: <process id>" when it has started the process.
  if grep -Fq "${BUNDLE_ID}: " "${console}"; then
    why="${why}, but simctl reported a process: a hang of the app before its first log line is possible too"
  fi
  t850_log "Simulator ${step}: the app never started (${why}). Console text of simctl:"
  head -n 5 "${console}"
  TEARDOWN_TIMEOUT="${STUCK_CALL_TIMEOUT}"
  [[ -z "${RETRY_NOTE}" ]] || fail_never_started "${step}" "${why}; the one retry of this run was already used"
  # All that can follow: this preparation, both launches, three crash report waits and the
  # cleanup, with 10 s for each of these ten calls to end after its limit, and 60 s for the rest.
  needed=$((2 * STUCK_CALL_TIMEOUT + STUCK_SHUTDOWN_TIMEOUT + STUCK_BOOT_TIMEOUT + STUCK_BOOT_WAIT_TIMEOUT \
    + LAUNCH_TIMEOUT + TIMEOUT + 3 * CRASH_WAIT + 3 * TEARDOWN_TIMEOUT + 10 * 10 + 60))
  if ((SECONDS + needed > TOTAL_TIMEOUT)); then
    fail_never_started "${step}" "${why}; no time for a retry: ${SECONDS} s used, up to ${needed} s needed, ${TOTAL_TIMEOUT} s allowed"
  fi
  simctl_step "stop app" "${STUCK_CALL_TIMEOUT}" terminate "${UDID}" "${BUNDLE_ID}" || rc=$?
  if ! own_log_unchanged "${before}"; then
    t850_log "Simulator ${step}: the app wrote its first line after the limit; no retry."
    return 1
  fi
  if [[ "${rc}" -ne 142 ]] && \
     simctl_step "answer check" "${STUCK_CALL_TIMEOUT}" get_app_container "${UDID}" "${BUNDLE_ID}" data; then
    action="the Simulator answers"
  elif [[ "${WAS_BOOTED}" == "1" ]]; then
    fail_never_started "${step}" "${why}; the Simulator does not answer, and this script did not boot it, so it was not shut down; restart it and run again"
  else
    simctl_step "shutdown" "${STUCK_SHUTDOWN_TIMEOUT}" shutdown "${UDID}" || true
    if ! simctl_step "boot" "${STUCK_BOOT_TIMEOUT}" boot "${UDID}" || \
       ! simctl_step "boot wait" "${STUCK_BOOT_WAIT_TIMEOUT}" bootstatus "${UDID}" -b; then
      fail_never_started "${step}" "${why}; the Simulator did not answer and could not be restarted"
    fi
    action="the Simulator did not answer and was restarted"
  fi
  RETRY_NOTE="one launch retry was needed: in the first ${step} launch the app never started (${why}); the machine or Simulator was stuck; ${action}"
  t850_warn "${RETRY_NOTE}"
  write_summary "- iOS Simulator smoke: ${RETRY_NOTE}."
}

# Runs one bounded `simctl launch --console`. It is repeated once when simctl itself
# failed before the app started with the Simulator FIFO error 17, and once per script run
# when it reached the limit before the app started (retry_stuck_launch).
launch_simctl() {
  local step="$1" limit="$2" log="$3" before="$4" marker="$5"
  shift 5
  local retry="" fifo_retried=0 rc=0 started
  while :; do
    started="${SECONDS}"
    rc=0
    t850_run_bounded "${limit}" "${log}" xcrun simctl launch --console --terminate-running-process \
      "${UDID}" "${BUNDLE_ID}" "$@" || rc=$?
    t850_log "Simulator ${step}${retry}: exit=${rc}, $((SECONDS - started)) s (limit ${limit} s)"
    retry=" (retry)"
    if [[ "${rc}" -eq 142 ]]; then
      if app_never_started "${before}" "${marker}" "${log}" && \
         retry_stuck_launch "${step}" "${limit}" "${before}" "${log}"; then
        continue
      fi
    elif [[ "${fifo_retried}" -eq 0 ]] && grep -Eq 'Unable to establish FIFO|Error 17, File exists|Error 17.*File exists' "${log}"; then
      local fifo_line
      fifo_line="$(grep -m 1 -E 'Unable to establish FIFO|Error 17' "${log}")"
      t850_log "Simulator ${step}: simctl failed before the app started (${fifo_line}); starting once more"
      cp "${log}" "${log%.log}.attempt1.log" 2>/dev/null || true
      fifo_retried=1
      continue
    fi
    break
  done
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
# Bound the list call too: an unbounded simctl here could hang the job
# before any of the setup limits below ever apply.
DEVICE_LIST_LOG="${TMP_DIR}/device-list.log"
t850_run_bounded "${SETUP_TIMEOUT}" "${DEVICE_LIST_LOG}" xcrun simctl list devices available || \
  t850_die "simctl list devices available timed out after ${SETUP_TIMEOUT} s (or failed); re-run once the Simulator is responsive."
while IFS= read -r _device_line; do
  [[ "${_device_line}" =~ ${DEVICE_LINE_RE} ]] || continue
  _device_name="${BASH_REMATCH[1]}"
  _device_name="${_device_name#"${_device_name%%[![:space:]]*}"}"
  _device_name="${_device_name%"${_device_name##*[![:space:]]}"}"
  DEV_NAMES+=("${_device_name}")
  DEV_UDIDS+=("${BASH_REMATCH[2]}")
  DEV_STATES+=("${BASH_REMATCH[3]}")
done < "${DEVICE_LIST_LOG}"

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
  # Teardown is best-effort, but on a slow runner a fixed 30/60 s alarm can
  # fire before simctl answers; use the setup limit so a slow runner only
  # ever fails after the large limits (the `|| true` keeps it non-fatal).
  # Only after a stuck launch the limit is short (STUCK_CALL_TIMEOUT).
  t850_run_bounded "${TEARDOWN_TIMEOUT}" /dev/null xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" || true
  t850_run_bounded "${TEARDOWN_TIMEOUT}" /dev/null xcrun simctl uninstall "${UDID}" "${BUNDLE_ID}" || true
}

cleanup() {
  if [[ "${SMOKE_FAILED}" == "1" ]]; then
    collect_failure_artifacts || true
  fi
  remove_app
  if [[ "${WAS_BOOTED}" == "0" && -n "${UDID:-}" ]]; then
    t850_run_bounded "${TEARDOWN_TIMEOUT}" /dev/null xcrun simctl shutdown "${UDID}" || true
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

CONTAINER_LOG="${TMP_DIR}/app-container.log"
DATA_DIR=""
# The container query is a setup call (like boot/install), so it gets the
# setup limit, not a fixed 30 s: on a slow runner a 30 s alarm ended the
# call while install had just taken 72 s. Retry up to 3 times; a 142 from
# t850_run_bounded means the limit, not a simctl error.
for _container_attempt in 1 2 3; do
  _container_rc=0
  t850_run_bounded "${SETUP_TIMEOUT}" "${CONTAINER_LOG}" xcrun simctl get_app_container "${UDID}" "${BUNDLE_ID}" data || _container_rc=$?
  if [[ "${_container_rc}" -eq 0 ]]; then
    DATA_DIR="$(head -n 1 "${CONTAINER_LOG}" | tr -d '\r')"
    [[ -n "${DATA_DIR}" && -d "${DATA_DIR}" ]] && break
    t850_log "Simulator get_app_container attempt ${_container_attempt}/3 returned no usable container (exit ${_container_rc}); retrying."
  elif [[ "${_container_rc}" -eq 142 ]]; then
    t850_log "Simulator get_app_container timed out after ${SETUP_TIMEOUT} s (attempt ${_container_attempt}/3); retrying."
  else
    t850_log "Simulator get_app_container attempt ${_container_attempt}/3 failed (exit ${_container_rc}); retrying."
  fi
  DATA_DIR=""
done
[[ -n "${DATA_DIR}" && -d "${DATA_DIR}" ]] || \
  t850_die "Could not resolve the app data container for ${BUNDLE_ID} on Simulator ${UDID} (timed out after ${SETUP_TIMEOUT} s per attempt, 3 attempts)."
APP_SUPPORT="${DATA_DIR}/Library/Application Support/T850/DayScene"
OWN_LOG="${APP_SUPPORT}/logs/T850.log"

# Run from the output directory (the bundle's parent), as documented.
cd "${APP_DIR}"

write_summary() {
  local line="$1"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "${line}" >> "${GITHUB_STEP_SUMMARY}"
  fi
}

# --- 1. --game-selftest (does not need Metal or cloud assets)
SELFTEST_LOG="${TMP_DIR}/game-selftest.log"
SELFTEST_OWN_BEFORE="${TMP_DIR}/game-selftest-own-log.before"
SELFTEST_OWN_NEW="${TMP_DIR}/game-selftest-own-log.new"
SELFTEST_CRASH_MARKER="${TMP_DIR}/game-selftest-crash.marker"
SELFTEST_CRASH_LIST="${TMP_DIR}/game-selftest-crash.list"
prepare_own_log_before "${SELFTEST_OWN_BEFORE}"
: > "${SELFTEST_CRASH_MARKER}"
SELFTEST_RC=0
launch_simctl "--game-selftest" "${LAUNCH_TIMEOUT}" "${SELFTEST_LOG}" "${SELFTEST_OWN_BEFORE}" "${SELFTEST_CRASH_MARKER}" \
  --game-selftest --unattended || SELFTEST_RC=$?

SELFTEST_CRASH_REPORT=""
if wait_for_new_crash_report "${SELFTEST_CRASH_MARKER}" "${SELFTEST_CRASH_LIST}"; then
  SELFTEST_CRASH_REPORT="$(head -n 1 "${SELFTEST_CRASH_LIST}")"
  fail_smoke "Simulator --game-selftest: a new DayScene crash report appeared (exit ${SELFTEST_RC})." "${SELFTEST_CRASH_REPORT}"
fi

if ! extract_new_own_log "${SELFTEST_OWN_BEFORE}" "${SELFTEST_OWN_NEW}"; then
  fail_smoke "Simulator --game-selftest: the app's own log is missing (own log ends earlier; exit ${SELFTEST_RC})."
fi
if ! grep -Fq '[App] iOS launch arguments' "${SELFTEST_OWN_NEW}" ||    ! grep -Fq -- '--game-selftest' "${SELFTEST_OWN_NEW}"; then
  fail_smoke "Simulator --game-selftest: the app's own log has no self-test lines from this launch (own log ends earlier; exit ${SELFTEST_RC})."
fi
SELFTEST_OWN_PASS="$(grep -c '\[GameSelfTest\] PASS ' "${SELFTEST_OWN_NEW}" || true)"
SELFTEST_OWN_FAIL="$(grep -c '\[GameSelfTest\] FAIL ' "${SELFTEST_OWN_NEW}" || true)"
t850_log "Simulator --game-selftest: own log PASS=${SELFTEST_OWN_PASS} FAIL=${SELFTEST_OWN_FAIL}"
if [[ "${SELFTEST_OWN_PASS}" -ne 78 || "${SELFTEST_OWN_FAIL}" -ne 0 ]] || \
   ! grep -Fq '[GameSelfTest] Summary: 78 PASS, 0 FAIL' "${SELFTEST_OWN_NEW}"; then
  fail_smoke "Simulator --game-selftest expected 78 PASS / 0 FAIL in the app's own log, got ${SELFTEST_OWN_PASS} PASS / ${SELFTEST_OWN_FAIL} FAIL (exit ${SELFTEST_RC})."
fi
CONSOLE_PASS="$(grep -c '^PASS ' "${SELFTEST_LOG}" || true)"
CONSOLE_FAIL="$(grep -c '^FAIL ' "${SELFTEST_LOG}" || true)"
if [[ "${CONSOLE_PASS}" -ne 78 || "${CONSOLE_FAIL}" -ne 0 ]]; then
  t850_log "Console text was cut before the self-test finished (console ${CONSOLE_PASS} PASS/${CONSOLE_FAIL} FAIL; the app's own log is complete: ${SELFTEST_OWN_PASS} PASS/${SELFTEST_OWN_FAIL} FAIL)."
fi
PASS_COUNT="${SELFTEST_OWN_PASS}"

# --- 2. Tracked-assets Metal scene (scene 4, HeightmapExample)
SCENE_LOG="${TMP_DIR}/scene4.log"
SCENE_OWN_BEFORE="${TMP_DIR}/scene4-own-log.before"
SCENE_OWN_NEW="${TMP_DIR}/scene4-own-log.new"
SCENE_CRASH_MARKER="${TMP_DIR}/scene4-crash.marker"
SCENE_CRASH_LIST="${TMP_DIR}/scene4-crash.list"
prepare_own_log_before "${SCENE_OWN_BEFORE}"
: > "${SCENE_CRASH_MARKER}"
SCENE_RC=0
launch_simctl "--scene 4" "${TIMEOUT}" "${SCENE_LOG}" "${SCENE_OWN_BEFORE}" "${SCENE_CRASH_MARKER}" \
  --api metal --unattended --scene 4 \
  --sceneFile Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5 || SCENE_RC=$?

if wait_for_new_crash_report "${SCENE_CRASH_MARKER}" "${SCENE_CRASH_LIST}"; then
  SCENE_CRASH_REPORT="$(head -n 1 "${SCENE_CRASH_LIST}")"
  fail_smoke "Simulator scene 4: a new DayScene crash report appeared (exit ${SCENE_RC})." "${SCENE_CRASH_REPORT}"
fi

if ! extract_new_own_log "${SCENE_OWN_BEFORE}" "${SCENE_OWN_NEW}"; then
  fail_smoke "Simulator scene 4: the app's own log is missing (own log ends earlier; exit ${SCENE_RC})."
fi
if ! grep -Fq '[App] iOS launch arguments' "${SCENE_OWN_NEW}" || \
   ! grep -Fq -- '--scene 4' "${SCENE_OWN_NEW}"; then
  fail_smoke "Simulator scene 4: the app's own log has no lines from this launch (own log ends earlier; exit ${SCENE_RC})."
fi

if grep -Eq 'MTLCreateSystemDefaultDevice returned nil|No Metal device available|Metal device initialization failed' "${SCENE_OWN_NEW}"; then
  MATCH="$(grep -m 3 -E 'MTLCreateSystemDefaultDevice returned nil|No Metal device available|Metal device initialization failed' "${SCENE_OWN_NEW}")"
  printf '%s\n' "${MATCH}"
  MATCH_LINE="${MATCH%%$'\n'*}"
  t850_log "[SKIP] iOS Simulator Metal smoke skipped: no usable Metal device on this runner (${MATCH_LINE})"
  t850_log "[SKIP] --game-selftest passed (${PASS_COUNT} PASS); only the scene 4 Metal render was skipped."
  write_summary "- iOS Simulator smoke: **SKIPPED** — no usable Metal device (\`${MATCH_LINE}\`); \`--game-selftest\` passed ${PASS_COUNT}/${PASS_COUNT}."
  exit 0
fi

if ! grep -Fq 'Loaded Scenes/HeightmapExample.t8scene' "${SCENE_OWN_NEW}"; then
  fail_smoke "Simulator scene 4 did not load the tracked HeightmapExample.t8scene (own log ends earlier; exit ${SCENE_RC})."
fi
if ! grep -Fq 'RT dump complete' "${SCENE_OWN_NEW}"; then
  fail_smoke "Simulator scene 4 did not complete a frame dump (own log ends earlier; exit ${SCENE_RC})."
fi

DUMP_PATH="$(grep 'RT dump complete' "${SCENE_OWN_NEW}" | tail -n 1 | \
  sed -n 's/.*RT dump complete -> \(.*\)\/ ([0-9][0-9]* files).*/\1/p')"
[[ -n "${DUMP_PATH}" ]] || \
  fail_smoke "Simulator scene 4: could not read the dump directory from the app's own log (exit ${SCENE_RC})."
if [[ "${DUMP_PATH}" = /* ]]; then
  DUMP_DIR="${DUMP_PATH}"
  DUMP_DISPLAY="${DUMP_PATH}"
else
  DUMP_DIR="${APP_SUPPORT}/${DUMP_PATH}"
  DUMP_DISPLAY="${DUMP_PATH}"
fi
[[ -d "${DUMP_DIR}" ]] || \
  fail_smoke "Simulator scene 4 dump directory is missing: ${DUMP_DISPLAY} (own log has RT dump complete; exit ${SCENE_RC})."

EXPECTED_DUMP_FILES=(
  RT_Dump_AdaptedLumCurrent.ppm
  RT_Dump_BackBuffer.ppm
  RT_Dump_Bloom.ppm
  RT_Dump_Deferred.ppm
  RT_Dump_Extra16F.ppm
  RT_Dump_GBuffer_Albedo.ppm
  RT_Dump_GBuffer_Depth.ppm
  RT_Dump_GBuffer_Emissive.ppm
  RT_Dump_GBuffer_Emissive.rgba
  RT_Dump_GBuffer_GeoNormal.ppm
  RT_Dump_GBuffer_Normals.ppm
  RT_Dump_GBuffer_PBR.ppm
  RT_Dump_GBuffer_Sheen.ppm
  RT_Dump_GBuffer_SpecularOcclusion.ppm
  RT_Dump_HDR_Final.ppm
  RT_Dump_ShadowAccum.ppm
  RT_Dump_ShadowMap_Depth.ppm
  snapshot.json
)
for dump_file in "${EXPECTED_DUMP_FILES[@]}"; do
  if [[ ! -f "${DUMP_DIR}/${dump_file}" || ! -s "${DUMP_DIR}/${dump_file}" ]]; then
    fail_smoke "Simulator scene 4 dump is incomplete: missing or empty ${dump_file} in ${DUMP_DISPLAY} (exit ${SCENE_RC})."
  fi
  case "${dump_file}" in
    *.ppm)
      if ! head -c 2 "${DUMP_DIR}/${dump_file}" | grep -Fxq 'P6'; then
        fail_smoke "Simulator scene 4 dump is incomplete: ${dump_file} is not a PPM image in ${DUMP_DISPLAY} (exit ${SCENE_RC})."
      fi
      ;;
  esac
done
if ! grep -Fq '"frame": 5' "${DUMP_DIR}/snapshot.json" || \
   ! grep -Fq '"scene": 4' "${DUMP_DIR}/snapshot.json" || \
   ! grep -Fq '"api": "metal"' "${DUMP_DIR}/snapshot.json"; then
  fail_smoke "Simulator scene 4 dump is incomplete: snapshot.json is not the frame 5 metal scene 4 snapshot (exit ${SCENE_RC})."
fi

# A clean checkout has only tracked assets; scene 4 falls back to checker
# textures for the cloud-only sky/LUT DDS files. Those specific fallbacks are
# expected; any other [ERROR] fails the smoke.
ERROR_COUNT="$(grep -c '\[ERROR\]' "${SCENE_OWN_NEW}" || true)"
MISSING_TEXTURE_COUNT="$(grep '\[ERROR\]' "${SCENE_OWN_NEW}" | grep -c "Texture '.*' not found, loading checker" || true)"
UNEXPECTED_ERROR_COUNT=$((ERROR_COUNT - MISSING_TEXTURE_COUNT))
if [[ "${UNEXPECTED_ERROR_COUNT}" -ne 0 ]]; then
  grep '\[ERROR\]' "${SCENE_OWN_NEW}" | grep -v "Texture '.*' not found, loading checker" >&2 || true
  fail_smoke "Simulator scene 4 logged ${UNEXPECTED_ERROR_COUNT} unexpected [ERROR] line(s) (${ERROR_COUNT} total, ${MISSING_TEXTURE_COUNT} missing cloud texture fallbacks; exit ${SCENE_RC})."
fi

if ! grep -Fq 'RT dump complete' "${SCENE_LOG}" || \
   ! grep -Fq 'Loaded Scenes/HeightmapExample.t8scene' "${SCENE_LOG}"; then
  t850_log "Console text was cut before the end of the run (simctl console is missing the scene 4 completion lines); the app's own log and dump files are complete."
fi

t850_log "PASS iOS Simulator smoke: --game-selftest ${SELFTEST_OWN_PASS} PASS/0 FAIL from the app's own log; scene 4 loaded bundled assets, dumped frame 5 (${DUMP_DISPLAY}, 18 files), ${UNEXPECTED_ERROR_COUNT} unexpected [ERROR] (${MISSING_TEXTURE_COUNT} missing cloud texture fallback(s)) (launch exit ${SCENE_RC})${RETRY_NOTE:+; ${RETRY_NOTE}}"
write_summary "- iOS Simulator smoke: **PASS** — verified from the app's own log and dump files: \`--game-selftest\` ${SELFTEST_OWN_PASS}/${SELFTEST_OWN_PASS}; scene 4 frame dump completed (18 files), 0 unexpected \`[ERROR]\` (${MISSING_TEXTURE_COUNT} tracked-only cloud texture fallback(s))."
