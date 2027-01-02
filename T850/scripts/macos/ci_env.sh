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
# Finder-started apps have PATH=/usr/bin:/bin:/usr/sbin:/sbin; Homebrew tools
# live in /opt/homebrew/bin or /usr/local/bin. Add them at the end when they
# exist (T850_EXTRA_PATH_DIRS is a test override; ':' separated).
T850_EXTRA_PATH_DIRS="${T850_EXTRA_PATH_DIRS:-/opt/homebrew/bin:/usr/local/bin}"
_t850_old_ifs="${IFS}"
IFS=':'
for _t850_dir in ${T850_EXTRA_PATH_DIRS}; do
  [[ -n "${_t850_dir}" && -d "${_t850_dir}" ]] || continue
  case ":${PATH}:" in
    *":${_t850_dir}:"*) ;;
    *) export PATH="${PATH}:${_t850_dir}" ;;
  esac
done
IFS="${_t850_old_ifs}"
unset _t850_old_ifs _t850_dir

t850_log() { printf '[T850 ci] %s\n' "$*"; }
t850_warn() { printf '[T850 ci] WARNING: %s\n' "$*" >&2; }
t850_die() { printf '[T850 ci] ERROR: %s\n' "$*" >&2; exit 1; }

# Resolve a path to its physical path when it exists (or its existing parent),
# stripping trailing slashes. Used by t850_remove_dir for comparisons.
_t850_remove_dir_canonical() {
  local p="${1-}" dir="" base="" real=""
  while [[ "${p}" != "/" && "${p}" == */ ]]; do p="${p%/}"; done
  if [[ -d "${p}" ]]; then
    ( cd -- "${p}" 2>/dev/null && /bin/pwd -P ) || printf '%s' "${p}"
  else
    dir="$(dirname -- "${p}")"
    base="$(basename -- "${p}")"
    if [[ -d "${dir}" ]]; then
      real="$( cd -- "${dir}" 2>/dev/null && /bin/pwd -P )" || { printf '%s' "${p}"; return 0; }
      if [[ "${real}" == "/" ]]; then printf '/%s' "${base}"; else printf '%s/%s' "${real}" "${base}"; fi
    else
      printf '%s' "${p}"
    fi
  fi
}

_t850_remove_dir_refuse() {
  printf '[T850 ci] ERROR: t850_remove_dir: refusing to remove %s: %s\n' "$1" "$2" >&2
}

# Safely delete a directory whose path comes from an option or environment
# variable. Refuses (clear message, returns 1, deletes nothing) for an empty,
# relative or ".." path, for /, $HOME, the repository root, T850/ and every
# parent of them (resolved with /bin/pwd -P for the real case), for every
# folder inside the repository that contains files tracked by git (including a
# nested repository), and for any path that is or lies inside a .git folder or
# git metadata directory (including a linked worktree's common git dir).
t850_remove_dir() {
  local target="${1-}" real_target="" base="" r="" p="" e=""
  local repo_real="" git_top="" ci_file="" script_dir=""
  local protected=() bases=() repo_roots=() git_paths=()
  local base_path="" git_meta="" rest="" comp=""

  if [[ -z "${target}" ]]; then
    _t850_remove_dir_refuse "(empty)" "empty path"
    return 1
  fi
  case "${target}" in
    /*) ;;
    *)
      _t850_remove_dir_refuse "${target}" "relative path (use an absolute path)"
      return 1
      ;;
  esac
  case "/${target}/" in
    *"/../"*)
      _t850_remove_dir_refuse "${target}" "path contains '..'"
      return 1
      ;;
  esac
  real_target="$(_t850_remove_dir_canonical "${target}")"
  while [[ "${real_target}" != "/" && "${real_target}" == */ ]]; do real_target="${real_target%/}"; done
  [[ -n "${real_target}" ]] || real_target="/"

  bases+=("/")
  if [[ -n "${HOME:-}" ]]; then bases+=("${HOME}"); fi
  if [[ -n "${REPO_ROOT:-}" && -d "${REPO_ROOT}" ]]; then
    repo_real="$(cd -- "${REPO_ROOT}" 2>/dev/null && /bin/pwd -P)" || repo_real=""
  fi
  if [[ -z "${repo_real}" ]]; then
    ci_file="${BASH_SOURCE[0]:-}"
    if [[ -n "${ci_file}" ]]; then
      script_dir="$(cd -- "$(dirname -- "${ci_file}")" 2>/dev/null && /bin/pwd -P)" || script_dir=""
      if [[ -n "${script_dir}" ]]; then
        repo_real="$(cd -- "${script_dir}/../.." 2>/dev/null && /bin/pwd -P)" || repo_real=""
      fi
    fi
  fi
  if [[ -n "${repo_real}" ]]; then
    bases+=("${repo_real}" "${repo_real}/T850")
    repo_roots+=("${repo_real}")
    if [[ -d "${repo_real}" ]] && command -v git >/dev/null 2>&1; then
      git_top="$(git -C "${repo_real}" rev-parse --show-toplevel 2>/dev/null || true)"
      if [[ -n "${git_top}" && -d "${git_top}" ]]; then
        git_top="$(cd -- "${git_top}" 2>/dev/null && /bin/pwd -P)" || git_top=""
        if [[ -n "${git_top}" ]]; then
          bases+=("${git_top}")
          if [[ "${git_top}" != "${repo_real}" ]]; then repo_roots+=("${git_top}"); fi
        fi
      fi
    fi
  fi
  if [[ -n "${SOURCE_ROOT:-}" ]]; then bases+=("${SOURCE_ROOT}"); fi

  # Git metadata directories (--git-dir and --git-common-dir; the common dir
  # is outside a linked worktree). Resolve them to their real spelling.
  if [[ "${#repo_roots[@]}" -gt 0 ]] && command -v git >/dev/null 2>&1; then
    for base_path in "${repo_roots[@]}"; do
      for git_meta in --git-dir --git-common-dir; do
        r="$(git -C "${base_path}" rev-parse "${git_meta}" 2>/dev/null || true)"
        [[ -n "${r}" ]] || continue
        case "${r}" in
          /*) ;;
          *) r="${base_path}/${r}" ;;
        esac
        r="$(_t850_remove_dir_canonical "${r}")"
        while [[ "${r}" != "/" && "${r}" == */ ]]; do r="${r%/}"; done
        [[ -n "${r}" ]] || continue
        e=""
        if [[ "${#git_paths[@]}" -gt 0 ]]; then
          for p in "${git_paths[@]}"; do
            if [[ "${p}" == "${r}" ]]; then e="1"; break; fi
          done
        fi
        if [[ -z "${e}" ]]; then git_paths+=("${r}"); fi
      done
    done
  fi

  for base_path in "${bases[@]}"; do
    r="$(_t850_remove_dir_canonical "${base_path}")"
    [[ -n "${r}" ]] || continue
    while :; do
      while [[ "${r}" != "/" && "${r}" == */ ]]; do r="${r%/}"; done
      [[ -n "${r}" ]] || r="/"
      e=""
      if [[ "${#protected[@]}" -gt 0 ]]; then
        for p in "${protected[@]}"; do
          if [[ "${p}" == "${r}" ]]; then e="1"; break; fi
        done
      fi
      if [[ -z "${e}" ]]; then protected+=("${r}"); fi
      [[ "${r}" == "/" ]] && break
      r="$(dirname -- "${r}")"
      [[ -z "${r}" || "${r}" == "." ]] && r="/"
    done
  done

  for p in "${protected[@]}"; do
    if [[ "${real_target}" == "${p}" ]]; then
      _t850_remove_dir_refuse "${target}" "protected path (resolved ${real_target})"
      return 1
    fi
  done

  # A .git folder/file itself or any path inside one (nested .git, submodule
  # .git file, linked worktree .git file); case-insensitive on macOS.
  rest="${real_target}"
  while [[ -n "${rest}" && "${rest}" != "/" ]]; do
    comp="${rest##*/}"
    case "${comp}" in
      .[gG][iI][tT])
        _t850_remove_dir_refuse "${target}" "path is or lies inside a .git folder (resolved ${real_target})"
        return 1
        ;;
    esac
    rest="${rest%/*}"
  done
  if [[ "${#git_paths[@]}" -gt 0 ]]; then
    for base_path in "${git_paths[@]}"; do
      case "${real_target}" in
        "${base_path}"|"${base_path}/"*)
          _t850_remove_dir_refuse "${target}" "path is inside a git metadata folder (${base_path})"
          return 1
          ;;
      esac
    done
  fi

  if [[ "${#repo_roots[@]}" -gt 0 ]]; then
    for base_path in "${repo_roots[@]}"; do
      case "${real_target}" in
        "${base_path}") r="." ;;
        "${base_path}/"*) r="${real_target#"${base_path}"/}" ;;
        *) continue ;;
      esac
      if command -v git >/dev/null 2>&1; then
        if p="$(git -C "${base_path}" ls-files -- "${r}" 2>/dev/null)"; then
          if [[ -n "${p}" ]]; then
            _t850_remove_dir_refuse "${target}" "folder contains git-tracked files (${base_path})"
            return 1
          fi
        else
          _t850_remove_dir_refuse "${target}" "cannot check git-tracked files in ${base_path}"
          return 1
        fi
        if [[ -d "${real_target}" ]]; then
          git_top="$(git -C "${real_target}" rev-parse --show-toplevel 2>/dev/null || true)"
          if [[ -n "${git_top}" && -d "${git_top}" ]]; then
            git_top="$(cd -- "${git_top}" 2>/dev/null && /bin/pwd -P)" || git_top=""
          fi
          case "${git_top}" in
            ""|"${base_path}") ;;
            "${base_path}/"*)
              case "${real_target}" in
                "${git_top}") r="." ;;
                "${git_top}/"*) r="${real_target#"${git_top}"/}" ;;
                *) r="." ;;
              esac
              if p="$(git -C "${git_top}" ls-files -- "${r}" 2>/dev/null)" && [[ -n "${p}" ]]; then
                _t850_remove_dir_refuse "${target}" "folder contains git-tracked files (nested repository ${git_top})"
                return 1
              fi
              ;;
          esac
        fi
      fi
    done
  fi

  rm -rf -- "${target}"
}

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

# Helper of t850_run_bounded. fd 3 is the caller's stderr.
_T850_BOUNDED_PERL='
use strict;
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
my ($limit, $grace, $sig, $status) = (shift, 5, "");
my $uptime = 8;  # CLOCK_UPTIME_RAW: stands still while the machine sleeps
my ($start, $awake) = (clock_gettime(CLOCK_MONOTONIC), clock_gettime($uptime));
open(my $report, ">&=", 3);
$SIG{CHLD} = "DEFAULT";
for my $name (qw(INT TERM HUP)) {
  $SIG{$name} = sub { $sig ||= $name } if ($SIG{$name} || "") ne "IGNORE";
}
my $pid = fork();
defined $pid or die "fork: $!\n";
if (!$pid) {
  setpgrp(0, 0);
  close $report;
  open(STDIN, "<", "/dev/null");  # a background group must not touch the terminal
  alarm $limit + 30;              # survives exec; only matters when this helper was killed
  exec { $ARGV[0] } @ARGV;
  print STDERR "cannot start $ARGV[0]: $!\n";
  exit 127;
}
setpgrp($pid, $pid);
# Waits until $end for the command, or for its whole group; true when it ended.
sub ended {
  my ($end, $group) = @_;
  for (my $nap = 0.005; ; $nap *= 2) {
    $status = $? if !defined $status && waitpid($pid, 1) == $pid;  # 1 = WNOHANG
    return 1 if defined $status && !($group && kill(0, -$pid));
    return 0 if ($sig && !$group) || clock_gettime(CLOCK_MONOTONIC) >= $end;
    $nap = 0.1 if $nap > 0.1;
    select(undef, undef, undef, $nap);
  }
}
my $late = 0;
if (!ended($start + $limit, 0)) {
  $late = !$sig;
  my $how = $sig || "TERM";
  kill $how, -$pid;
  if (!ended(clock_gettime(CLOCK_MONOTONIC) + $grace, 1)) {
    $how = "KILL";
    kill $how, -$pid;
    $how = "nothing, process $pid is stuck in the system"
      if !ended(clock_gettime(CLOCK_MONOTONIC) + $grace, 1);
  }
  my $passed = clock_gettime(CLOCK_MONOTONIC) - $start;
  my $asleep = $passed - (clock_gettime($uptime) - $awake);
  printf $report "[T850 ci] Limit of %d s reached: %d s passed, %d s of them with the machine asleep; ended by %s.\n",
    $limit, $passed, $asleep, $how if $late;
}
if ($sig) { $SIG{$sig} = "DEFAULT"; kill $sig, $$; sleep 1; }
exit 142 if $late;
exit(($status & 127) ? 128 + ($status & 127) : $status >> 8);
'

# Run a command with a hard limit in seconds. macOS has no coreutils `timeout`
# by default; Perl ships with macOS. Output goes to <logfile>, and stdout/stderr
# are also printed on failure by the caller. Exit code: 142 when the limit was
# reached, otherwise the code of the command (128 + signal, 127 = not found).
# The command runs in its own process group without input. At the limit the
# group gets TERM and 5 s later KILL, so a command that ignores signals and the
# children of a command end too: this returns at most 10 s after the limit.
# The time the machine sleeps counts (the clock of alarm() stands still then).
# Ctrl-C, TERM and HUP are passed on to the group.
t850_run_bounded() {
  local seconds="$1"
  local logfile="$2"
  shift 2
  mkdir -p "$(dirname -- "${logfile}")"
  local rc=0
  set +e
  perl -e "${_T850_BOUNDED_PERL}" "${seconds}" "$@" 3>&2 >"${logfile}" 2>&1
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
