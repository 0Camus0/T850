#!/usr/bin/env bash
# Prepare the pinned T850/Librerias/vcpkg checkout for iOS builds. Delegates to
# the shared macOS helper so both jobs pin the same gitlink revision.
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
exec bash "${SCRIPT_DIR}/../macos/PrepareVcpkg.sh" "$@"
