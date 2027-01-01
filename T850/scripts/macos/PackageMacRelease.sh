#!/usr/bin/env bash
# Stage and package the macOS arm64 Release runtime as
# T850-macOS-arm64-Release.zip. All non-system dylibs are bundled with
# @executable_path/lib rpaths, binaries are ad-hoc signed, tracked assets and
# the cloud manifest are included, license texts are bundled, and a launcher
# script keeps writes out of the package directory.
#
# MoltenVK always comes from the pinned release archive (verified by SHA-256),
# never from a local ~/.local/opt copy, so local and CI packages ship the same
# libMoltenVK.dylib.
#
# Usage: PackageMacRelease.sh [--configuration Release] [--output PATH]
#                             [--skip-moltenvk]
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ci_env.sh
source "${SCRIPT_DIR}/ci_env.sh"

CONFIG="Release"
OUTPUT="${REPO_ROOT}/T850/artifacts/macos/T850-macOS-arm64-Release.zip"
SKIP_MOLTENVK=0
MOLTENVK_VERSION="1.4.2"
MOLTENVK_ARCHIVE_SHA256="f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e"
MOLTENVK_DYLIB_SHA256="aef00b13bcc808adf15b85bef9ae67393d92be7ed5dfe41cad16fa809e4a4c5f"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configuration|--config) CONFIG="$2"; shift 2 ;;
    --output) OUTPUT="$2"; shift 2 ;;
    --skip-moltenvk) SKIP_MOLTENVK=1; shift ;;
    -h|--help)
      cat <<'USAGE'
Usage: PackageMacRelease.sh [options]
  --configuration NAME  Build configuration (default Release)
  --output PATH         Output zip (default T850/artifacts/macos/T850-macOS-arm64-Release.zip)
  --skip-moltenvk       Do not bundle libMoltenVK.dylib + MoltenVK_icd.json
USAGE
      exit 0
      ;;
    *) t850_die "Unknown option: $1" ;;
  esac
done

t850_require_tools otool install_name_tool codesign vtool zip python3 git rsync shasum curl tar
[[ "${OUTPUT}" = /* ]] || OUTPUT="${REPO_ROOT}/${OUTPUT}"

RUNTIME_DIR="${SOURCE_ROOT}/bin/macOS/${CONFIG}"
[[ -x "${RUNTIME_DIR}/DayScene" ]] || t850_die "Missing ${RUNTIME_DIR}/DayScene; run BuildMacRelease.sh first."
[[ -x "${RUNTIME_DIR}/T8ditor" ]] || t850_die "Missing ${RUNTIME_DIR}/T8ditor; run BuildMacRelease.sh first."

STAGE_NAME="T850-macOS-arm64-Release"
STAGE_PARENT="${SOURCE_ROOT}/build/macos-package"
STAGE="${STAGE_PARENT}/${STAGE_NAME}"
t850_remove_dir "${STAGE_PARENT}"
mkdir -p "${STAGE}/lib" "${STAGE}/Assets" "$(dirname -- "${OUTPUT}")"

cp "${RUNTIME_DIR}/DayScene" "${STAGE}/DayScene"
cp "${RUNTIME_DIR}/T8ditor" "${STAGE}/T8ditor"
chmod 755 "${STAGE}/DayScene" "${STAGE}/T8ditor"

# --- Bundled dylib: Vulkan loader (linked by DayScene/T8ditor for the MoltenVK fallback)
VCPKG_INSTALLED_DIR="${SOURCE_ROOT}/Librerias/vcpkg/installed/arm64-osx"
VCPKG_LIB_DIR="${VCPKG_INSTALLED_DIR}/lib"
VCPKG_VULKAN_LICENSE="${VCPKG_INSTALLED_DIR}/share/vulkan-loader/copyright"
[[ -f "${VCPKG_VULKAN_LICENSE}" ]] || t850_die "Missing vcpkg Vulkan loader license: ${VCPKG_VULKAN_LICENSE}"
mkdir -p "${STAGE}/licenses"
cp "${REPO_ROOT}/LICENSE" "${STAGE}/LICENSE"
cp "${VCPKG_VULKAN_LICENSE}" "${STAGE}/licenses/vulkan-loader.txt"
VULKAN_DYLIB=""
if [[ -f "${VCPKG_LIB_DIR}/libvulkan.1.4.341.dylib" ]]; then
  VULKAN_DYLIB="${VCPKG_LIB_DIR}/libvulkan.1.4.341.dylib"
else
  VULKAN_DYLIB="$(find "${VCPKG_LIB_DIR}" -maxdepth 1 -type f -name 'libvulkan.*.dylib' | head -1 || true)"
fi
[[ -n "${VULKAN_DYLIB}" ]] || t850_die "Could not find the vcpkg arm64-osx libvulkan dylib in ${VCPKG_LIB_DIR}."
cp "${VULKAN_DYLIB}" "${STAGE}/lib/$(basename -- "${VULKAN_DYLIB}")"
VULKAN_BASENAME="$(basename -- "${VULKAN_DYLIB}")"

# Replace any embedded absolute vcpkg/build path ending in /etc (the Vulkan
# loader bakes its SYSCONFDIR at build time) with /etc, NUL-padded in place.
python3 - "${STAGE}/lib/${VULKAN_BASENAME}" <<'PY'
import pathlib, re, sys
path = pathlib.Path(sys.argv[1])
data = path.read_bytes()
pattern = re.compile(rb'/[^\x00]*?(?:vcpkg|packages|/Users/|/private/var/)[^\x00]*?/etc(?=\x00)')
def repl(match):
    value = match.group(0)
    return b'/etc' + b'\x00' * (len(value) - 4)
updated = pattern.sub(repl, data)
if updated != data:
    path.write_bytes(updated)
    print(f"[T850 ci] patched embedded build paths in {path.name}")
PY

# --- MoltenVK fallback (not linked; loaded through MoltenVK_icd.json)
# Always use the pinned release archive so local and CI packages contain the
# same libMoltenVK.dylib; stop on an archive or dylib hash mismatch.
if [[ "${SKIP_MOLTENVK}" != "1" ]]; then
  MOLTENVK_CACHE_DIR="${SOURCE_ROOT}/build/macos-package-cache/MoltenVK-${MOLTENVK_VERSION}"
  MOLTENVK_ARCHIVE="${MOLTENVK_CACHE_DIR}/MoltenVK-${MOLTENVK_VERSION}-macos.tar"
  if [[ ! -f "${MOLTENVK_ARCHIVE}" ]]; then
    mkdir -p "${MOLTENVK_CACHE_DIR}"
    t850_log "Downloading MoltenVK ${MOLTENVK_VERSION} archive (pinned SHA-256)"
    curl -fL --retry 3 --connect-timeout 20 -o "${MOLTENVK_ARCHIVE}.tmp" \
      "https://github.com/KhronosGroup/MoltenVK/releases/download/v${MOLTENVK_VERSION}/MoltenVK-macos.tar" \
      || t850_die "Failed to download MoltenVK ${MOLTENVK_VERSION}."
    mv "${MOLTENVK_ARCHIVE}.tmp" "${MOLTENVK_ARCHIVE}"
  fi
  ACTUAL_ARCHIVE_SHA256="$(shasum -a 256 "${MOLTENVK_ARCHIVE}" | awk '{print $1}')"
  [[ "${ACTUAL_ARCHIVE_SHA256}" == "${MOLTENVK_ARCHIVE_SHA256}" ]] || \
    t850_die "MoltenVK ${MOLTENVK_VERSION} archive SHA-256 mismatch: expected ${MOLTENVK_ARCHIVE_SHA256}, got ${ACTUAL_ARCHIVE_SHA256} (${MOLTENVK_ARCHIVE})."
  if [[ ! -f "${MOLTENVK_CACHE_DIR}/libMoltenVK.dylib" || ! -f "${MOLTENVK_CACHE_DIR}/MoltenVK_icd.json" || ! -f "${MOLTENVK_CACHE_DIR}/LICENSE" ]]; then
    EXTRACT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/t850-moltenvk.XXXXXX")"
    tar xf "${MOLTENVK_ARCHIVE}" -C "${EXTRACT_DIR}"
    FOUND_DYLIB="$(find "${EXTRACT_DIR}" -name libMoltenVK.dylib -type f | head -1 || true)"
    [[ -n "${FOUND_DYLIB}" ]] || { rm -rf "${EXTRACT_DIR}"; t850_die "MoltenVK archive did not contain libMoltenVK.dylib."; }
    FOUND_ICD="$(find "${EXTRACT_DIR}" -name MoltenVK_icd.json -type f | head -1 || true)"
    FOUND_LICENSE="$(find "${EXTRACT_DIR}" -name LICENSE -type f | head -1 || true)"
    [[ -n "${FOUND_LICENSE}" ]] || { rm -rf "${EXTRACT_DIR}"; t850_die "MoltenVK archive did not contain LICENSE."; }
    cp "${FOUND_DYLIB}" "${MOLTENVK_CACHE_DIR}/libMoltenVK.dylib"
    cp "${FOUND_LICENSE}" "${MOLTENVK_CACHE_DIR}/LICENSE"
    if [[ -n "${FOUND_ICD}" ]]; then
      cp "${FOUND_ICD}" "${MOLTENVK_CACHE_DIR}/MoltenVK_icd.json"
    else
      printf '%s\n' '{"file_format_version":"1.0.0","ICD":{"library_path":"./libMoltenVK.dylib","api_version":"1.4.0","is_portability_driver":true}}' \
        > "${MOLTENVK_CACHE_DIR}/MoltenVK_icd.json"
    fi
    rm -rf "${EXTRACT_DIR}"
  fi
  ACTUAL_DYLIB_SHA256="$(shasum -a 256 "${MOLTENVK_CACHE_DIR}/libMoltenVK.dylib" | awk '{print $1}')"
  [[ "${ACTUAL_DYLIB_SHA256}" == "${MOLTENVK_DYLIB_SHA256}" ]] || \
    t850_die "libMoltenVK.dylib SHA-256 mismatch: expected ${MOLTENVK_DYLIB_SHA256}, got ${ACTUAL_DYLIB_SHA256}."
  cp "${MOLTENVK_CACHE_DIR}/libMoltenVK.dylib" "${STAGE}/lib/libMoltenVK.dylib"
  cp "${MOLTENVK_CACHE_DIR}/MoltenVK_icd.json" "${STAGE}/lib/MoltenVK_icd.json"
  cp "${MOLTENVK_CACHE_DIR}/LICENSE" "${STAGE}/licenses/moltenvk.txt"
  python3 - "${STAGE}/lib/MoltenVK_icd.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
data = json.loads(path.read_text(encoding='utf-8'))
data.setdefault('ICD', {})['library_path'] = './libMoltenVK.dylib'
path.write_text(json.dumps(data, indent=4) + '\n', encoding='utf-8')
PY
fi

# --- Rewrite executable rpaths: the build's vcpkg rpath is absolute.
fix_rpaths() {
  local exe="$1"
  local rp
  while IFS= read -r rp; do
    [[ -n "${rp}" ]] || continue
    install_name_tool -delete_rpath "${rp}" "${exe}"
  done < <(otool -l "${exe}" | awk '/cmd LC_RPATH/{want=1; next} want && /^[[:space:]]*path /{print $2; want=0}')
  install_name_tool -add_rpath "@executable_path/lib" "${exe}"
}
fix_rpaths "${STAGE}/DayScene"
fix_rpaths "${STAGE}/T8ditor"
install_name_tool -id "@rpath/${VULKAN_BASENAME}" "${STAGE}/lib/${VULKAN_BASENAME}"

# --- Tracked (and currently non-ignored working-tree) assets + cloud manifest
ASSET_LIST="$(mktemp "${TMPDIR:-/tmp}/t850-assets.XXXXXX")"
trap 'rm -f "${ASSET_LIST}"' EXIT
while IFS= read -r -d '' path; do
  rel="${path#T850/Assets/}"
  case "${rel}" in
    .t850-cloud-assets.json|*.download|*.DS_Store) continue ;;
    .t8cache/*|*/.t8cache/*|Shaders/.t8shadercache/*|Textures/GeneratedIBLCache/*) continue ;;
  esac
  printf '%s\n' "${rel}" >> "${ASSET_LIST}"
done < <(git -C "${REPO_ROOT}" ls-files -z --cached --others --exclude-standard -- \
  T850/Assets/Shaders T850/Assets/Models T850/Assets/Fonts T850/Assets/Textures \
  T850/Assets/Scenes T850/Assets/Layouts T850/Assets/model-cloud-manifest.json)
[[ -s "${ASSET_LIST}" ]] || t850_die "No tracked assets were found for the package."
rsync -a --files-from="${ASSET_LIST}" "${SOURCE_ROOT}/Assets/" "${STAGE}/Assets/"
[[ -f "${STAGE}/Assets/model-cloud-manifest.json" ]] || t850_die "Assets/model-cloud-manifest.json is missing from the package."
for asset in Shaders Models Fonts Textures Scenes Layouts; do
  [[ -d "${STAGE}/Assets/${asset}" ]] || t850_die "Assets/${asset} is missing from the package."
done

# Content stamp so the launcher refreshes its writable copy when assets change.
ASSET_VERSION="$(find "${STAGE}/Assets" -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | awk '{print $1}')"
printf '%s\n' "${ASSET_VERSION}" > "${STAGE}/.assets-version"

# --- Launcher, config, cloud downloader
cp "${SCRIPT_DIR}/T850.sh" "${STAGE}/T850.sh"
cp "${SCRIPT_DIR}/T850.command" "${STAGE}/T850.command"
cp "${SCRIPT_DIR}/config_macos.json" "${STAGE}/config.json"
cp "${SOURCE_ROOT}/steamdeck/DownloadCloudAssets.py" "${STAGE}/DownloadCloudAssets.py"
chmod 755 "${STAGE}/T850.sh" "${STAGE}/T850.command" "${STAGE}/DownloadCloudAssets.py"

# --- Native macOS launcher app (SwiftUI, built by BuildMacLauncher.sh)
bash "${SCRIPT_DIR}/BuildMacLauncher.sh"
LAUNCHER_APP="${SOURCE_ROOT}/bin/macOS/Launcher/T850Launcher.app"
[[ -d "${LAUNCHER_APP}" ]] || t850_die "Missing ${LAUNCHER_APP}; BuildMacLauncher.sh did not produce it."
cp -R "${LAUNCHER_APP}" "${STAGE}/T850Launcher.app"
chmod -R u+w "${STAGE}/T850Launcher.app"
codesign --force --deep --sign - "${STAGE}/T850Launcher.app" >/dev/null
codesign --verify --deep --strict "${STAGE}/T850Launcher.app" || t850_die "codesign verification failed for T850Launcher.app."

# --- Ad-hoc sign every Mach-O (no identity required)
for dylib in "${STAGE}/lib/"*.dylib; do
  codesign --force --deep --sign - "${dylib}"
done
codesign --force --deep --sign - "${STAGE}/DayScene"
codesign --force --deep --sign - "${STAGE}/T8ditor"
for macho in "${STAGE}/DayScene" "${STAGE}/T8ditor" "${STAGE}/lib/"*.dylib; do
  codesign --verify --strict "${macho}" || t850_die "codesign verification failed for ${macho}."
done

rm -f "${OUTPUT}"
(cd "${STAGE_PARENT}" && zip -qry -X "${OUTPUT}" "${STAGE_NAME}")
t850_remove_dir "${STAGE_PARENT}"
[[ -s "${OUTPUT}" ]] || t850_die "Package was not created: ${OUTPUT}"
t850_log "Created ${OUTPUT} ($(du -h "${OUTPUT}" | awk '{print $1}'), sha256 $(shasum -a 256 "${OUTPUT}" | awk '{print $1}'))"
