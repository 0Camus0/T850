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

# build.yml passes --app relative to the repository root.
REPO_ROOT="$(cd -- "${SOURCE_ROOT}/.." && pwd)"
SMOKE_OUT="$(cd / && bash "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" --app T850/bin/missing/DayScene.app 2>&1 || true)"
if ! grep -Fq "Simulator app not found: ${REPO_ROOT}/T850/bin/missing/DayScene.app" <<< "${SMOKE_OUT}"; then
  printf '%s\n' "${SMOKE_OUT}" >&2
  echo "FAIL SmokeTestIOS.sh does not resolve a relative --app from the repository root" >&2
  exit 1
fi
echo "PASS iOS script syntax and relative --app path"
