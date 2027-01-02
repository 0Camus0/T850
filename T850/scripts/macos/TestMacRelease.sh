#!/usr/bin/env bash
# Run the macOS Release gates: --game-selftest must exit 0 with exactly 78 PASS
# lines and 0 FAIL lines, and the shader-limit / sampler-register audits must
# pass. Asset-independent; no cloud assets are required.
#
# DayScene runs through scripts/macos/run-safe.sh so the crash helper is loaded
# (no crash dialogs) and the GPU lock/time limit apply. The helper is build
# output: BuildCrashStack.sh builds it when missing; if that fails, DayScene
# runs directly with a warning so the gate still works without the toolchain.
#
# Usage: TestMacRelease.sh [--configuration Release] [--expected-pass 78]
#                          [--day-scene PATH]
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ci_env.sh
source "${SCRIPT_DIR}/ci_env.sh"

CONFIG="Release"
EXPECTED_PASS=78
DAY_SCENE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configuration|--config) CONFIG="$2"; shift 2 ;;
    --expected-pass) EXPECTED_PASS="$2"; shift 2 ;;
    --day-scene) DAY_SCENE="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $0 [--configuration Release] [--expected-pass 78] [--day-scene PATH]"
      exit 0
      ;;
    *) t850_die "Unknown option: $1" ;;
  esac
done

[[ -n "${DAY_SCENE}" ]] || DAY_SCENE="${SOURCE_ROOT}/bin/macOS/${CONFIG}/DayScene"
[[ -x "${DAY_SCENE}" ]] || t850_die "DayScene executable not found: ${DAY_SCENE}"
t850_require_tools python3

RUN_SAFE="${SOURCE_ROOT}/scripts/macos/run-safe.sh"
CRASH_HELPER="${SOURCE_ROOT}/build/metal-port/crashstack-macos.dylib"
BUILD_CRASH_STACK="${SCRIPT_DIR}/BuildCrashStack.sh"
if [[ ! -f "${CRASH_HELPER}" && -f "${BUILD_CRASH_STACK}" ]]; then
  t850_log "Crash helper missing; building with ${BUILD_CRASH_STACK}"
  if ! bash "${BUILD_CRASH_STACK}"; then
    t850_warn "BuildCrashStack.sh failed; running DayScene without the crash helper"
  fi
fi
DAY_SCENE_CMD=("${DAY_SCENE}" --game-selftest --unattended)
if [[ -f "${RUN_SAFE}" && -f "${CRASH_HELPER}" ]]; then
  DAY_SCENE_CMD=("${RUN_SAFE}" 120 "${DAY_SCENE}" --game-selftest --unattended)
elif [[ -f "${RUN_SAFE}" ]]; then
  t850_warn "Crash helper missing (${CRASH_HELPER}); running DayScene without run-safe.sh"
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/t850-macos-test.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

RUN_DIR="$(dirname -- "${DAY_SCENE}")"
LOG="${TMP_DIR}/game-selftest.log"

t850_log "Running --game-selftest from ${RUN_DIR}"
RC=0
(cd "${RUN_DIR}" && "${DAY_SCENE_CMD[@]}") >"${LOG}" 2>&1 || RC=$?
cat "${LOG}"
PASS_COUNT="$(grep -c '^PASS ' "${LOG}" || true)"
FAIL_COUNT="$(grep -c '^FAIL ' "${LOG}" || true)"
t850_log "game-selftest exit=${RC} PASS=${PASS_COUNT} FAIL=${FAIL_COUNT} (expected exit=0 PASS=${EXPECTED_PASS} FAIL=0)"
[[ "${RC}" -eq 0 ]] || t850_die "game-selftest exited with ${RC}."
[[ "${PASS_COUNT}" -eq "${EXPECTED_PASS}" ]] || t850_die "game-selftest reported ${PASS_COUNT} PASS lines, expected exactly ${EXPECTED_PASS}."
[[ "${FAIL_COUNT}" -eq 0 ]] || t850_die "game-selftest reported ${FAIL_COUNT} FAIL lines."

for check in check_shader_limits.py check_sampler_registers.py; do
  t850_log "Running ${check}"
  python3 "${SOURCE_ROOT}/scripts/validation/${check}" | tee "${TMP_DIR}/${check}.log"
done
t850_log "PASS macOS Release tests: ${PASS_COUNT} self-test PASS, shader limits and sampler registers OK"
