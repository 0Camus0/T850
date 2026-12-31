#!/usr/bin/env bash
# Prepare the pinned T850/Librerias/vcpkg checkout. Clones vcpkg at the gitlink
# revision recorded in HEAD when the folder is empty, verifies the checked-out
# revision, and bootstraps the vcpkg binary unless --no-bootstrap is given.
#
# Usage: PrepareVcpkg.sh [--no-bootstrap]
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ci_env.sh
source "${SCRIPT_DIR}/ci_env.sh"

BOOTSTRAP=1
for arg in "$@"; do
  case "${arg}" in
    --no-bootstrap) BOOTSTRAP=0 ;;
    -h|--help)
      echo "Usage: $0 [--no-bootstrap]"
      exit 0
      ;;
    *) t850_die "Unknown option: ${arg}" ;;
  esac
done

t850_require_tools git

VCPKG_DIR="${SOURCE_ROOT}/Librerias/vcpkg"
PINNED_REVISION="$(git -C "${REPO_ROOT}" rev-parse HEAD:T850/Librerias/vcpkg 2>/dev/null || true)"
[[ -n "${PINNED_REVISION}" ]] || t850_die "Cannot read the recorded vcpkg revision (git rev-parse HEAD:T850/Librerias/vcpkg)."

if [[ ! -f "${VCPKG_DIR}/bootstrap-vcpkg.sh" ]]; then
  if [[ -d "${VCPKG_DIR}" ]]; then
    # A fresh clone creates an empty gitlink directory; git clone accepts an
    # empty directory, but remove it first when it is truly empty so the clone
    # does not complain about unknown files.
    if [[ -z "$(ls -A "${VCPKG_DIR}")" ]]; then
      rmdir "${VCPKG_DIR}"
    fi
  fi
  mkdir -p "$(dirname -- "${VCPKG_DIR}")"
  t850_log "Cloning vcpkg into ${VCPKG_DIR}"
  git clone https://github.com/microsoft/vcpkg.git "${VCPKG_DIR}" || t850_die "vcpkg clone failed."
  git -C "${VCPKG_DIR}" checkout --detach "${PINNED_REVISION}" || t850_die "Cannot check out the recorded vcpkg revision ${PINNED_REVISION}."
fi

ACTUAL_REVISION="$(git -C "${VCPKG_DIR}" rev-parse HEAD 2>/dev/null || true)"
if [[ "${ACTUAL_REVISION}" != "${PINNED_REVISION}" ]]; then
  t850_die "vcpkg in ${VCPKG_DIR} is at ${ACTUAL_REVISION:-<unknown>}, expected pinned ${PINNED_REVISION}."
fi
t850_log "vcpkg pinned revision ${PINNED_REVISION}"

if [[ "${BOOTSTRAP}" == "1" && ! -x "${VCPKG_DIR}/vcpkg" ]]; then
  t850_log "Bootstrapping vcpkg"
  (cd "${VCPKG_DIR}" && sh bootstrap-vcpkg.sh -disableMetrics) || t850_die "vcpkg bootstrap failed."
fi
