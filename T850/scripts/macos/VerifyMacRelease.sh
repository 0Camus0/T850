#!/usr/bin/env bash
# Audit and smoke-test a T850-macOS-arm64-Release zip:
#   * required files and tracked/cloud manifest present
#   * every Mach-O is ad-hoc signed and links only system/@rpath/@loader_path libs
#   * LC_RPATH entries are relative (@executable_path/lib or @loader_path)
#   * LC_BUILD_VERSION platform MACOS and minos <= 14.0 (executables == 14.0)
#   * no /Users, /opt/homebrew or build/vcpkg paths in Mach-O strings
#   * --game-selftest runs from an extracted, read-only copy with a clean env
#     through scripts/macos/run-safe.sh (crash helper, GPU lock, time limit; the
#     helper is built with BuildCrashStack.sh when missing, direct fallback with
#     a warning) and via T850.sh (writes land under HOME, never in the package)
#
# Usage: VerifyMacRelease.sh --package T850-macOS-arm64-Release.zip
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ci_env.sh
source "${SCRIPT_DIR}/ci_env.sh"

PACKAGE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --package) PACKAGE="$2"; shift 2 ;;
    -h|--help) echo "Usage: $0 --package T850-macOS-arm64-Release.zip"; exit 0 ;;
    *) t850_die "Unknown option: $1" ;;
  esac
done
[[ -n "${PACKAGE}" ]] || t850_die "--package is required."
[[ "${PACKAGE}" = /* ]] || PACKAGE="${REPO_ROOT}/${PACKAGE}"
[[ -f "${PACKAGE}" ]] || t850_die "Package not found: ${PACKAGE}"

t850_require_tools unzip otool vtool codesign strings python3

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/t850-macos-verify.XXXXXX")"
TMP_DIR="$(cd -- "${TMP_DIR}" && pwd)"
cleanup() {
  chmod -R u+w "${TMP_DIR}" 2>/dev/null || true
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT
unzip -q "${PACKAGE}" -d "${TMP_DIR}"

PKG="${TMP_DIR}/T850-macOS-arm64-Release"
[[ -d "${PKG}" ]] || t850_die "Package does not contain top-level T850-macOS-arm64-Release/."
for required in DayScene T8ditor T850.sh T850.command config.json DownloadCloudAssets.py \
    LICENSE licenses/vulkan-loader.txt licenses/moltenvk.txt \
    lib/libMoltenVK.dylib lib/MoltenVK_icd.json Assets/model-cloud-manifest.json \
    Assets/Shaders Assets/Models Assets/Fonts Assets/Textures Assets/Scenes Assets/Layouts \
    T850Launcher.app/Contents/MacOS/T850Launcher T850Launcher.app/Contents/Info.plist \
    T850Launcher.app/Contents/Resources/scenes.json T850Launcher.app/Contents/Resources/AppIcon.icns; do
  [[ -e "${PKG}/${required}" ]] || t850_die "Package is missing ${required}."
done
for license in LICENSE licenses/vulkan-loader.txt licenses/moltenvk.txt; do
  [[ -s "${PKG}/${license}" ]] || t850_die "Package license file is empty: ${license}."
done
[[ -x "${PKG}/DayScene" && -x "${PKG}/T8ditor" && -x "${PKG}/T850.sh" ]] || t850_die "Package executables are not executable."
[[ -x "${PKG}/T850Launcher.app/Contents/MacOS/T850Launcher" ]] || t850_die "Package launcher executable is not executable."
plutil -lint "${PKG}/T850Launcher.app/Contents/Info.plist" >/dev/null || t850_die "T850Launcher Info.plist failed plutil -lint."
codesign --verify --deep --strict "${PKG}/T850Launcher.app" || t850_die "codesign --verify --deep failed for T850Launcher.app."
[[ -s "${PKG}/T850Launcher.app/Contents/Resources/scenes.json" ]] || t850_die "T850Launcher scenes.json resource is empty."

MACHOS=("${PKG}/DayScene" "${PKG}/T8ditor" "${PKG}/T850Launcher.app/Contents/MacOS/T850Launcher")
for dylib in "${PKG}/lib/"*.dylib; do
  if [[ -f "${dylib}" ]]; then
    MACHOS+=("${dylib}")
  fi
done
[[ "${#MACHOS[@]}" -ge 2 ]] || t850_die "Package contains no dylibs."

DEPLOY="${T850_MACOS_DEPLOYMENT_TARGET}"
ls "${PKG}/lib/"libvulkan*.dylib >/dev/null 2>&1 || t850_die "Expected a libvulkan dylib in package lib/."

for macho in "${MACHOS[@]}"; do
  name="${macho#"${PKG}/"}"
  codesign --verify --strict "${macho}" || t850_die "codesign --verify failed for ${name}"

  # Linked libraries: only system frameworks/libraries or package-relative rpaths.
  while IFS= read -r dep; do
    [[ -n "${dep}" ]] || continue
    case "${dep}" in
      /usr/lib/*|/System/Library/*) ;;
      @rpath/*)
        libname="${dep#@rpath/}"
        [[ -e "${PKG}/lib/${libname}" ]] || [[ -e "${PKG}/${libname}" ]] || \
          t850_die "${name} depends on ${dep}, which is not in the package."
        ;;
      @loader_path/*|@executable_path/*) ;;
      *) t850_die "${name} has a non-relocatable dependency: ${dep}" ;;
    esac
  done < <(otool -L "${macho}" | awk '/\(compatibility version/ {print $1}')

  # Rpaths must be relative, and executables must carry @executable_path/lib.
  RPATHS="$(otool -l "${macho}" | awk '/cmd LC_RPATH/{want=1; next} want && /^[[:space:]]*path /{print $2; want=0}')"
  if [[ -n "${RPATHS}" ]]; then
    while IFS= read -r rp; do
      [[ -n "${rp}" ]] || continue
      case "${rp}" in
        @executable_path/lib|@loader_path|@loader_path/lib|@executable_path|/usr/lib/swift) ;;
        *) t850_die "${name} has a non-relocatable LC_RPATH: ${rp}" ;;
      esac
    done <<< "${RPATHS}"
  fi
  if [[ "${name}" == "DayScene" || "${name}" == "T8ditor" ]]; then
    printf '%s\n' "${RPATHS}" | grep -Fx '@executable_path/lib' >/dev/null || \
      t850_die "${name} is missing LC_RPATH @executable_path/lib."
  fi

  # LC_BUILD_VERSION platform + minos.
  BUILD_INFO="$(vtool -show-build "${macho}")"
  PLATFORMS="$(printf '%s\n' "${BUILD_INFO}" | awk '/platform /{print $2}' | sort -u | tr '\n' ' ')"
  [[ "${PLATFORMS}" == "MACOS " ]] || t850_die "${name} is not built for platform MACOS (${PLATFORMS})."
  while IFS= read -r minos; do
    [[ -n "${minos}" ]] || continue
    awk -v value="${minos}" -v max="${DEPLOY}" 'BEGIN {
      split(value, v, "."); split(max, m, ".");
      if (v[1]*1000 + v[2] > m[1]*1000 + m[2]) exit 1
    }' || t850_die "${name} has minos ${minos} newer than ${DEPLOY}."
    if [[ "${name}" == "DayScene" || "${name}" == "T8ditor" || "${name}" == lib/libvulkan.*.dylib || "${name}" == "T850Launcher.app/Contents/MacOS/T850Launcher" ]]; then
      awk -v value="${minos}" -v want="${DEPLOY}" 'BEGIN {
        split(value, v, "."); split(want, m, ".");
        if (v[1]*1000 + v[2] != m[1]*1000 + m[2]) exit 1
      }' || t850_die "${name} should have minos ${DEPLOY}, found ${minos}."
    fi
  done < <(printf '%s\n' "${BUILD_INFO}" | awk '/minos /{print $2}')

  # No absolute home/build/vcpkg paths in strings (the launcher may name the
  # two Homebrew PATH directories it appends at runtime).
  if strings -a "${macho}" | grep -E '/Users/|/opt/homebrew|/private/var/folders/|Librerias/vcpkg|T850/build/' \
    | grep -vE '^(/opt/homebrew/bin|/usr/local/bin)(:(/opt/homebrew/bin|/usr/local/bin))*$' >"${TMP_DIR}/forbidden.txt"; then
    head -10 "${TMP_DIR}/forbidden.txt" >&2
    t850_die "${name} contains absolute build/Homebrew paths in strings."
  fi
  t850_log "audited ${name}: platform=${PLATFORMS% } minos=$(printf '%s\n' "${BUILD_INFO}" | awk '/minos /{print $2}' | sort -u | tr '\n' ' ') deps+rpath+signature OK"
done

# --- Clean-environment self-test from a copied, read-only location
RUN_SAFE="${SOURCE_ROOT}/scripts/macos/run-safe.sh"
CRASH_HELPER="${SOURCE_ROOT}/build/metal-port/crashstack-macos.dylib"
BUILD_CRASH_STACK="${SCRIPT_DIR}/BuildCrashStack.sh"
if [[ ! -f "${CRASH_HELPER}" && -f "${BUILD_CRASH_STACK}" ]]; then
  t850_log "Crash helper missing; building with ${BUILD_CRASH_STACK}"
  if ! bash "${BUILD_CRASH_STACK}"; then
    t850_warn "BuildCrashStack.sh failed; running DayScene without the crash helper"
  fi
fi
DAY_SELFTEST_CMD=(./DayScene --game-selftest --unattended)
if [[ -f "${RUN_SAFE}" && -f "${CRASH_HELPER}" ]]; then
  DAY_SELFTEST_CMD=("${RUN_SAFE}" 120 ./DayScene --game-selftest --unattended)
elif [[ -f "${RUN_SAFE}" ]]; then
  t850_warn "Crash helper missing (${CRASH_HELPER}); running DayScene without run-safe.sh"
fi
TEST_HOME="${TMP_DIR}/home"
mkdir -p "${TEST_HOME}"
chmod -R a-w "${PKG}"
PACKAGE_FILES_BEFORE="$(cd "${PKG}" && find . -print | LC_ALL=C sort)"

# Native launcher: headless selftest and print-command from the read-only package.
LAUNCHER="${PKG}/T850Launcher.app/Contents/MacOS/T850Launcher"
LAUNCHER_LOG="${TMP_DIR}/launcher-selftest.log"
RC=0
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="${TEST_HOME}" \
  T850_LAUNCHER_PREFS_SUITE="com.t850.launcher.verify" \
  "${LAUNCHER}" --selftest >"${LAUNCHER_LOG}" 2>&1 || RC=$?
[[ "${RC}" -eq 0 ]] || { cat "${LAUNCHER_LOG}" >&2; t850_die "Packaged T850Launcher --selftest exited ${RC}."; }
grep -Fq 'PASS launcher selftest' "${LAUNCHER_LOG}" || { cat "${LAUNCHER_LOG}" >&2; t850_die "Packaged T850Launcher --selftest did not report PASS."; }
PRINT_CMD="$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="${TEST_HOME}" \
  T850_LAUNCHER_PREFS_SUITE="com.t850.launcher.verify.print" \
  "${LAUNCHER}" --print-command 2>"${TMP_DIR}/launcher-print.err")" || {
  cat "${TMP_DIR}/launcher-print.err" >&2
  t850_die "Packaged T850Launcher --print-command failed."
}
[[ "${PRINT_CMD}" == *"${PKG}/T850.sh"* ]] || t850_die "T850Launcher --print-command did not use the package T850.sh: ${PRINT_CMD}"
[[ "${PRINT_CMD}" == *"T850.sh' --api metal "* || "${PRINT_CMD}" == *"T850.sh --api metal "* ]] || t850_die "Unexpected T850Launcher --print-command output: ${PRINT_CMD}"
[[ "${PRINT_CMD}" == *" --scene 7 "* ]] || t850_die "T850Launcher --print-command did not use the default scene: ${PRINT_CMD}"
t850_log "launcher selftest and print-command from read-only package: OK"

LOG="${TMP_DIR}/direct-selftest.log"
RC=0
(cd "${PKG}" && env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="${TEST_HOME}" \
  "${DAY_SELFTEST_CMD[@]}") >"${LOG}" 2>&1 || RC=$?
PASS_COUNT="$(grep -c '^PASS ' "${LOG}" || true)"
FAIL_COUNT="$(grep -c '^FAIL ' "${LOG}" || true)"
t850_log "clean-env direct self-test: exit=${RC} PASS=${PASS_COUNT} FAIL=${FAIL_COUNT}"
[[ "${RC}" -eq 0 ]] || { cat "${LOG}" >&2; t850_die "Packaged DayScene self-test exited ${RC}."; }
[[ "${PASS_COUNT}" -eq 78 ]] || { cat "${LOG}" >&2; t850_die "Packaged DayScene self-test reported ${PASS_COUNT} PASS lines, expected 78."; }
[[ "${FAIL_COUNT}" -eq 0 ]] || { cat "${LOG}" >&2; t850_die "Packaged DayScene self-test reported ${FAIL_COUNT} FAIL lines."; }

# Launcher path: writes only under HOME; package is read-only.
LAUNCHER_HOME="${TMP_DIR}/launcher-home"
mkdir -p "${LAUNCHER_HOME}"
LOG="${TMP_DIR}/launcher-selftest.log"
RC=0
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="${LAUNCHER_HOME}" \
  "${PKG}/T850.sh" --no-download --game-selftest --unattended >"${LOG}" 2>&1 || RC=$?
PASS_COUNT="$(grep -c '^PASS ' "${LOG}" || true)"
FAIL_COUNT="$(grep -c '^FAIL ' "${LOG}" || true)"
DATA_DIR="${LAUNCHER_HOME}/Library/Application Support/T850/DayScene"
[[ -f "${DATA_DIR}/Assets/model-cloud-manifest.json" ]] || t850_die "Launcher did not stage tracked assets into ${DATA_DIR}/Assets."
[[ -f "${DATA_DIR}/config.json" ]] || t850_die "Launcher did not stage config.json into ${DATA_DIR}."
[[ "${RC}" -eq 0 && "${PASS_COUNT}" -eq 78 && "${FAIL_COUNT}" -eq 0 ]] || {
  cat "${LOG}" >&2
  t850_die "Launcher self-test failed: exit=${RC} PASS=${PASS_COUNT} FAIL=${FAIL_COUNT}."
}
t850_log "launcher self-test from read-only package: exit=${RC} PASS=${PASS_COUNT} FAIL=${FAIL_COUNT}, data dir ${DATA_DIR}"
PACKAGE_FILES_AFTER="$(cd "${PKG}" && find . -print | LC_ALL=C sort)"
[[ "${PACKAGE_FILES_BEFORE}" == "${PACKAGE_FILES_AFTER}" ]] || t850_die "Running the package wrote files into the read-only package folder."
t850_log "PASS macOS package verification: ${PACKAGE}"
