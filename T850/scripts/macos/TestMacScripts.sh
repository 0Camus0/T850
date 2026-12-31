#!/usr/bin/env bash
# Syntax-check the macOS/iOS CI scripts and exercise the packaged T850.sh
# launcher against a fake read-only package (no build required).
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

echo "PASS macOS/iOS script syntax and T850.sh launcher fixture"
