#!/usr/bin/env bash
# Build the T850 crash-report helper dylibs into T850/build/metal-port/:
#   crashstack-macos.dylib   macOS executables (DYLD_INSERT_LIBRARIES)
#   crashstack-iossim.dylib  iOS Simulator (SIMCTL_CHILD_DYLD_INSERT_LIBRARIES)
# Source: scripts/macos/crashstack.c. On a crash the helper prints a
# "[CRASH] call stack:" backtrace to stderr and exits with 128+signal, so macOS
# writes no crash report and shows no dialog. build/ is ignored by git; build
# the helpers locally when needed.
#
# Usage: BuildCrashStack.sh [-h|--help]
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ci_env.sh
source "${SCRIPT_DIR}/ci_env.sh"

for arg in "$@"; do
  case "${arg}" in
    -h|--help)
      cat <<'USAGE'
Usage: BuildCrashStack.sh [options]
  -h, --help   Show this help
Builds into T850/build/metal-port/:
  crashstack-macos.dylib   macOS host architecture, minimum macOS 14.0
  crashstack-iossim.dylib  iOS Simulator host architecture, minimum iOS 17.0
USAGE
      exit 0
      ;;
    *) t850_die "Unknown option: ${arg}" ;;
  esac
done

t850_require_tools clang xcrun

SOURCE_FILE="${SCRIPT_DIR}/crashstack.c"
OUT_DIR="${SOURCE_ROOT}/build/metal-port"
MACOS_OUT="${OUT_DIR}/crashstack-macos.dylib"
IOS_SIM_OUT="${OUT_DIR}/crashstack-iossim.dylib"
MACOS_MIN="${T850_MACOS_DEPLOYMENT_TARGET:-14.0}"
IOS_MIN="${T850_IOS_DEPLOYMENT_TARGET:-17.0}"
HOST_ARCH="$(uname -m)"

[[ -f "${SOURCE_FILE}" ]] || t850_die "Crash helper source not found: ${SOURCE_FILE}"
mkdir -p "${OUT_DIR}"

SIM_SDK="$(xcrun --sdk iphonesimulator --show-sdk-path 2>&1)" || t850_die "Cannot locate the iOS Simulator SDK: ${SIM_SDK}"

t850_log "Building ${MACOS_OUT} (${HOST_ARCH}, macOS ${MACOS_MIN}+)"
clang -dynamiclib -arch "${HOST_ARCH}" -mmacosx-version-min="${MACOS_MIN}" \
  -o "${MACOS_OUT}" "${SOURCE_FILE}"

t850_log "Building ${IOS_SIM_OUT} (${HOST_ARCH}, iOS Simulator ${IOS_MIN}+)"
xcrun --sdk iphonesimulator clang -dynamiclib -arch "${HOST_ARCH}" \
  -isysroot "${SIM_SDK}" -mios-simulator-version-min="${IOS_MIN}" \
  -o "${IOS_SIM_OUT}" "${SOURCE_FILE}"

t850_log "Built crash helpers:"
t850_log "  ${MACOS_OUT}"
t850_log "  ${IOS_SIM_OUT}"
