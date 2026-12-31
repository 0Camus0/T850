#!/usr/bin/env bash
# Shared macOS/iOS CI environment helpers. Source this file; do not execute it.
# Sets SOURCE_ROOT (T850/) and REPO_ROOT (repository root), prepares PATH for
# CMake/Ninja, selects the pinned Xcode 27.3 toolchain and defines small
# logging/timeout helpers used by the macOS and iOS scripts.

if [[ -n "${T850_CI_ENV_SOURCED:-}" ]]; then
  return 0
fi
T850_CI_ENV_SOURCED=1

T850_CI_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_ROOT="$(cd -- "${T850_CI_SCRIPT_DIR}/../.." && pwd)"
REPO_ROOT="$(cd -- "${SOURCE_ROOT}/.." && pwd)"

# The runner has CMake 4.1.2 / Ninja 1.13.2 on PATH; this Mac keeps its
# user-level toolchain in ~/.local/bin (see SetupMacToolchain.sh).
if [[ -d "${HOME}/.local/bin" && ":${PATH}:" != *":${HOME}/.local/bin:"* ]]; then
  export PATH="${HOME}/.local/bin:${PATH}"
fi

t850_log() { printf '[T850 ci] %s\n' "$*"; }
t850_warn() { printf '[T850 ci] WARNING: %s\n' "$*" >&2; }
t850_die() { printf '[T850 ci] ERROR: %s\n' "$*" >&2; exit 1; }

t850_require_tools() {
  local tool
  for tool in "$@"; do
    command -v "${tool}" >/dev/null 2>&1 || t850_die "Required tool '${tool}' was not found on PATH (${PATH})."
  done
}

# Pin Xcode 27.3 on purpose: it matches the verified iOS 27.3 SDK. GitHub's
# xcode-27 runner also installs Xcode 27.0/27.1/27.2 and its default can drift,
# so prefer /Applications/Xcode_27.3.app explicitly. On a developer Mac with
# only /Applications/Xcode.app, accept that install when it reports Xcode 27.3.
t850_select_xcode() {
  local desired="27.3"
  local candidate="${T850_XCODE_DEVELOPER_DIR:-}"
  if [[ -z "${candidate}" ]]; then
    if [[ -d "/Applications/Xcode_${desired}.app/Contents/Developer" ]]; then
      candidate="/Applications/Xcode_${desired}.app/Contents/Developer"
    elif [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
      candidate="/Applications/Xcode.app/Contents/Developer"
    else
      t850_die "Xcode ${desired} was not found at /Applications/Xcode_${desired}.app or /Applications/Xcode.app. Set T850_XCODE_DEVELOPER_DIR to its Contents/Developer directory."
    fi
  fi
  [[ -d "${candidate}" ]] || t850_die "T850_XCODE_DEVELOPER_DIR does not exist: ${candidate}"
  local version_output
  version_output="$(DEVELOPER_DIR="${candidate}" xcodebuild -version 2>&1)" || \
    t850_die "xcodebuild failed with DEVELOPER_DIR=${candidate}: ${version_output}"
  local version
  version="$(printf '%s\n' "${version_output}" | awk 'NR==1 {print $2}')"
  if [[ "${version}" != "${desired}" ]]; then
    t850_die "Xcode ${desired} is required (found ${version} at ${candidate}). Install /Applications/Xcode_${desired}.app or set T850_XCODE_DEVELOPER_DIR."
  fi
  export DEVELOPER_DIR="${candidate}"
  local macos_sdk ios_sdk ios_sim_sdk
  macos_sdk="$(xcrun --sdk macosx --show-sdk-version)"
  ios_sdk="$(xcrun --sdk iphoneos --show-sdk-version)"
  ios_sim_sdk="$(xcrun --sdk iphonesimulator --show-sdk-version)"
  t850_log "DEVELOPER_DIR=${DEVELOPER_DIR} (Xcode ${version}; macOS SDK ${macos_sdk}, iOS SDK ${ios_sdk}, Simulator SDK ${ios_sim_sdk})"
}

# Run a command with a wall-clock limit. macOS has no coreutils `timeout` by
# default; Perl ships with macOS and its alarm survives exec. Output goes to
# <logfile>, and stdout/stderr are also printed on failure by the caller.
t850_run_bounded() {
  local seconds="$1"
  local logfile="$2"
  shift 2
  mkdir -p "$(dirname -- "${logfile}")"
  local rc=0
  set +e
  perl -e 'alarm shift; exec @ARGV' "${seconds}" "$@" >"${logfile}" 2>&1
  rc=$?
  set -e
  return "${rc}"
}

t850_default_jobs() {
  local jobs="${T850_BUILD_JOBS:-3}"
  if ! [[ "${jobs}" =~ ^[0-9]+$ ]] || [[ "${jobs}" -lt 1 ]]; then
    t850_die "Invalid job count '${jobs}' (T850_BUILD_JOBS/--jobs); expected a positive integer."
  fi
  printf '%s' "${jobs}"
}

T850_MACOS_DEPLOYMENT_TARGET="${T850_MACOS_DEPLOYMENT_TARGET:-14.0}"
T850_IOS_DEPLOYMENT_TARGET="${T850_IOS_DEPLOYMENT_TARGET:-17.0}"
T850_XCODE_VERSION="27.3"
