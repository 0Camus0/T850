#!/bin/bash
# run-safe.sh <seconds> <program> [arguments...]
# Starts one DayScene/T8ditor test so that a failure never opens a macOS crash dialog.
# Example (from T850/bin/macOS/Release):
#   ../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --scene 1 --unattended
# Environment variables go in front:
#   T850_METAL_FRAMES=3 ../../../scripts/macos/run-safe.sh 120 ./DayScene ...
# Crash helper: <source-root>/build/metal-port/crashstack-macos.dylib, built by
# T850/scripts/macos/BuildCrashStack.sh from T850/scripts/macos/crashstack.c.
# - always uses that helper directly in the child; the caller's DYLD_INSERT_LIBRARIES is ignored
#   (macOS strips DYLD_* when it starts its own tools: timeout, perl, bash, sh, env, lockf)
# - address/UB sanitizer builds end with exit code 77 instead of abort()
# - checks that every library of the program can be found before starting it
# - takes the GPU lock /private/tmp/t850-gpu.lock (unless T850_LOCKED=1), then applies the time limit (exit 124)
# - reports it when macOS still wrote a crash report for this program (exit code 99)
# Exit codes: 64 usage, 65 missing helper, 66 not a program, 67 missing library, 124 time limit, 99 crash report.
set -u
[ $# -ge 2 ] || { sed -n 2,16p "$0"; exit 64; }
case $1 in ''|*[!0-9]*) echo "run-safe: first argument must be the time limit in seconds" >&2; exit 64;; esac
here=$(cd "$(dirname "$0")" && pwd); source_root=$(cd "$here/../.." && pwd); helper=$source_root/build/metal-port/crashstack-macos.dylib; limit=$1; prog=$2; shift 2
[ -f "$helper" ] || { echo "run-safe: crash helper missing: $helper (build it with T850/scripts/macos/BuildCrashStack.sh)" >&2; exit 65; }
[ -f "$prog" ] && [ -x "$prog" ] || { echo "run-safe: not a program: $prog" >&2; exit 66; }
if [ -z "${T850_LOCKED:-}" ]; then T850_LOCKED=1 exec lockf -k -t 1800 /private/tmp/t850-gpu.lock "$here/run-safe.sh" "$limit" "$prog" "$@"; fi
dir=$(cd "$(dirname "$prog")" && pwd)
while read -r lib; do
  case $lib in /usr/lib/*|/System/*|@rpath/libclang_rt*|'') ;; @executable_path/*|@loader_path/*) [ -e "$dir/${lib#*/}" ] || { echo "run-safe: missing library $lib" >&2; exit 67; };;
  @rpath/*) ;; *) [ -e "$lib" ] || { echo "run-safe: missing library $lib" >&2; exit 67; };; esac
done < <(otool -L "$prog" | tail -n +2 | awk '{print $1}')
export ASAN_OPTIONS="${ASAN_OPTIONS:+$ASAN_OPTIONS:}detect_container_overflow=0:abort_on_error=0:halt_on_error=1:exitcode=77"
export UBSAN_OPTIONS="${UBSAN_OPTIONS:+$UBSAN_OPTIONS:}abort_on_error=0:halt_on_error=1:print_stacktrace=1:exitcode=77"
# Tests stay in the background: no Dock icon, and the window never takes the keyboard focus.
# T850_FOREGROUND=1 starts the program as a normal app (for playing by hand).
if [ -z "${T850_FOREGROUND:-}" ]; then export SDL_MAC_BACKGROUND_APP=1 SDL_WINDOW_ACTIVATE_WHEN_SHOWN=0; fi
mark=$(mktemp -t runsafe); name=$(basename "$prog")
# macOS removes DYLD_* when it starts its own tools (perl, bash, env, lockf), so the helper is set
# in the child, directly before the program starts.
perl -e '
  my $h=shift; my $t=shift; my $pid=fork(); die "fork" unless defined $pid;
  if(!$pid){ $ENV{DYLD_INSERT_LIBRARIES}=$h; exec @ARGV or exit 127; }
  my $late=0; $SIG{ALRM}=sub{ $late=1; kill "TERM",$pid; sleep 5; kill "KILL",$pid; }; $SIG{TERM}=$SIG{INT}=sub{ kill "TERM",$pid; };
  alarm $t; while(waitpid($pid,0)<0){ last unless $!{EINTR}; } my $s=$?; alarm 0; exit 124 if $late; exit(($s&127)?128+($s&127):$s>>8);' "$helper" "$limit" "$prog" "$@"
rc=$?
sleep 1; new=$(find "$HOME/Library/Logs/DiagnosticReports" -maxdepth 1 -name "$name-*.ips" -newer "$mark" 2>/dev/null | head -1); rm -f "$mark"
[ -n "$new" ] && { echo "run-safe: macOS wrote a crash report: $new" >&2; exit 99; }
exit $rc
