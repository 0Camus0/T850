#!/usr/bin/env bash
# Syntax-check the iOS CI scripts (build, package, smoke) and the macOS helpers
# they source.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"

for script in "${SCRIPT_DIR}"/*.sh "${SOURCE_ROOT}/scripts/macos"/*.sh; do
  [[ -f "${script}" ]] || continue
  bash -n "${script}"
done
bash "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" --help >/dev/null
bash "${SOURCE_ROOT}/scripts/ios/BuildIOS.sh" --help >/dev/null

# build.yml passes --app relative to the repository root.
REPO_ROOT="$(cd -- "${SOURCE_ROOT}/.." && pwd)"
SMOKE_OUT="$(cd / && bash "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" --app T850/bin/missing/DayScene.app 2>&1 || true)"
if ! grep -Fq "Simulator app not found: ${REPO_ROOT}/T850/bin/missing/DayScene.app" <<< "${SMOKE_OUT}"; then
  printf '%s\n' "${SMOKE_OUT}" >&2
  echo "FAIL SmokeTestIOS.sh does not resolve a relative --app from the repository root" >&2
  exit 1
fi

# A hanging simctl must not hold a CI job, so every call that acts on a device goes through a limit.
UNBOUNDED="$(grep -nE 'xcrun simctl' "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" | \
  grep -vE 't850_run_bounded|simctl list|^[0-9]+: *(#|t850_die)' || true)"
if [[ -n "${UNBOUNDED}" ]]; then
  printf '%s\n' "${UNBOUNDED}" >&2
  echo "FAIL SmokeTestIOS.sh has simctl calls without a time limit" >&2
  exit 1
fi
# --device must be documented in the help text.
SMOKE_HELP="$(bash "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" --help)"
grep -Fq -- "--device NAME_OR_UDID" <<< "${SMOKE_HELP}" || {
  echo "FAIL SmokeTestIOS.sh --help does not document --device" >&2
  exit 1
}

# --- Fake-xcrun device selection tests -------------------------------------
# The fake xcrun answers `simctl list devices available` from a per-case
# fixture and records every call, so these cases never touch a real
# Simulator. It delegates non-simctl calls (SDK versions) to the real xcrun.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/t850-ios-scripts.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT
FAKE_BIN="${WORK}/bin"
FAKE_APP="${WORK}/DayScene.app"
FAKE_DEVICES_FILE="${WORK}/devices.txt"
FAKE_XCRUN_LOG="${WORK}/xcrun.log"
mkdir -p "${FAKE_BIN}" "${FAKE_APP}"
printf '#!/bin/sh\nexit 0\n' > "${FAKE_APP}/DayScene"
chmod +x "${FAKE_APP}/DayScene"
export FAKE_XCRUN_LOG FAKE_DEVICES_FILE
export FAKE_REAL_XCRUN="$(command -v xcrun)"
cat > "${FAKE_BIN}/xcrun" <<'FAKE_XCRUN'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_XCRUN_LOG:?}"
if [[ "${1:-}" == "simctl" ]]; then
  case "${2:-}" in
    list) cat "${FAKE_DEVICES_FILE:?}"; exit 0 ;;
    boot|bootstatus|terminate|uninstall|shutdown) exit 0 ;;
    install) [[ "${FAKE_INSTALL_FAIL:-}" == "1" ]] && exit 1 || exit 0 ;;
    launch)
      if [[ "$*" == *"--game-selftest"* ]]; then
        for i in $(seq 1 78); do printf 'PASS fake-selftest-%s\n' "${i}"; done
      else
        printf 'Loaded Scenes/HeightmapExample.t8scene\nRT dump complete\n'
      fi
      exit 0 ;;
    *) exit 0 ;;
  esac
fi
exec "${FAKE_REAL_XCRUN:?}" "$@"
FAKE_XCRUN
chmod +x "${FAKE_BIN}/xcrun"

U17="A1B2C3D4-E5F6-4789-8ABC-DEF012345678"
U17B="B2C3D4E5-F607-489A-9BCD-EF1234567890"
U17E="22222222-2222-2222-2222-222222222222"
UIPAD="33333333-3333-3333-3333-333333333333"
UIPAD_PRO="C3D4E5F6-0718-49AB-ACDE-F12345678901"
U18="44444444-4444-4444-4444-444444444444"
write_devices() {
  local _file="$1"; shift
  { printf '== Devices ==\n-- iOS 27.3 --\n'; printf '%s\n' "$@"; } > "${_file}"
}

assert_contains() {
  grep -Fq -- "$2" "$1" || { printf 'FAIL %s: %s missing from %s:\n' "$3" "$2" "$1"; cat "$1" >&2; exit 1; }
}
assert_xcrun_has() {
  grep -Eq -- "$1" "${FAKE_XCRUN_LOG}" || { printf 'FAIL %s: xcrun log missing /%s/:\n' "$2" "$1"; cat "${FAKE_XCRUN_LOG}" >&2; exit 1; }
}
assert_xcrun_lacks() {
  if grep -Eq -- "$1" "${FAKE_XCRUN_LOG}"; then
    printf 'FAIL %s: xcrun log unexpectedly has /%s/:\n' "$2" "$1"; cat "${FAKE_XCRUN_LOG}" >&2; exit 1
  fi
}

# $1 name, $2 devices file, $3 expected exit class (0 or nonzero); rest are
# extra SmokeTestIOS.sh arguments. Leaves stdout in $WORK/out.log.
run_smoke_case() {
  local _name="$1" _devices="$2" _expect="$3"; shift 3
  : > "${FAKE_XCRUN_LOG}"
  local _rc=0
  FAKE_DEVICES_FILE="${_devices}" FAKE_INSTALL_FAIL="${FAKE_INSTALL_FAIL:-}" PATH="${FAKE_BIN}:${PATH}" \
    env -u CI bash "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" \
    --app "${FAKE_APP}" --timeout 30 --launch-timeout 30 --setup-timeout 30 "$@" \
    > "${WORK}/out.log" 2>&1 || _rc=$?
  if [[ "${_expect}" == "0" && "${_rc}" -ne 0 ]]; then
    printf 'FAIL %s: expected exit 0, got %s:\n' "${_name}" "${_rc}"; cat "${WORK}/out.log" >&2; exit 1
  fi
  if [[ "${_expect}" == "nonzero" && "${_rc}" -eq 0 ]]; then
    printf 'FAIL %s: expected nonzero exit:\n' "${_name}"; cat "${WORK}/out.log" >&2; exit 1
  fi
  printf 'ok - %s (exit %s)\n' "${_name}" "${_rc}"
}

# (a) One iPhone already booted, no --device: use it, no boot, no shutdown.
DEV_A="${WORK}/devices-a.txt"
write_devices "${DEV_A}" \
  "    iPhone 18 Pro (${U18}) (Shutdown) " \
  "    iPhone 17e (${U17E}) (Shutdown) " \
  "    iPhone 17 (${U17}) (Booted) " \
  "    iPad (${UIPAD}) (Shutdown) "
run_smoke_case "booted iPhone used, no boot/shutdown" "${DEV_A}" 0
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17' (${U17})" "booted iPhone used"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "booted iPhone used"
assert_xcrun_lacks '^simctl shutdown ' "booted iPhone used"
assert_xcrun_has "^simctl install ${U17} " "booted iPhone used"

# (b) Nothing booted: fresh fallback boots iPhone 17e first and shuts it
# down. iPhone 17 is listed first so the 17e preference is not just order.
DEV_B="${WORK}/devices-b.txt"
write_devices "${DEV_B}" \
  "    iPhone 17 (${U17}) (Shutdown) " \
  "    iPhone 17e (${U17E}) (Shutdown) " \
  "    iPad (${UIPAD}) (Shutdown) "
run_smoke_case "none booted boots and shuts down iPhone 17e" "${DEV_B}" 0
assert_contains "${WORK}/out.log" "Using Simulator device 'iPhone 17e' (${U17E})" "none booted"
assert_xcrun_has "^simctl boot ${U17E}\$" "none booted"
assert_xcrun_has "^simctl shutdown ${U17E}\$" "none booted"

# (c) --device naming a booted device: use it even when another is booted.
DEV_C="${WORK}/devices-c.txt"
write_devices "${DEV_C}" \
  "    iPhone 17e (${U17E}) (Booted) " \
  "    iPhone 17 (${U17}) (Booted) "
run_smoke_case "--device picks the named booted device" "${DEV_C}" 0 --device "iPhone 17"
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17' (${U17}) selected with --device" "--device booted"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "--device booted"
assert_xcrun_lacks '^simctl shutdown ' "--device booted"

# (d) --device target not booted while another is: stop, do not boot a second.
DEV_D="${WORK}/devices-d.txt"
write_devices "${DEV_D}" \
  "    iPhone 17 (${U17}) (Shutdown) " \
  "    iPhone 17e (${U17E}) (Booted) "
run_smoke_case "--device not booted with another booted stops" "${DEV_D}" nonzero --device "iPhone 17"
assert_contains "${WORK}/out.log" "selected with --device is not booted" "--device not booted"
assert_contains "${WORK}/out.log" "'iPhone 17e' (${U17E}) is already booted" "--device not booted"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "--device not booted"

# (e) --device target not booted and none booted: boot it and shut it down.
DEV_E="${WORK}/devices-e.txt"
write_devices "${DEV_E}" \
  "    iPhone 17 (${U17}) (Shutdown) " \
  "    iPhone 17e (${U17E}) (Shutdown) "
run_smoke_case "--device not booted with none booted boots it" "${DEV_E}" 0 --device "iPhone 17"
assert_xcrun_has "^simctl boot ${U17}\$" "--device sole"
assert_xcrun_has "^simctl shutdown ${U17}\$" "--device sole"

# (f) Two booted, no --device: take the first iPhone in list order and name it.
DEV_F="${WORK}/devices-f.txt"
write_devices "${DEV_F}" \
  "    iPhone 17e (${U17E}) (Booted) " \
  "    iPhone 17 (${U17}) (Booted) "
run_smoke_case "two booted picks first iPhone" "${DEV_F}" 0
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17e' (${U17E})" "two booted"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "two booted"
assert_xcrun_lacks '^simctl shutdown ' "two booted"

# (g) --device by UDID, case-insensitively.
DEV_G="${WORK}/devices-g.txt"
write_devices "${DEV_G}" \
  "    iPhone 17 (${U17}) (Booted) "
run_smoke_case "--device by lowercase UDID" "${DEV_G}" 0 --device "a1b2c3d4-e5f6-4789-8abc-def012345678"
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17' (${U17}) selected with --device" "--device UDID"
assert_xcrun_lacks '^simctl shutdown ' "--device UDID"

# (h) Unknown --device: clear error, no boot.
DEV_H="${WORK}/devices-h.txt"
write_devices "${DEV_H}" \
  "    iPhone 17 (${U17}) (Shutdown) "
run_smoke_case "unknown --device errors" "${DEV_H}" nonzero --device "iPhone 99"
assert_contains "${WORK}/out.log" "No available iOS Simulator device matches --device 'iPhone 99'" "unknown --device"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "unknown --device"

# (i) Booted parenthesised iPad only, no --device: use it, no second boot.
DEV_I="${WORK}/devices-i.txt"
write_devices "${DEV_I}" \
  "    iPhone 17e (${U17E}) (Shutdown) " \
  "    iPhone 17 (${U17}) (Shutdown) " \
  "    iPad (A16) (${UIPAD}) (Booted) " \
  "    iPad Pro 13-inch (M5) (${UIPAD_PRO}) (Shutdown) "
run_smoke_case "booted iPad (A16) used, no boot/shutdown" "${DEV_I}" 0
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPad (A16)' (${UIPAD})" "booted iPad (A16)"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "booted iPad (A16)"
assert_xcrun_lacks '^simctl shutdown ' "booted iPad (A16)"
assert_xcrun_has "^simctl install ${UIPAD} " "booted iPad (A16)"

# (j) --device by a parenthesised name, booted: use it, no boot/shutdown.
run_smoke_case "--device iPad (A16) booted" "${DEV_I}" 0 --device "iPad (A16)"
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPad (A16)' (${UIPAD}) selected with --device" "--device iPad (A16)"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "--device iPad (A16)"
assert_xcrun_lacks '^simctl shutdown ' "--device iPad (A16)"

# (k) --device parenthesised name not booted while an iPhone is: stop, no boot.
DEV_K="${WORK}/devices-k.txt"
write_devices "${DEV_K}" \
  "    iPhone 17 (${U17}) (Booted) " \
  "    iPad (A16) (${UIPAD}) (Shutdown) "
run_smoke_case "--device iPad (A16) not booted stops" "${DEV_K}" nonzero --device "iPad (A16)"
assert_contains "${WORK}/out.log" "selected with --device is not booted" "--device iPad (A16) not booted"
assert_contains "${WORK}/out.log" "'iPhone 17' (${U17}) is already booted" "--device iPad (A16) not booted"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "--device iPad (A16) not booted"

# (l) Booted parenthesised iPad Pro only, no --device: use it, no boot.
DEV_L="${WORK}/devices-l.txt"
write_devices "${DEV_L}" \
  "    iPad Pro 13-inch (M5) (${UIPAD_PRO}) (Booted) " \
  "    iPhone 17 (${U17}) (Shutdown) "
run_smoke_case "booted iPad Pro 13-inch (M5) used" "${DEV_L}" 0
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPad Pro 13-inch (M5)' (${UIPAD_PRO})" "booted iPad Pro"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "booted iPad Pro"
assert_xcrun_lacks '^simctl shutdown ' "booted iPad Pro"

# (m) Duplicate names: --device prefers the booted copy.
DEV_M="${WORK}/devices-m.txt"
write_devices "${DEV_M}" \
  "    iPhone 17 (${U17}) (Shutdown) " \
  "    iPhone 17 (${U17B}) (Booted) "
run_smoke_case "--device prefers booted duplicate name" "${DEV_M}" 0 --device "iPhone 17"
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17' (${U17B}) selected with --device" "duplicate names"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "duplicate names"
assert_xcrun_lacks '^simctl shutdown ' "duplicate names"

# (n) Lowercase device name matches.
run_smoke_case "--device by lowercase name" "${DEV_G}" 0 --device "iphone 17"
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17' (${U17}) selected with --device" "lowercase name"

# (o) --device "" is a clear error before any device work.
run_smoke_case "--device empty errors" "${DEV_H}" nonzero --device ""
assert_contains "${WORK}/out.log" "--device requires a non-empty simulator name or UDID." "empty --device"

# (p) Install failure after the script booted a device: shut it down.
FAKE_INSTALL_FAIL=1
run_smoke_case "script-booted failure shuts down" "${DEV_B}" nonzero
assert_xcrun_has "^simctl boot ${U17E}\$" "script-booted failure"
assert_xcrun_has "^simctl shutdown ${U17E}\$" "script-booted failure"
FAKE_INSTALL_FAIL=
# (q) Install failure on a pre-booted device: leave it booted.
FAKE_INSTALL_FAIL=1
run_smoke_case "pre-booted failure leaves it booted" "${DEV_A}" nonzero
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "pre-booted failure"
assert_xcrun_lacks '^simctl shutdown ' "pre-booted failure"
FAKE_INSTALL_FAIL=

# Real list: every `simctl list devices available` line must parse with the
# script's own DEVICE_LINE_RE into name/UDID/state, including names with
# parentheses. Read-only; no Simulator is booted or shut down.
if command -v xcrun >/dev/null 2>&1; then
  PARSE_RE="$(sed -n "s/^DEVICE_LINE_RE='\(.*\)'$/\1/p" "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh")"
  [[ -n "${PARSE_RE}" ]] || { echo "FAIL could not extract DEVICE_LINE_RE" >&2; exit 1; }
  RAW_LIST="$(xcrun simctl list devices available 2>/dev/null)" || { echo "FAIL real simctl list failed" >&2; exit 1; }
  TOTAL_LINES="$(printf '%s\n' "${RAW_LIST}" | grep -cE '^[[:space:]]+[^ ].* \([0-9A-Fa-f-]{36}\) \(' || true)"
  PARSED_LINES=0; PARSE_SEEN_PAREN=0
  while IFS= read -r _raw_line; do
    [[ "${_raw_line}" =~ ${PARSE_RE} ]] || continue
    _parsed_name="${BASH_REMATCH[1]}"; _parsed_udid="${BASH_REMATCH[2]}"; _parsed_state="${BASH_REMATCH[3]}"
    PARSED_LINES=$((PARSED_LINES + 1))
    [[ "${_parsed_udid}" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]] || \
      { echo "FAIL real list line parsed a non-UDID: ${_raw_line}" >&2; exit 1; }
    [[ "${_parsed_state}" == "Booted" || "${_parsed_state}" == "Shutdown" || "${_parsed_state}" == "Shutting Down" || "${_parsed_state}" == "Booting" ]] || \
      { echo "FAIL real list line parsed a bad state: ${_raw_line}" >&2; exit 1; }
    [[ "${_parsed_name}" == *"("* ]] && PARSE_SEEN_PAREN=1
  done <<< "${RAW_LIST}"
  if [[ "${TOTAL_LINES}" -lt 1 || "${PARSED_LINES}" -ne "${TOTAL_LINES}" ]]; then
    echo "FAIL real simctl list: parsed ${PARSED_LINES} of ${TOTAL_LINES} device lines" >&2
    printf '%s\n' "${RAW_LIST}" >&2
    exit 1
  fi
  if grep -q 'iPad (' <<< "${RAW_LIST}" && [[ "${PARSE_SEEN_PAREN}" -ne 1 ]]; then
    echo "FAIL real simctl list has a parenthesised name that did not parse" >&2
    exit 1
  fi
  printf 'ok - real simctl list parses %s/%s device lines\n' "${PARSED_LINES}" "${TOTAL_LINES}"
fi

echo "PASS iOS script syntax, relative --app path, simctl time limits, fake-xcrun device selection and real-list parsing"
