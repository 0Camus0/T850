#!/usr/bin/env bash
# Syntax-check the macOS/iOS CI scripts, exercise the packaged T850.sh
# launcher against a fake read-only package, and test t850_select_xcode with a
# fake xcodebuild/xcrun (no build required).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"

for script in "${SCRIPT_DIR}"/*.sh "${SOURCE_ROOT}/scripts/ios"/*.sh; do
  [[ -f "${script}" ]] || continue
  bash -n "${script}"
done

FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/t850-mac-scripts.XXXXXX")"
cleanup() {
  chmod -R u+w "${FIXTURE}" 2>/dev/null || true
  rm -rf "${FIXTURE}"
}
trap cleanup EXIT

PKG="${FIXTURE}/T850-macOS-arm64-Release"
mkdir -p "${PKG}/Assets/Shaders" "${PKG}/Assets/Models" "${PKG}/Assets/Fonts" \
         "${PKG}/Assets/Textures" "${PKG}/Assets/Scenes" "${PKG}/Assets/Layouts"
printf '{"assets": []}\n' > "${PKG}/Assets/model-cloud-manifest.json"
printf '{}\n' > "${PKG}/config.json"
printf 'shader\n' > "${PKG}/Assets/Shaders/FS_Test.metal"
printf 'asset-version-1\n' > "${PKG}/.assets-version"
cp "${SCRIPT_DIR}/T850.sh" "${PKG}/T850.sh"
cp "${SCRIPT_DIR}/T850.command" "${PKG}/T850.command"
cat > "${PKG}/DownloadCloudAssets.py" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[sys.argv.index('--root') + 1])
(root / 'cloud-stub-ran').write_text('ok\n')
print('[T850] stub cloud assets')
PY
cat > "${PKG}/DayScene" <<'SH'
#!/usr/bin/env bash
printf 'DayScene\nPWD=%s\n' "$PWD"
printf 'ARG=%s\n' "$@"
SH
cat > "${PKG}/T8ditor" <<'SH'
#!/usr/bin/env bash
printf 'T8ditor\nPWD=%s\n' "$PWD"
printf 'ARG=%s\n' "$@"
SH
chmod 755 "${PKG}/T850.sh" "${PKG}/T850.command" "${PKG}/DownloadCloudAssets.py" "${PKG}/DayScene" "${PKG}/T8ditor"

DATA="${FIXTURE}/home/Library/Application Support/T850/DayScene"
chmod -R a-w "${PKG}"

out="$(HOME="${FIXTURE}/home" bash "${PKG}/T850.sh" --game-selftest --unattended)"
[[ "${out}" == DayScene$'\n'* ]] || { echo "unexpected launcher output: ${out}" >&2; exit 1; }
[[ "${out}" == *"PWD=${DATA}"* ]]
[[ "${out}" == *$'ARG=--config\nARG='"${DATA}"$'/config.json'* ]]
[[ "${out}" == *$'ARG=--game-selftest\nARG=--unattended'* ]]
[[ -f "${DATA}/Assets/model-cloud-manifest.json" ]]
[[ -f "${DATA}/Assets/Shaders/FS_Test.metal" ]]
[[ -f "${DATA}/config.json" ]]
[[ -f "${DATA}/cloud-stub-ran" ]]
[[ "$(cat "${DATA}/.package-assets-version")" == "asset-version-1" ]]

# --editor launches T8ditor from the same writable data directory.
out="$(HOME="${FIXTURE}/home" bash "${PKG}/T850.sh" --editor --width 800)"
[[ "${out}" == T8ditor$'\n'* ]]
[[ "${out}" == *"PWD=${DATA}"* ]]
[[ "${out}" == *$'ARG=--api\nARG=metal'* ]]
[[ "${out}" == *$'ARG=--width\nARG=800'* ]]

# --no-download skips the downloader; --reset-config restores config.json.
rm -f "${DATA}/cloud-stub-ran"
printf 'user edit\n' > "${DATA}/config.json"
out="$(HOME="${FIXTURE}/home" bash "${PKG}/T850.sh" --no-download --reset-config --scene 4 --sceneFile Scenes/HeightmapExample.t8scene)"
[[ ! -f "${DATA}/cloud-stub-ran" ]]
cmp -s "${PKG}/config.json" "${DATA}/config.json"
[[ "${out}" == *$'ARG=--scene\nARG=4'* ]]
[[ "${out}" == *$'ARG=--sceneFile\nARG=Scenes/HeightmapExample.t8scene'* ]]

# Explicit --data-dir wins; --help exits 0.
out="$(bash "${PKG}/T850.sh" --help)"
[[ "${out}" == *"--data-dir DIR"* ]]
ALT="${FIXTURE}/alt-data"
out="$(HOME="${FIXTURE}/home" bash "${PKG}/T850.sh" --no-download --data-dir "${ALT}")"
[[ "${out}" == *"PWD=${ALT}"* ]]
[[ -f "${ALT}/Assets/model-cloud-manifest.json" ]]

# --- Fake xcodebuild / xcrun tests for t850_select_xcode -------------------
FAKE_XCODE_BIN="${FIXTURE}/fake-xcode-bin"
FAKE_XCODE_DEV="${FIXTURE}/FakeXcode.app/Contents/Developer"
EMPTY_APPS="${FIXTURE}/empty-applications"
mkdir -p "${FAKE_XCODE_BIN}" "${FAKE_XCODE_DEV}" "${EMPTY_APPS}"
cat > "${FAKE_XCODE_BIN}/xcodebuild" <<'SH'
#!/usr/bin/env bash
if [[ -n "${FAKE_XCODE_FAIL:-}" ]]; then
  printf 'xcodebuild: error: fake failure\n'
  exit 1
fi
printf 'Xcode %s\nBuild version FAKE\n' "${FAKE_XCODE_VERSION:?}"
SH
cat > "${FAKE_XCODE_BIN}/xcrun" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${FAKE_XCODE_VERSION:-27.3}"
SH
chmod 755 "${FAKE_XCODE_BIN}/xcodebuild" "${FAKE_XCODE_BIN}/xcrun"

XCODE_CASE_LOG="${FIXTURE}/xcode-case.log"
# $1 name, $2 expected exit class (0 or nonzero), $3 fake Xcode version; rest
# are NAME=VALUE environment assignments (GITHUB_ACTIONS, T850_XCODE_...).
run_xcode_case() {
  local _name="$1" _expect="$2" _version="$3"; shift 3
  local _rc=0
  env -i PATH="${FAKE_XCODE_BIN}:/usr/bin:/bin:/usr/sbin:/sbin" \
    HOME="${FIXTURE}/home" FAKE_XCODE_VERSION="${_version}" "$@" \
    /bin/bash -c 'source "$1"; t850_select_xcode' _ "${SCRIPT_DIR}/ci_env.sh" \
    > "${XCODE_CASE_LOG}" 2>&1 || _rc=$?
  if [[ "${_expect}" == "0" && "${_rc}" -ne 0 ]]; then
    printf 'FAIL %s: expected exit 0, got %s:\n' "${_name}" "${_rc}"; cat "${XCODE_CASE_LOG}" >&2; exit 1
  fi
  if [[ "${_expect}" == "nonzero" && "${_rc}" -eq 0 ]]; then
    printf 'FAIL %s: expected nonzero exit:\n' "${_name}"; cat "${XCODE_CASE_LOG}" >&2; exit 1
  fi
  printf 'ok - %s (exit %s)\n' "${_name}" "${_rc}"
}
xcode_assert_has() {
  grep -Fq -- "$1" "${XCODE_CASE_LOG}" || { printf 'FAIL %s: %s missing from:\n' "$2" "$1"; cat "${XCODE_CASE_LOG}" >&2; exit 1; }
}
xcode_assert_lacks() {
  if grep -Fq -- "$1" "${XCODE_CASE_LOG}"; then
    printf 'FAIL %s: unexpected %s in:\n' "$2" "$1"; cat "${XCODE_CASE_LOG}" >&2; exit 1
  fi
}
xcode_assert_one_warning() {
  local _count
  _count="$(grep -c '^\[T850 ci\] WARNING:' "${XCODE_CASE_LOG}" || true)"
  [[ "${_count}" -eq 1 ]] || { printf 'FAIL %s: expected 1 warning, got %s:\n' "$1" "${_count}"; cat "${XCODE_CASE_LOG}" >&2; exit 1; }
}

run_xcode_case "Xcode 27.2 older locally fails" nonzero 27.2 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "Xcode 27.3 or newer is required (found 27.2 at ${FAKE_XCODE_DEV})" "older local"
xcode_assert_lacks "WARNING:" "older local"

run_xcode_case "Xcode 27.3 locally passes without warning" 0 27.3 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "[T850 ci] DEVELOPER_DIR=${FAKE_XCODE_DEV} (Xcode 27.3; macOS SDK 27.3, iOS SDK 27.3, Simulator SDK 27.3)" "equal local"
xcode_assert_lacks "WARNING:" "equal local"

run_xcode_case "Xcode 27.4 locally passes with one warning" 0 27.4 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "Xcode 27.4 is newer than the verified 27.3; continuing locally (CI pins 27.3)." "newer local"
xcode_assert_has "[T850 ci] DEVELOPER_DIR=${FAKE_XCODE_DEV} (Xcode 27.4; macOS SDK 27.4, iOS SDK 27.4, Simulator SDK 27.4)" "newer local"
xcode_assert_one_warning "newer local"

run_xcode_case "Xcode 27.10 locally is newer than 27.3" 0 27.10 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "Xcode 27.10 is newer than the verified 27.3; continuing locally (CI pins 27.3)." "newer 27.10"
xcode_assert_one_warning "newer 27.10"

run_xcode_case "Xcode 27.3.1 locally is newer than 27.3" 0 27.3.1 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "Xcode 27.3.1 is newer than the verified 27.3; continuing locally (CI pins 27.3)." "newer 27.3.1"

run_xcode_case "Xcode 27.3 with GITHUB_ACTIONS passes" 0 27.3 GITHUB_ACTIONS=true T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "[T850 ci] DEVELOPER_DIR=${FAKE_XCODE_DEV} (Xcode 27.3;" "equal CI"
xcode_assert_lacks "WARNING:" "equal CI"

run_xcode_case "Xcode 27.4 with GITHUB_ACTIONS fails" nonzero 27.4 GITHUB_ACTIONS=true T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "Xcode 27.3 is required (found 27.4 at ${FAKE_XCODE_DEV})" "newer CI"
xcode_assert_lacks "WARNING:" "newer CI"

run_xcode_case "no Xcode installed fails clearly" nonzero 27.3 T850_XCODE_APP_DIR="${EMPTY_APPS}"
xcode_assert_has "Xcode 27.3 was not found at ${EMPTY_APPS}/Xcode_27.3.app or ${EMPTY_APPS}/Xcode.app." "no Xcode"
xcode_assert_has "Set T850_XCODE_DEVELOPER_DIR to its Contents/Developer directory." "no Xcode"

run_xcode_case "non-numeric xcodebuild version fails clearly" nonzero not-a-version T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "did not report a numeric Xcode version (first line: 'Xcode not-a-version')" "malformed version"
xcode_assert_has "Expected Xcode 27.3 or newer." "malformed version"

run_xcode_case "xcodebuild failure is reported" nonzero 27.3 FAKE_XCODE_FAIL=1 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "xcodebuild failed with DEVELOPER_DIR=${FAKE_XCODE_DEV}: xcodebuild: error: fake failure" "xcodebuild failure"

echo "PASS macOS/iOS script syntax, T850.sh launcher fixture and Xcode version selection"
