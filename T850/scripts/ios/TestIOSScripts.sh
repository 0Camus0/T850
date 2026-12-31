#!/usr/bin/env bash
# Syntax-check the iOS CI scripts (build, package, smoke) and the macOS helpers
# they source.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"

for script in "${SCRIPT_DIR}"/*.sh "${SOURCE_ROOT}/scripts/macos"/*.sh; do
  [[ -f "${script}" ]] || continue
  bash -n "${script}"
done
bash "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" --help >/dev/null
bash "${SOURCE_ROOT}/scripts/ios/BuildIOS.sh" --help >/dev/null
echo "PASS iOS script syntax"
