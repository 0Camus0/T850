#!/usr/bin/env bash
# Install the user-level macOS build toolchain for the T850 macOS SDL/Vulkan
# (MoltenVK) target. Nothing here needs root: tools land in
# ${HOME}/.local/opt and are symlinked into ${HOME}/.local/bin.
#
# Prerequisites owned by macOS itself (install full Xcode, not only the Command
# Line Tools, from the App Store or developer.apple.com, then agree to the Xcode
# license once):
#   sudo xcodebuild -license accept
#
# Usage:
#   ./scripts/macos/SetupMacToolchain.sh
#
# Environment overrides:
#   T850_MAC_TOOLCHAIN_PREFIX   install root (default: $HOME/.local/opt)
#   T850_MAC_TOOLCHAIN_BIN      symlink dir  (default: $HOME/.local/bin)
#   T850_MAC_TOOLCHAIN_DOWNLOAD download cache (default: mktemp dir)
set -euo pipefail

CMAKE_VERSION="4.5.2"
NINJA_VERSION="1.13.2"
PKGCONF_VERSION="3.0.12"
MOLTENVK_VERSION="1.4.2"

PREFIX="${T850_MAC_TOOLCHAIN_PREFIX:-$HOME/.local/opt}"
BIN_DIR="${T850_MAC_TOOLCHAIN_BIN:-$HOME/.local/bin}"
DOWNLOAD_DIR="${T850_MAC_TOOLCHAIN_DOWNLOAD:-}"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ci_env.sh
source "${SCRIPT_DIR}/ci_env.sh"

log() { printf '[T850 macos] %s\n' "$*"; }

if [[ "$(uname -s)" != "Darwin" || "$(uname -m)" != "arm64" ]]; then
  log "This script targets arm64 macOS (Apple Silicon); detected $(uname -s) $(uname -m)."
  exit 1
fi

# The active developer directory can be Xcode.app whose license is not agreed
# yet, which makes /usr/bin/git, clang and xcrun fail. Prefer the Command Line
# Tools when that happens so this script can run before the sudo license step.
if ! xcrun --show-sdk-path >/dev/null 2>&1 && [[ -d /Library/Developer/CommandLineTools ]]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  log "DEVELOPER_DIR=$DEVELOPER_DIR (Xcode license not agreed for the active Xcode)"
fi

command -v curl >/dev/null || { log "curl is required"; exit 1; }
command -v tar >/dev/null || { log "tar is required"; exit 1; }
command -v git >/dev/null || { log "git is required"; exit 1; }

mkdir -p "${PREFIX}" "${BIN_DIR}"

if [[ -z "${DOWNLOAD_DIR}" ]]; then
  DOWNLOAD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/t850-macos-toolchain.XXXXXX")"
  trap 't850_remove_dir "${DOWNLOAD_DIR}" || true' EXIT
fi
mkdir -p "${DOWNLOAD_DIR}"

fetch() { # fetch <url> <file>
  local url="$1" out="$2"
  if [[ ! -s "${out}" ]]; then
    log "Downloading ${url}"
    curl -fL --retry 3 --connect-timeout 20 -o "${out}" "${url}"
  fi
}

# --- CMake -----------------------------------------------------------------
if [[ ! -x "${PREFIX}/CMake.app/Contents/bin/cmake" ]]; then
  archive="${DOWNLOAD_DIR}/cmake-${CMAKE_VERSION}-macos-universal.tar.gz"
  fetch "https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION}/cmake-${CMAKE_VERSION}-macos-universal.tar.gz" "${archive}"
  t850_remove_dir "${DOWNLOAD_DIR}/cmake-extract"
  t850_remove_dir "${PREFIX}/CMake.app"
  mkdir -p "${DOWNLOAD_DIR}/cmake-extract"
  tar xzf "${archive}" -C "${DOWNLOAD_DIR}/cmake-extract"
  cp -R "${DOWNLOAD_DIR}/cmake-extract/cmake-${CMAKE_VERSION}-macos-universal/CMake.app" "${PREFIX}/CMake.app"
fi
for tool in cmake ctest cpack; do
  ln -sf "${PREFIX}/CMake.app/Contents/bin/${tool}" "${BIN_DIR}/${tool}"
done

# --- Ninja -----------------------------------------------------------------
if [[ ! -x "${BIN_DIR}/ninja" ]]; then
  archive="${DOWNLOAD_DIR}/ninja-${NINJA_VERSION}-mac.zip"
  fetch "https://github.com/ninja-build/ninja/releases/download/v${NINJA_VERSION}/ninja-mac.zip" "${archive}"
  t850_remove_dir "${DOWNLOAD_DIR}/ninja-extract"
  mkdir -p "${DOWNLOAD_DIR}/ninja-extract"
  unzip -q "${archive}" -d "${DOWNLOAD_DIR}/ninja-extract"
  install -m 755 "${DOWNLOAD_DIR}/ninja-extract/ninja" "${BIN_DIR}/ninja"
fi

# --- pkg-config (pkgconf) --------------------------------------------------
# vcpkg ports on macOS call pkg-config; Homebrew is not required.
if [[ ! -x "${PREFIX}/pkgconf/bin/pkgconf" ]]; then
  archive="${DOWNLOAD_DIR}/pkgconf-${PKGCONF_VERSION}.tar.xz"
  fetch "https://github.com/pkgconf/pkgconf/releases/download/pkgconf-${PKGCONF_VERSION}/pkgconf-${PKGCONF_VERSION}.tar.xz" "${archive}"
  t850_remove_dir "${DOWNLOAD_DIR}/pkgconf-${PKGCONF_VERSION}"
  tar xJf "${archive}" -C "${DOWNLOAD_DIR}"
  (
    cd "${DOWNLOAD_DIR}/pkgconf-${PKGCONF_VERSION}"
    ./configure --prefix="${PREFIX}/pkgconf" >/dev/null
    make -j"$(sysctl -n hw.ncpu)" >/dev/null
    make install >/dev/null
  )
fi
ln -sf "${PREFIX}/pkgconf/bin/pkgconf" "${BIN_DIR}/pkgconf"
ln -sf "${PREFIX}/pkgconf/bin/pkgconf" "${BIN_DIR}/pkg-config"

# --- MoltenVK --------------------------------------------------------------
# The Vulkan loader needs an ICD; MoltenVK is the Vulkan-on-Metal driver.
# vcpkg at the pinned commit has no moltenvk port, so install the official
# release: dylib + MoltenVK_icd.json under ${PREFIX}/MoltenVK.
MOLTENVK_ICD="${PREFIX}/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json"
if [[ ! -f "${MOLTENVK_ICD}" ]]; then
  archive="${DOWNLOAD_DIR}/MoltenVK-${MOLTENVK_VERSION}-macos.tar"
  fetch "https://github.com/KhronosGroup/MoltenVK/releases/download/v${MOLTENVK_VERSION}/MoltenVK-macos.tar" "${archive}"
  t850_remove_dir "${PREFIX}/MoltenVK"
  member="MoltenVK-${MOLTENVK_VERSION}"
  tar xf "${archive}" -C "${DOWNLOAD_DIR}"
  if [[ -d "${DOWNLOAD_DIR}/${member}/MoltenVK" ]]; then
    mkdir -p "${PREFIX}/MoltenVK"
    cp -R "${DOWNLOAD_DIR}/${member}/." "${PREFIX}/MoltenVK/"
  else
    mkdir -p "${PREFIX}/MoltenVK"
    cp -R "${DOWNLOAD_DIR}/MoltenVK/." "${PREFIX}/MoltenVK/"
  fi
  t850_remove_dir "${DOWNLOAD_DIR}/${member}"
  t850_remove_dir "${DOWNLOAD_DIR}/MoltenVK"
fi

# --- vcpkg (pinned submodule) ---------------------------------------------
VCPKG_DIR="${SOURCE_ROOT}/Librerias/vcpkg"
if [[ ! -f "${VCPKG_DIR}/vcpkg" ]]; then
  log "Initialising the vcpkg submodule"
  git -C "${REPO_ROOT}" submodule update --init T850/Librerias/vcpkg
  (cd "${VCPKG_DIR}" && sh bootstrap-vcpkg.sh -disableMetrics)
fi

export PATH="${BIN_DIR}:${PATH}"
log "cmake   $(cmake --version | head -1)"
log "ninja   $(ninja --version)"
log "pkgconf $(pkg-config --version)"
log "vcpkg   $("${VCPKG_DIR}/vcpkg" version | head -1)"
log "MoltenVK ICD: ${MOLTENVK_ICD}"
log "Toolchain ready. Export PATH=\"${BIN_DIR}:\$PATH\" in new shells (it is already on PATH in this account)."
