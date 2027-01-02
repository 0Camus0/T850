#!/usr/bin/env bash
# T850 macOS launcher (shipped inside the T850-macOS-arm64-Release package).
#
# The package folder is treated as read-only: tracked assets and config.json are
# copied into a per-user writable data directory, cloud assets are downloaded
# there, and DayScene/T8ditor run with that directory as cwd so logs, dumps,
# shader/mesh caches and the cloud verification stamp never touch the package.
#
# Usage: ./T850.sh [options] [-- application args]
#   --editor            Launch T8ditor instead of DayScene.
#   --data-dir DIR      Writable data directory (default:
#                       $HOME/Library/Application Support/T850/DayScene, or
#                       $T850_MACOS_DATA_DIR when set).
#   --no-download       Skip DownloadCloudAssets.py (offline use).
#   --download-only     Stage the data directory and run DownloadCloudAssets.py
#                       with its progress on stdout, then exit (T850Launcher).
#   --reset-config      Replace the data-directory config.json from the package.
#   -h, --help          Show this help.
# All other arguments are passed to the executable (for example --scene 4
# --sceneFile Scenes/HeightmapExample.t8scene --game-selftest).
set -euo pipefail

# Finder-started apps have PATH=/usr/bin:/bin:/usr/sbin:/sbin; Homebrew tools
# live in /opt/homebrew/bin or /usr/local/bin. Add them at the end when they
# exist (T850_EXTRA_PATH_DIRS is a test override; ':' separated).
T850_EXTRA_PATH_DIRS="${T850_EXTRA_PATH_DIRS:-/opt/homebrew/bin:/usr/local/bin}"
_t850_old_ifs="${IFS}"
IFS=':'
for _t850_dir in ${T850_EXTRA_PATH_DIRS}; do
  [[ -n "${_t850_dir}" && -d "${_t850_dir}" ]] || continue
  case ":${PATH}:" in
    *":${_t850_dir}:"*) ;;
    *) export PATH="${PATH}:${_t850_dir}" ;;
  esac
done
IFS="${_t850_old_ifs}"
unset _t850_old_ifs _t850_dir

PACKAGE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="${T850_MACOS_DATA_DIR:-${HOME}/Library/Application Support/T850/DayScene}"
EDITOR=0
DOWNLOAD=1
DOWNLOAD_ONLY=0
RESET_CONFIG=0
APP_ARGS=()

usage() {
  cat <<'USAGE'
Usage: ./T850.sh [options] [-- application args]

Options:
  --editor            Launch T8ditor instead of DayScene.
  --data-dir DIR      Writable data directory (default: $HOME/Library/Application Support/T850/DayScene).
  --no-download       Skip cloud asset download/verification.
  --download-only     Stage the data directory and run the asset downloader with
                      progress on stdout, then exit without launching DayScene.
  --reset-config      Replace config.json in the data directory from the package.
  -h, --help          Show this help.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --editor) EDITOR=1; shift ;;
    --data-dir) DATA_DIR="$2"; shift 2 ;;
    --no-download|--skip-assets|--offline) DOWNLOAD=0; shift ;;
    --download-only|--assets-only) DOWNLOAD_ONLY=1; shift ;;
    --reset-config) RESET_CONFIG=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; APP_ARGS+=("$@"); break ;;
    *) APP_ARGS+=("$1"); shift ;;
  esac
done

if [[ "${EDITOR}" == "1" ]]; then
  EXECUTABLE="${PACKAGE_DIR}/T8ditor"
else
  EXECUTABLE="${PACKAGE_DIR}/DayScene"
fi
if [[ "${DOWNLOAD_ONLY}" != "1" ]]; then
  [[ -x "${EXECUTABLE}" ]] || { echo "[T850] Missing executable: ${EXECUTABLE}" >&2; exit 1; }
fi

mkdir -p "${DATA_DIR}" "${DATA_DIR}/logs"

# ---------------------------------------------------------------------------
# Tracked assets: copy into the writable tree when the package asset set changes.
# ---------------------------------------------------------------------------
ASSET_VERSION=""
if [[ -f "${PACKAGE_DIR}/.assets-version" ]]; then
  ASSET_VERSION="$(cat "${PACKAGE_DIR}/.assets-version")"
fi
APPLIED_VERSION=""
if [[ -f "${DATA_DIR}/.package-assets-version" ]]; then
  APPLIED_VERSION="$(cat "${DATA_DIR}/.package-assets-version")"
fi
if [[ -d "${PACKAGE_DIR}/Assets" && ( ! -d "${DATA_DIR}/Assets" || "${ASSET_VERSION}" != "${APPLIED_VERSION}" ) ]]; then
  mkdir -p "${DATA_DIR}/Assets"
  # ditto merges directories and preserves permissions; stale files from an older
  # package are harmless and cloud-downloaded binaries already present are kept.
  ditto "${PACKAGE_DIR}/Assets" "${DATA_DIR}/Assets"
  chmod -R u+w "${DATA_DIR}/Assets"
  if [[ -n "${ASSET_VERSION}" ]]; then
    printf '%s\n' "${ASSET_VERSION}" > "${DATA_DIR}/.package-assets-version"
  fi
fi
[[ -d "${DATA_DIR}/Assets" ]] || { echo "[T850] Package has no Assets directory." >&2; exit 1; }

# ---------------------------------------------------------------------------
# Config: keep user edits in the data directory, seed from the package once.
# ---------------------------------------------------------------------------
if [[ "${RESET_CONFIG}" == "1" || ! -f "${DATA_DIR}/config.json" ]]; then
  cp -f "${PACKAGE_DIR}/config.json" "${DATA_DIR}/config.json"
  chmod u+w "${DATA_DIR}/config.json"
fi

# ---------------------------------------------------------------------------
# Cloud assets: tracked files are in Assets/ already; DownloadCloudAssets.py
# fetches missing heavy models/textures and writes its verification stamp under
# the writable data directory.
# ---------------------------------------------------------------------------
DOWNLOAD_RC=0
if [[ "${DOWNLOAD}" == "1" && -f "${PACKAGE_DIR}/DownloadCloudAssets.py" ]]; then
  if command -v python3 >/dev/null 2>&1; then
    if [[ "${DOWNLOAD_ONLY}" == "1" ]]; then
      # Direct output (no log redirect) so T850Launcher can show the downloader's
      # "Downloaded i/N" progress lines; propagate its exit status.
      python3 "${PACKAGE_DIR}/DownloadCloudAssets.py" --root "${DATA_DIR}" \
        --jobs "${T850_CLOUD_DOWNLOAD_THREADS:-4}" \
        --fresh-seconds "${T850_CLOUD_FRESH_SECONDS:-300}" || DOWNLOAD_RC=$?
    elif ! python3 "${PACKAGE_DIR}/DownloadCloudAssets.py" --root "${DATA_DIR}" \
        --jobs "${T850_CLOUD_DOWNLOAD_THREADS:-4}" \
        --fresh-seconds "${T850_CLOUD_FRESH_SECONDS:-300}" \
        >> "${DATA_DIR}/logs/asset_download.log" 2>&1; then
      echo "[T850] Warning: cloud assets are incomplete; see ${DATA_DIR}/logs/asset_download.log" >&2
    fi
  else
    echo "[T850] Warning: python3 not found; skipping cloud asset download." >&2
    if [[ "${DOWNLOAD_ONLY}" == "1" ]]; then
      DOWNLOAD_RC=1
    fi
  fi
fi
if [[ "${DOWNLOAD_ONLY}" == "1" ]]; then
  exit "${DOWNLOAD_RC}"
fi
[[ -x "${EXECUTABLE}" ]] || { echo "[T850] Missing executable: ${EXECUTABLE}" >&2; exit 1; }

# MoltenVK ICD is bundled for --api vulkan; the default native Metal path ignores it.
if [[ -f "${PACKAGE_DIR}/lib/MoltenVK_icd.json" ]]; then
  export VK_DRIVER_FILES="${PACKAGE_DIR}/lib/MoltenVK_icd.json"
fi
export SDL_VIDEO_MINIMIZE_ON_FOCUS_LOSS=0
export SDL_GAMECONTROLLER_USE_BUTTON_LABELS=1

cd "${DATA_DIR}"
if [[ "${EDITOR}" == "1" ]]; then
  exec "${EXECUTABLE}" --api metal --logLevel info ${APP_ARGS[@]+"${APP_ARGS[@]}"}
fi
exec "${EXECUTABLE}" --config "${DATA_DIR}/config.json" ${APP_ARGS[@]+"${APP_ARGS[@]}"}
