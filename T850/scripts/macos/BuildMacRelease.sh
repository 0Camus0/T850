#!/usr/bin/env bash
# Configure and build DayScene + T8ditor for macOS arm64 (native Metal, with
# MoltenVK fallback). Uses the pinned vcpkg checkout with the arm64-osx overlay
# triplet (deployment target 14.0) and defaults to 3 parallel jobs; under
# GitHub Actions (GITHUB_ACTIONS set) --jobs above 3 is capped to 3 to fit the
# 3-core / 7 GB macOS runner.
#
# Usage: BuildMacRelease.sh [--configuration Release] [--build-dir DIR]
#                           [--jobs N] [--deployment-target 14.0] [--clean]
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ci_env.sh
source "${SCRIPT_DIR}/ci_env.sh"

CONFIG="Release"
BUILD_DIR="${SOURCE_ROOT}/build/macos-release"
JOBS="$(t850_default_jobs)"
DEPLOYMENT_TARGET="${T850_MACOS_DEPLOYMENT_TARGET}"
CLEAN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configuration|--config) CONFIG="$2"; shift 2 ;;
    --build-dir)
      [[ -n "${2:-}" ]] || t850_die "--build-dir must not be empty."
      BUILD_DIR="$2"; shift 2 ;;
    --jobs) JOBS="$2"; shift 2 ;;
    --deployment-target) DEPLOYMENT_TARGET="$2"; shift 2 ;;
    --clean) CLEAN=1; shift ;;
    -h|--help)
      cat <<'USAGE'
Usage: BuildMacRelease.sh [options]
  --configuration NAME     CMake build type (default Release)
  --build-dir DIR          Build directory (default T850/build/macos-release)
  --jobs N                 Parallel jobs (default 3; max 3 on GitHub Actions)
  --deployment-target VER  macOS minimum version (default 14.0)
  --clean                  Remove the build directory first
USAGE
      exit 0
      ;;
    *) t850_die "Unknown option: $1" ;;
  esac
done

if ! [[ "${JOBS}" =~ ^[0-9]+$ ]] || [[ "${JOBS}" -lt 1 ]]; then
  t850_die "Invalid job count '${JOBS}'."
fi
if [[ -n "${GITHUB_ACTIONS:-}" && "${JOBS}" -gt 3 ]]; then
  t850_warn "Capping jobs at 3 on GitHub Actions (requested ${JOBS}) to fit the 3-core / 7 GB runner."
  JOBS=3
fi
[[ "${BUILD_DIR}" = /* ]] || BUILD_DIR="${SOURCE_ROOT}/${BUILD_DIR}"

t850_require_tools cmake ninja git
t850_select_xcode

t850_log "cmake   $(cmake --version | head -1)"
t850_log "ninja   $(ninja --version)"
t850_log "jobs    ${JOBS} (CMAKE_BUILD_PARALLEL_LEVEL/VCPKG_MAX_CONCURRENCY=${JOBS})"
t850_log "target  macOS ${DEPLOYMENT_TARGET} (${CONFIG}) in ${BUILD_DIR}"

"${SCRIPT_DIR}/PrepareVcpkg.sh"

# The overlay triplet pins VCPKG_OSX_DEPLOYMENT_TARGET=14.0 so libvulkan.dylib
# and static vcpkg objects match the executable's LC_BUILD_VERSION.
export VCPKG_OVERLAY_TRIPLETS="${SCRIPT_DIR}/vcpkg-triplets"
export VCPKG_MAX_CONCURRENCY="${JOBS}"
export CMAKE_BUILD_PARALLEL_LEVEL="${JOBS}"

# Keep host/build paths out of __FILE__ (T8_LOG macros) and debug strings so the
# packaged binaries contain no /Users/<name> or build-directory paths.
PREFIX_FLAGS="-ffile-prefix-map=${SOURCE_ROOT}=. -fdebug-prefix-map=${SOURCE_ROOT}=. -ffile-prefix-map=${REPO_ROOT}=. -fdebug-prefix-map=${REPO_ROOT}=. -fdebug-prefix-map=${BUILD_DIR}=."

if [[ "${CLEAN}" == "1" ]]; then
  t850_remove_dir "${BUILD_DIR}"
fi
mkdir -p "${BUILD_DIR}"

cmake -S "${SOURCE_ROOT}" -B "${BUILD_DIR}" -G Ninja \
  -DCMAKE_BUILD_TYPE="${CONFIG}" \
  -DCMAKE_MAKE_PROGRAM="$(command -v ninja)" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="${DEPLOYMENT_TARGET}" \
  -DCMAKE_C_FLAGS="${PREFIX_FLAGS}" \
  -DCMAKE_CXX_FLAGS="${PREFIX_FLAGS}" \
  -DCMAKE_OBJCXX_FLAGS="${PREFIX_FLAGS}" \
  -DT850_PLATFORM_MACOS=ON \
  -DT850_BUILD_EDITOR=ON

cmake --build "${BUILD_DIR}" --target DayScene T8ditor --parallel "${JOBS}"

RUNTIME_DIR="${SOURCE_ROOT}/bin/macOS/${CONFIG}"
[[ -x "${RUNTIME_DIR}/DayScene" ]] || t850_die "Build output not found: ${RUNTIME_DIR}/DayScene"
[[ -x "${RUNTIME_DIR}/T8ditor" ]] || t850_die "Build output not found: ${RUNTIME_DIR}/T8ditor"
for asset in Shaders Models Fonts Textures Scenes Layouts; do
  [[ -e "${RUNTIME_DIR}/${asset}" ]] || t850_die "Staged asset link missing: ${RUNTIME_DIR}/${asset}"
done
t850_log "Built ${RUNTIME_DIR}/DayScene and T8ditor"
