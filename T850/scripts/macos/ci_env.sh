#!/usr/bin/env bash
# Shared macOS/iOS CI environment helpers. Source this file; do not execute it.
# Sets SOURCE_ROOT (T850/) and REPO_ROOT (repository root), prepares PATH for
# CMake/Ninja, selects the Xcode toolchain (27.3 exactly on GitHub Actions,
# 27.3 or newer on a developer Mac) and defines small logging/timeout helpers
# used by the macOS and iOS scripts.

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

# True when $1 is a dotted numeric version (for example 27.3 or 27.10).
t850_version_is_numeric() {
  case "$1" in
    ""|.*|*.|*..*|*[!0-9.]*) return 1 ;;
    *) return 0 ;;
  esac
}

# Compare dotted numeric versions: succeeds when $1 is >= $2. Each component
# is compared as a base-10 integer (27.10 > 27.3) and missing components count
# as 0; bash 3.2 has no sort -V.
t850_version_ge() {
  local left="$1" right="$2" l r
  while [[ -n "${left}" || -n "${right}" ]]; do
    l="${left%%.*}"
    r="${right%%.*}"
    if [[ "${left}" == *.* ]]; then left="${left#*.}"; else left=""; fi
    if [[ "${right}" == *.* ]]; then right="${right#*.}"; else right=""; fi
    if (( 10#${l:-0} > 10#${r:-0} )); then return 0; fi
    if (( 10#${l:-0} < 10#${r:-0} )); then return 1; fi
  done
  return 0
}

# Xcode 27.3 matches the verified iOS 27.3 SDK. GitHub's xcode-27 runner also
# installs Xcode 27.0/27.1/27.2 and its default can drift, so on GitHub Actions
# (GITHUB_ACTIONS set) require Xcode 27.3 exactly and prefer
# /Applications/Xcode_27.3.app explicitly. On a developer Mac accept 27.3 or
# newer: a newer Xcode warns once and continues, an older one stops.
# T850_XCODE_APP_DIR overrides the /Applications search root for tests.
t850_select_xcode() {
  local desired="27.3"
  local app_dir="${T850_XCODE_APP_DIR:-/Applications}"
  local candidate="${T850_XCODE_DEVELOPER_DIR:-}"
  if [[ -z "${candidate}" ]]; then
    if [[ -d "${app_dir}/Xcode_${desired}.app/Contents/Developer" ]]; then
      candidate="${app_dir}/Xcode_${desired}.app/Contents/Developer"
    elif [[ -d "${app_dir}/Xcode.app/Contents/Developer" ]]; then
      candidate="${app_dir}/Xcode.app/Contents/Developer"
    else
      t850_die "Xcode ${desired} was not found at ${app_dir}/Xcode_${desired}.app or ${app_dir}/Xcode.app. Set T850_XCODE_DEVELOPER_DIR to its Contents/Developer directory."
    fi
  fi
  [[ -d "${candidate}" ]] || t850_die "T850_XCODE_DEVELOPER_DIR does not exist: ${candidate}"
  local version_output first_line version
  version_output="$(DEVELOPER_DIR="${candidate}" xcodebuild -version 2>&1)" || \
    t850_die "xcodebuild failed with DEVELOPER_DIR=${candidate}: ${version_output}"
  first_line="${version_output%%$'\n'*}"
  version="$(printf '%s\n' "${version_output}" | awk 'NR==1 {print $2}')"
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
    if [[ "${version}" != "${desired}" ]]; then
      t850_die "Xcode ${desired} is required (found ${version:-unknown} at ${candidate}). Install /Applications/Xcode_${desired}.app or set T850_XCODE_DEVELOPER_DIR."
    fi
  else
    if ! t850_version_is_numeric "${version}"; then
      t850_die "xcodebuild -version at ${candidate} did not report a numeric Xcode version (first line: '${first_line}'). Expected Xcode ${desired} or newer."
    fi
    if ! t850_version_ge "${version}" "${desired}"; then
      t850_die "Xcode ${desired} or newer is required (found ${version} at ${candidate}). Install /Applications/Xcode_${desired}.app or set T850_XCODE_DEVELOPER_DIR."
    fi
    if ! t850_version_ge "${desired}" "${version}"; then
      t850_warn "Xcode ${version} is newer than the verified ${desired}; continuing locally (CI pins ${desired})."
    fi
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
