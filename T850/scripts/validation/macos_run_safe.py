#!/usr/bin/env python3
"""Shared macOS run-safe.sh wrapper for validation scripts.

On macOS, DayScene runs through scripts/macos/run-safe.sh so the crash helper
is loaded and the GPU lock/time limit apply. Windows, Linux and web keep the
direct executable command.

macos_run_safe(exe, timeout) returns (prefix_args, outer_timeout):
  - non-macOS: ([str(exe)], timeout)
  - macOS without run-safe.sh/crash helper: ([str(exe)], timeout)
  - macOS with run-safe.sh: ([run_safe, str(int(timeout)), str(exe)], None)

The outer timeout is None on the macOS run-safe path: run-safe.sh owns the
limit and may first wait up to 1800 s for the shared GPU lock, so a Python
timeout of timeout + 15 would kill the wrapper while it is still waiting.
"""
import subprocess
import sys
from pathlib import Path

PROJECT = Path(__file__).resolve().parent.parents[1]  # T850 source root
_RUN_SAFE = None  # macOS: None = not checked, "" = direct fallback, else run-safe path


def macos_run_safe(exe, timeout):
    """Return (prefix_args, outer_timeout) for one DayScene command."""
    global _RUN_SAFE
    if sys.platform != "darwin":
        return [str(exe)], timeout
    if _RUN_SAFE is None:
        run_safe = PROJECT / "scripts" / "macos" / "run-safe.sh"
        builder = PROJECT / "scripts" / "macos" / "BuildCrashStack.sh"
        helper = PROJECT / "build" / "metal-port" / "crashstack-macos.dylib"
        if not run_safe.is_file():
            print(f"WARNING: {run_safe} not found; running DayScene directly without run-safe.sh")
            _RUN_SAFE = ""
        else:
            if not helper.is_file() and builder.is_file():
                print(f"Crash helper missing; building with {builder}")
                built = None
                try:
                    built = subprocess.run(["bash", str(builder)], cwd=str(PROJECT),
                                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                           text=True, timeout=180)
                except (OSError, subprocess.TimeoutExpired) as error:
                    print(f"WARNING: BuildCrashStack.sh failed ({error}); running DayScene without run-safe.sh")
                if built is not None and built.returncode != 0:
                    tail = "\n".join(built.stdout.strip().splitlines()[-5:])
                    print(f"WARNING: BuildCrashStack.sh exited {built.returncode}; "
                          f"running DayScene without run-safe.sh\n{tail}")
            if helper.is_file():
                _RUN_SAFE = str(run_safe)
            else:
                print(f"WARNING: crash helper missing ({helper}); running DayScene without run-safe.sh")
                _RUN_SAFE = ""
    if not _RUN_SAFE:
        return [str(exe)], timeout
    # run-safe exits 124 after its own limit; leave the whole wait to run-safe.sh.
    return [_RUN_SAFE, str(int(timeout)), str(exe)], None
