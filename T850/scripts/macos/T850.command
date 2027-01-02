#!/usr/bin/env bash
# Double-clickable macOS launcher wrapper. Right-click -> Open in Finder to
# approve the non-notarised package once, or run T850.sh from Terminal.
exec "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/T850.sh" "$@"
